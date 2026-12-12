#!/bin/sh
# 失敗した Bash コマンドがサンドボックスで止まったように見えるときに、止まった接続先やパスを出力から取り出して
# allow.sh check で判定し、その結果とスキル sandbox-allow の案内を Claude に伝える PostToolUseFailure フック。
#
# 標準入力からフックの JSON を読む。判定は設定ファイルを読むだけであり、書き込みも通信もしない。
# 常に終了コード 0 を返す。jq がないときや入力が想定と異なるときは何も出力しない。
# エラーの文の形式は Claude Code が保証していないため、検知する語句と取り出す形は少数に限る。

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

# 検知した語、複合コマンドかどうか、判定する値（{kind, value}。kind が null なら read と write のどちらか）を出す。
DETECT_FILTER='
  def phrases:
    ["blocked-by-allowlist", "Operation not permitted", "Read-only file system", "unable to unlink old"];
  def compound_marks: ["&&", "||", ";", "|", ">", "<", "$(", "`"];
  def is_compound($command):
    ($command | type) == "string" and any(compound_marks[]; . as $mark | $command | contains($mark));
  def within($path; $dir): ($dir | type) == "string" and ($path == $dir or ($path | startswith($dir + "/")));
  # 正規表現の時間が出力の長さで増えすぎないよう、出力の末尾だけを読む。ブロックは末尾の 16384 文字、
  # 道具が表示するパスは、ブロックの前の末尾の 8192 文字から取り出す（jq の length は文字数を数える）。
  def block_limit: 16384;
  def path_limit: 8192;
  def tail($n): if length > $n then .[length - $n:] else . end;
  def rtrim_space:
    explode as $c
    | (first(range(($c | length) - 1; -1; -1) | select($c[.] | IN(9, 10, 13, 32) | not)) // -1) as $last
    | $c[:$last + 1] | implode;
  # Claude Code が出力の末尾に加える <sandbox_violations> のブロックと、その前の出力に分ける。
  # 終了タグの後に空白しかないときだけ、ブロックとして扱う。出力の途中にある同じ形の行は、
  # コマンドの出力であり偽装されうるため、ブロックとして扱わない。
  # jq 1.7 の rindex はバイトの位置を返し、文字の位置と食い違うため、split で分ける。
  def split_output($error):
    ($error | tail(block_limit) | rtrim_space) as $tail
    | ($tail | split("<sandbox_violations>")) as $parts
    | if ($tail | endswith("</sandbox_violations>")) and ($parts | length) >= 2
      then {block: ($parts[-1] | rtrimstr("</sandbox_violations>")), before: ($parts[:-1] | join("<sandbox_violations>"))}
      else {block: "", before: $tail}
      end
    | .before |= tail(path_limit);
  # ブロックの行。例: deny network-outbound example.com:443 (理由)、deny file-write-create /path
  # 値は、行の終わりか「 (」の直前まで続くものに限る。空白を含むパスの途中で切らないためである。
  def violations($block):
    [ $block
      | match("deny(?:\\([0-9]+\\))? (network-outbound|file-read[a-z-]*|file-write[a-z-]*) ([^ \n]{1,4096})(?= \\(|\n|$)"; "g")
      | .captures | {op: .[0].string, value: .[1].string}
      | if .op == "network-outbound" then {kind: "domain", value: (.value | sub(":[0-9]+$"; ""))}
        elif (.op | startswith("file-write")) then {kind: "write", value: .value}
        else {kind: "read", value: .value}
        end
      | . + {trusted: true} ];
  # 道具が表示するパス。例: touch: /path: Operation not permitted、cannot touch '"'"'/path'"'"': Read-only file system
  # パスは、行頭か空白か引用符の直後から始まるものに限る。相対パスの途中の / から取り出さないためである。
  # 文の中の語をパスと取り違えないよう、空白を含むパスは取り出さない。
  def path_errors($text):
    [ $text | match("(?<![^\\s'"'"'\"])(/[^:'"'"'\\s]{0,4096})'"'"'?: (Operation not permitted|Read-only file system)"; "g")
      | .captures | {kind: (if .[1].string == "Read-only file system" then "write" else null end), value: .[0].string, trusted: false} ];

  select(type == "object" and .tool_name == "Bash" and (.error | type) == "string")
  | .error as $error
  | .cwd as $cwd
  | [phrases[] | select(. as $phrase | $error | contains($phrase))] as $seen
  | select($seen | length > 0)
  | (.tool_input | if type == "object" then .command else null end) as $command
  | split_output($error) as $output
  | (violations($output.block) + path_errors($output.before)) as $found
  | [ $found[] | select(.kind == "domain" or (within(.value; $cwd) | not)) ] as $outside
  | { seen: $seen,
      compound: is_compound($command),
      # 同じ値は、出てきた順の最初の 1 つにまとめる。種類の分かるものを優先する。
      targets: (reduce $outside[] as $target ([];
        if any(.[]; .value == $target.value)
        then map(if .value == $target.value and .kind == null then $target else . end)
        else . + [$target]
        end)) }
