#!/bin/sh
# MCP のツールの呼び出しの前に、利用者が許可していないツールを止める PreToolUse フック（マッチャー mcp__.*）。
#
# MCP のツールは OS のサンドボックスの外で動き、外の状態を変えうる。permissions.allow にも permissions.deny にも
# ないツールは、自動承認のモードでは分類器の判定で問いなしに動く。このフックは、そうしたツールを止め、操作を
# 「承認なしで実行できる」か「実行できない」のどちらかにする（docs/architecture.md の原則 3）。
#
# 通すのは、ツールの名前が、ユーザー設定か管理設定の permissions.allow の次の規則に一致する呼び出しだけである。
# - 完全な名前の規則（mcp__<サーバー>__<ツール>）
# - サーバーのすべてのツールの規則（mcp__<サーバー>__*）
# プロジェクトの設定（.claude/settings.json、.claude/settings.local.json）の allow は数えない。複製した
# リポジトリが自分で許可を広げられないようにするためである。テストのための SANDBOX_ALLOW_EXTRA_MANAGED_DIR も
# 数えない。通すときは何も出力せず、Claude Code の権限のルールに判定を任せる（deny の規則はそのまま効く）。
# それ以外は deny を返し、利用者が自分のシェルで実行する allow.sh add mcpallow と mcpdeny のコマンドを示す。
# CLAUDE_CONFIG_DIR が ~/.claude でない、設定を読めない、JSON でない、jq や lib.sh がないなど、判定できない
# ときも deny を返す。
# 読むのは設定ファイルだけであり、書き込みも通信もしない。常に終了コード 0 を返す。

FALLBACK_DENY='{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"Blocked: could not tell whether this MCP tool is allowed. The user should check that the settings file is readable, that jq is installed, and that CLAUDE_CONFIG_DIR does not point away from ~/.claude."}}'

deny_fallback() {
    printf '%s\n' "$FALLBACK_DENY"
    exit 0
}

