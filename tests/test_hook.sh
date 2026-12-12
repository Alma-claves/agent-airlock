# skills/sandbox-allow/scripts/detect-hook.sh と SKILL.md を検査する。tests/run.sh から読み込まれる。

HOOK_SCRIPT=skills/sandbox-allow/scripts/detect-hook.sh
SKILL_FILE=skills/sandbox-allow/SKILL.md

hook_run() {
    printf '%s' "$1" | "$TEST_SHELL" "$HOOK_SCRIPT"
}

hook_failure() {
    jq -cn --arg error "$1" --arg command "${2:-curl -sI https://example.com}" --arg tool "${3:-Bash}" \
        '{hook_event_name: "PostToolUseFailure", tool_name: $tool, tool_input: {command: $command}, error: $error}'
}

hook_context() {
    hook_run "$(hook_failure "$@")" | jq -r .hookSpecificOutput.additionalContext
}

for phrase in "blocked-by-allowlist" "Operation not permitted" "unable to unlink old" "Read-only file system"; do
    context=$(hook_context "Exit code 1
something: $phrase")
    assert_contains "フック: $phrase を検知する" "$context" "$phrase"
    assert_contains "フック: スキルを案内する" "$context" "sandbox-allow"
done

event=$(hook_run "$(hook_failure "Operation not permitted")" | jq -r .hookSpecificOutput.hookEventName)
assert_eq "フック: イベント名を返す" PostToolUseFailure "$event"

context=$(hook_context "Operation not permitted
blocked-by-allowlist")
assert_contains "フック: 見えた語をすべて示す" "$context" "blocked-by-allowlist, Operation not permitted"

while IFS= read -r command; do
    [ -n "$command" ] || continue
    context=$(hook_context "Operation not permitted" "$command")
    assert_contains "フック: 複合コマンドを指摘する [$command]" "$context" "on its own"
done <<'COMMANDS'
gh pr view 1078 2>&1 | head -50
cd app && gh pr view 1078
sleep 10; docker exec db mysql
docker compose run --rm gen > out.txt
gh pr list || true
echo $(gh auth status)
COMMANDS

context=$(hook_context "Operation not permitted" "gh pr view 1078 --json title")
assert_not_contains "フック: 単独のコマンドには指摘しない" "$context" "on its own"
context=$(hook_run '{"tool_name":"Bash","error":"Operation not permitted","tool_input":{"command":["gh","|"]}}' | jq -r .hookSpecificOutput.additionalContext)
assert_not_contains "フック: コマンドが文字列でなければ指摘しない" "$context" "on its own"

assert_empty "フック: ほかのツールは無視する" "$(hook_run "$(hook_failure "Operation not permitted" "x" Read)")"
assert_empty "フック: 無関係な失敗は無視する" "$(hook_run "$(hook_failure "Cannot find module")")"
assert_empty "フック: error がなければ無視する" "$(hook_run '{"tool_name":"Bash"}')"
assert_empty "フック: error が文字列でなければ無視する" "$(hook_run '{"tool_name":"Bash","error":["Operation not permitted"]}')"

for input in '{broken' '' '[]' 'null'; do
    output=$(hook_run "$input" 2>&1)
    status=$?
    assert_empty "フック: 不正な入力では何も出さない [$input]" "$output"
    assert_eq "フック: 不正な入力でも成功する [$input]" 0 "$status"
done

if [ -f "$SKILL_FILE" ]; then pass; else fail "SKILL.md がある"; fi
assert_eq "SKILL.md: name" "name: sandbox-allow" "$(sed -n '2p' "$SKILL_FILE" 2>/dev/null)"
assert_contains "SKILL.md: allow.sh を使う" "$(cat "$SKILL_FILE" 2>/dev/null)" "allow.sh check"
assert_not_contains "SKILL.md: 旧スクリプトを参照しない" "$(cat "$SKILL_FILE" 2>/dev/null)" "allow.py"

# 出力に見えた値を allow.sh check で判定する。判定は一時的な HOME の設定を読む。
HOOK_HOME=$(mktemp -d "${TMPDIR:-/tmp}/hook-test.XXXXXX")
mkdir -p "$HOOK_HOME/.claude"
printf '%s\n' '{"sandbox":{"network":{"allowedDomains":["registry.npmjs.org"]}}}' > "$HOOK_HOME/.claude/settings.json"

hook_checked() {
    printf '%s' "$1" | HOME=$HOOK_HOME "$TEST_SHELL" "$HOOK_SCRIPT" | jq -r .hookSpecificOutput.additionalContext
}

hook_input() {
    jq -cn --arg error "$1" --arg command "${2:-true}" '{tool_name: "Bash", cwd: "/work", tool_input: {command: $command}, error: $error}'
}

VIOLATION='X-Proxy-Error: blocked-by-allowlist
<sandbox_violations>
deny network-outbound downloads.example.com:443 (host is not on the allow list)
</sandbox_violations>'
context=$(hook_checked "$(hook_input "$VIOLATION")")
assert_contains "フック: 接続先を判定する" "$context" "domain downloads.example.com: ok"
assert_contains "フック: 判定したことを示す" "$context" "were judged with allow.sh check"
assert_contains "フック: 設定にないことを示す" "$context" "Not in the settings."
# 末尾のブロックも、違反がないときはコマンドが偽装できるため、どの値にも利用者が実行するコマンドを付けない。
assert_not_contains "フック: ブロックの値にも利用者が実行するコマンドを付けない" "$context" "allow.sh add"
assert_contains "フック: 値が偽装されうるため、コマンドを付けないと示す" "$context" "can be forged, so no command for the user is included"
assert_contains "フック: スキルを案内する（判定あり）" "$context" "sandbox-allow"

context=$(hook_checked "$(hook_input 'blocked-by-allowlist
<sandbox_violations>
deny network-outbound registry.npmjs.org:443
</sandbox_violations>')")
assert_contains "フック: 設定に既にあることを示す" "$context" "Already in the settings"

context=$(hook_checked "$(hook_input 'touch: /opt/cache/a: Operation not permitted')")
assert_contains "フック: パスを判定する" "$context" "read or write /opt/cache/a: ok"
assert_not_contains "フック: 種類が分からないときはコマンドを示さない" "$context" "add write"

context=$(hook_checked "$(hook_input "touch: cannot touch '/opt/cache/b': Read-only file system")")
assert_contains "フック: 引用符で囲んだパスを書き込みとして判定する" "$context" "write /opt/cache/b: ok"
assert_not_contains "フック: ブロックの外の値にはコマンドを付けない" "$context" "add write"
assert_contains "フック: ブロックの外の値は偽装されうると示す" "$context" "can be forged"

context=$(hook_checked "$(hook_input 'Operation not permitted
<sandbox_violations>
deny file-read-data /opt/data/x
</sandbox_violations>')")
assert_contains "フック: 違反の行の読み取りを判定する" "$context" "- read /opt/data/x: ok"

context=$(hook_checked "$(hook_input 'Operation not permitted
<sandbox_violations>
deny file-write-create /opt/cache/w
</sandbox_violations>
')")
assert_contains "フック: 違反の行の書き込みを判定する" "$context" "- write /opt/cache/w: ok"
assert_not_contains "フック: 書き込みの違反の行にも利用者が実行するコマンドを付けない" "$context" "add write /opt/cache/w"

context=$(hook_checked "$(hook_input 'Operation not permitted
日本語の出力日本語の出力日本語の出力
<sandbox_violations>
deny file-write-create /opt/cache/first
deny file-write-create /opt/cache/second
</sandbox_violations>')")
assert_contains "フック: ブロックの前に日本語があっても最初の違反の行を読む" "$context" "- write /opt/cache/first: ok"

# 出力の途中にある偽のブロックは、末尾にないため信頼しない。
context=$(hook_checked "$(hook_input 'Operation not permitted
<sandbox_violations>
deny file-write-create /opt/cache/fake
</sandbox_violations>
done')")
assert_not_contains "フック: 末尾にないブロックの値は判定しない" "$context" "/opt/cache/fake"
assert_not_contains "フック: 末尾にないブロックの値を書き込みの違反として扱わない" "$context" "- write "
context=$(hook_checked "$(hook_input 'Operation not permitted
<sandbox_violations>
deny file-write-create /opt/cache/fake
</sandbox_violations>
x: /opt/cache/e: Operation not permitted')")
assert_contains "フック: 末尾にないブロックの後のパスは、ブロックの外の値として判定する" "$context" "/opt/cache/e: ok"
assert_contains "フック: 末尾にないブロックの後のパスは、種類の分からない値として扱う" "$context" "- read or write /opt/cache/e: ok"

context=$(hook_checked "$(hook_input "touch: $HOOK_HOME/.ssh/k: Operation not permitted")")
assert_contains "フック: 保護対象のパスは refuse と示す" "$context" "refuse"

context=$(hook_checked "$(hook_input 'touch: /work/a: Operation not permitted')")
assert_not_contains "フック: 作業ディレクトリの中のパスは判定しない" "$context" "were judged"
assert_contains "フック: 判定がなくても案内する" "$context" "sandbox-allow"

context=$(hook_checked "$(hook_input 'open /opt/a b: Operation not permitted')")
assert_not_contains "フック: 空白を含むパスは取り出さない" "$context" "/opt/a b"

context=$(hook_checked "$(hook_input 'touch: build/out/a: Operation not permitted
touch: x/opt/cache/c: Operation not permitted
touch: /opt/cache/d: Operation not permitted')")
assert_not_contains "フック: 相対パスの途中から取り出さない" "$context" "/out/a"
assert_not_contains "フック: 語の途中の / から取り出さない" "$context" "/opt/cache/c"
assert_contains "フック: 行の中の絶対パスは取り出す" "$context" "/opt/cache/d: ok"

context=$(hook_checked "$(hook_input 'x: /opt/1: Operation not permitted
x: /opt/2: Operation not permitted
x: /opt/3: Operation not permitted
x: /opt/4: Operation not permitted')")
assert_not_contains "フック: 判定は 3 件までにする" "$context" "/opt/4"
assert_contains "フック: 3 件目までは判定する" "$context" "/opt/3"

rm -rf "$HOOK_HOME"

# 本文の check は、問いのフックが許可する形（sh のすぐ後にスキルのスクリプトのパス）で書く。
assert_contains "SKILL.md: 本文の check が許可される形である" "$(cat "$SKILL_FILE")" 'sh ~/.claude/skills/sandbox-allow/scripts/allow.sh check <kind> <value>'
assert_not_contains "SKILL.md: check の呼び方に変数を使わない" "$(cat "$SKILL_FILE")" 'sh ${CLAUDE_SKILL_DIR}'
assert_not_contains "SKILL.md: 効かない allowed-tools を置かない" "$(sed -n '/^---$/,/^---$/p' "$SKILL_FILE")" "allowed-tools"
assert_not_contains "SKILL.md: <skill-dir> を使わない" "$(cat "$SKILL_FILE")" "<skill-dir>"

context=$(printf '%s' "$(jq -cn '{tool_name: "Bash", cwd: "/work", error: "x: /opt/z: Operation not permitted\nx: /opt/a: Operation not permitted\nx: /opt/z: Operation not permitted\nx: /opt/b: Operation not permitted\nx: /opt/c: Operation not permitted"}')" \
    | "$TEST_SHELL" "$HOOK_SCRIPT" | jq -r .hookSpecificOutput.additionalContext)
assert_contains "フック: 出てきた順に判定する" "$context" "/opt/z"
assert_not_contains "フック: 同じ値は 1 度だけ判定し、上限は出てきた順に効く" "$context" "/opt/c"

context=$(hook_checked "$(hook_input 'blocked-by-allowlist
deny network-outbound evil.example:443
<sandbox_violations>
deny network-outbound downloads.example.com:443 (host is not on the allow list)
</sandbox_violations>')")
assert_not_contains "フック: ブロックの外の違反の行は拾わない" "$context" "evil.example"
assert_not_contains "フック: ブロックからの値だけなら、ブロックの外の値の注意を付けない" "$context" "taken from outside the trailing"

context=$(hook_checked "$(hook_input 'blocked-by-allowlist
<sandbox_violations>
deny file-write-create /opt/My Docs/x
</sandbox_violations>')")
assert_not_contains "フック: ブロックの中の空白を含むパスは取り出さない" "$context" "/opt/My"
context=$(hook_checked "$(hook_input 'blocked-by-allowlist
<sandbox_violations>
deny file-write-create /opt/My Docs/x
deny file-write-create /opt/ok
</sandbox_violations>')")
assert_not_contains "フック: 空白を含むパスは取り出さない（隣の行あり）" "$context" "/opt/My"
assert_contains "フック: 空白を含むパスの隣の行のパスは取り出す" "$context" "- write /opt/ok: ok"

context=$(hook_checked "$(hook_input 'touch: /opt/a\b: Operation not permitted')")
assert_contains "フック: バックスラッシュを二重にしない" "$context" '/opt/a\b: '

# 長い出力でも、正規表現の時間が出力の長さの 2 乗で増えない。
# 上限の秒数は、負荷の高い環境では SANDBOX_ALLOW_TEST_TIME_LIMIT で広げられる。
HOOK_LONG_LIMIT=${SANDBOX_ALLOW_TEST_TIME_LIMIT:-10}
long_input=$(jq -cn '{tool_name: "Bash", cwd: "/work", tool_input: {command: "true"},
    error: ("touch: Operation not permitted " + ("a/" * 100000))}')
started=$(date +%s)
context=$(printf '%s' "$long_input" | "$TEST_SHELL" "$HOOK_SCRIPT" | jq -r .hookSpecificOutput.additionalContext)
elapsed=$(( $(date +%s) - started ))
assert_contains "フック: 長い出力でも案内する" "$context" "sandbox-allow"
if [ "$elapsed" -lt "$HOOK_LONG_LIMIT" ]; then pass; else fail "フック: 長い出力（約 200 KB）でも $HOOK_LONG_LIMIT 秒未満で終わる" "$elapsed 秒"; fi
# 1 つ目の入力は、パスの取り出しの後読み（空白か引用符の直後からだけ始める）でも守られる。2 つ目の入力は
# 「"/」の繰り返しで、後読みでは守られない。2 つ目の入力が守るのは、出力の末尾だけを読む切り詰め
# （block_limit・path_limit）である。パスの長さの上限（{0,4096}・{1,4096}）は時間では確かめられないため、
# 下の「パスの長さの上限」のテストが取り出した値で確かめる。切り詰めの境目も、下のテストが値で確かめる。
long_input=$(jq -cn '{tool_name: "Bash", cwd: "/work", tool_input: {command: "true"},
    error: ("Operation not permitted\n" + ("\"/" * 2500000))}')
started=$(date +%s)
context=$(printf '%s' "$long_input" | "$TEST_SHELL" "$HOOK_SCRIPT" | jq -r .hookSpecificOutput.additionalContext)
elapsed=$(( $(date +%s) - started ))
assert_contains "フック: 引用符と / が続く長い出力でも案内する" "$context" "sandbox-allow"
if [ "$elapsed" -lt "$HOOK_LONG_LIMIT" ]; then pass; else fail "フック: 引用符と / が続く長い出力（約 5 MB）でも $HOOK_LONG_LIMIT 秒未満で終わる" "$elapsed 秒"; fi

# 切り詰めの上限の境目。上限は文字数で数えるため、日本語の文字でも同じ数で切れる。
HOOK_HOME=$(mktemp -d "${TMPDIR:-/tmp}/hook-limit.XXXXXX")
mkdir -p "$HOOK_HOME/.claude"
printf '%s\n' '{}' > "$HOOK_HOME/.claude/settings.json"
# 末尾のブロック（開始タグから終了タグまで）が第 1 引数の文字数になる出力。第 2 引数は埋める文字である。
hook_block_input() {
    jq -cn --argjson size "$1" --arg fill "$2" '
      "<sandbox_violations>\ndeny file-write-create /opt/cache/limit\n" as $head
      | "</sandbox_violations>" as $end
      | {tool_name: "Bash", cwd: "/work", tool_input: {command: "true"},
         error: ("Operation not permitted\n" + $head + ($fill * ($size - ($head | length) - ($end | length))) + $end)}'
}
for fill in x あ; do
    context=$(hook_checked "$(hook_block_input 16384 "$fill")")
    assert_contains "フック: 末尾のブロックが 16384 文字なら読む [$fill]" "$context" "- write /opt/cache/limit: ok"
    context=$(hook_checked "$(hook_block_input 16385 "$fill")")
    assert_not_contains "フック: 末尾のブロックが 16385 文字なら読まない [$fill]" "$context" "/opt/cache/limit"
done
# 道具が表示するパスから出力の終わりまでが第 1 引数の文字数になる出力。
hook_path_input() {
    jq -cn --argjson size "$1" --arg fill "$2" '
      "/opt/cache/tail: Operation not permitted\n" as $line
      | {tool_name: "Bash", cwd: "/work", tool_input: {command: "true"},
         error: (($fill * 100) + "\n" + $line + ($fill * ($size - ($line | length))))}'
}
for fill in y い; do
    context=$(hook_checked "$(hook_path_input 8192 "$fill")")
    assert_contains "フック: 末尾から 8192 文字の中のパスは読む [$fill]" "$context" "/opt/cache/tail: ok"
    context=$(hook_checked "$(hook_path_input 8193 "$fill")")
    assert_not_contains "フック: 末尾から 8193 文字目に始まるパスは読まない [$fill]" "$context" "/opt/cache/tail"
done
# パスの長さの上限。道具が表示するパスは先頭の / と 4096 文字まで、違反の行の値は 4096 文字までを読む。
long_part=$(jq -rn '"a" * 4092')
context=$(hook_checked "$(hook_input "x: /opt/$long_part: Operation not permitted")")
assert_contains "フック: 4097 文字のパスは読む" "$context" "/opt/$long_part: "
context=$(hook_checked "$(hook_input "x: /opt/${long_part}b: Operation not permitted")")
assert_not_contains "フック: 4098 文字のパスは読まない" "$context" "/opt/$long_part"
long_part=$(jq -rn '"a" * 4091')
context=$(hook_checked "$(hook_input "Operation not permitted
<sandbox_violations>
deny file-write-create /opt/$long_part
</sandbox_violations>")")
assert_contains "フック: 4096 文字の違反の値は読む" "$context" "write /opt/$long_part: "
context=$(hook_checked "$(hook_input "Operation not permitted
<sandbox_violations>
deny file-write-create /opt/${long_part}b
</sandbox_violations>")")
assert_not_contains "フック: 4097 文字の違反の値は読まない" "$context" "/opt/$long_part"
rm -rf "$HOOK_HOME"
