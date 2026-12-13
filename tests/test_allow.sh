# Check skills/sandbox-allow/scripts/allow.sh. Loaded by tests/run.sh.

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

# The kind, the value, and the expected result, separated by |.
while IFS='|' read -r kind value expected; do
    [ -n "$kind" ] || continue
    result=$(allow_field "$(allow_check "$kind" "$value")" result)
    assert_eq "check $kind [$value]" "$expected" "$result"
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

# Every credential that the base settings deny reading is refused as an allowance. This prevents adding it to
# only one of the lists.
for path in $(jq -r '.sandbox.credentials.files[].path' config/base.json); do
    assert_eq "check read: refuses the credentials that the base settings deny [$path]" refuse "$(allow_field "$(allow_check read "$path")" result)"
done

# A control character is refused as a usage error.
newline_value='rel
result: ok'
allow check read "$newline_value" --home "$ALLOW_HOME" >/dev/null 2>&1
assert_eq "exit code 2 for a value with a newline" 2 "$?"
tab='	'
allow check exclude "bash${tab}-c" --home "$ALLOW_HOME" >/dev/null 2>&1
assert_eq "exit code 2 for a value with a tab" 2 "$?"

# A protected path placed through a symlink with another name.
ALLOW_LINKED_HOME="$ALLOW_WORK/linked"
mkdir -p "$ALLOW_LINKED_HOME/.claude.real"
ln -s "$ALLOW_LINKED_HOME/.claude.real" "$ALLOW_LINKED_HOME/.claude"
result=$(allow_field "$(allow check write "$ALLOW_LINKED_HOME/.claude.real/x" --home "$ALLOW_LINKED_HOME")" result)
assert_eq "refuse for a protected path at the real path of a symlink" refuse "$result"

# Check of the --allow and --deny rules.
allow_reset
for rule in 'Bash(*)' '*' '' 'Bash()' 'Read(~/.ssh/**)' 'bash *' 'Bash(python3 *)' 'Bash(rm *)' 'Bash(git *)' 'terraformx *'; do
    allow_add exclude 'terraform *' --reason "x" --deny 'terraform apply *' --allow "$rule" --yes >/dev/null 2>&1
    assert_eq "add: refuses --allow [$rule]" 1 "$?"
done
output=$(allow_add exclude 'terraform *' --reason "x" --deny 'terraform apply *' --allow 'Bash(rm *)' --yes)
assert_contains "add: shows the reason when --allow is not an operation of the command that runs outside the sandbox" "$(allow_field "$output" reason)" "operations of the command that runs outside the sandbox (terraform *)"
for rule in 'Bash(*)' '*' '' 'Bash()' 'Read(~/.ssh/**)'; do
    allow_add exclude 'terraform *' --reason "x" --deny "$rule" >/dev/null 2>&1
    assert_eq "add: refuses --deny [$rule]" 1 "$?"
done
allow_add domain example.org --reason "x" --allow 'terraform plan *' >/dev/null 2>&1
assert_eq "add: --allow can be used only with exclude" 1 "$?"
allow_add domain example.org --reason "x" --deny 'terraform apply *' >/dev/null 2>&1
assert_eq "add: --deny can be used only with exclude" 1 "$?"
assert_eq "add: does not write when a rule is refused" '{}' "$(jq -c . "$ALLOW_SETTINGS")"

# A settings file that is a symlink is written at its real path.
ALLOW_DOT="$ALLOW_WORK/dot"
mkdir -p "$ALLOW_DOT"
printf '{}\n' > "$ALLOW_DOT/settings.json"
ln -s "$ALLOW_DOT/settings.json" "$ALLOW_WORK/linked-settings.json"
SANDBOX_ALLOW_LOG="$ALLOW_WORK/change.log" allow add domain example.org --reason x --home "$ALLOW_HOME" --settings "$ALLOW_WORK/linked-settings.json" >/dev/null
if [ -L "$ALLOW_WORK/linked-settings.json" ]; then pass; else fail "add: keeps the symlink"; fi
assert_eq "add: writes to the real path" '["example.org"]' "$(jq -c .sandbox.network.allowedDomains "$ALLOW_DOT/settings.json")"

