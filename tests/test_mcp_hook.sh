# skills/sandbox-allow/scripts/mcp-allow-hook.sh とその登録を検査する。tests/run.sh から読み込まれる。

MCP_HOOK=skills/sandbox-allow/scripts/mcp-allow-hook.sh
MCP_WORK=$(mktemp -d "${TMPDIR:-/tmp}/mcp-hook.XXXXXX")
MCP_WORK=$(CDPATH='' cd -P -- "$MCP_WORK" && pwd -P)
MCP_HOME="$MCP_WORK/home"
MCP_PROJECT="$MCP_WORK/project"
MCP_MANAGED_MAC="$MCP_WORK/managed-mac"
MCP_MANAGED_LINUX="$MCP_WORK/managed-linux"
mkdir -p "$MCP_HOME/.claude" "$MCP_PROJECT/.claude" "$MCP_MANAGED_MAC" "$MCP_MANAGED_LINUX"

# フックは管理設定を固定の場所から読む。テストを流すマシンの管理設定に結果が左右されないよう、また管理設定の
# 経路を確かめられるよう、スクリプトを写して 2 つの場所を一時ディレクトリに置き換える。本体に場所を変える仕組みを
# 足すと、許可を広げる経路になるため、写しで置き換える。
MCP_SCRIPTS="$MCP_WORK/scripts"
mkdir -p "$MCP_SCRIPTS"
cp skills/sandbox-allow/scripts/*.sh "$MCP_SCRIPTS/"
sed -e "s|^MANAGED_DIR_MACOS=.*|MANAGED_DIR_MACOS=\"$MCP_MANAGED_MAC\"|" \
    -e "s|^MANAGED_DIR_LINUX=.*|MANAGED_DIR_LINUX=\"$MCP_MANAGED_LINUX\"|" \
    "$MCP_HOOK" > "$MCP_SCRIPTS/mcp-allow-hook.sh"
assert_eq "MCP のフック: 写しの管理設定の場所を置き換えた" 2 \
    "$(grep -c "^MANAGED_DIR_[A-Z]*=\"$MCP_WORK/managed-" "$MCP_SCRIPTS/mcp-allow-hook.sh")"
MCP_TEST_HOOK="$MCP_SCRIPTS/mcp-allow-hook.sh"

# フックは CLAUDE_CONFIG_DIR が ~/.claude でなければ止める。テストを流す人の実際の設定を読まないよう、ホームを
# 一時ディレクトリにし、CLAUDE_CONFIG_DIR をその .claude に向ける。ほかのテストのファイルに残さないよう、
# このファイルの終わりで元に戻す。
MCP_SAVED_CONFIG_DIR=${CLAUDE_CONFIG_DIR-unset}
CLAUDE_CONFIG_DIR=$MCP_HOME/.claude
export CLAUDE_CONFIG_DIR

# 第 1 引数のツールの名前で、ホームを MCP_HOME にしてフックを実行し、出力を返す。
mcp_run() {
    jq -cn --arg tool "$1" --arg cwd "$MCP_PROJECT" '{hook_event_name: "PreToolUse", tool_name: $tool, tool_input: {}, cwd: $cwd}' \
        | (cd "$MCP_PROJECT" && HOME=$MCP_HOME CLAUDE_PROJECT_DIR=$MCP_PROJECT "$TEST_SHELL" "$MCP_TEST_HOOK")
}

# 出力の判定を返す。何も出力しなければ「pass」とする。
mcp_decision() {
    output=$(mcp_run "$1")
    if [ -z "$output" ]; then
        printf 'pass\n'
    else
        printf '%s' "$output" | jq -r '.hookSpecificOutput.permissionDecision'
    fi
}

printf '%s\n' '{"permissions": {"allow": ["mcp__demo__get_item", "mcp__wide__*", "mcp__*", "mcp__glob__get_*", "mcp__paren__tool(x)", "mcp__a__b__*"]}}' \
    > "$MCP_HOME/.claude/settings.json"
assert_eq "MCP のフック: ユーザー設定の allow の完全な名前は通す" pass "$(mcp_decision mcp__demo__get_item)"
assert_eq "MCP のフック: ユーザー設定の mcp__<サーバー>__* は、そのサーバーのツールを通す" pass "$(mcp_decision mcp__wide__anything)"
assert_eq "MCP のフック: allow にないツールは止める" deny "$(mcp_decision mcp__demo__create_item)"
assert_eq "MCP のフック: mcp__* の規則では通さない" deny "$(mcp_decision mcp__other__tool)"
assert_eq "MCP のフック: ツールの名前の途中のワイルドカードは数えない" deny "$(mcp_decision mcp__glob__get_a)"
assert_eq "MCP のフック: 括弧つきの規則は数えない" deny "$(mcp_decision 'mcp__paren__tool(x)')"
assert_eq "MCP のフック: サーバーの名前の前方一致では通さない" deny "$(mcp_decision mcp__wider__tool)"
assert_eq "MCP のフック: ツールの名前のないものは通さない" deny "$(mcp_decision mcp__wide__)"
assert_eq "MCP のフック: サーバーの名前に __ を含む mcp__a__b__* の規則では mcp__a__b__c を通さない" deny "$(mcp_decision mcp__a__b__c)"
assert_empty "MCP のフック: MCP でないツールは扱わない" "$(mcp_run Bash)"

reason=$(mcp_run mcp__demo__create_item | jq -r '.hookSpecificOutput.permissionDecisionReason')
assert_contains "MCP のフック: 理由にツールの名前を示す" "$reason" "mcp__demo__create_item"
assert_contains "MCP のフック: 理由にユーザー設定の allow に足すことを示す" "$reason" "~/.claude/settings.json の permissions.allow"
assert_contains "MCP のフック: 理由に allow.sh add mcpallow のコマンドを示す" "$reason" \
    'sh ~/.claude/skills/sandbox-allow/scripts/allow.sh add mcpallow mcp__demo__create_item --reason "<使い道>" --yes'
assert_contains "MCP のフック: 理由に allow.sh add mcpdeny のコマンドを示す" "$reason" \
    'sh ~/.claude/skills/sandbox-allow/scripts/allow.sh add mcpdeny mcp__demo__create_item --reason "<使い道>"'
reason=$(mcp_run "mcp__demo__it's;rm" | jq -r '.hookSpecificOutput.permissionDecisionReason')
assert_contains "MCP のフック: コマンドのツールの名前は、シェルで安全に貼れる形にする" "$reason" \
    "add mcpallow 'mcp__demo__it'\\''s;rm' --reason"
assert_eq "MCP のフック: イベント名を返す" PreToolUse "$(mcp_run mcp__demo__create_item | jq -r '.hookSpecificOutput.hookEventName')"

# allow.sh が confirm にした値（allow.sh check mcpallow）を allow に入れると、フックが通す。2 つの実装（allow.sh の
# mcp_rule_form とフックの MATCH_FILTER）が同じ形を受け付けることを、両方を通して確かめる。値と、そのとき通るはずの
# ツールの名前を「|」で区切る。
while IFS='|' read -r rule tool; do
    [ -n "$rule" ] || continue
    verdict=$("$TEST_SHELL" skills/sandbox-allow/scripts/allow.sh check mcpallow "$rule" --home "$MCP_HOME" \
        --settings "$MCP_WORK/none.json" | sed -n 's/^result: //p')
    assert_eq "allow.sh とフック: $rule は allow.sh で confirm" confirm "$verdict"
    jq -cn --arg rule "$rule" '{permissions: {allow: [$rule]}}' > "$MCP_HOME/.claude/settings.json"
    assert_eq "allow.sh とフック: allow.sh が confirm にした $rule で、フックは $tool を通す" pass "$(mcp_decision "$tool")"
done <<'LIST'
mcp__example__get_item|mcp__example__get_item
mcp__example__*|mcp__example__anything
mcp__my-server.v2__list_items|mcp__my-server.v2__list_items
mcp__my-server.v2__*|mcp__my-server.v2__list_items
LIST

# プロジェクトの設定の allow は数えない。
printf '%s\n' '{"permissions": {"allow": ["mcp__demo__get_item"]}}' > "$MCP_HOME/.claude/settings.json"
printf '%s\n' '{"permissions": {"allow": ["mcp__project__tool", "mcp__projwide__*"]}}' > "$MCP_PROJECT/.claude/settings.json"
printf '%s\n' '{"permissions": {"allow": ["mcp__local__tool"]}}' > "$MCP_PROJECT/.claude/settings.local.json"
assert_eq "MCP のフック: プロジェクトの settings.json の allow では通さない" deny "$(mcp_decision mcp__project__tool)"
assert_eq "MCP のフック: プロジェクトの mcp__<サーバー>__* でも通さない" deny "$(mcp_decision mcp__projwide__tool)"
assert_eq "MCP のフック: プロジェクトの settings.local.json の allow では通さない" deny "$(mcp_decision mcp__local__tool)"

# 管理設定の allow は数える。managed-settings.d の中のファイルと、ドットで始まる名前のファイルも読む。
printf '%s\n' '{"permissions": {"allow": ["mcp__managed__tool"]}}' > "$MCP_MANAGED_MAC/managed-settings.json"
mkdir -p "$MCP_MANAGED_LINUX/managed-settings.d"
printf '%s\n' '{"permissions": {"allow": ["mcp__dropin__tool"]}}' > "$MCP_MANAGED_LINUX/managed-settings.d/10-mcp.json"
printf '%s\n' '{"permissions": {"allow": ["mcp__dotfile__*"]}}' > "$MCP_MANAGED_LINUX/managed-settings.d/.20-mcp.json"
assert_eq "MCP のフック: 管理設定の managed-settings.json の allow は通す" pass "$(mcp_decision mcp__managed__tool)"
assert_eq "MCP のフック: 管理設定の managed-settings.d の中の allow は通す" pass "$(mcp_decision mcp__dropin__tool)"
assert_eq "MCP のフック: managed-settings.d のドットで始まる名前のファイルの allow も通す" pass "$(mcp_decision mcp__dotfile__tool)"
assert_eq "MCP のフック: 管理設定を読めるときは、ユーザー設定の allow も通す" pass "$(mcp_decision mcp__demo__get_item)"
printf '%s\n' '{broken' > "$MCP_MANAGED_MAC/managed-settings.json"
assert_eq "MCP のフック: 管理設定が JSON でなければ止める" deny "$(mcp_decision mcp__demo__get_item)"
printf '%s\n' '{"permissions": {"allow": ["mcp__managed__tool"]}}' > "$MCP_MANAGED_MAC/managed-settings.json"
printf '%s\n' '{"permissions": {"allow": {}}}' > "$MCP_MANAGED_LINUX/managed-settings.d/30-broken.json"
assert_eq "MCP のフック: managed-settings.d の中の allow が配列でなければ止める" deny "$(mcp_decision mcp__demo__get_item)"
rm -f "$MCP_MANAGED_LINUX/managed-settings.d/30-broken.json"
chmod 000 "$MCP_MANAGED_MAC/managed-settings.json"
if [ -r "$MCP_MANAGED_MAC/managed-settings.json" ]; then
    pass  # root などで権限を外しても読めるときは確かめられない
else
    assert_eq "MCP のフック: 管理設定を読めなければ止める" deny "$(mcp_decision mcp__demo__get_item)"
fi
chmod 600 "$MCP_MANAGED_MAC/managed-settings.json"
chmod 000 "$MCP_MANAGED_LINUX/managed-settings.d"
if [ -r "$MCP_MANAGED_LINUX/managed-settings.d" ]; then
    pass
else
    assert_eq "MCP のフック: managed-settings.d を一覧できなければ止める" deny "$(mcp_decision mcp__demo__get_item)"
fi
chmod 700 "$MCP_MANAGED_LINUX/managed-settings.d"
assert_eq "MCP のフック: 管理設定の権限を戻せば通す" pass "$(mcp_decision mcp__dropin__tool)"
rm -rf "$MCP_MANAGED_MAC"/* "$MCP_MANAGED_LINUX/managed-settings.d"

# テストのための管理設定の場所の環境変数（問いのフックが読む SANDBOX_ALLOW_EXTRA_MANAGED_DIR）は、このフックには
# 効かない。
MCP_EXTRA="$MCP_WORK/extra"
mkdir -p "$MCP_EXTRA"
printf '%s\n' '{"permissions": {"allow": ["mcp__extra__tool"]}}' > "$MCP_EXTRA/managed-settings.json"
output=$(jq -cn '{tool_name: "mcp__extra__tool"}' | HOME=$MCP_HOME SANDBOX_ALLOW_EXTRA_MANAGED_DIR=$MCP_EXTRA "$TEST_SHELL" "$MCP_TEST_HOOK" \
    | jq -r '.hookSpecificOutput.permissionDecision')
assert_eq "MCP のフック: SANDBOX_ALLOW_EXTRA_MANAGED_DIR は効かず、その下の allow では通さない" deny "$output"

# CLAUDE_CONFIG_DIR が ~/.claude でなければ、読むべき設定を確かめられないため止める。
MCP_OTHER_CONFIG="$MCP_WORK/other-config"
mkdir -p "$MCP_OTHER_CONFIG"
printf '%s\n' '{"permissions": {"allow": ["mcp__demo__get_item"]}}' > "$MCP_OTHER_CONFIG/settings.json"
output=$(jq -cn '{tool_name: "mcp__demo__get_item"}' | HOME=$MCP_HOME CLAUDE_CONFIG_DIR=$MCP_OTHER_CONFIG "$TEST_SHELL" "$MCP_TEST_HOOK" \
    | jq -r '.hookSpecificOutput.permissionDecision')
assert_eq "MCP のフック: CLAUDE_CONFIG_DIR がほかの場所なら止める" deny "$output"
output=$(jq -cn '{tool_name: "mcp__demo__get_item"}' | HOME=$MCP_HOME CLAUDE_CONFIG_DIR=$MCP_HOME/./.claude/ "$TEST_SHELL" "$MCP_TEST_HOOK")
assert_empty "MCP のフック: CLAUDE_CONFIG_DIR が末尾の / や . を含む ~/.claude なら通す" "$output"
output=$(jq -cn '{tool_name: "mcp__demo__get_item"}' | env -u CLAUDE_CONFIG_DIR HOME=$MCP_HOME "$TEST_SHELL" "$MCP_TEST_HOOK")
assert_empty "MCP のフック: CLAUDE_CONFIG_DIR がなければ ~/.claude を読んで通す" "$output"

# 判定できないときは止める。
printf '%s\n' '{broken' > "$MCP_HOME/.claude/settings.json"
assert_eq "MCP のフック: ユーザー設定が JSON でなければ止める" deny "$(mcp_decision mcp__demo__get_item)"
printf '%s\n' '{"permissions": {"allow": "mcp__demo__get_item"}}' > "$MCP_HOME/.claude/settings.json"
assert_eq "MCP のフック: allow が配列でなければ止める" deny "$(mcp_decision mcp__demo__get_item)"
printf '%s\n' '{"permissions": {"allow": ["mcp__demo__get_item"]}}' > "$MCP_HOME/.claude/settings.json"
chmod 000 "$MCP_HOME/.claude/settings.json"
if [ -r "$MCP_HOME/.claude/settings.json" ]; then
    pass  # root などで権限を外しても読めるときは確かめられない
else
    assert_eq "MCP のフック: ユーザー設定を読めなければ止める" deny "$(mcp_decision mcp__demo__get_item)"
fi
chmod 600 "$MCP_HOME/.claude/settings.json"
chmod 000 "$MCP_HOME/.claude"
if [ -x "$MCP_HOME/.claude" ]; then
    pass
else
    assert_eq "MCP のフック: ユーザー設定があるかを確かめられなければ止める" deny "$(mcp_decision mcp__demo__get_item)"
fi
chmod 700 "$MCP_HOME/.claude"
assert_eq "MCP のフック: 権限を戻せば通す" pass "$(mcp_decision mcp__demo__get_item)"
rm -f "$MCP_HOME/.claude/settings.json"
assert_eq "MCP のフック: ユーザー設定がなければ止める" deny "$(mcp_decision mcp__demo__get_item)"

for input in '{broken' '' '[]' 'null' '{"tool_name": 1}'; do
    output=$(printf '%s' "$input" | HOME=$MCP_HOME "$TEST_SHELL" "$MCP_TEST_HOOK" 2>&1)
    status=$?
    assert_eq "MCP のフック: 不正な入力では止める [$input]" deny "$(printf '%s' "$output" | jq -r '.hookSpecificOutput.permissionDecision')"
    assert_eq "MCP のフック: 不正な入力でも成功する [$input]" 0 "$status"
done

# 判定に使うものがないときは止める。
printf '%s\n' '{"permissions": {"allow": ["mcp__demo__get_item"]}}' > "$MCP_HOME/.claude/settings.json"
MCP_LONE="$MCP_WORK/lone"
mkdir -p "$MCP_LONE"
cp "$MCP_TEST_HOOK" "$MCP_LONE/"
output=$(jq -cn '{tool_name: "mcp__demo__get_item"}' | HOME=$MCP_HOME "$TEST_SHELL" "$MCP_LONE/mcp-allow-hook.sh" \
    | jq -r '.hookSpecificOutput.permissionDecision')
assert_eq "MCP のフック: lib.sh がなければ止める" deny "$output"
MCP_NOJQ="$MCP_WORK/nojq"
mkdir -p "$MCP_NOJQ"
output=$(printf '%s' '{"tool_name":"mcp__demo__get_item"}' | HOME=$MCP_HOME PATH=$MCP_NOJQ "$TEST_SHELL" "$MCP_TEST_HOOK")
assert_contains "MCP のフック: jq がなければ止める" "$output" '"permissionDecision":"deny"'

chmod -R u+rwx "$MCP_WORK" 2>/dev/null
rm -rf "$MCP_WORK"
if [ "$MCP_SAVED_CONFIG_DIR" = unset ]; then
    unset CLAUDE_CONFIG_DIR
else
    CLAUDE_CONFIG_DIR=$MCP_SAVED_CONFIG_DIR
fi

# 登録は、配列の位置によらず、マッチャーで探して確かめる。
MCP_ENTRY_FILTER='[.hooks.PreToolUse[]? | select(.matcher == "mcp__.*")]'
assert_eq "base.json: MCP のフックを mcp__.* に 1 つ登録する" 1 "$(jq "$MCP_ENTRY_FILTER | length" config/base.json)"
assert_contains "base.json: MCP のフックのスクリプトを指す" "$(jq -r "$MCP_ENTRY_FILTER | .[0].hooks[0].command" config/base.json)" \
    "sh ~/.claude/skills/sandbox-allow/scripts/mcp-allow-hook.sh"
