# skills/sandbox-allow/scripts/allow.sh を検査する。tests/run.sh から読み込まれる。

ALLOW_SCRIPT=skills/sandbox-allow/scripts/allow.sh
ALLOW_WORK=$(mktemp -d "${TMPDIR:-/tmp}/allow-test.XXXXXX")
ALLOW_HOME="$ALLOW_WORK/home"
ALLOW_SETTINGS="$ALLOW_HOME/.claude/settings.json"
mkdir -p "$ALLOW_HOME/.claude" "$ALLOW_HOME/.ssh"

allow() {
    "$TEST_SHELL" "$ALLOW_SCRIPT" "$@"
}

allow_check() {
    allow check "$@" --home "$ALLOW_HOME" --settings "$ALLOW_SETTINGS"
}

allow_add() {
    SANDBOX_ALLOW_LOG="${ALLOW_LOG:-$ALLOW_WORK/change.log}" \
        allow add "$@" --home "$ALLOW_HOME" --settings "$ALLOW_SETTINGS"
}

allow_field() {
    printf '%s\n' "$1" | sed -n "s/^$2: //p"
}

allow_reset() {
    allow_empty='{}'
    printf '%s\n' "${1:-$allow_empty}" > "$ALLOW_SETTINGS"
    rm -f "$ALLOW_SETTINGS".bak-* "$ALLOW_WORK/change.log"
}

# 種類、値、期待する判定を「|」で区切る。
while IFS='|' read -r kind value expected; do
    [ -n "$kind" ] || continue
    result=$(allow_field "$(allow_check "$kind" "$value")" result)
    assert_eq "判定 $kind [$value]" "$expected" "$result"