# A parent path, and paths through a symlink.
result=$(allow_field "$(allow_check read "$(dirname "$ALLOW_HOME")")" result)
assert_eq "refuse for the parent of the home" refuse "$result"

ln -s "$ALLOW_HOME/.ssh" "$ALLOW_HOME/link-to-ssh"
result=$(allow_field "$(allow_check read "$ALLOW_HOME/link-to-ssh")" result)
assert_eq "refuse for a symlink to credentials" refuse "$result"
result=$(allow_field "$(allow_check read "$ALLOW_HOME/link-to-ssh/inner")" result)
assert_eq "refuse for a path inside the target of a symlink" refuse "$result"

# Protected paths that the user adds.
result=$(allow_field "$(SANDBOX_ALLOW_EXTRA_PROTECTED='.local/state/tool:notes' allow_check read '~/notes/private')" result)
assert_eq "refuse for an added protected path" refuse "$result"
result=$(allow_field "$(allow_check read '~/notes/private')" result)
assert_eq "ok when it is not added" ok "$result"

# The output of check.
allow_reset '{"sandbox":{"network":{"allowedDomains":["example.com"]}}}'
output=$(allow_check domain example.com)
assert_eq "check: a value in the settings" yes "$(allow_field "$output" present)"
assert_contains "check: shows the add command for ok" "$output" "add domain example.com"
output=$(allow_check domain other.example.org)
assert_eq "check: a value not in the settings" no "$(allow_field "$output" present)"
output=$(allow_check domain '*.example.org')
assert_contains "check: shows --yes for confirm" "$output" "--yes"
output=$(allow_check exclude 'terraform *')
assert_contains "check: shows --deny for exclude" "$output" "--deny"
output=$(allow_check domain '*')
assert_not_contains "check: shows no command for refuse" "$output" "command:"

allow_reset 'not json'
output=$(allow_check domain example.com)
status=$?
assert_eq "check: does not fail on settings it cannot read" 0 "$status"
assert_eq "check: unknown for settings it cannot read" unknown "$(allow_field "$output" present)"
allow_reset '{"sandbox":"text"}'
assert_eq "check: unknown for an unexpected shape, because it cannot be checked" unknown "$(allow_field "$(allow_check domain example.com)" present)"

allow check nosuchkind value >/dev/null 2>&1
assert_eq "check: exit code 2 for an unknown kind" 2 "$?"

# add: adding, backup, and log.
allow_reset '{"theme":"dark","sandbox":{"network":{"allowedDomains":["a.example.com"]},"enabled":true}}'
output=$(allow_add domain b.example.com --reason "download source")
assert_eq "add: writes" yes "$(allow_field "$output" written)"
assert_eq "add: appends the value at the end" '["a.example.com","b.example.com"]' "$(jq -c .sandbox.network.allowedDomains "$ALLOW_SETTINGS")"
assert_eq "add: keeps the other keys and their order" '["theme","sandbox"]' "$(jq -c 'keys_unsorted' "$ALLOW_SETTINGS")"
backup=$(allow_field "$output" backup)
assert_eq "add: the backup keeps the original value" '["a.example.com"]' "$(jq -c .sandbox.network.allowedDomains "$backup")"
assert_contains "add: logs the change" "$(cat "$ALLOW_WORK/change.log")" "b.example.com"
assert_empty "add: leaves no temporary file" "$(find "$ALLOW_HOME/.claude" -name '.settings-*')"

output=$(allow_add domain c.example.com --reason "second time")
assert_eq "add: does not overwrite the backup of the day" '["a.example.com"]' "$(jq -c .sandbox.network.allowedDomains "$backup")"

before=$(cat "$ALLOW_SETTINGS")
output=$(allow_add domain b.example.com --reason "duplicate")
assert_eq "add: a value already present" yes "$(allow_field "$output" already_present)"
assert_eq "add: does not change for a value already present" "$before" "$(cat "$ALLOW_SETTINGS")"