command -v jq >/dev/null 2>&1 || deny_fallback
# スクリプトの場所は、外の道具（dirname）を使わずに求める。道具が失敗すると、作業ディレクトリの lib.sh を
# 読み込んでしまうためである。lib.sh を読む前なので共有できず、allow.sh、deny-prompt-hook.sh、detect-hook.sh、
# mcp-allow-hook.sh と、スキル mcp-onboard の apply-list.sh に同じ処理がある。変えるときは 5 か所を変える。
# 失敗したときの終わり方だけは、スクリプトの役割ごとに違う（allow.sh と apply-list.sh は exit 2、detect-hook.sh と
# deny-prompt-hook.sh は exit 0、mcp-allow-hook.sh は deny_fallback）。
# $0 に / がないのは、作業ディレクトリのスクリプトを名前だけで実行したときである。シェルが PATH から探した
# ときも / がなくなるため、作業ディレクトリにそのスクリプトがなければ止める。
case $0 in
    */*) SCRIPT_DIR=${0%/*} ;;
    *)
        [ -f "./$0" ] || deny_fallback
        SCRIPT_DIR=.
        ;;
esac
SCRIPT_DIR=$(CDPATH='' cd -- "${SCRIPT_DIR:-/}" && pwd -P) && [ -n "$SCRIPT_DIR" ] || deny_fallback
# 読めない lib.sh を読み込むと、シェルが止まり、何も返さなくなる。読めるときだけ読み込む。
[ -f "$SCRIPT_DIR/lib.sh" ] && [ -r "$SCRIPT_DIR/lib.sh" ] && . "$SCRIPT_DIR/lib.sh" || deny_fallback

INPUT=$(cat) || deny_fallback
# ツールの名前を取り出す。入力が JSON のオブジェクトでないか、名前が文字列でなければ判定できない。
TOOL_NAME=$(printf '%s' "$INPUT" | jq -er 'if type == "object" and (.tool_name | type) == "string" then .tool_name else error("no tool name") end' 2>/dev/null) \
    || deny_fallback
# マッチャーの外のツールは扱わない。登録を誤ったときに、ほかのツールを止めないためである。
case $TOOL_NAME in
    mcp__*) ;;
    *) exit 0 ;;
esac

# permissions.allow の規則を集める。第 1 引数のファイルがなければ何も出さない。あるのに読めない、JSON でない、
# あるかないかを確かめられない（lib.sh の sa_is_absent）ときは偽を返す。permissions.allow が文字列の配列でない
# ときも、読み違えたまま判定しないよう偽を返す。
ALLOW_FILTER='
  if type != "object" then error("not an object")
  elif .permissions == null then empty
  elif (.permissions | type) != "object" then error("permissions")
  elif .permissions.allow == null then empty
  elif (.permissions.allow | type) != "array" or any(.permissions.allow[]; type != "string") then error("allow")
  else .permissions.allow[] end'
read_allow() {
    if [ -e "$1" ]; then
        [ -f "$1" ] && [ -r "$1" ] || return 1
        jq -cn --slurpfile file "$1" '$file[]' >/dev/null 2>&1 || return 1
        jq -r "$ALLOW_FILTER" "$1" 2>/dev/null
    else
        sa_is_absent "$1"
    fi
}

# 第 1 引数の管理設定のディレクトリの allow の規則を出す。
read_managed_allow() {
    read_allow "$1/managed-settings.json" || return 1
    if [ -e "$1/managed-settings.d" ]; then
        # 中を一覧できないと、読まない設定が残るため判定できないものとする。
        [ -d "$1/managed-settings.d" ] && [ -r "$1/managed-settings.d" ] && [ -x "$1/managed-settings.d" ] || return 1
        # Claude Code がドットで始まる名前のファイルを読むかを確かめていないため、それらも読む。
        for file in "$1/managed-settings.d"/*.json "$1/managed-settings.d"/.[!.]*.json "$1/managed-settings.d"/..?*.json; do
            read_allow "$file" || return 1
        done
    else
        sa_is_absent "$1/managed-settings.d"
    fi
}

# ユーザー設定の場所は、ホームの .claude の下である。CLAUDE_CONFIG_DIR があって、正規化した値がそこでなければ、
# 読むべき設定を確かめられないものとして止める（deny-prompt-hook.sh と同じ条件。docs/architecture.md の 4.5）。
HOME_DIR=$(sa_normalize "${HOME:-/}") && [ -n "$HOME_DIR" ] && [ "$HOME_DIR" != / ] || deny_fallback
if [ -n "${CLAUDE_CONFIG_DIR:-}" ]; then
    CONFIG_DIR=$(sa_normalize "$CLAUDE_CONFIG_DIR") && [ "$CONFIG_DIR" = "$HOME_DIR/.claude" ] || deny_fallback
fi
CONFIG_DIR=$HOME_DIR/.claude
# 管理設定の場所。テストは、このスクリプトを写して 2 つの値を一時ディレクトリに置き換える。環境変数などで
# 場所を変える仕組みは、許可を広げる経路になるため置かない。
MANAGED_DIR_MACOS="/Library/Application Support/ClaudeCode"
MANAGED_DIR_LINUX=/etc/claude-code
RULES=$(
    read_allow "$CONFIG_DIR/settings.json" || exit 1
    read_managed_allow "$MANAGED_DIR_MACOS" || exit 1
    read_managed_allow "$MANAGED_DIR_LINUX" || exit 1
) || deny_fallback

# 規則とツールの名前を比べる。完全な名前の規則はワイルドカードと括弧を含まないものに限る。サーバーの規則は
# mcp__<サーバー>__* の形で、サーバーの名前が空でなく、ワイルドカードと括弧と __ を含まないものに限る。サーバーの
# 名前は mcp__ の後の最初の __ の前までであり（allow.sh の mcp_rule_form と同じ読み方）、mcp__a__b__* はサーバー a の
# ツール b__* の規則として読めるため、サーバー a__b のすべてのツールとしては数えない。
# ほかの形（mcp__*、mcp__<サーバー>、ツールの名前の途中のワイルドカード、括弧つきの規則）は数えない。
MATCH_FILTER='
  def plain: test("^[^*?()\\[\\]{}\\s]+$");
  [ $rules | split("\n")[] | select(length > 0)
    | . as $rule
    | select(
        ($rule | plain) and $rule == $tool
        or (($rule | startswith("mcp__")) and ($rule | endswith("__*"))
            and ($rule[5:-3] as $server | ($server | length) > 0 and ($server | plain)
                 and ($server | contains("__") | not))
            and ($tool | startswith($rule[:-1]))
            and ($tool | length) > ($rule | length) - 1) ) ]
  | length > 0'
MATCHED=$(jq -nr --arg rules "$RULES" --arg tool "$TOOL_NAME" "$MATCH_FILTER" 2>/dev/null) || deny_fallback
[ "$MATCHED" = true ] && exit 0
[ "$MATCHED" = false ] || deny_fallback

# 利用者が貼るコマンドに入れるため、ツールの名前はシェルで安全に貼れる形にする。
QUOTED_TOOL=$(sa_quote "$TOOL_NAME") && [ -n "$QUOTED_TOOL" ] || deny_fallback
ALLOW_COMMAND="sh ~/.claude/skills/sandbox-allow/scripts/allow.sh add"
jq -cn --arg tool "$TOOL_NAME" --arg allow_cmd "$ALLOW_COMMAND mcpallow $QUOTED_TOOL --reason \"<reason>\" --yes" \
    --arg deny_cmd "$ALLOW_COMMAND mcpdeny $QUOTED_TOOL --reason \"<reason>\"" \
    '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny",
  permissionDecisionReason: ("Blocked: MCP tool " + $tool + " is not in permissions.allow of the user or managed settings."
    + "\n\nIf the tool only reads, the user can allow it from their own terminal:\n  "
    + $allow_cmd
    + "\n\nIf the tool changes anything, deny it and do that work in the service itself:\n  " + $deny_cmd
    + "\n\nThe user decides which. Rules in a project .claude/settings.json do not count. Do not retry this call; tell the user.")}}' \
    2>/dev/null || deny_fallback