done <<'CASES'
read|~/.ssh|refuse
read|~/.ssh/config|refuse
write|~/.aws/credentials|refuse
read|~/.gnupg|refuse
read|~/.kube/config|refuse
read|~/.netrc|refuse
read|~/.config|refuse
read|~/.claude|refuse
write|~/.claude/skills|refuse
read|~/.claude.json|refuse
read|~|refuse
read|~/|refuse
read|/|refuse
read|relative/path|refuse
read|~other/path|refuse
read|~/cache/../.ssh|refuse
write|~/.cache/tool|ok
read|/opt/tool|ok
dir|~/work/notes|confirm
dir|~/.ssh|refuse
dir|~|refuse
domain|example.com|ok
domain|Downloads.Example.com|ok
domain|*.example.com|confirm
domain|*|refuse
domain||refuse
domain|*.com|refuse
domain|127.0.0.1|refuse
domain|localhost|refuse
domain|::1|refuse
domain|https://example.com|refuse
domain|example.com:8080|refuse
domain|example.com/path|refuse
domain|a.*.example.com|refuse
domain|-bad.example.com|refuse
domain|bad..example.com|refuse
exclude|terraform *|confirm
exclude|curl *|confirm
exclude|vim *|confirm
exclude|*|refuse
exclude||refuse
exclude|bash *|refuse
exclude|sh|refuse
exclude|/bin/sh -c *|refuse
exclude|python3 *|refuse
exclude|python3.12 *|refuse
exclude|node *|refuse
exclude|env *|refuse
exclude|sudo *|refuse
exclude|foo 'bar|refuse
exclude|foo; rm -rf *|refuse
exclude|s? *|refuse
exclude|ba[s]h *|refuse
exclude|{sh,bash} *|refuse
exclude|./gradlew *|confirm
exclude|/opt/tools/run.sh|confirm
exclude|make *|confirm
exclude|git -c core.pager=x log|confirm
exclude|npm run *|confirm
write|~/.gitconfig|refuse
write|~/.config/git/config|refuse
write|~/.zlogout|refuse
write|~/.config/fish/config.fish|refuse
write|~/.local/bin|refuse
write|/usr/local/bin|refuse
write|/etc/paths.d|refuse
write|/Library/LaunchDaemons|refuse
write|/Applications|refuse
write|/opt/homebrew/bin|refuse
write|/opt|refuse
dir|/usr/local/bin|refuse
read|/usr/local/bin|ok
write|/opt/cache|ok
read|/System/Volumes/Data/Users/x/.ssh|refuse
write|/System/Volumes/Data/opt/cache|refuse
dir|/system/volumes/data|refuse
domain|metadata.google.internal|refuse
domain|printer.local|refuse
domain|metadata|refuse
domain|*.github.io|confirm
domain|*.vercel.app|confirm
machlookup|com.apple.trustd.agent|confirm
machlookup|*|refuse
machlookup|com.apple.*|refuse
machlookup|justname|refuse
read|~/.SSH|refuse
write|~/.Claude/x|refuse
write|~/.zshrc|refuse
write|~/.bashrc|refuse
write|~/.profile|refuse
write|~/Library/LaunchAgents|refuse
read|~/Library/Keychains|refuse
read|~/Library|refuse
read|~/.git-credentials|refuse
read|~/.config/op|refuse
read|~/.okta|refuse
read|~/.vault-token|refuse
read|~/.terraformrc|refuse
read|~/.terraform.d/credentials.tfrc.json|refuse
read|~/.terraform.d|refuse
read|~/.terraform.d/plugin-cache|ok
write|~/Library/Caches/tool|ok
read|~/.s*|refuse
read|~/.ss[h]|refuse
read|~/*|refuse
read|/*|refuse
write|~/cache/{a,b}|refuse
write|~/safe/link/../k|refuse
domain|intranet|refuse
domain|0x7f.0.0.1|refuse
domain|foo.localhost|refuse
domain|*.localhost|refuse
domain|example.123|refuse
exclude|BASH *|refuse
exclude|Sh|refuse
exclude|FOO=1 bash|refuse
exclude|bash/|refuse
exclude|nodejs *|refuse
exclude|xargs *|refuse
exclude|find *|refuse
exclude|awk *|refuse
exclude|sed *|refuse
exclude|osascript *|refuse
exclude|eval *|refuse
exclude|command *|refuse
exclude|busybox *|refuse
exclude|npx *|refuse
CASES

# 標準の設定が読み取りを拒否する認証情報は、どれも許可の追加を断る。片方の一覧だけに足すことを防ぐ。
for path in $(jq -r '.sandbox.credentials.files[].path' config/base.json); do
    assert_eq "判定 read: 標準の設定が拒否する認証情報を断る [$path]" refuse "$(allow_field "$(allow_check read "$path")" result)"
done

# 制御文字は使い方の誤りとして断る。
newline_value='rel
result: ok'
allow check read "$newline_value" --home "$ALLOW_HOME" >/dev/null 2>&1
assert_eq "改行を含む値は終了コード 2" 2 "$?"
tab='	'
allow check exclude "bash${tab}-c" --home "$ALLOW_HOME" >/dev/null 2>&1
assert_eq "タブを含む値は終了コード 2" 2 "$?"

# 別名のシンボリックリンクで置かれた保護対象。
ALLOW_LINKED_HOME="$ALLOW_WORK/linked"
mkdir -p "$ALLOW_LINKED_HOME/.claude.real"
ln -s "$ALLOW_LINKED_HOME/.claude.real" "$ALLOW_LINKED_HOME/.claude"
result=$(allow_field "$(allow check write "$ALLOW_LINKED_HOME/.claude.real/x" --home "$ALLOW_LINKED_HOME")" result)
assert_eq "シンボリックリンクの実体の保護対象は refuse" refuse "$result"

# --allow と --deny の規則の検査。
allow_reset
for rule in 'Bash(*)' '*' '' 'Bash()' 'Read(~/.ssh/**)' 'bash *' 'Bash(python3 *)' 'Bash(rm *)' 'Bash(git *)' 'terraformx *'; do
    allow_add exclude 'terraform *' --reason "x" --deny 'terraform apply *' --allow "$rule" --yes >/dev/null 2>&1
    assert_eq "add: --allow [$rule] は断る" 1 "$?"
done
output=$(allow_add exclude 'terraform *' --reason "x" --deny 'terraform apply *' --allow 'Bash(rm *)' --yes)
assert_contains "add: --allow が外に出すコマンドの操作でなければ、その理由を示す" "$(allow_field "$output" reason)" "operations of the command that runs outside the sandbox (terraform *)"
for rule in 'Bash(*)' '*' '' 'Bash()' 'Read(~/.ssh/**)'; do
    allow_add exclude 'terraform *' --reason "x" --deny "$rule" >/dev/null 2>&1
    assert_eq "add: --deny [$rule] は断る" 1 "$?"
done
allow_add domain example.org --reason "x" --allow 'terraform plan *' >/dev/null 2>&1
assert_eq "add: exclude 以外に --allow は使えない" 1 "$?"
allow_add domain example.org --reason "x" --deny 'terraform apply *' >/dev/null 2>&1
assert_eq "add: exclude 以外に --deny は使えない" 1 "$?"
assert_eq "add: 規則を断ったときは書き込まない" '{}' "$(jq -c . "$ALLOW_SETTINGS")"

# シンボリックリンクの設定ファイルは、実体に書き込む。
ALLOW_DOT="$ALLOW_WORK/dot"
mkdir -p "$ALLOW_DOT"
printf '{}\n' > "$ALLOW_DOT/settings.json"
ln -s "$ALLOW_DOT/settings.json" "$ALLOW_WORK/linked-settings.json"
SANDBOX_ALLOW_LOG="$ALLOW_WORK/change.log" allow add domain example.org --reason x --home "$ALLOW_HOME" --settings "$ALLOW_WORK/linked-settings.json" >/dev/null
if [ -L "$ALLOW_WORK/linked-settings.json" ]; then pass; else fail "add: シンボリックリンクを保つ"; fi
assert_eq "add: 実体に書き込む" '["example.org"]' "$(jq -c .sandbox.network.allowedDomains "$ALLOW_DOT/settings.json")"

# 親のパスと、シンボリックリンクを通るパス。
result=$(allow_field "$(allow_check read "$(dirname "$ALLOW_HOME")")" result)
assert_eq "ホームの親は refuse" refuse "$result"

ln -s "$ALLOW_HOME/.ssh" "$ALLOW_HOME/link-to-ssh"
result=$(allow_field "$(allow_check read "$ALLOW_HOME/link-to-ssh")" result)
assert_eq "認証情報へのシンボリックリンクは refuse" refuse "$result"
result=$(allow_field "$(allow_check read "$ALLOW_HOME/link-to-ssh/inner")" result)
assert_eq "シンボリックリンクの先の中のパスは refuse" refuse "$result"

# 利用者が追加する保護対象。
result=$(allow_field "$(SANDBOX_ALLOW_EXTRA_PROTECTED='.local/state/tool:notes' allow_check read '~/notes/private')" result)
assert_eq "追加の保護対象は refuse" refuse "$result"
result=$(allow_field "$(allow_check read '~/notes/private')" result)
assert_eq "追加しなければ ok" ok "$result"

# check の出力。
allow_reset '{"sandbox":{"network":{"allowedDomains":["example.com"]}}}'
output=$(allow_check domain example.com)
assert_eq "check: 設定にある値" yes "$(allow_field "$output" present)"
assert_contains "check: ok なら追加のコマンドを示す" "$output" "add domain example.com"
output=$(allow_check domain other.example.org)
assert_eq "check: 設定にない値" no "$(allow_field "$output" present)"
output=$(allow_check domain '*.example.org')
assert_contains "check: confirm なら --yes を示す" "$output" "--yes"
output=$(allow_check exclude 'terraform *')
assert_contains "check: exclude なら --deny を示す" "$output" "--deny"
output=$(allow_check domain '*')
assert_not_contains "check: refuse ならコマンドを示さない" "$output" "command:"

allow_reset 'not json'
output=$(allow_check domain example.com)
status=$?
assert_eq "check: 読めない設定でも失敗しない" 0 "$status"
assert_eq "check: 読めない設定は unknown" unknown "$(allow_field "$output" present)"
allow_reset '{"sandbox":"text"}'
assert_eq "check: 想定外の形は確かめられないものとして unknown にする" unknown "$(allow_field "$(allow_check domain example.com)" present)"

allow check nosuchkind value >/dev/null 2>&1
assert_eq "check: 不明な種類は終了コード 2" 2 "$?"

# add: 追加、バックアップ、記録。
allow_reset '{"theme":"dark","sandbox":{"network":{"allowedDomains":["a.example.com"]},"enabled":true}}'
output=$(allow_add domain b.example.com --reason "取得先")
assert_eq "add: 書き込む" yes "$(allow_field "$output" written)"
assert_eq "add: 値を末尾に追加する" '["a.example.com","b.example.com"]' "$(jq -c .sandbox.network.allowedDomains "$ALLOW_SETTINGS")"
assert_eq "add: ほかのキーと順序を保つ" '["theme","sandbox"]' "$(jq -c 'keys_unsorted' "$ALLOW_SETTINGS")"
backup=$(allow_field "$output" backup)
assert_eq "add: バックアップに元の値が残る" '["a.example.com"]' "$(jq -c .sandbox.network.allowedDomains "$backup")"
assert_contains "add: 変更を記録する" "$(cat "$ALLOW_WORK/change.log")" "b.example.com"
assert_empty "add: 一時ファイルを残さない" "$(find "$ALLOW_HOME/.claude" -name '.settings-*')"

output=$(allow_add domain c.example.com --reason "2 回目")
assert_eq "add: その日のバックアップを上書きしない" '["a.example.com"]' "$(jq -c .sandbox.network.allowedDomains "$backup")"

before=$(cat "$ALLOW_SETTINGS")
output=$(allow_add domain b.example.com --reason "重複")
assert_eq "add: すでにある値" yes "$(allow_field "$output" already_present)"
assert_eq "add: すでにある値は変更しない" "$before" "$(cat "$ALLOW_SETTINGS")"

# add: 書き込まない場合。
allow_reset
output=$(allow_add domain '*' --reason "x")
assert_eq "add: refuse は終了コード 1" 1 "$?"
assert_eq "add: refuse は書き込まない" '{}' "$(jq -c . "$ALLOW_SETTINGS")"
allow_add domain '*.example.org' --reason "x" >/dev/null
assert_eq "add: confirm は --yes が要る" 1 "$?"
allow_add domain example.org --reason "  " >/dev/null
assert_eq "add: 使い道が要る" 1 "$?"
allow_add exclude 'terraform *' --reason "x" --yes >/dev/null
assert_eq "add: exclude は --deny が要る" 1 "$?"
allow_add exclude 'terraform *' --reason "x" --deny 'terraform apply *' --allow 'Bash(terraform plan *)' >/dev/null
assert_eq "add: exclude は一覧に当たらないコマンドでも --yes が要る" '{}' "$(jq -c . "$ALLOW_SETTINGS")"
allow_add exclude 'terraform *' --reason "x" --deny 'terraform apply *' --ask 'terraform plan *' --yes >/dev/null
assert_eq "add: --ask は断る" 1 "$?"
assert_eq "add: 断ったときは書き込まない" '{}' "$(jq -c . "$ALLOW_SETTINGS")"

output=$(allow_add domain example.org --reason "x" --dry-run)
assert_contains "add: --dry-run は差分を示す" "$output" "+"
assert_eq "add: --dry-run は書き込まない" '{}' "$(jq -c . "$ALLOW_SETTINGS")"

# add: 各種類。
allow_add domain '*.example.org' --reason "x" --yes >/dev/null
assert_eq "add: --yes で confirm を書き込む" '["*.example.org"]' "$(jq -c .sandbox.network.allowedDomains "$ALLOW_SETTINGS")"
allow_add machlookup com.apple.trustd.agent --reason "x" --yes >/dev/null
assert_eq "add: Mach のサービス" '["com.apple.trustd.agent"]' "$(jq -c .sandbox.network.allowMachLookup "$ALLOW_SETTINGS")"
allow_add exclude 'terraform *' --reason "x" --deny 'terraform apply *' --allow 'Bash(terraform plan *)' --yes >/dev/null
assert_eq "add: exclude を追加する" '["terraform *"]' "$(jq -c .sandbox.excludedCommands "$ALLOW_SETTINGS")"
assert_eq "add: --deny を Bash() で包む" '["Bash(terraform apply *)"]' "$(jq -c .permissions.deny "$ALLOW_SETTINGS")"
assert_eq "add: 規則の形はそのまま使う" '["Bash(terraform plan *)"]' "$(jq -c .permissions.allow "$ALLOW_SETTINGS")"

# add: 異常系。
allow_reset
output=$(ALLOW_LOG=/nonexistent/dir/log allow_add domain example.org --reason "x")
assert_eq "add: 記録できなくても設定は書き込む" '["example.org"]' "$(jq -c .sandbox.network.allowedDomains "$ALLOW_SETTINGS")"
assert_eq "add: 記録できなかったことを示す" no "$(allow_field "$output" log_written)"

rm -f "$ALLOW_SETTINGS"
allow_add domain example.org --reason "x" >/dev/null 2>&1
assert_eq "add: 設定ファイルがないときは止める" 1 "$?"

allow_reset '[1,2]'
allow_add domain example.org --reason "x" >/dev/null 2>&1
assert_eq "add: 設定がオブジェクトでないときは止める" 1 "$?"
allow_reset '{"sandbox":{"network":{"allowedDomains":"text"}}}'
allow_add domain example.org --reason "x" >/dev/null 2>&1
assert_eq "add: 追加先が配列でないときは止める" 1 "$?"
assert_eq "add: 止めたときは変更しない" '"text"' "$(jq -c .sandbox.network.allowedDomains "$ALLOW_SETTINGS")"

allow_reset
chmod 600 "$ALLOW_SETTINGS"
allow_add domain example.org --reason "x" >/dev/null
assert_eq "add: ファイルの権限を保つ" "$(ls -l "$ALLOW_SETTINGS" | cut -c1-10)" "-rw-------"

allow_reset
chmod 555 "$ALLOW_HOME/.claude"
allow_add domain example.org --reason "x" >/dev/null 2>&1
assert_eq "add: 書き込めないときは止める" 1 "$?"
chmod 755 "$ALLOW_HOME/.claude"
assert_eq "add: 書き込めないときは変更しない" '{}' "$(jq -c . "$ALLOW_SETTINGS")"

# 保護対象の一覧は、sort と tr を使わずに作る。以前は「tr | sort -u」のパイプで作り、途中の失敗を拾えなかった。
# 両方をすべての呼び出しで失敗させても判定が変わらないことを、理由とともに確かめる（使う形に戻す退行を
# 捕まえる）。一覧を作れないときと、作れたのに空のときの refuse は、tests/test_faults.sh が確かめる。
mkdir -p "$ALLOW_WORK/fake-bin"
fault_tool "$ALLOW_WORK/fake-bin" sort
fault_tool "$ALLOW_WORK/fake-bin" tr
output=$(PATH="$ALLOW_WORK/fake-bin:$PATH"; export PATH; fault_once 1 "$FAULT_NEVER" allow_check dir '~/.claude/skills/a')
assert_eq "check: sort と tr が失敗しても、保護対象のパスを refuse にする（使う形に戻す退行を捕まえる）" refuse "$(allow_field "$output" result)"
assert_contains "check: sort と tr が失敗しても、保護対象に触れることを理由に示す（使う形に戻す退行を捕まえる）" "$(allow_field "$output" reason)" "or Claude Code settings"
output=$(PATH="$ALLOW_WORK/fake-bin:$PATH"; export PATH; fault_once 1 "$FAULT_NEVER" allow_check dir /opt/zz)
assert_eq "check: sort と tr が失敗しても、ほかのパスは confirm にする（使う形に戻す退行を捕まえる）" confirm "$(allow_field "$output" result)"
assert_contains "check: sort と tr が失敗しても、ほかのパスの理由を示す（使う形に戻す退行を捕まえる）" "$(allow_field "$output" reason)" "Sandboxed commands can also write"
assert_eq "check: 保護対象の一覧を作るときに sort と tr を 1 回も呼ばない" 0 \
    "$(PATH="$ALLOW_WORK/fake-bin:$PATH"; export PATH; fault_calls allow_check dir /opt/zz)"

# add が書き込むのは、判定した値そのものである。以前は、書き込む値を tr で作り直し、2 回目以降の tr が失敗すると
# 空の値を書き込んだ。tr を 2 回目から失敗させる（使う形に戻す退行を捕まえる）。
allow_reset
output=$(PATH="$ALLOW_WORK/fake-bin:$PATH"; export PATH; fault_once 2 "$FAULT_NEVER" allow_add domain ' Example.COM ' --reason "x")
assert_eq "add: tr が失敗しても、判定した値（小文字にした接続先）を書き込む" '["example.com"]' "$(jq -c .sandbox.network.allowedDomains "$ALLOW_SETTINGS")"

# add の途中で外の道具が失敗しても、設定は元のまま（unchanged）か、判定した値を正しく加えたもの（expected）になる。
# 道具ごとに、n 回目だけを失敗させる場合と、n 回目から後をすべて失敗させる場合を試す。
allow_reset
allow_add exclude 'terraform *' --reason x --deny 'terraform apply *' --yes >/dev/null
ALLOW_EXPECTED=$(jq -cS . "$ALLOW_SETTINGS")
# 下の検査は同時に実行するため、設定を書き換える 2 つの関数は、実行ごとに別のホームを使う。
allow_own_home() {
    ALLOW_HOME="$FAULT_STATE/home"
    ALLOW_SETTINGS="$ALLOW_HOME/.claude/settings.json"
    ALLOW_LOG="$FAULT_STATE/change.log"
    mkdir -p "$ALLOW_HOME/.claude" "$ALLOW_HOME/.ssh"
    allow_reset
}
allow_add_outcome() (
    allow_own_home
    (PATH="$FAULT_BIN:$PATH"; export PATH; allow_add exclude 'terraform *' --reason x --deny 'terraform apply *' --yes) >/dev/null 2>&1
    allow_actual=$(jq -cS . "$ALLOW_SETTINGS" 2>/dev/null)
    case $allow_actual in
        '{}') printf unchanged ;;
        "$ALLOW_EXPECTED") printf expected ;;
        *) printf 'other:%s' "$allow_actual" ;;
    esac
)
# 失敗させなければ、判定した値を書く（expected）。これを確かめないと、add が何も書かない形に壊れても通る。
FAULT_BIN="$ALLOW_WORK/fake-none"
mkdir -p "$FAULT_BIN"
assert_eq "add: 失敗させなければ、判定した値を書き込む [exclude の --deny]" expected "$(fault_none allow_add_outcome)"
# cmp と diff は、比べられないときに 2 以上を返す。「違う」（1）と区別して止めることを確かめる。
for tool in cmp diff; do
    FAULT_BIN="$ALLOW_WORK/fake-$tool-2"
    mkdir -p "$FAULT_BIN"
    fault_tool "$FAULT_BIN" "$tool"
    assert_eq "add: $tool が 2 を返したら書き込まない" unchanged \
        "$(FAULT_STATUS=2; export FAULT_STATUS; fault_once 1 "$FAULT_NEVER" allow_add_outcome)"
done
for tool in jq date cmp diff sed cat cp mv mktemp; do
    FAULT_BIN="$ALLOW_WORK/fake-$tool"
    mkdir -p "$FAULT_BIN"
    fault_tool "$FAULT_BIN" "$tool"
    fault_sweep "add: $tool が失敗しても、設定は元のままか、判定した値を正しく加えたものになる" "unchanged|expected" allow_add_outcome
done
unset FAULT_BIN

# lib.sh の関数が add の途中で失敗しても、同じく、元のままか判定した値を正しく加えたものになる。種類ごとに、
# 失敗させずに書いた設定を expected とする。第 1 引数は検査の名前、第 2 引数より後の関数の名前を、
# 「--」の後の add の引数で試す。
allow_add_case() (
    allow_own_home
    allow_case_script=$1
    shift
    SANDBOX_ALLOW_LOG="$ALLOW_LOG" "$TEST_SHELL" "$allow_case_script" add "$@" \
        --home "$ALLOW_HOME" --settings "$ALLOW_SETTINGS" >/dev/null 2>&1
    allow_actual=$(jq -cS . "$ALLOW_SETTINGS" 2>/dev/null)
    case $allow_actual in
        '{}') printf unchanged ;;
        "$ALLOW_CASE_EXPECTED") printf expected ;;
        *) printf 'other:%s' "$allow_actual" ;;
    esac
)
allow_add_sweeps() {
    allow_sweep_label=$1
    shift
    allow_sweep_funcs=""
    while [ "$1" != -- ]; do
        allow_sweep_funcs="$allow_sweep_funcs $1"
        shift
    done
    shift
    allow_reset
    SANDBOX_ALLOW_LOG="$ALLOW_WORK/change.log" "$TEST_SHELL" "$ALLOW_SCRIPT" add "$@" \
        --home "$ALLOW_HOME" --settings "$ALLOW_SETTINGS" >/dev/null
    ALLOW_CASE_EXPECTED=$(jq -cS . "$ALLOW_SETTINGS")
    assert_not_contains "add: 失敗させなければ、値を書き込む [$allow_sweep_label]" "$ALLOW_CASE_EXPECTED" '{}'
    assert_eq "add: 失敗させなければ、判定した値を書き込む [$allow_sweep_label]" expected \
        "$(fault_none allow_add_case "$ALLOW_SCRIPT" "$@")"
    for allow_sweep_func in $allow_sweep_funcs; do
        allow_sweep_dir="$ALLOW_WORK/add-$allow_sweep_func"
        [ -d "$allow_sweep_dir" ] || fault_scripts "$allow_sweep_dir" "$allow_sweep_func" \
            || fail "add: $allow_sweep_func を包めない"
        for FAULT_MODE in $(fault_modes_for "$allow_sweep_func"); do
            fault_sweep "add: $allow_sweep_func の失敗（${FAULT_MODE}）でも、元のままか、判定した値を正しく加えたものになる [$allow_sweep_label]" \
                "unchanged|expected" allow_add_case "$allow_sweep_dir/allow.sh" "$@"
        done
    done
    FAULT_MODE=fail
}
allow_add_sweeps domain sa_trim sa_lower sa_backup sa_write_atomic -- domain ' Example.COM ' --reason x
allow_add_sweeps "exclude の --deny と --allow" sa_trim sa_lower -- exclude 'Terraform *' --reason x --yes \
    --deny 'terraform apply *' --allow 'Bash(Terraform plan *)'
allow_add_sweeps write sa_resolve sa_lower -- write /opt/zz --reason x

assert_eq "add: tr を 1 回も呼ばない" 0 \
    "$(PATH="$ALLOW_WORK/fake-bin:$PATH"; export PATH; fault_calls allow_add domain ' Example.COM ' --reason "x")"

# --deny の規則を設定に加える jq（引数を読むときの 1 回目の jq）が失敗したら、その理由を示して止める。
FAULT_BIN="$ALLOW_WORK/fake-jq"
allow_reset
output=$( (PATH="$FAULT_BIN:$PATH"; export PATH; fault_once 1 1 allow_add exclude 'terraform *' --reason "x" --deny 'terraform apply *') 2>&1)
assert_contains "add: --deny の規則を加える jq が失敗したら、その理由を示す" "$output" "cannot add the --deny rule"
assert_eq "add: --deny の規則を加える jq が失敗したら書き込まない" '{}' "$(jq -c . "$ALLOW_SETTINGS")"

# 記録の行の日付を作る date（2 回目の date。1 回目はバックアップの名前）が失敗したら、記録せずに、記録できなかったことを示す。
FAULT_BIN="$ALLOW_WORK/fake-date"
allow_reset
output=$(PATH="$FAULT_BIN:$PATH"; export PATH; fault_once 2 2 allow_add domain example.org --reason "x")
assert_eq "add: 記録の日付を作れなければ、記録できなかったことを示す" no "$(allow_field "$output" log_written)"
assert_eq "add: 記録の日付を作れなくても、設定は書き込む" '["example.org"]' "$(jq -c .sandbox.network.allowedDomains "$ALLOW_SETTINGS")"
assert_empty "add: 記録の日付を作れなければ、記録の行を書かない" "$(cat "$ALLOW_WORK/change.log" 2>/dev/null)"

# 書き込みを確かめる jq が失敗し、元に戻す mv も失敗したら、戻せなかったことと、バックアップの場所を示す。
mkdir -p "$ALLOW_WORK/fake-restore"
printf '%s\n' '#!/bin/sh' '[ "$1" = empty ] && exit 1' "exec '$(command -v jq)' \"\$@\"" > "$ALLOW_WORK/fake-restore/jq"
chmod +x "$ALLOW_WORK/fake-restore/jq"
fault_tool "$ALLOW_WORK/fake-restore" mv
allow_reset
output=$( (PATH="$ALLOW_WORK/fake-restore:$PATH"; export PATH; fault_once 2 "$FAULT_NEVER" allow_add domain example.org --reason "x") 2>&1)
assert_contains "add: 書き込みを確かめられず、元にも戻せなければ、そのことを示す" "$output" "could not be restored"
assert_contains "add: 元に戻せなければ、バックアップの場所を示す" "$output" ".bak-"
unset FAULT_BIN

# present は、設定のその場所が配列でないときや、途中の型が違うときは、確かめられないため unknown にする。
# 以前は no にし、add が失敗する設定に add のコマンドを示した。
while IFS='|' read -r label settings; do
    [ -n "$label" ] || continue
    allow_reset "$settings"
    assert_eq "check: present を確かめられなければ unknown にする [$label]" unknown \
        "$(allow_field "$(allow_check domain example.com)" present)"
done <<'LIST'
配列でない|{"sandbox":{"network":{"allowedDomains":"example.com"}}}
途中が配列|{"sandbox":{"network":[]}}
LIST
allow_reset '{"sandbox":{"network":{"allowedDomains":["example.com"]}}}'
assert_eq "check: 配列にあれば present を yes にする" yes "$(allow_field "$(allow_check domain example.com)" present)"
allow_reset
assert_eq "check: 項目がなければ present を no にする" no "$(allow_field "$(allow_check domain example.com)" present)"

# ホームのパス（HOME）に制御文字があれば、保護対象の一覧を改行で分けられないため止める。
allow_reset
output=$(HOME="$(printf '/tmp/a\nb')" "$TEST_SHELL" "$ALLOW_SCRIPT" check read /opt/zz --settings "$ALLOW_SETTINGS" 2>&1)
assert_empty "check: HOME に制御文字があれば判定を出さない" "$(allow_field "$output" result)"
assert_contains "check: HOME に制御文字があれば、その理由を示す" "$output" "control character"

# --deny と --allow の規則に ASCII の印字できる文字以外があれば、Claude Code が実際のコマンドに一致させるかを
# 確かめられないため、書き込まない。以前は、キリル文字の і を使った効かない --deny と一緒に exclude を書き込んだ。
allow_reset
for option in --deny --allow; do
    if [ "$option" = --deny ]; then
        output=$(allow_add exclude 'terraform *' --reason "x" --yes --deny 'Bash(terraform apply *)' --deny 'Bash(gіt push *)')
    else
        output=$(allow_add exclude 'terraform *' --reason "x" --yes --deny 'Bash(terraform apply *)' --allow 'Bash(terraform stаtus)')
    fi
    assert_eq "add: $option の規則に ASCII 以外の文字があれば書き込まない" no "$(allow_field "$output" written)"
    assert_contains "add: $option の規則に ASCII 以外の文字があれば、その理由を示す" "$(allow_field "$output" reason)" "outside printable ASCII"
done
assert_eq "add: 規則に ASCII 以外の文字があれば設定を変えない" '{}' "$(jq -c . "$ALLOW_SETTINGS")"

# MCP の種類。値には example の名前を使う。
allow_reset '{"permissions": {"deny": ["mcp__example__delete_item"]}}'
while IFS='|' read -r kind value expected; do
    [ -n "$kind" ] || continue
    result=$(allow_field "$(allow_check "$kind" "$value")" result)
    assert_eq "判定 $kind [$value]" "$expected" "$result"
done <<'CASES'
mcpallow|mcp__example__get_item|confirm
mcpallow|mcp__example__*|confirm
mcpallow|mcp__my-server.v2__list_items|confirm
mcpallow|mcp__example__delete_item|refuse
mcpallow|mcp__*|refuse
mcpallow|mcp__example|refuse
mcpallow|mcp__example__|refuse
mcpallow|mcp____tool|refuse
mcpallow|mcp__example__get_*|refuse
mcpallow|mcp__ex*__tool|refuse
mcpallow|mcp__example__tool(x)|refuse
mcpallow|mcp__example__get item|refuse
mcpallow|mcp__example__get?|refuse
mcpallow|Bash(ls *)|refuse
mcpallow|example__get_item|refuse
mcpallow|*|refuse
mcpdeny|mcp__example__create_item|ok
mcpdeny|mcp__example__delete_item|ok
mcpdeny|mcp__example__*|refuse
mcpdeny|mcp__*|refuse
mcpdeny|mcp__example__tool(x)|refuse
mcpserver|https://mcp.example.com/mcp|confirm
mcpserver|https://*.example.com/*|confirm
mcpserver|http://mcp.example.com/mcp|refuse
mcpserver|http://localhost:3000/mcp|refuse
mcpserver|mcp.example.com|refuse
mcpserver|https://|refuse
mcpserver|https://*/mcp|refuse
mcpserver|https://user@mcp.example.com/mcp|refuse
mcpserver|https://mcp.example.com/a b|refuse
mcpserver|https://mcp.example.com/$(x)|refuse
mcpallow|mcp__ex[a]__t|refuse
mcpallow|mcp__ex__t{x}|refuse
mcpallow|mcp__ex__t[1]|refuse
mcpdeny|mcp__ex__t{x}|refuse
mcpserver|https://*.com/*|refuse
mcpserver|https://*.*/mcp|refuse
mcpserver|https://*.*.com/mcp|refuse
mcpserver|https://*.com:443/mcp|refuse
mcpserver|https://localhost/mcp|refuse
mcpserver|https://mcp.example.com:8443/mcp|confirm
mcpserver|https://mcp.example.com/'x'|refuse
mcpserver|https://mcp.example.com/"x"|refuse
mcpserver|https://mcp.example.com/`x`|refuse
mcpserver|https://mcp.example.com/a\b|refuse
mcpserver|https://mcp.example.com/<x>|refuse
mcpserver|https://mcp.example.com/{x}|refuse
mcpserver|https://mcp.ëxample.com/mcp|refuse
CASES