# add: cases where it does not write.
allow_reset
output=$(allow_add domain '*' --reason "x")
assert_eq "add: exit code 1 for refuse" 1 "$?"
assert_eq "add: does not write for refuse" '{}' "$(jq -c . "$ALLOW_SETTINGS")"
allow_add domain '*.example.org' --reason "x" >/dev/null
assert_eq "add: confirm needs --yes" 1 "$?"
allow_add domain example.org --reason "  " >/dev/null
assert_eq "add: needs a reason" 1 "$?"
allow_add exclude 'terraform *' --reason "x" --yes >/dev/null
assert_eq "add: exclude needs --deny" 1 "$?"
allow_add exclude 'terraform *' --reason "x" --deny 'terraform apply *' --allow 'Bash(terraform plan *)' >/dev/null
assert_eq "add: exclude needs --yes even for a command that matches no list" '{}' "$(jq -c . "$ALLOW_SETTINGS")"
allow_add exclude 'terraform *' --reason "x" --deny 'terraform apply *' --ask 'terraform plan *' --yes >/dev/null
assert_eq "add: refuses --ask" 1 "$?"
assert_eq "add: does not write when refused" '{}' "$(jq -c . "$ALLOW_SETTINGS")"

output=$(allow_add domain example.org --reason "x" --dry-run)
assert_contains "add: --dry-run shows the diff" "$output" "+"
assert_eq "add: --dry-run does not write" '{}' "$(jq -c . "$ALLOW_SETTINGS")"

# add: each kind.
allow_add domain '*.example.org' --reason "x" --yes >/dev/null
assert_eq "add: writes confirm with --yes" '["*.example.org"]' "$(jq -c .sandbox.network.allowedDomains "$ALLOW_SETTINGS")"
allow_add machlookup com.apple.trustd.agent --reason "x" --yes >/dev/null
assert_eq "add: Mach service" '["com.apple.trustd.agent"]' "$(jq -c .sandbox.network.allowMachLookup "$ALLOW_SETTINGS")"
allow_add exclude 'terraform *' --reason "x" --deny 'terraform apply *' --allow 'Bash(terraform plan *)' --yes >/dev/null
assert_eq "add: adds exclude" '["terraform *"]' "$(jq -c .sandbox.excludedCommands "$ALLOW_SETTINGS")"
assert_eq "add: wraps --deny in Bash()" '["Bash(terraform apply *)"]' "$(jq -c .permissions.deny "$ALLOW_SETTINGS")"
assert_eq "add: uses the rule form as it is" '["Bash(terraform plan *)"]' "$(jq -c .permissions.allow "$ALLOW_SETTINGS")"

# add: error cases.
allow_reset
output=$(ALLOW_LOG=/nonexistent/dir/log allow_add domain example.org --reason "x")
assert_eq "add: writes the settings even when it cannot log" '["example.org"]' "$(jq -c .sandbox.network.allowedDomains "$ALLOW_SETTINGS")"
assert_eq "add: shows that it could not log" no "$(allow_field "$output" log_written)"

rm -f "$ALLOW_SETTINGS"
allow_add domain example.org --reason "x" >/dev/null 2>&1
assert_eq "add: stops when there is no settings file" 1 "$?"

allow_reset '[1,2]'
allow_add domain example.org --reason "x" >/dev/null 2>&1
assert_eq "add: stops when the settings are not an object" 1 "$?"
allow_reset '{"sandbox":{"network":{"allowedDomains":"text"}}}'
allow_add domain example.org --reason "x" >/dev/null 2>&1
assert_eq "add: stops when the target is not an array" 1 "$?"
assert_eq "add: does not change when it stops" '"text"' "$(jq -c .sandbox.network.allowedDomains "$ALLOW_SETTINGS")"

