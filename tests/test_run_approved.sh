# Test skills/sandbox-allow/scripts/run-approved.sh with harmless commands in a temporary directory. tests/run.sh loads
# this file.

APPROVED_WORK=$(mktemp -d "${TMPDIR:-/tmp}/run-approved-test.XXXXXX")
APPROVED_WORK=$(CDPATH='' cd -P -- "$APPROVED_WORK" && pwd -P)
APPROVED_SCRIPT="$PWD/skills/sandbox-allow/scripts/run-approved.sh"
APPROVED_MARK="$APPROVED_WORK/ran"
mkdir -p "$APPROVED_WORK/work/dir" "$APPROVED_WORK/bin"

# Run the script in the work directory with the arguments as they are. Remove the mark that the test commands leave
# first. Write the standard output and the standard error to files, and return the exit code.
approved_run() {
    rm -f "$APPROVED_MARK"
    (
        cd "$APPROVED_WORK/work" || exit 99
        PATH="$APPROVED_WORK/bin:$PATH" APPROVED_MARK=$APPROVED_MARK "$TEST_SHELL" "$APPROVED_SCRIPT" "$@"
    ) > "$APPROVED_WORK/stdout" 2> "$APPROVED_WORK/stderr"
}
approved_call() {
    approved_run --what 'Test command' --impact 'Nothing' "$@"
}
approved_sha() {
    { shasum -a 256 < "$1" 2>/dev/null || sha256sum < "$1"; } | cut -d ' ' -f 1
}
# Check that the last call ran nothing: argument 2 is the exit code, and argument 3 is the expected one. Argument 4 is
# a part of the standard error.
approved_assert_not_run() {
    assert_eq "$1: exit code $3" "$3" "$2"
    if [ -e "$APPROVED_MARK" ]; then fail "$1: runs nothing"; else pass; fi
    assert_empty "$1: nothing on the standard output" "$(cat "$APPROVED_WORK/stdout")"
    assert_contains "$1: says why" "$(cat "$APPROVED_WORK/stderr")" "$4"
}

# A command that leaves the mark. mark is found in PATH, and mark.sh is a file to compare.
cat > "$APPROVED_WORK/bin/mark" <<'EOS'
#!/bin/sh
: > "$APPROVED_MARK"
EOS
cat > "$APPROVED_WORK/work/mark.sh" <<'EOS'
#!/bin/sh
: > "$APPROVED_MARK"
printf 'out:%s\n' "$#" "$@"
echo err >&2
exit 7
EOS
chmod +x "$APPROVED_WORK/bin/mark" "$APPROVED_WORK/work/mark.sh"
# The same behavior with different content, so that a comparison with the wrong one of the two files fails.
{ cat "$APPROVED_WORK/work/mark.sh"; echo '# another file'; } > "$APPROVED_WORK/work/with space.sh"
chmod +x "$APPROVED_WORK/work/with space.sh"
APPROVED_SHA=$(approved_sha "$APPROVED_WORK/work/mark.sh")
APPROVED_UPPER_SHA=$(printf '%s' "$APPROVED_SHA" | tr 'a-f' 'A-F')
APPROVED_OTHER_SHA=0000000000000000000000000000000000000000000000000000000000000000

# --- Wrong usage ---
approved_usage() {
    label=$1
    shift
    approved_run "$@"
    approved_assert_not_run "usage [$label]" "$?" 2 "Usage: "
}
approved_usage "no arguments"
approved_usage "no --what" --impact i -- mark
approved_usage "no --impact" --what w -- mark
approved_usage "empty --what" --what '' --impact i -- mark
approved_usage "blank --what" --what "$(printf ' \t ')" --impact i -- mark
approved_usage "empty --impact" --what w --impact '' -- mark
approved_usage "blank --impact" --what w --impact '  ' -- mark
approved_usage "--what twice" --what w --what w --impact i -- mark
approved_usage "--impact twice" --what w --impact i --impact i -- mark
approved_usage "--sha256 twice" --what w --impact i --sha256 a --sha256 a -- mark
approved_usage "unknown option" --what w --impact i --yes -- mark
approved_usage "unknown word" --what w --impact i mark
approved_usage "option with =" --what=w --impact i -- mark
approved_usage "no --" --what w --impact i
approved_usage "no value for the last option" --what w --impact
approved_usage "no value for --sha256" --what w --impact i --sha256
approved_usage "no command" --what w --impact i --
approved_usage "empty command" --what w --impact i -- ''
approved_usage "command that starts with -" --what w --impact i -- -a x mark

# --- Runs the command ---
approved_call -- mark
assert_eq "command in PATH: exit code 0" 0 "$?"
if [ -e "$APPROVED_MARK" ]; then pass; else fail "command in PATH: runs"; fi
assert_empty "command in PATH: adds nothing to the output" "$(cat "$APPROVED_WORK/stdout" "$APPROVED_WORK/stderr")"