# 区切りの「|」と制御文字は、上の表に書けないため個別に確かめる。制御文字（タブ、改行）を含む値は、ほかの種類と
# 同じく使い方の誤りとして判定を出さずに止め（終了コード 2）、書き込まない。
assert_eq "判定 mcpserver [| を含む URL]" refuse \
    "$(allow_field "$(allow_check mcpserver 'https://mcp.example.com/a|b')" result)"
tab=$(printf '\t')
for kind_value in "mcpallow mcp__example__get${tab}item" "mcpserver https://mcp.example.com/a${tab}b" \
    "mcpallow mcp__example__get
item" "mcpserver https://mcp.example.com/a
b"; do
    kind=${kind_value%% *}
    value=${kind_value#* }
    output=$(allow_check "$kind" "$value" 2>/dev/null)
    status=$?
    assert_eq "判定 $kind [制御文字を含む値] は使い方の誤りとして止める" 2 "$status"
    assert_empty "判定 $kind [制御文字を含む値] は結果を出さない" "$(allow_field "$output" result)"
done

output=$(allow_check mcpallow mcp__example__get_item)
assert_contains "mcpallow: /mcp の説明で確かめることを示す" "$(allow_field "$output" reason)" "check its description in /mcp"
assert_contains "mcpallow: add のコマンドに --yes を付ける" "$(allow_field "$output" command)" "add mcpallow mcp__example__get_item --reason"
assert_contains "mcpallow: サーバー単位の規則は、あとで足したツールも通ることを示す" \
    "$(allow_field "$(allow_check mcpallow 'mcp__example__*')" reason)" "write tools the server adds later"
assert_contains "mcpallow: deny にある名前は、その理由を示す" \
    "$(allow_field "$(allow_check mcpallow mcp__example__delete_item)" reason)" "already in permissions.deny"
assert_eq "mcpdeny: deny にある名前は present を yes にする" yes \
    "$(allow_field "$(allow_check mcpdeny mcp__example__delete_item)" present)"
assert_contains "mcpdeny: サーバー単位の deny を断る理由を示す" \
    "$(allow_field "$(allow_check mcpdeny 'mcp__example__*')" reason)" "would also block the read tools"
assert_contains "mcpserver: allowedMcpServers がないときは、ほかのサーバーに接続できなくなることを示す" \
    "$(allow_field "$(allow_check mcpserver https://mcp.example.com/mcp)" reason)" "every other MCP server stops connecting"
assert_contains "mcpserver: * を含む URL は、一致する範囲を示す" \
    "$(allow_field "$(allow_check mcpserver 'https://*.example.com/*')" reason)" "every URL that matches"
allow_reset '{"allowedMcpServers": []}'
assert_contains "mcpserver: allowedMcpServers が空のときも、ほかのサーバーに接続できなくなることを示す" \
    "$(allow_field "$(allow_check mcpserver https://mcp.example.com/mcp)" reason)" "every other MCP server stops connecting"
allow_reset '{"allowedMcpServers": [{"serverUrl": "https://other.example.com/mcp"}]}'
output=$(allow_check mcpserver https://mcp.example.com/mcp)
assert_not_contains "mcpserver: allowedMcpServers があれば、ほかのサーバーが止まるとは示さない" "$(allow_field "$output" reason)" "stops connecting"
assert_eq "mcpserver: 同じ serverUrl がなければ present を no にする" no "$(allow_field "$output" present)"
assert_eq "mcpserver: 同じ serverUrl があれば present を yes にする" yes \
    "$(allow_field "$(allow_check mcpserver https://other.example.com/mcp)" present)"
allow_reset '{"allowedMcpServers": "broken"}'
assert_eq "mcpserver: allowedMcpServers が配列でなければ refuse にする" refuse \
    "$(allow_field "$(allow_check mcpserver https://mcp.example.com/mcp)" result)"
allow_reset '{"permissions": {"deny": "broken"}}'
assert_eq "mcpallow: permissions.deny が配列でなければ refuse にする" refuse \
    "$(allow_field "$(allow_check mcpallow mcp__example__get_item)" result)"
allow_reset '{broken'
assert_eq "mcpallow: 設定ファイルが JSON でなければ refuse にする" refuse \
    "$(allow_field "$(allow_check mcpallow mcp__example__get_item)" result)"
assert_eq "mcpserver: 設定ファイルが JSON でなければ refuse にする" refuse \
    "$(allow_field "$(allow_check mcpserver https://mcp.example.com/mcp)" result)"
rm -f "$ALLOW_SETTINGS"
assert_eq "mcpallow: 設定ファイルがなくても判定する" confirm \
    "$(allow_field "$(allow_check mcpallow mcp__example__get_item)" result)"
assert_contains "mcpserver: 設定ファイルがなければ allowedMcpServers もないものとして示す" \
    "$(allow_field "$(allow_check mcpserver https://mcp.example.com/mcp)" reason)" "is missing or empty"

# add: MCP の種類。
allow_reset
allow_add mcpallow mcp__example__get_item --reason "x" >/dev/null
assert_eq "add: mcpallow は --yes がなければ書き込まない" '{}' "$(jq -c . "$ALLOW_SETTINGS")"
output=$(allow_add mcpserver https://mcp.example.com/mcp --reason "x")
assert_eq "add: mcpserver は --yes がなければ書き込まない" no "$(allow_field "$output" written)"
assert_contains "add: mcpserver を --yes なしで実行すると、判定の理由を示す" "$(allow_field "$output" reason)" "every other MCP server stops connecting"
assert_eq "add: mcpserver を --yes なしで実行しても設定を変えない" '{}' "$(jq -c . "$ALLOW_SETTINGS")"
for kind_value in "mcpallow mcp__example__get${tab}item" "mcpserver https://mcp.example.com/a${tab}b"; do
    allow_add "${kind_value%% *}" "${kind_value#* }" --reason "x" --yes >/dev/null 2>&1
    assert_eq "add: ${kind_value%% *} はタブを含む値を書き込まない" '{}' "$(jq -c . "$ALLOW_SETTINGS")"
done
allow_add mcpallow mcp__example__get_item --reason "x" --yes >/dev/null
assert_eq "add: mcpallow を permissions.allow に足す" '["mcp__example__get_item"]' "$(jq -c .permissions.allow "$ALLOW_SETTINGS")"
allow_add mcpdeny mcp__example__create_item --reason "x" >/dev/null
assert_eq "add: mcpdeny を permissions.deny に足す" '["mcp__example__create_item"]' "$(jq -c .permissions.deny "$ALLOW_SETTINGS")"
output=$(allow_add mcpallow mcp__example__create_item --reason "x" --yes)
assert_eq "add: deny にある名前は mcpallow で足さない" no "$(allow_field "$output" written)"
allow_add mcpserver https://mcp.example.com/mcp --reason "x" --yes >/dev/null
assert_eq "add: mcpserver を {serverUrl} の形で足す" '[{"serverUrl":"https://mcp.example.com/mcp"}]' \
    "$(jq -c .allowedMcpServers "$ALLOW_SETTINGS")"
output=$(allow_add mcpserver https://mcp.example.com/mcp --reason "x" --yes)
assert_eq "add: 同じ serverUrl は足さない" yes "$(allow_field "$output" already_present)"
assert_eq "add: 同じ serverUrl を重ねない" 1 "$(jq '.allowedMcpServers | length' "$ALLOW_SETTINGS")"
allow_add mcpallow 'mcp__example__*' --reason "x" --deny 'mcp__example__create_item' --yes >/dev/null 2>&1
assert_eq "add: --deny は exclude でだけ受け付ける" '["mcp__example__get_item"]' "$(jq -c .permissions.allow "$ALLOW_SETTINGS")"
assert_contains "add: MCP の追加を記録する" "$(cat "$ALLOW_WORK/change.log")" "allowedMcpServers	https://mcp.example.com/mcp"
output=$(allow_add mcpdeny 'mcp__example__*' --reason "x")
assert_eq "add: サーバー単位の mcpdeny は書き込まない" no "$(allow_field "$output" written)"

# here-document は一時ファイルを作れないと黙って空になり、判定が許可する側に倒れるため、判定のスクリプトでは使わない。
assert_empty "スクリプト: here-document を使わない" \
    "$(grep -n '<<' skills/sandbox-allow/scripts/allow.sh skills/sandbox-allow/scripts/lib.sh skills/sandbox-allow/scripts/deny-prompt-hook.sh)"

# bash 3.2 は、変数の名前の直後の ASCII 以外のバイトを名前の一部として読む（「$name（」が別の変数になる）。
# コメントを除き、変数の直後に ASCII 以外の文字を置かない。
assert_empty "スクリプト: 変数の直後に ASCII 以外の文字を置かない" \
    "$(LC_ALL=C grep -nE '\$[A-Za-z_][A-Za-z0-9_]*[^ -~]' skills/sandbox-allow/scripts/*.sh install.sh tests/*.sh | LC_ALL=C grep -vE '^[^:]*:[0-9]+:[[:space:]]*#')"

rm -rf "$ALLOW_WORK"