allow_reset
chmod 600 "$ALLOW_SETTINGS"
allow_add domain example.org --reason "x" >/dev/null
assert_eq "add: keeps the file permissions" "$(ls -l "$ALLOW_SETTINGS" | cut -c1-10)" "-rw-------"

allow_reset
chmod 555 "$ALLOW_HOME/.claude"
allow_add domain example.org --reason "x" >/dev/null 2>&1
assert_eq "add: stops when it cannot write" 1 "$?"
chmod 755 "$ALLOW_HOME/.claude"
assert_eq "add: does not change when it cannot write" '{}' "$(jq -c . "$ALLOW_SETTINGS")"

# The list of protected paths is made without sort and tr. It used to be made with the pipe tr | sort -u, which could
# not catch a failure on the way. Check, with the reasons, that the results do not change even when both fail on every
# call (this catches a regression back to using them). tests/test_faults.sh checks the refuse when the list cannot be
# made, and when it was made but is empty.
mkdir -p "$ALLOW_WORK/fake-bin"
fault_tool "$ALLOW_WORK/fake-bin" sort
fault_tool "$ALLOW_WORK/fake-bin" tr
output=$(PATH="$ALLOW_WORK/fake-bin:$PATH"; export PATH; fault_once 1 "$FAULT_NEVER" allow_check dir '~/.claude/skills/a')
assert_eq "check: refuse for a protected path even when sort and tr fail (catches a regression back to using them)" refuse "$(allow_field "$output" result)"
assert_contains "check: shows touching a protected path as the reason even when sort and tr fail (catches a regression back to using them)" "$(allow_field "$output" reason)" "or Claude Code settings"
output=$(PATH="$ALLOW_WORK/fake-bin:$PATH"; export PATH; fault_once 1 "$FAULT_NEVER" allow_check dir /opt/zz)
assert_eq "check: confirm for another path even when sort and tr fail (catches a regression back to using them)" confirm "$(allow_field "$output" result)"
assert_contains "check: shows the reason for another path even when sort and tr fail (catches a regression back to using them)" "$(allow_field "$output" reason)" "Sandboxed commands can also write"
assert_eq "check: does not call sort or tr at all when it makes the list of protected paths" 0 \
    "$(PATH="$ALLOW_WORK/fake-bin:$PATH"; export PATH; fault_calls allow_check dir /opt/zz)"

# What add writes is the value that it checked. It used to rebuild the value to write with tr, and wrote an empty value
# when tr failed from the second call on. Make tr fail from the second call on (this catches a regression back to
# using it).
allow_reset
output=$(PATH="$ALLOW_WORK/fake-bin:$PATH"; export PATH; fault_once 2 "$FAULT_NEVER" allow_add domain ' Example.COM ' --reason "x")
assert_eq "add: writes the checked value (the host in lowercase) even when tr fails" '["example.com"]' "$(jq -c .sandbox.network.allowedDomains "$ALLOW_SETTINGS")"

# When an outside tool fails during add, the settings stay as they were (unchanged) or get the checked value added
# correctly (expected). For each tool, try making only call n fail, and making call n and every later call fail.
allow_reset
allow_add exclude 'terraform *' --reason x --deny 'terraform apply *' --yes >/dev/null
ALLOW_EXPECTED=$(jq -cS . "$ALLOW_SETTINGS")
# The checks below run at the same time, so the 2 functions that change the settings use a separate home for each
# run.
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
# Without a failure, add writes the checked value (expected). Without this check, the tests pass even if add breaks
# and writes nothing.
FAULT_BIN="$ALLOW_WORK/fake-none"
mkdir -p "$FAULT_BIN"
assert_eq "add: writes the checked value when nothing fails [--deny of exclude]" expected "$(fault_none allow_add_outcome)"
# cmp and diff return 2 or more when they cannot compare. Check that add tells this apart from a difference (1) and
# stops.
for tool in cmp diff; do
    FAULT_BIN="$ALLOW_WORK/fake-$tool-2"
    mkdir -p "$FAULT_BIN"
    fault_tool "$FAULT_BIN" "$tool"
    assert_eq "add: does not write when $tool returns 2" unchanged \
        "$(FAULT_STATUS=2; export FAULT_STATUS; fault_once 1 "$FAULT_NEVER" allow_add_outcome)"