approved_call --sha256 "$APPROVED_SHA" -- ./mark.sh 'a  b' '' '$HOME' '*' ';' --what
assert_eq "file: returns the exit code of the command" 7 "$?"
assert_eq "file: passes the arguments as they are" "$(printf 'out:%s\n' 6 'a  b' '' '$HOME' '*' ';' --what)" "$(cat "$APPROVED_WORK/stdout")"
assert_eq "file: returns the standard error of the command" err "$(cat "$APPROVED_WORK/stderr")"

approved_run --sha256 "$APPROVED_SHA" --impact i --what w -- sh mark.sh
assert_eq "options in another order: runs" 7 "$?"
approved_call -- pwd
assert_eq "runs in the current directory" "$APPROVED_WORK/work" "$(cat "$APPROVED_WORK/stdout")"
approved_call -- sh -c 'echo "$0" | tr a b; exit 3' a
assert_eq "sh -c without a file: runs without --sha256" 3 "$?"
assert_eq "sh -c without a file: the shell reads the line only once" b "$(cat "$APPROVED_WORK/stdout")"
printf 'from stdin\n' > "$APPROVED_WORK/input"
approved_call -- cat < "$APPROVED_WORK/input"
assert_eq "passes the standard input" "from stdin" "$(cat "$APPROVED_WORK/stdout")"
approved_call -- no-such-command-for-test
assert_eq "command not found: exit code 127" 127 "$?"
approved_call -- ./no-such-file
status=$?
# The shell decides between 126 and 127 here.
case $status in 126 | 127) pass ;; *) fail "path not found: no file to compare, runs nothing" "exit code: $status" ;; esac
# The variables of the script do not reach the command.
approved_call -- env
assert_not_contains "does not pass its own values to the command" "$(cat "$APPROVED_WORK/stdout")" "Test command"
# Assignments anywhere in a line, and the variables of for.
approved_variables() {
    grep -v '^ *#' | grep -oE '(^|[ ;&|(])[A-Za-z_][A-Za-z0-9_]*=|^ *for [A-Za-z_][A-Za-z0-9_]*' \
        | sed -e 's/=$//' -e 's/^.*[ ;&|(]//' | sort -u
}
assert_eq "finds variables at the start and in the middle of a line, and those of for" "first last loop middle" \
    "$(printf '%s\n' 'first=1' '[ -f x ] && middle=1' 'for loop do' 'case x in x) last=1 ;; esac' '# comment=1' \
        | approved_variables | tr '\n' ' ' | sed 's/ $//')"
names=$(approved_variables < "$APPROVED_SCRIPT")
assert_contains "finds the variables of the script" "$names" "_what"
assert_empty "every variable of the script starts with _" "$(printf '%s\n' "$names" | grep -v '^_')"
# A name that the script uses inside is not run in place of a command.
for name in usage_error refuse is_interpreter file_to_compare file_sha256; do
    approved_call -- "$name"
    assert_eq "a function name is not a command [$name]" 127 "$?"
done

# --- The file to compare ---
# Run each form without --sha256, with another value, and with the right value.
approved_compare() {
    label=$1
    file=$2
    shift 2
    approved_call -- "$@"
    approved_assert_not_run "compare [$label] without --sha256" "$?" 1 "--sha256"
    approved_call --sha256 "$APPROVED_OTHER_SHA" -- "$@"
    approved_assert_not_run "compare [$label] with another value" "$?" 1 "does not match"
    approved_call --sha256 '' -- "$@"
    approved_assert_not_run "compare [$label] with an empty value" "$?" 1 "does not match"
    approved_call --sha256 "$(approved_sha "$APPROVED_WORK/work/$file")" -- "$@"
    assert_eq "compare [$label] with the right value: runs" 7 "$?"
    if [ -e "$APPROVED_MARK" ]; then pass; else fail "compare [$label] with the right value: leaves the mark"; fi
}
approved_compare "relative path" mark.sh ./mark.sh
approved_compare "absolute path" mark.sh "$APPROVED_WORK/work/mark.sh"
approved_compare "path with a space" "with space.sh" "./with space.sh"
approved_compare "sh" mark.sh sh mark.sh
approved_compare "path of an interpreter" mark.sh /bin/sh mark.sh
approved_compare "option before the file" mark.sh sh -u mark.sh
approved_compare "the first file of two" mark.sh sh mark.sh "with space.sh"
approved_compare "directory before the file" mark.sh sh -c '. ./mark.sh' dir mark.sh
ln -s mark.sh "$APPROVED_WORK/work/link.sh"
approved_compare "symlink" mark.sh ./link.sh

# Every name of an interpreter. The fake ones run the file with sh.
APPROVED_INTERPRETERS='sh bash zsh dash ksh fish python python3 python3.12 node bun deno ruby perl osascript'
for doc in docs/architecture.md docs/ja/architecture.md; do
    listed=$(grep -F '`osascript`' "$doc" | grep -oE '`[^`]+`' | tr -d '`' | tr '\n' ' ')
    assert_eq "$doc: lists the names of interpreters" "$APPROVED_INTERPRETERS" "${listed% }"
