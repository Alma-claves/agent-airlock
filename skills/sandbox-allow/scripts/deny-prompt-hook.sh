#!/bin/sh
# 自動承認のモードで Bash の承認の問いが出る直前に、問いの代わりに許可か拒否を返す PermissionRequest フック。
#
# 操作は「承認なしで実行できる」か「実行できない」のどちらかにする。フックには問いの理由が渡らないため、
# 許可するのは「sh|bash|python3 ~/.claude/skills/<名前>/scripts/<ファイル> [引数...]」の形の単純なコマンドを
# サンドボックスの中で実行するときだけであり、ほかはすべて拒否する。ほかのモードでは問いが通常の確認の
# 手段なので、何も返さない。
#
# 許可の条件と理由は、リポジトリの docs/architecture.md の 4.5 の表を正とする。条件は表にだけ書き、
# ここには書き写さない。1 つでも確かめられなければ許可しない。
# 読む設定は、ユーザー設定、プロジェクトの根（CLAUDE_PROJECT_DIR）と cwd の .claude/settings.json と
# .claude/settings.local.json、管理設定（managed-settings.json と managed-settings.d/*.json）である。
# 設定から読む値は、sandbox の enabled・failIfUnavailable・allowUnsandboxedCommands・excludedCommands・
# filesystem.allowWrite・filesystem.denyWrite と、permissions の additionalDirectories・allow（Edit などの
# ファイルを書き換えるツールの規則）・deny である。インタープリタを探す PATH も確かめる。
# SANDBOX_ALLOW_EXTRA_MANAGED_DIR を指定すると、その下の管理設定も読む（テストのため）。読む設定を
# 増やすだけで、許可の条件を緩めることはない。
# Claude Code がディレクトリの追加を提案しているとき（入力の permission_suggestions）は、そのディレクトリを
# allow.sh check dir で判定し、拒否の文に加える。判定は設定ファイルを読むだけで、書き込みも通信もしない。
# jq がないときや入力が不正なときも何も返さず、Claude Code の通常の動作になる。自動承認のモードの Bash の問いだと
# 分かった後に拒否の文を組み立てられなければ、決まった文の拒否を返す。常に終了コード 0 を返す。

command -v jq >/dev/null 2>&1 || exit 0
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
        [ -f "./$0" ] || exit 0
        SCRIPT_DIR=.
        ;;
esac
SCRIPT_DIR=$(CDPATH='' cd -- "${SCRIPT_DIR:-/}" && pwd -P) && [ -n "$SCRIPT_DIR" ] || exit 0
ALLOW_SCRIPT="$SCRIPT_DIR/allow.sh"
# lib.sh は判定にだけ使う。ないときは判定を省き、案内だけを返す。
HAS_LIB=no
# 読めない lib.sh を読み込むと、シェルが止まり、何も返さなくなる。読めるときだけ読み込む。
if [ -f "$SCRIPT_DIR/lib.sh" ] && [ -r "$SCRIPT_DIR/lib.sh" ] && . "$SCRIPT_DIR/lib.sh"; then
    HAS_LIB=yes
fi
# lib.sh がないときも案内の文を組み立てられるよう、判定しなかった件数の文は空にする（判定もしないため）。
# lib.sh の SA_JQ_MESSAGE_DEFS の skipped_note と同じ引数の形にする（tests/test_lib.sh が比べる）。
[ -n "${SA_JQ_MESSAGE_DEFS:-}" ] || SA_JQ_MESSAGE_DEFS='def skipped_note($total; $done; $max; $noun): "";'
# 許可してよい形のコマンドなら、インタープリタの名前とスクリプトのパス（~ を展開したもの）を出す。ほかの入力では
# 何も出さない。
SKILL_COMMAND_FILTER='
  select(.tool_input | type == "object")
  # サンドボックスの外で動かす指定は、false と明示されているか、ないときだけ認める。
  | select((.tool_input | has("dangerouslyDisableSandbox") | not) or .tool_input.dangerouslyDisableSandbox == false)
  | .tool_input.command as $command
  | select(($command | type) == "string")
  | select($command | test("[;&|<>`$()\\\\*?\\[\\]{}\\n\\r]") | not)
  # タブのほかの制御文字（NUL など）は、jq -r の出力をコマンド置換で受けると落ちることがあり、値を正確に
  # 再現できないため認めない。
  | select($command | gsub("\t"; "") | test("[[:cntrl:]]") | not)
  | ($command | capture("^[ \\t]*(?<interpreter>sh|bash|python3)[ \\t]+(?<path>[^ \\t\\x27\\x22]+)(?:[ \\t].*)?$")) as $parts
  | ($parts.path | if startswith("~/") then $home + .[1:] else . end) as $path
  | select($path | startswith($home + "/.claude/skills/"))
  | ($path | ltrimstr($home + "/.claude/skills/")) as $rest
  | select($rest | test("^[A-Za-z0-9_.+-]+/scripts/[A-Za-z0-9_.+/-]+$"))
  | select($rest | split("/") | all(. != "" and . != "." and . != ".."))
  # 1 行目にインタープリタの名前、2 行目にスクリプトのパスを出す。どちらも改行を含まない。
  | $parts.interpreter, $path'