done
for tool in jq date cmp diff sed cat cp mv mktemp; do
    FAULT_BIN="$ALLOW_WORK/fake-$tool"
    mkdir -p "$FAULT_BIN"
    fault_tool "$FAULT_BIN" "$tool"
    fault_sweep "add: even when $tool fails, the settings stay as they were or get the checked value added correctly" "unchanged|expected" allow_add_outcome
done
unset FAULT_BIN

# When a function of lib.sh fails during add, the settings likewise stay as they were or get the checked value added
# correctly. For each kind, the settings written without a failure are expected. The first argument is the name of
# the check. The functions named from the second argument on are tried with the add arguments after --.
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
    assert_not_contains "add: writes a value when nothing fails [$allow_sweep_label]" "$ALLOW_CASE_EXPECTED" '{}'
    assert_eq "add: writes the checked value when nothing fails [$allow_sweep_label]" expected \
        "$(fault_none allow_add_case "$ALLOW_SCRIPT" "$@")"
    for allow_sweep_func in $allow_sweep_funcs; do
        allow_sweep_dir="$ALLOW_WORK/add-$allow_sweep_func"
        [ -d "$allow_sweep_dir" ] || fault_scripts "$allow_sweep_dir" "$allow_sweep_func" \
            || fail "add: cannot wrap $allow_sweep_func"
        for FAULT_MODE in $(fault_modes_for "$allow_sweep_func"); do
            fault_sweep "add: when $allow_sweep_func fails (${FAULT_MODE}), the settings stay as they were or get the checked value added correctly [$allow_sweep_label]" \
                "unchanged|expected" allow_add_case "$allow_sweep_dir/allow.sh" "$@"
        done
    done
    FAULT_MODE=fail
}
allow_add_sweeps domain sa_trim sa_lower sa_backup sa_write_atomic -- domain ' Example.COM ' --reason x
allow_add_sweeps "--deny and --allow of exclude" sa_trim sa_lower -- exclude 'Terraform *' --reason x --yes \
    --deny 'terraform apply *' --allow 'Bash(Terraform plan *)'
allow_add_sweeps write sa_resolve sa_lower -- write /opt/zz --reason x

assert_eq "add: does not call tr at all" 0 \
    "$(PATH="$ALLOW_WORK/fake-bin:$PATH"; export PATH; fault_calls allow_add domain ' Example.COM ' --reason "x")"

# When the jq that adds the --deny rule to the settings (the first jq, which reads the arguments) fails, add shows
# the reason and stops.
FAULT_BIN="$ALLOW_WORK/fake-jq"
allow_reset
output=$( (PATH="$FAULT_BIN:$PATH"; export PATH; fault_once 1 1 allow_add exclude 'terraform *' --reason "x" --deny 'terraform apply *') 2>&1)
assert_contains "add: shows the reason when the jq that adds the --deny rule fails" "$output" "cannot add the --deny rule"
assert_eq "add: does not write when the jq that adds the --deny rule fails" '{}' "$(jq -c . "$ALLOW_SETTINGS")"

# When the date that makes the date of the log line fails (the second date. The first is for the backup name), add
# does not log, and shows that it could not log.
FAULT_BIN="$ALLOW_WORK/fake-date"
allow_reset
output=$(PATH="$FAULT_BIN:$PATH"; export PATH; fault_once 2 2 allow_add domain example.org --reason "x")
assert_eq "add: shows that it could not log when it cannot make the date of the log" no "$(allow_field "$output" log_written)"
assert_eq "add: writes the settings even when it cannot make the date of the log" '["example.org"]' "$(jq -c .sandbox.network.allowedDomains "$ALLOW_SETTINGS")"
assert_empty "add: writes no log line when it cannot make the date of the log" "$(cat "$ALLOW_WORK/change.log" 2>/dev/null)"