done
for name in $APPROVED_INTERPRETERS; do
    printf '#!/bin/sh\nexec /bin/sh "$@"\n' > "$APPROVED_WORK/bin/$name"
    chmod +x "$APPROVED_WORK/bin/$name"
    approved_call -- "$name" mark.sh
    approved_assert_not_run "interpreter $name without --sha256" "$?" 1 "--sha256"
    approved_call --sha256 "$APPROVED_SHA" -- "$name" mark.sh
    assert_eq "interpreter $name with the right value: runs" 7 "$?"
    approved_call --sha256 "$APPROVED_SHA" -- "$APPROVED_WORK/bin/$name" mark.sh
    assert_eq "interpreter $name by its path: compares the argument, not the interpreter" 7 "$?"
    rm -f "$APPROVED_WORK/bin/$name"
done
# Other names are not interpreters. A file in their arguments is not compared (a limit in docs/architecture.md).
for name in perl5.34 python3.12-config python3. shfmt env SH Python3; do
    printf '#!/bin/sh\nshift $(($# - 1))\nexec /bin/sh "$1"\n' > "$APPROVED_WORK/bin/$name"
    chmod +x "$APPROVED_WORK/bin/$name"
    approved_call -- "$name" mark.sh
    assert_eq "not an interpreter [$name]: runs without --sha256" 7 "$?"
    approved_call --sha256 "$APPROVED_SHA" -- "$name" mark.sh
    approved_assert_not_run "not an interpreter [$name] with --sha256" "$?" 1 "no file to compare"
    rm -f "$APPROVED_WORK/bin/$name"
done

# --sha256 without a file to compare.
for command in mark ./no-such-file ./dir; do
    approved_call --sha256 "$APPROVED_SHA" -- "$command"
    approved_assert_not_run "--sha256 without a file to compare [$command]" "$?" 1 "no file to compare"
done
approved_call --sha256 "$APPROVED_SHA" -- sh -c mark
approved_assert_not_run "--sha256 without a file to compare [sh -c]" "$?" 1 "no file to compare"
approved_call --sha256 '' -- mark
approved_assert_not_run "empty --sha256 without a file to compare" "$?" 1 "no file to compare"

# The value is compared as it is, so upper case does not match.
approved_call --sha256 "$APPROVED_UPPER_SHA" -- ./mark.sh
approved_assert_not_run "value in upper case" "$?" 1 "does not match"

# The file changed after the value was taken.
APPROVED_BEFORE=$(approved_sha "$APPROVED_WORK/work/with space.sh")
printf '# changed\n' >> "$APPROVED_WORK/work/with space.sh"
approved_call --sha256 "$APPROVED_BEFORE" -- "./with space.sh"
approved_assert_not_run "changed file" "$?" 1 "does not match"

# The file cannot be read. root can read regardless of permissions, so this is not checked as root.
if [ "$(id -u)" != 0 ]; then
    chmod 300 "$APPROVED_WORK/work/with space.sh"
    approved_call --sha256 "$APPROVED_SHA" -- "./with space.sh"
    approved_assert_not_run "unreadable file" "$?" 1 "could not be calculated"
    chmod 700 "$APPROVED_WORK/work/with space.sh"
else
    echo "skipped as root: unreadable file"
fi

# The SHA-256 cannot be calculated. The fake tools come first in PATH and hide the real ones.
approved_fake_tools() {
    for tool in shasum sha256sum; do
        printf '#!/bin/sh\n%s\n' "$1" > "$APPROVED_WORK/bin/$tool"
        chmod +x "$APPROVED_WORK/bin/$tool"
    done
}
while IFS='|' read -r label body; do
    [ -n "$label" ] || continue
    approved_fake_tools "$body"
    approved_call --sha256 "$APPROVED_SHA" -- ./mark.sh
    approved_assert_not_run "SHA-256 tool: $label" "$?" 1 "could not be calculated"
    approved_call --sha256 '' -- ./mark.sh
    approved_assert_not_run "SHA-256 tool: $label, empty value" "$?" 1 "could not be calculated"
done <<LIST
fails|exit 1
prints nothing|exit 0
prints the right value and fails|echo '$APPROVED_SHA  -'; exit 1
prints something else|echo 'error: x'
prints a short value|echo 'abc123  -'
prints a value with 63 characters|echo '${APPROVED_SHA%?}  -'
prints a value with 65 characters|echo '${APPROVED_SHA}0  -'
prints upper case|echo '$APPROVED_UPPER_SHA  -'
LIST
# With only one of the two tools, that one is used.
approved_fake_tools "exit 1"
printf '#!/bin/sh\necho "%s  -"\n' "$APPROVED_SHA" > "$APPROVED_WORK/bin/sha256sum"
approved_call --sha256 "$APPROVED_SHA" -- ./mark.sh
assert_eq "SHA-256 tool: uses sha256sum when shasum fails" 7 "$?"
rm -f "$APPROVED_WORK/bin/shasum" "$APPROVED_WORK/bin/sha256sum"

rm -rf "$APPROVED_WORK"