# 設定の値を、スクリプトを置いてはいけないディレクトリにする定義。SA_JQ_PATH_DEFS（lib.sh）の後、
# SKILL_SETTINGS_FILTER の前に付ける（つなげ方は SKILL_SETTINGS_FILTER の前のコメントを参照）。
# 値を正確に再現できない形は、すべてのスクリプトを含む「/」にして許可しない。
SKILL_SCOPE_DEFS='
  # ファイルを書き換えるツールの名前。規則の検出（edits_files）とパターンの取り出し（edit_scope）は、
  # この一覧だけから組み立てる。
  def edit_tools: ["Edit", "Write", "MultiEdit", "NotebookEdit"] | join("|");
  # 設定の場所を基準にした相対パスの基準。ユーザー設定は ~/.claude、プロジェクトの設定はプロジェクトの根か
  # 作業ディレクトリである。どの設定の値かを区別しないため、すべてで比べる。
  def settings_bases: [$home + "/.claude", $project, $cwd];
  # 値を正確に再現できない形の判定（unreproducible）は、SA_JQ_PATH_DEFS（lib.sh）の定義を使う。
  # 「~」と「~/」で始まる値を {bases, rest} にする。「~名前」は null にする。ほかの値には other を使う。
  def tilde_or(other):
    if . == "~" then {bases: [$home], rest: ""}
    elif startswith("~/") then {bases: [$home], rest: .[2:]}
    elif startswith("~") then null
    else other end;
  # 「/」で始まる値を、絶対パスと extra の基準のそれぞれからのパスにする。基準の「」は絶対パスを表し、
  # 「」 + 「/」 + 残りで、先頭の「/」が二重にならない。
  def slash_scope(extra): {bases: ([""] + extra), rest: .[1:]};
  # パスを「/」で分け、ワイルドカード（* ? [ {）を含む最初の部分より前だけを残す。パターンに一致しうるパスは、
  # すべてその下にある。ワイルドカードより後に「..」があると下に限られないため、null を返す。
  def glob_base:
    split("/") as $parts
    | ([range(0; $parts | length) | select($parts[.] | test("[*?\\[{]"))] | first // ($parts | length)) as $i
    | if any($parts[$i:][]; . == "..") then null else $parts[:$i] | join("/") end;
  # {bases, rest}（基準の候補と、基準からのパターン）を、一致しうるパスをすべて含むディレクトリにする。
  # null（一致を確かめられない形）は「/」にする。
  def scope_dirs:
    if . == null then "/"
    else (.rest | glob_base) as $base
      | if $base == null then "/" else .bases[] + "/" + $base end
    end;
  # 作業ディレクトリを基準にした相対パスの基準。cd のあとの cwd と、セッションを始めたプロジェクトの根の両方で比べる。
  def cwd_bases: [$cwd, $project];
  # 「~」「~/」「/」で始まる値と相対パスを {bases, rest} にする。「/」は絶対パスと設定の場所の両方で読み、
  # 相対パスは relative_bases を基準にする。allowWrite と Edit などの規則で、違うのは相対パスの基準だけである。
  def scoped(relative_bases):
    tilde_or(if startswith("/") then slash_scope(settings_bases) else {bases: relative_bases, rest: ltrimstr("./")} end);
  # permissions.additionalDirectories の値。ワイルドカードとしては読まない。「~」と「~/」はホームを基準にするが、
  # 展開されずに相対パスとして読まれる場合にも備え、作業ディレクトリとプロジェクトの根を基準にしても比べる。
  # scoped は使わない。scoped は「/」を設定の場所の基準でも読み、相対パスの先頭の「./」を取り除くが、
  # additionalDirectories の「/」は絶対パスだけで読み、「./」を取り除かずに基準につなぐ（. は SA_JQ_PATH_DEFS の normalize が解決する）。
  def additional_dir_scope:
    if unreproducible then "/"
    else (tilde_or(if startswith("/") then slash_scope([]) else {bases: cwd_bases, rest: .} end),
          (select(. == "~" or startswith("~/")) | {bases: cwd_bases, rest: .}))
      | if . == null then "/" else .bases[] + "/" + .rest end
    end;
  # sandbox.filesystem.allowWrite の値。公式の文書では、「/」と「//」は絶対パス、「~/」はホーム、それ以外は
  # 設定の場所が基準である。「/」も確かめられないため、設定の場所を基準にした読み方でも比べる。
  def write_scope:
    if unreproducible then null else scoped(settings_bases) end
    | scope_dirs;
  # permissions.allow の、ファイルを書き換えるツールの規則。パターンは gitignore の書き方で、公式の文書では
  # 「//」は絶対パス、「~/」はホーム、「/」は設定の場所、それ以外は現在のディレクトリが基準である。
  # 「/」は絶対パスのつもりで書かれうるため、絶対パスとしても比べる。次の形は一致を確かめられないため null にする:
  # パターンのない規則、空のパターン、* だけのパターン、否定（!）、展開されうる文字か前後の空白を含むパターン
  # （unreproducible）、ツールの名前の後に「(」がすぐ続かない規則や先頭に空白がある規則などの形の崩れた規則。
  # Claude Code が規則の前後の空白を削るか、ツールの名前の大文字と小文字を区別するかを確かめていないため、
  # 規則の検出は、先頭の空白を許し、大文字と小文字を区別しない。検出した規則は、取り出せなければ「/」になる。
  def edits_files: test("^\\s*(" + edit_tools + ")([^A-Za-z0-9_]|$)"; "i");
  def edit_scope:
    (first(capture("^(" + edit_tools + ")\\((?<pattern>.*)\\)$"; "i")) // null) as $rule
    | if $rule == null then null
      else $rule.pattern
        | if . == "" or test("^[*]+$") or startswith("!") or unreproducible then null
          elif startswith("//") then {bases: [""], rest: .[2:]}
          else scoped(cwd_bases)
          end
      end
    | scope_dirs;
'

# 設定の配列（1 つ目はユーザー設定）を読み、許可の条件を満たせば 1 行目に ok を、2 行目から、シンボリック
# リンクを解決して比べ直すディレクトリを出す。満たさなければ何も出さない。スクリプトを置いてはいけない
# ディレクトリは、作業ディレクトリ、プロジェクトの根、additionalDirectories、allowWrite、ファイルを書き換える
# ツールの許可の規則が書き込める場所を含むディレクトリである。解決の前の文字列でスクリプトを含むものや「/」が
# あれば、解決せずに拒否する。
# 単独では動かない。jq には "$SA_JQ_PATH_DEFS $SKILL_SCOPE_DEFS $SKILL_SETTINGS_FILTER" をつなげて渡し、変数
# $all（読んだすべての設定の配列）、$trusted（そのうちユーザー設定と管理設定の配列）、$home、$cwd、$project
# （. と .. を解決した絶対パス）、$command（前後の空白を除いたコマンド）、$interpreter（sh・bash・python3）、
# $script（スクリプトのパス）、$real（その実体）を --arg と --argjson で渡す（skill_script_allowed を参照）。
SKILL_SETTINGS_FILTER='
  # excludedCommands のパターンを正規表現にする。旧い形の末尾の「:*」は「 *」と同じ意味である。
  # 「 *」は引数がない場合も含め、広めに一致させる。
  def pattern_regex:
    sub(":\\*$"; " *")
    | gsub("(?<c>[.^$|?+()\\[\\]{}\\\\])"; "\\\(.c)")
    | gsub(" \\*$"; "( .*)?")
    | gsub("\\*"; ".*")
    | "^" + . + "$";
  # excludedCommands のパターンの最初の語（前の空白を除き、旧い形の「:*」は「 *」にしたもの）。語の区切りは、
  # 改行を含むすべての空白とする。
  def rule_head: sub(":\\*$"; " *") | sub("^\\s+"; "") | capture("^(?<head>\\S*)").head;
  # パターンの最初の語が、インタープリタの名前（$word）に一致しうれば真を返す。Claude Code が excludedCommands を
  # 完全一致で比べるか前方一致で比べるかを確かめていないため、最初の語が一致しうるパターンは、コマンド全体に
  # 一致しうるものとして扱う。読み違えても許可しない側になるよう、次のように広めに一致させる: 大文字と小文字を
  # 区別しない。* と ? をワイルドカードとして読む。[ ] { } \ と引用符を含む語と空の語は一致しうるものとする。
  # 「/」を含む語（/bin/sh など）は、最後の部分でも比べる。
  def head_may_match($word):
    if . == "" or test("[\\[\\]{}\\\\\"\\x27]") then true
    else any(., (split("/") | last);
        (ascii_downcase | gsub("(?<c>[.^$|+()])"; "\\\(.c)") | gsub("\\*"; ".*") | gsub("\\?"; ".") | "^" + . + "$") as $re
        | $word | ascii_downcase | test($re))
    end;
  # ~/.claude/skills への書き込みを拒否する値と規則。展開や読み方を確かめられる「~」の形だけを数える
  # （docs/architecture.md の 4.5 の表）。
  def skills_write_denied: . as $value | any("~", "~/", "~/.claude", "~/.claude/", "~/.claude/skills", "~/.claude/skills/"; . == $value);
  def skills_edit_denied: . as $rule | any("Edit(~/**)", "Edit(~/.claude/**)", "Edit(~/.claude/skills/**)"; . == $rule);
  def strings_or_absent: . == null or (type == "array" and all(.[]; type == "string"));
  # ユーザー設定と管理設定（$trusted）に、~/.claude/skills へのサンドボックスの書き込みの拒否と、Edit の権限の
  # 拒否の両方がなければ許可しない。拒否の規則は、ほかの経路（--add-dir、--settings など）が足す許可より
  # 優先されるため、フックから見えない経路があっても、スクリプトを書き換えられない。
  select($trusted | type == "array" and length > 0 and all(.[]; type == "object"))
  | select(any($trusted[]; .sandbox.filesystem.denyWrite | if type == "array" then .[] else empty end | select(type == "string") | skills_write_denied)
           and any($trusted[]; .permissions.deny | if type == "array" then .[] else empty end | select(type == "string") | skills_edit_denied))
  | $all
  | select(type == "array" and length > 0 and all(.[]; type == "object"))
  | select(all(.[]; (.sandbox // {}) | type == "object"))
  | select(all(.[]; (.sandbox.filesystem // {}) | type == "object"))
  | select(all(.[]; (.permissions // {}) | type == "object"))
  | select(.[0].sandbox.enabled == true and all(.[]; .sandbox.enabled != false))
  | select(.[0].sandbox.failIfUnavailable == true and all(.[]; .sandbox.failIfUnavailable | . == null or . == true))
  | select(.[0].sandbox.allowUnsandboxedCommands == false
           and all(.[]; .sandbox.allowUnsandboxedCommands | . == null or . == false))
  | select(all(.[]; [.sandbox.excludedCommands, .sandbox.filesystem.allowWrite, .sandbox.filesystem.denyWrite,
                     .permissions.additionalDirectories, .permissions.allow, .permissions.deny] | all(.[]; strings_or_absent)))
  # 設定の env が、インタープリタの読み込むファイルや探す場所を変える変数（RISKY_ENV_NAMES と PATH）を
  # 持てば許可しない。
  | select(all(.[]; (.env // {}) | type == "object" and (keys | any(. as $name | $risky | index($name)) | not)))
  | [ .[] | .sandbox.excludedCommands // [] | .[] ] as $excluded
  | select(any($excluded[]; . as $pattern | ($command | test($pattern | pattern_regex)) or ($pattern | rule_head | head_may_match($interpreter))) | not)
  | [ $cwd, $project,
      (.[] | .permissions.additionalDirectories // [] | .[] | additional_dir_scope),
      (.[] | .sandbox.filesystem.allowWrite // [] | .[] | write_scope),
      (.[] | .permissions.allow // [] | .[] | select(edits_files) | edit_scope) ] as $raw
  # 制御文字を含む値は、ディレクトリを 1 行ずつ出す形で正確に再現できないため許可しない。
  | select(all($raw[]; test("[[:cntrl:]]") | not))
  | [ $raw[] | normalize ] | unique as $directories
  # 大文字と小文字だけが違う書き方は、ここでは比べない。すべてのディレクトリを、解決の後に
  # is_outside_directory が大文字と小文字を区別せずに比べ直す。
  | select(any($directories[]; . == "/" or contains_path($script) or contains_path($real)) | not)
  | "ok", $directories[]'

# 案内の文を組み立てられないときに返す拒否。jq を使わずに出せるよう、決まった文にする。
FALLBACK_DENY='{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"auto mode では承認プロンプトを出さない設定のため、このコマンドを拒否しました（書き直し方の文を組み立てられませんでした）。コマンドを単純な形に書き直すか、利用者が ! で実行する 1 行を示してください。"}}}'

# 拒否する入力なら、提案されたディレクトリの配列を出す（ないときは空の配列）。ほかの入力では何も出さない。
SELECT_FILTER='
  select(type == "object" and .tool_name == "Bash" and .permission_mode == "auto")
  | [ (.permission_suggestions // [])
      | if type == "array" then .[] else empty end
      | select(type == "object")
      | (.directories // []) | if type == "array" then .[] else empty end
      | select(type == "string" and length > 0) ]
  | unique'

MESSAGE_FILTER='
  def denial:
    "auto mode では承認プロンプトを出さない設定のため、このコマンドを拒否しました。"
    + "多い原因は、読み取りだけではないコマンド（sh、bash、python3 など）が作業ディレクトリの外のパスか実行時に決まるパスを含むことと、シェルの解析で追えない形（cd の繰り返し、サブシェルなど）であることです。サンドボックスの中で動くコマンドは、permissions.allow に一致していても承認プロンプトが出ます。"
    + "外のパスはツールの設定か環境変数で渡し、コマンドを単純な形に書き直してください。"
    + "スキルが同梱するスクリプトは、sh、bash、python3 のすぐ後に ~/.claude/skills/<名前>/scripts/ の下のパスを書き、パイプ、リダイレクト、;、$、* などを付けない単純なコマンドなら許可されます。その形で呼び直してください。形が正しいのに拒否されたときは、設定が許可の条件を満たしていません。同じ呼び出しを繰り返さず、利用者が ! で実行する 1 行を示してください。"
    + "サンドボックスの許可の不足が疑われるときは、スキル sandbox-allow で原因と許可してよいかを判定できます。"
    + "書き直せないときや、重要なパスの削除などのときは、利用者が ! で実行する 1 行を示してください。";
  def check_line:
    "- dir \(.value): \(.result // "判定できない")（\(.reason // "allow.sh check の出力を読めない")）";
  {
    hookSpecificOutput: {
      hookEventName: "PermissionRequest",
      decision: {
        behavior: "deny",
        message: (
          denial
          + (if $judged | not then
               "\nClaude Code が提案したディレクトリの追加を、allow.sh check で判定できませんでした（設定は変更していません）。"
             elif length > 0 then
               "\nClaude Code が提案したディレクトリの追加を allow.sh check で判定しました（設定は変更していません）:\n"
               + (map(check_line) | join("\n"))
               + skipped_note($total; length; $max; "提案")
               + "\nrefuse のものは提案しません。ok や confirm でも、追加したディレクトリにはサンドボックスの中のコマンドからも書き込めるため、まずコマンドの書き直しを考えてください。"
             else "" end)
        )
      }
    }
  }'

# 読む設定ファイルを、{"all": すべての設定の配列, "trusted": ユーザー設定と管理設定の配列} の JSON にして出す。
# どちらの配列も、ユーザー設定が先頭である。第 1 引数はホーム、第 2 引数はプロジェクトの根、第 3 引数は
# 作業ディレクトリである。ないファイルは飛ばす。あるのに読めないファイル、
# JSON でないファイル、あるかないかを確かめられないファイル（lib.sh の sa_is_absent）があれば偽を返す。
# ユーザー設定は、ちょうど 1 つの JSON の値を求める（許可の条件の根拠になるため）。ほかのファイルは、空なら
# 設定なしとし、値が 2 つ以上あれば並べて足す。ほかのファイルの値は条件を厳しくすることしかできないため、
# フックが Claude Code より多く読んでも、許可する側には倒れない。フックが読み落とすと許可する側に倒れうる
# ため、読み落としうる形（読めない、一覧できない、あるかないかを確かめられない）は許可しない。
read_settings() (
    settings=$(jq -c -n --slurpfile user "$1/.claude/settings.json" \
        'if ($user | length) == 1 then {all: $user, trusted: $user} else error("user settings") end' 2>/dev/null) || exit 1
    # 第 1 引数のファイルを足す。第 2 引数が trusted なら、trusted の配列にも足す。
    add() {
        if [ -e "$1" ]; then
            settings=$(printf '%s' "$settings" | jq -c --slurpfile file "$1" --arg scope "$2" \
                '.all += $file | if $scope == "trusted" then .trusted += $file else . end' 2>/dev/null)
        else
            sa_is_absent "$1"
        fi
    }
    for dir in "$2" "$3"; do
        add "$dir/.claude/settings.json" project || exit 1
        add "$dir/.claude/settings.local.json" project || exit 1
    done
    # 第 1 引数の管理設定のディレクトリを読む。第 2 引数は add の第 2 引数である。
    add_managed() {
        add "$1/managed-settings.json" "$2" || return 1
        if [ -e "$1/managed-settings.d" ]; then
            # 中を一覧できないと、読まない設定が残るため許可しない。
            [ -d "$1/managed-settings.d" ] && [ -r "$1/managed-settings.d" ] && [ -x "$1/managed-settings.d" ] || return 1
            # Claude Code がドットで始まる名前のファイルを読むかを確かめていないため、それらも読む
            # （読む設定を増やすだけで、条件を緩めない）。
            for file in "$1/managed-settings.d"/*.json "$1/managed-settings.d"/.[!.]*.json "$1/managed-settings.d"/..?*.json; do
                add "$file" "$2" || return 1
            done
        else
            sa_is_absent "$1/managed-settings.d"
        fi
    }
    add_managed "/Library/Application Support/ClaudeCode" trusted || exit 1
    add_managed /etc/claude-code trusted || exit 1
    # テストのために指定したディレクトリは、条件を厳しくする設定としてだけ読む。拒否の規則の条件（trusted）には
    # 数えない。環境変数で指せる場所の規則で、条件を満たせないようにするためである。
    if [ -n "${SANDBOX_ALLOW_EXTRA_MANAGED_DIR:-}" ]; then
        add_managed "$SANDBOX_ALLOW_EXTRA_MANAGED_DIR" extra || exit 1
    fi
    printf '%s\n' "$settings"
)

# 第 1 引数の書き換えられるディレクトリ（. と .. を解決したもの）について、比べる対象（TARGETS）のどれもが、
# そのディレクトリの中にも、シンボリックリンクを解決したディレクトリの中にもなければ真を返す。解決できない
# ときや小文字にできないときと、ディレクトリ（解決の前と後）に ASCII の印字できる文字以外があるときや、
# /System/Volumes/Data の下（lib.sh の sa_is_data_volume_alias）にあるときは偽を返す。
# ASCII の大文字と小文字は区別せずに比べる（理由は lib.sh の sa_lower の説明を参照する）。
# TARGETS は、小文字にした絶対パスを 1 行に 1 つずつ並べたもので、呼び出し元の skill_script_allowed の
# サブシェルで設定済みである（lib.sh の sa_each が渡せる引数は 1 つだけのため）。スクリプトとその実体、
# インタープリタを探す PATH のディレクトリ（解決の前と後）、インタープリタの実体である。
is_outside_directory() {
    _dir=$1
    sa_is_printable_ascii "$_dir" || return 1
    _dir=$(sa_lower "$_dir") && [ -n "$_dir" ] || return 1
    _resolved=$(sa_resolve "$1") && [ -n "$_resolved" ] || return 1
    sa_is_printable_ascii "$_resolved" || return 1
    _resolved=$(sa_lower "$_resolved") && [ -n "$_resolved" ] || return 1
    ! sa_is_data_volume_alias "$_dir" && ! sa_is_data_volume_alias "$_resolved" || return 1
    sa_each "$SA_NL" is_target_outside "$TARGETS"
}

# 第 1 引数の対象が、is_outside_directory の _dir と _resolved のどちらの中にもなければ真を返す。対象が
# /System/Volumes/Data の下にあれば、同じ場所を違う書き方で指しうるため偽を返す。
is_target_outside() {
    ! sa_is_data_volume_alias "$1" || return 1
    if sa_is_within "$1" "$_dir" || sa_is_within "$1" "$_resolved"; then
        return 1
    fi
    return 0
}

# PATH の部分（第 1 引数）を、印を付けた 1 行で出す。INTERPRETER がそこにある実行できる通常のファイルなら「+」、
# そこにないなら「-」、ないことを確かめられない（親のディレクトリを検索できないなど）なら「?」を前に付ける。
# 相対パスの部分は、実行するシェルの作業ディレクトリを基準にするため、ここでは調べずに「-」を付けて出す
# （見つかったディレクトリより前にあれば、path_dir_targets が拒否する）。見つかった後の部分は、調べずに
# 何も出さない（_path_found。sa_each は、呼ぶ関数を同じサブシェルで続けて動かすため、値が次の呼び出しに残る）。
# 偽は返さない。
path_entry() {
    [ "$_path_found" = no ] || return 0
    case $1 in
        /*) ;;
        *)
            printf -- '-%s\n' "$1"
            return 0
            ;;
    esac
    if [ -f "$1/$INTERPRETER" ] && [ -x "$1/$INTERPRETER" ]; then
        _path_found=yes
        printf '+%s\n' "$1"
    elif [ -e "$1/$INTERPRETER" ] || [ -L "$1/$INTERPRETER" ] || sa_is_absent "$1/$INTERPRETER"; then
        printf -- '-%s\n' "$1"
    else
        printf '?%s\n' "$1"
    fi
}

# path_entry の印の付いた行（第 1 引数）のディレクトリを、小文字にした解決の前と後のパスの 2 行で出す。
# 「?」の行（あるかを確かめられない）、絶対パスでないとき、解決できないとき、ASCII の印字できる文字以外が
# あるときは偽を返す。
path_dir_targets() {
    case $1 in
        [-+]/*) ;;
        *) return 1 ;;
    esac
    _path_dir=$(sa_normalize "${1#?}") && [ -n "$_path_dir" ] || return 1
    _path_real=$(sa_resolve "$_path_dir") && [ -n "$_path_real" ] || return 1
    sa_is_printable_ascii "$_path_dir" && sa_is_printable_ascii "$_path_real" || return 1
    _path_dir=$(sa_lower "$_path_dir") && [ -n "$_path_dir" ] || return 1
    _path_real=$(sa_lower "$_path_real") && [ -n "$_path_real" ] || return 1
    printf '%s\n%s\n' "$_path_dir" "$_path_real"
}

# インタープリタ（INTERPRETER）を PATH から探し、比べる対象を 1 行に 1 つずつ出す。PATH の先頭から、
# インタープリタが見つかったディレクトリまでのすべてのディレクトリ（解決の前と後）と、インタープリタの実体である。
# 見つかったディレクトリより前のディレクトリも含めるのは、そこに同じ名前のファイルを置かれると、先に
# 見つかるためである。見つかったディレクトリより後ろの部分は調べない。PATH がないとき、空の部分（作業
# ディレクトリを表す）か制御文字を含むとき、インタープリタが見つからないときは偽を返す。
interpreter_targets() {
    [ -n "${PATH:-}" ] || return 1
    ! sa_has_control "$PATH" || return 1
    case :$PATH: in
        *::*) return 1 ;;
    esac
    _path_found=no
    _listing=$(sa_each : path_entry "$PATH") && [ -n "$_listing" ] || return 1
    _listing=$SA_NL$_listing
    case $_listing in
        *"$SA_NL+"*) ;;
        *) return 1 ;;
    esac
    # 見つかったディレクトリまでの行。最後の行が、見つかったディレクトリである。
    _after=${_listing#*"$SA_NL+"}
    _found=${_after%%"$SA_NL"*}
    _upto=${_listing%%"$SA_NL+"*}$SA_NL+$_found
    sa_each "$SA_NL" path_dir_targets "$_upto" || return 1
    _found_real=$(sa_resolve "$_found/$INTERPRETER") && [ -n "$_found_real" ] || return 1
    sa_is_printable_ascii "$_found_real" || return 1
    _found_real=$(sa_lower "$_found_real") && [ -n "$_found_real" ] || return 1
    printf '%s\n' "$_found_real"
}

# インタープリタが読み込むファイルや探す場所を変える環境変数の名前。フックの環境と、設定の env のどちらかに
# あれば許可しない（値によらない）。許可したスクリプトを動かすインタープリタが、書き換えられるファイルを
# 読み込みうるためである。
RISKY_ENV_NAMES='BASH_ENV ENV SHELLOPTS BASHOPTS PYTHONPATH PYTHONHOME PYTHONSTARTUP PYTHONUSERBASE PYTHONPLATLIBDIR DYLD_INSERT_LIBRARIES DYLD_LIBRARY_PATH DYLD_FRAMEWORK_PATH DYLD_FALLBACK_LIBRARY_PATH LD_PRELOAD LD_LIBRARY_PATH'

# RISKY_ENV_NAMES のどれもフックの環境（書き出された変数）になければ真を返す。bash の SHELLOPTS のように、
# 書き出さなくてもシェルの変数としてある名前があるため、変数があるかではなく、export -p の出力で調べる。
# 値の中に同じ形の文字列があっても、許可しない側に倒れるだけである。
has_no_risky_env() {
    _exported=$(export -p) || return 1
    _exported=$SA_NL$_exported$SA_NL
    for _name in $RISKY_ENV_NAMES; do
        case $_exported in
            *" $_name="* | *" $_name$SA_NL"*) return 1 ;;
        esac
    done
    return 0
}

# 許可してよいスキルのスクリプトの呼び出しなら真を返す。第 1 引数はフックの入力である。
# 変数を呼び出し元に残さないよう、サブシェルで動かす。
skill_script_allowed() (
    [ "$HAS_LIB" = yes ] || exit 1
    home=$(sa_normalize "${HOME:-/}") && [ -n "$home" ] && [ "$home" != / ] || exit 1
    # ユーザー設定の場所を変えているときは、読むべき設定を確かめられない。
    if [ -n "${CLAUDE_CONFIG_DIR:-}" ]; then
        config_dir=$(sa_normalize "$CLAUDE_CONFIG_DIR") && [ "$config_dir" = "$home/.claude" ] || exit 1
    fi
    has_no_risky_env || exit 1
    parsed=$(printf '%s' "$1" | jq -r --arg home "$home" "$SKILL_COMMAND_FILTER" 2>/dev/null) || exit 1
    case $parsed in
        *"$SA_NL"*) ;;
        *) exit 1 ;;
    esac
    INTERPRETER=${parsed%%"$SA_NL"*}
    script=${parsed#*"$SA_NL"}
    case $INTERPRETER in
        sh | bash | python3) ;;
        *) exit 1 ;;
    esac
    [ -n "$script" ] && [ -f "$script" ] || exit 1
    # パスのどこかがシンボリックリンクなら、実体が書き換えられる場所にありうるため許可しない。
    real_home=$(sa_resolve "$home") && [ -n "$real_home" ] || exit 1
    real=$(sa_resolve "$script") && [ -n "$real" ] || exit 1
    [ "$real" = "$real_home/${script#"$home"/}" ] || exit 1
    # ハードリンクがあると、拒否の規則はパスで比べるため、別の名前から同じ中身を書き換えられうる。導入した
    # スクリプトのリンクの数は 1 なので、1 でなければ許可しない。
    links=$(find "$real" -prune -links 1 -print 2>/dev/null) && [ "$links" = "$real" ] || exit 1
    # スクリプトと実体のパスは、ASCII の印字できる文字だけに限る（理由は lib.sh の sa_lower の説明を参照する）。
    # ~/.claude/skills/ より後ろは SKILL_COMMAND_FILTER が英数字と _.+- に限るため、ASCII 以外が入りうるのは
    # ホームの部分である。
    sa_is_printable_ascii "$script" && sa_is_printable_ascii "$real" || exit 1
    script_lower=$(sa_lower "$script") && [ -n "$script_lower" ] || exit 1
    real_lower=$(sa_lower "$real") && [ -n "$real_lower" ] || exit 1
    # インタープリタも PATH から探されるため、スクリプトと同じく、書き換えられる場所にないことを確かめる。
    interpreter=$(interpreter_targets) && [ -n "$interpreter" ] || exit 1
    TARGETS="$script_lower$SA_NL$real_lower$SA_NL$interpreter"
    cwd=$(printf '%s' "$1" | jq -r '.cwd | if type == "string" and startswith("/") and (test("[[:cntrl:]]") | not) then . else empty end' 2>/dev/null) \
        && [ -n "$cwd" ] || exit 1
    cwd=$(sa_normalize "$cwd") && [ -n "$cwd" ] || exit 1
    # Claude Code はプロジェクトの設定を、セッションを始めたディレクトリから読む。cd のあとの cwd からは求められない。
    case "${CLAUDE_PROJECT_DIR:-}" in
        *"
"*) exit 1 ;;
        /*) project=$(sa_normalize "$CLAUDE_PROJECT_DIR") && [ -n "$project" ] || exit 1 ;;
        *) exit 1 ;;
    esac
    command=$(printf '%s' "$1" | jq -r '.tool_input.command | sub("^[ \t]+"; "") | sub("[ \t]+$"; "")' 2>/dev/null) || exit 1
    settings=$(read_settings "$home" "$project" "$cwd") || exit 1
    verdict=$(jq -n -r --argjson settings "$settings" --arg home "$home" --arg cwd "$cwd" --arg project "$project" \
        --arg command "$command" --arg interpreter "$INTERPRETER" --arg script "$script" --arg real "$real" \
        --arg risky "$RISKY_ENV_NAMES PATH" \
        '$settings.all as $all | $settings.trusted as $trusted | ($risky | split(" ")) as $risky | '"$SA_JQ_PATH_DEFS $SKILL_SCOPE_DEFS $SKILL_SETTINGS_FILTER" \
        2>/dev/null) || exit 1
    # 1 行目は ok、2 行目からは書き換えられるディレクトリ（作業ディレクトリ、プロジェクトの根、追加した
    # ディレクトリ、書き込みを許可した場所）である。作業ディレクトリは必ずあるため、ディレクトリがなければ
    # 判定に失敗したとみなす（lib.sh の sa_each は、空の一覧に偽を返す）。
    case $verdict in
        "ok$SA_NL"?*) ;;
        *) exit 1 ;;
    esac
    sa_each "$SA_NL" is_outside_directory "${verdict#"ok$SA_NL"}" || exit 1
    exit 0
)

input=$(cat) || exit 0
selected=$(printf '%s' "$input" | jq -c "$SELECT_FILTER" 2>/dev/null) || exit 0
[ -n "$selected" ] || exit 0
if skill_script_allowed "$input"; then
    printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}'
    exit 0
fi

# checks は判定の結果の配列である。提案を判定できなかったときは、judged を false にして、判定できなかったことを示す。
checks='[]'
judged=true
if [ -f "$ALLOW_SCRIPT" ] && [ "$HAS_LIB" = yes ]; then
    if ! targets=$(printf '%s' "$selected" | jq -c 'map({check: "dir", value: .})' 2>/dev/null) \
        || ! checks=$(sa_check_targets "$ALLOW_SCRIPT" "$targets") || [ -z "$checks" ]; then
        checks='[]'
        judged=false
    fi
fi

printf '%s' "$checks" | jq -c --argjson total "$selected" --argjson max "${SA_MAX_CHECKS:-0}" --argjson judged "$judged" \
    '($total | length) as $total | '"${SA_JQ_MESSAGE_DEFS:-} $MESSAGE_FILTER" 2>/dev/null || printf '%s\n' "$FALLBACK_DENY"

exit 0