# When the jq that checks the write fails, and the mv that restores the original also fails, add shows that it could
# not restore the original, and where the backup is.
mkdir -p "$ALLOW_WORK/fake-restore"
printf '%s\n' '#!/bin/sh' '[ "$1" = empty ] && exit 1' "exec '$(command -v jq)' \"\$@\"" > "$ALLOW_WORK/fake-restore/jq"
chmod +x "$ALLOW_WORK/fake-restore/jq"
fault_tool "$ALLOW_WORK/fake-restore" mv
allow_reset
output=$( (PATH="$ALLOW_WORK/fake-restore:$PATH"; export PATH; fault_once 2 "$FAULT_NEVER" allow_add domain example.org --reason "x") 2>&1)
assert_contains "add: shows it when it can neither check the write nor restore the original" "$output" "could not be restored"
assert_contains "add: shows where the backup is when it cannot restore the original" "$output" ".bak-"
unset FAULT_BIN

# present is unknown when that place in the settings is not an array, or when a type on the way differs, because it
# cannot be checked. It used to be no, and add commands were shown for settings on which add fails.
while IFS='|' read -r label settings; do
    [ -n "$label" ] || continue
    allow_reset "$settings"
    assert_eq "check: unknown when present cannot be checked [$label]" unknown \
        "$(allow_field "$(allow_check domain example.com)" present)"
done <<'LIST'
not an array|{"sandbox":{"network":{"allowedDomains":"example.com"}}}
array on the way|{"sandbox":{"network":[]}}
LIST
allow_reset '{"sandbox":{"network":{"allowedDomains":["example.com"]}}}'
assert_eq "check: present is yes when the value is in the array" yes "$(allow_field "$(allow_check domain example.com)" present)"
allow_reset
assert_eq "check: present is no when the item is missing" no "$(allow_field "$(allow_check domain example.com)" present)"

# When the home path (HOME) has a control character, the list of protected paths cannot be split by newlines, so
# check stops.
allow_reset
output=$(HOME="$(printf '/tmp/a\nb')" "$TEST_SHELL" "$ALLOW_SCRIPT" check read /opt/zz --settings "$ALLOW_SETTINGS" 2>&1)
assert_empty "check: no result when HOME has a control character" "$(allow_field "$output" result)"
assert_contains "check: shows the reason when HOME has a control character" "$output" "control character"

# When a --deny or --allow rule has a character outside printable ASCII, it cannot be checked whether Claude Code
# matches the rule to the real command, so add does not write. It used to write exclude together with a --deny
# that did not work because it used the Cyrillic і.
allow_reset
for option in --deny --allow; do
    if [ "$option" = --deny ]; then
        output=$(allow_add exclude 'terraform *' --reason "x" --yes --deny 'Bash(terraform apply *)' --deny 'Bash(gіt push *)')
    else
        output=$(allow_add exclude 'terraform *' --reason "x" --yes --deny 'Bash(terraform apply *)' --allow 'Bash(terraform stаtus)')
    fi
    assert_eq "add: does not write when an $option rule has a character outside ASCII" no "$(allow_field "$output" written)"
    assert_contains "add: shows the reason when an $option rule has a character outside ASCII" "$(allow_field "$output" reason)" "outside printable ASCII"
done
assert_eq "add: does not change the settings when a rule has a character outside ASCII" '{}' "$(jq -c . "$ALLOW_SETTINGS")"

# The MCP kinds. The values use the name example.
allow_reset '{"permissions": {"deny": ["mcp__example__delete_item"]}}'
while IFS='|' read -r kind value expected; do
    [ -n "$kind" ] || continue
    result=$(allow_field "$(allow_check "$kind" "$value")" result)
    assert_eq "check $kind [$value]" "$expected" "$result"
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