'

# 判定の結果から、Claude に伝える文を作る。
MESSAGE_FILTER='
  def compound_note:
    " The command has a pipe, &&, ;, a redirect or similar, so it ran inside the sandbox even if it starts with a tool in excludedCommands. Running that tool on its own may succeed.";
  def kind_text: if .kind == null then "read or write" else .kind end;
  def present_text:
    if .present == "yes" then " Already in the settings, so this is not a missing allowance. Reopen the session or look for another cause."
    elif .present == "no" then " Not in the settings."
    else "" end;
  def result_line:
    "- \(kind_text) \(.value): \(.result // "could not be judged") (\(.reason // "the output of allow.sh check could not be read"))."
    + present_text;

  .detected as $detected
  | .checks as $checks
  | {
      hookSpecificOutput: {
        hookEventName: "PostToolUseFailure",
        additionalContext: (
          "The sandbox may have caused this failure (seen: \($detected.seen | join(", ")))."
          + (if $detected.compound then compound_note else "" end)
          + (if ($checks | length) > 0 then
               "\nValues seen in the output were judged with allow.sh check (settings unchanged):\n"
               + ($checks | map(result_line) | join("\n"))
               + skipped_note($detected.targets | length; $checks | length; $max; "value")
               + "\nEach result is about the exact value seen in the output."
               # 出力の末尾のブロックも、違反がなく Claude Code がブロックを付けないときは、コマンドが偽装できる。
               # どの値も確かめられないため、利用者が実行するコマンドは付けない（docs/architecture.md の制約 81）。
               + " The values come from command output and can be forged, so no command for the user is included."
               + (if any($checks[]; .trusted | not) then " Values taken from outside the trailing <sandbox_violations> block may not even have been printed by the tool." else "" end)
               + (if any($checks[]; .kind == null) then " For read or write, the result is the same either way." else "" end)
               + " Do not suggest adding refused values. Use the sandbox-allow skill to find the cause and the narrowest scope before suggesting anything. The user adds allowances in their own terminal."
             else
               " Use the sandbox-allow skill to find the cause and judge whether to allow it."
             end)
        )
      }
    }
'

input=$(cat) || exit 0
detected=$(printf '%s' "$input" | jq -c "$DETECT_FILTER" 2>/dev/null) || exit 0
[ -n "$detected" ] || exit 0

checks='[]'
if [ -f "$ALLOW_SCRIPT" ] && [ "$HAS_LIB" = yes ]; then
    # read と write の判定は同じであるため、どちらか分からないときは write で判定する。
    targets=$(printf '%s' "$detected" | jq -c '.targets | map(. + {check: (.kind // "write")})' 2>/dev/null) || targets='[]'
    # 判定できなかったときは、一部が欠けた結果を示さず、案内だけにする。
    checks=$(sa_check_targets "$ALLOW_SCRIPT" "$targets") && [ -n "$checks" ] || checks='[]'
fi

jq -n -c --argjson detected "$detected" --argjson checks "$checks" --argjson max "${SA_MAX_CHECKS:-0}" \
    "${SA_JQ_MESSAGE_DEFS:-}"' {detected: $detected, checks: $checks} | '"$MESSAGE_FILTER" 2>/dev/null

exit 0