# The separator | and control characters cannot be written in the table above, so they are checked one by one. A
# value with a control character (tab, newline) stops as a usage error without a result (exit code 2), like the
# other kinds, and is not written.
assert_eq "check mcpserver [URL with |]" refuse \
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
    assert_eq "check $kind [value with a control character] stops as a usage error" 2 "$status"
    assert_empty "check $kind [value with a control character] gives no result" "$(allow_field "$output" result)"
done

output=$(allow_check mcpallow mcp__example__get_item)
assert_contains "mcpallow: shows to check its description in /mcp" "$(allow_field "$output" reason)" "check its description in /mcp"
assert_contains "mcpallow: puts --yes in the add command" "$(allow_field "$output" command)" "add mcpallow mcp__example__get_item --reason"
assert_contains "mcpallow: shows that a rule for a whole server also lets through tools added later" \
    "$(allow_field "$(allow_check mcpallow 'mcp__example__*')" reason)" "write tools the server adds later"
assert_contains "mcpallow: shows the reason for a name in deny" \
    "$(allow_field "$(allow_check mcpallow mcp__example__delete_item)" reason)" "already in permissions.deny"
assert_eq "mcpdeny: present is yes for a name in deny" yes \
    "$(allow_field "$(allow_check mcpdeny mcp__example__delete_item)" present)"
assert_contains "mcpdeny: shows the reason to refuse a deny for a whole server" \
    "$(allow_field "$(allow_check mcpdeny 'mcp__example__*')" reason)" "would also block the read tools"
assert_contains "mcpserver: shows that other servers can no longer connect when there is no allowedMcpServers" \
    "$(allow_field "$(allow_check mcpserver https://mcp.example.com/mcp)" reason)" "every other MCP server stops connecting"
assert_contains "mcpserver: shows the range that matches for a URL with *" \
    "$(allow_field "$(allow_check mcpserver 'https://*.example.com/*')" reason)" "every URL that matches"
allow_reset '{"allowedMcpServers": []}'
assert_contains "mcpserver: shows that other servers can no longer connect also when allowedMcpServers is empty" \
    "$(allow_field "$(allow_check mcpserver https://mcp.example.com/mcp)" reason)" "every other MCP server stops connecting"
allow_reset '{"allowedMcpServers": [{"serverUrl": "https://other.example.com/mcp"}]}'
output=$(allow_check mcpserver https://mcp.example.com/mcp)
assert_not_contains "mcpserver: does not show that other servers stop when allowedMcpServers exists" "$(allow_field "$output" reason)" "stops connecting"
assert_eq "mcpserver: present is no when the same serverUrl is missing" no "$(allow_field "$output" present)"
assert_eq "mcpserver: present is yes when the same serverUrl exists" yes \
    "$(allow_field "$(allow_check mcpserver https://other.example.com/mcp)" present)"
allow_reset '{"allowedMcpServers": "broken"}'
assert_eq "mcpserver: refuse when allowedMcpServers is not an array" refuse \
    "$(allow_field "$(allow_check mcpserver https://mcp.example.com/mcp)" result)"
allow_reset '{"permissions": {"deny": "broken"}}'
assert_eq "mcpallow: refuse when permissions.deny is not an array" refuse \
    "$(allow_field "$(allow_check mcpallow mcp__example__get_item)" result)"
allow_reset '{broken'
assert_eq "mcpallow: refuse when the settings file is not JSON" refuse \
    "$(allow_field "$(allow_check mcpallow mcp__example__get_item)" result)"
assert_eq "mcpserver: refuse when the settings file is not JSON" refuse \
    "$(allow_field "$(allow_check mcpserver https://mcp.example.com/mcp)" result)"
rm -f "$ALLOW_SETTINGS"
assert_eq "mcpallow: checks even without a settings file" confirm \
    "$(allow_field "$(allow_check mcpallow mcp__example__get_item)" result)"
assert_contains "mcpserver: shows allowedMcpServers as missing when there is no settings file" \
    "$(allow_field "$(allow_check mcpserver https://mcp.example.com/mcp)" reason)" "is missing or empty"

# add: the MCP kinds.
allow_reset
allow_add mcpallow mcp__example__get_item --reason "x" >/dev/null
assert_eq "add: mcpallow does not write without --yes" '{}' "$(jq -c . "$ALLOW_SETTINGS")"
output=$(allow_add mcpserver https://mcp.example.com/mcp --reason "x")
assert_eq "add: mcpserver does not write without --yes" no "$(allow_field "$output" written)"
assert_contains "add: mcpserver without --yes shows the reason of the check" "$(allow_field "$output" reason)" "every other MCP server stops connecting"
assert_eq "add: mcpserver without --yes does not change the settings" '{}' "$(jq -c . "$ALLOW_SETTINGS")"
for kind_value in "mcpallow mcp__example__get${tab}item" "mcpserver https://mcp.example.com/a${tab}b"; do
    allow_add "${kind_value%% *}" "${kind_value#* }" --reason "x" --yes >/dev/null 2>&1
    assert_eq "add: ${kind_value%% *} does not write a value with a tab" '{}' "$(jq -c . "$ALLOW_SETTINGS")"
done
allow_add mcpallow mcp__example__get_item --reason "x" --yes >/dev/null
assert_eq "add: adds mcpallow to permissions.allow" '["mcp__example__get_item"]' "$(jq -c .permissions.allow "$ALLOW_SETTINGS")"
allow_add mcpdeny mcp__example__create_item --reason "x" >/dev/null
assert_eq "add: adds mcpdeny to permissions.deny" '["mcp__example__create_item"]' "$(jq -c .permissions.deny "$ALLOW_SETTINGS")"
output=$(allow_add mcpallow mcp__example__create_item --reason "x" --yes)
assert_eq "add: mcpallow does not add a name in deny" no "$(allow_field "$output" written)"
allow_add mcpserver https://mcp.example.com/mcp --reason "x" --yes >/dev/null
assert_eq "add: adds mcpserver in the form {serverUrl}" '[{"serverUrl":"https://mcp.example.com/mcp"}]' \
    "$(jq -c .allowedMcpServers "$ALLOW_SETTINGS")"
output=$(allow_add mcpserver https://mcp.example.com/mcp --reason "x" --yes)
assert_eq "add: does not add the same serverUrl" yes "$(allow_field "$output" already_present)"
assert_eq "add: does not repeat the same serverUrl" 1 "$(jq '.allowedMcpServers | length' "$ALLOW_SETTINGS")"
allow_add mcpallow 'mcp__example__*' --reason "x" --deny 'mcp__example__create_item' --yes >/dev/null 2>&1
assert_eq "add: --deny is accepted only with exclude" '["mcp__example__get_item"]' "$(jq -c .permissions.allow "$ALLOW_SETTINGS")"
assert_contains "add: logs the MCP addition" "$(cat "$ALLOW_WORK/change.log")" "allowedMcpServers	https://mcp.example.com/mcp"
output=$(allow_add mcpdeny 'mcp__example__*' --reason "x")
assert_eq "add: does not write an mcpdeny for a whole server" no "$(allow_field "$output" written)"

# A here-document silently becomes empty when it cannot create a temporary file, and the check then leans to
# allow. So the check scripts do not use it.
assert_empty "script: does not use a here-document" \
    "$(grep -n '<<' skills/sandbox-allow/scripts/allow.sh skills/sandbox-allow/scripts/lib.sh skills/sandbox-allow/scripts/deny-prompt-hook.sh)"

# bash 3.2 reads a non-ASCII byte right after a variable name as part of the name ($name followed by a full-width
# parenthesis becomes another variable). Outside comments, do not put a non-ASCII character right after a variable.
assert_empty "script: no character outside ASCII right after a variable" \
    "$(LC_ALL=C grep -nE '\$[A-Za-z_][A-Za-z0-9_]*[^ -~]' skills/sandbox-allow/scripts/*.sh install.sh tests/*.sh | LC_ALL=C grep -vE '^[^:]*:[0-9]+:[[:space:]]*#')"

rm -rf "$ALLOW_WORK"
