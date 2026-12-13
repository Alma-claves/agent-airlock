# Check that the code of skills/sandbox-allow/scripts/lib.sh written in two ways, in the shell and in jq, returns
# the same result. Loaded by tests/run.sh. deny-prompt-hook.sh uses the jq side for the comparison before it resolves
# symlinks, and the shell side for the comparison after it resolves them, so a difference makes the 2 comparisons
# disagree.

# Pass the table on standard input (one input per line, two values separated by |) through both the shell and jq
# versions of the function named by the first argument. For each line, print the input, the shell result, and the jq
# result, separated by tabs. Load lib.sh only inside this subshell.
lib_compare() (
    . skills/sandbox-allow/scripts/lib.sh
    while IFS='|' read -r first second; do
        case "$1" in
            normalize)
                shell_result=$(sa_normalize "$first")
                jq_result=$(jq -nr --arg path "$first" "$SA_JQ_PATH_DEFS"' $path | normalize')
                ;;
            within)
                if sa_is_within "$first" "$second"; then shell_result=true; else shell_result=false; fi
                jq_result=$(jq -nr --arg path "$first" --arg dir "$second" "$SA_JQ_PATH_DEFS"' $dir | contains_path($path)')
                ;;
        esac
        printf '%s|%s\t%s\t%s\n' "$first" "$second" "$shell_result" "$jq_result"
    done
)

LIB_TAB=$(printf '\t')
while IFS=$LIB_TAB read -r input shell_result jq_result; do
    [ -n "$input" ] || continue
    assert_eq "lib.sh: sa_normalize matches normalize in jq [$input]" "$shell_result" "$jq_result"
done <<EOF
$(lib_compare normalize <<'LIST'
|
/|
//|
///a//b///|
/a/./b|
/a/../b|
/../a|
/a/b/..|
/a/b/../..|
/a/b/../../..|
a/b|
./a|
../a|
/a/b/|
/a*b/[c]/{d}|
/~/x|
/a b/c|
LIST
)
EOF

while IFS=$LIB_TAB read -r input shell_result jq_result; do
    [ -n "$input" ] || continue
    assert_eq "lib.sh: sa_is_within matches contains_path in jq [$input]" "$shell_result" "$jq_result"
done <<EOF
$(lib_compare within <<'LIST'
/a|/a
/a/b|/a
/a|/a/b
/ab|/a
/a/b|/a/
/a|/a/
/a/|/a
/a|/
/|/
/a|
/a*b/c|/a*b
/axb/c|/a*b
/a[b]/c|/a[b]
/ab/c|/a[b]
/a b/c|/a b
LIST
)
EOF

# sa_is_absent returns false for a relative path (following the parents never reaches /). Before, the parent was the
# path itself, and the function called itself without end.
assert_eq "lib.sh: sa_is_absent returns false for a relative path" 1 "$( (. skills/sandbox-allow/scripts/lib.sh; sa_is_absent nonexistent/x; printf '%s' "$?") )"
assert_eq "lib.sh: sa_is_absent returns false for a path without /" 1 "$( (. skills/sandbox-allow/scripts/lib.sh; sa_is_absent nonexistent; printf '%s' "$?") )"
assert_eq "lib.sh: sa_is_absent returns true for an absolute path that it can confirm is absent" 0 "$( (. skills/sandbox-allow/scripts/lib.sh; sa_is_absent /nonexistent-sa/x; printf '%s' "$?") )"

# sa_quote makes a form that can be pasted into a shell, without outside tools.
LIB_QUOTE="'"
assert_eq "lib.sh: sa_quote prints a value without symbols as it is" abc "$( (. skills/sandbox-allow/scripts/lib.sh; sa_quote abc) )"
assert_eq "lib.sh: sa_quote puts quotes around a value with a space" "${LIB_QUOTE}a b${LIB_QUOTE}" "$( (. skills/sandbox-allow/scripts/lib.sh; sa_quote 'a b') )"
assert_eq "lib.sh: sa_quote makes an empty value only quotes" "${LIB_QUOTE}${LIB_QUOTE}" "$( (. skills/sandbox-allow/scripts/lib.sh; sa_quote '') )"
assert_eq "lib.sh: sa_quote closes the quotes and opens them again" "${LIB_QUOTE}it${LIB_QUOTE}\\${LIB_QUOTE}${LIB_QUOTE}s${LIB_QUOTE}" \
    "$( (. skills/sandbox-allow/scripts/lib.sh; sa_quote "it${LIB_QUOTE}s") )"
assert_eq "lib.sh: the result of sa_quote read by the shell is the original value" "it${LIB_QUOTE}s a ${LIB_QUOTE}x${LIB_QUOTE}" \
    "$(eval "printf '%s' $( (. skills/sandbox-allow/scripts/lib.sh; sa_quote "it${LIB_QUOTE}s a ${LIB_QUOTE}x${LIB_QUOTE}") )")"

# The code that finds the location of the script runs before lib.sh is loaded, so it cannot be shared. It is written
# in the same form in 3 scripts. Only the exit code on a stop differs. allow.sh returns 2, the same as for a usage
# error, and the 2 hooks return 0 so that they do not get in the way of the normal work of Claude Code (section 4.5 of
# docs/architecture.md). Before the comparison, change the 0 of the hooks to 2.
lib_script_dir() {
    sed -n '/^# Find the location of the script without outside tools/,/^SCRIPT_DIR=\$(CDPATH/p' "$1"
}
LIB_SCRIPT_DIR=$(lib_script_dir skills/sandbox-allow/scripts/allow.sh)
assert_contains "lib.sh: the code that finds the location of the script is in allow.sh" "$LIB_SCRIPT_DIR" 'SCRIPT_DIR=${0%/*}'
for script in deny-prompt-hook.sh detect-hook.sh; do
    assert_eq "lib.sh: the code that finds the location of the script has the same form in allow.sh and $script" "$LIB_SCRIPT_DIR" \
        "$(lib_script_dir "skills/sandbox-allow/scripts/$script" | sed 's/ || exit 0$/ || exit 2/')"
done

# sa_is_unreproducible and unreproducible in jq treat the same values as values whose match cannot be confirmed.
LIB_TAB=$(printf '\t')
for value in '~/.ssh' '~/.ssh ' ' ~/.ssh' "$(printf '~/.ssh\t')" '/a/$HOME' '/a/${HOME}' '/a/%HOME%' '/a/`id`' '/a/\b' '/a b/c' 'plain'; do
    shell_result=$( (. skills/sandbox-allow/scripts/lib.sh; if sa_is_unreproducible "$value"; then echo true; else echo false; fi) )
    jq_result=$(jq -nr --arg value "$value" "$(. skills/sandbox-allow/scripts/lib.sh; printf '%s' "$SA_JQ_PATH_DEFS")"' $value | unreproducible')
    assert_eq "lib.sh: sa_is_unreproducible matches unreproducible in jq [$value]" "$shell_result" "$jq_result"
done

# sa_lower changes only the ASCII uppercase letters to lowercase. It does not change lowercase letters, digits,
# symbols, or bytes outside ASCII.
LIB_UPPER=ABCDEFGHIJKLMNOPQRSTUVWXYZ
LIB_LOWER=abcdefghijklmnopqrstuvwxyz
assert_eq "lib.sh: sa_lower changes all of A to Z to lowercase" "$LIB_LOWER" "$( (. skills/sandbox-allow/scripts/lib.sh; sa_lower "$LIB_UPPER") )"
assert_eq "lib.sh: sa_lower does not change lowercase letters, symbols, or digits" "$LIB_LOWER/0-9_.~ " "$( (. skills/sandbox-allow/scripts/lib.sh; sa_lower "$LIB_LOWER/0-9_.~ ") )"
assert_eq "lib.sh: sa_lower does not change bytes outside ASCII" "/users/é/ſsh/x" "$( (. skills/sandbox-allow/scripts/lib.sh; sa_lower "/Users/é/ſsh/X") )"
assert_eq "lib.sh: sa_lower returns empty for an empty value" "" "$( (. skills/sandbox-allow/scripts/lib.sh; sa_lower "") )"
assert_eq "lib.sh: sa_lower also changes a value with a newline to lowercase as it is" "$(printf 'a\nb')" "$( (. skills/sandbox-allow/scripts/lib.sh; sa_lower "$(printf 'A\nB')") )"

# sa_each calls the function for each part that is not empty. It returns false for an empty list and when the
# function returns false.
lib_each_status() (
    . skills/sandbox-allow/scripts/lib.sh
    lib_echo() { printf '[%s]' "$1"; }
    lib_false_at_b() { printf '[%s]' "$1"; [ "$1" != b ]; }
    case $1 in
        empty) sa_each : lib_echo "" ;;
        separators) sa_each : lib_echo ":::" ;;
        stop) sa_each : lib_false_at_b "a:b:c" ;;
        parts) sa_each : lib_echo "a::b:" ;;
        glob) sa_each "$SA_NL" lib_echo "*" ;;
    esac
    printf ' %s' "$?"
)
assert_eq "lib.sh: sa_each returns false for an empty list" " 1" "$(lib_each_status empty)"
assert_eq "lib.sh: sa_each returns false for a list of only separators" " 1" "$(lib_each_status separators)"
assert_eq "lib.sh: sa_each stops where the function returns false" "[a][b] 1" "$(lib_each_status stop)"
assert_eq "lib.sh: sa_each skips empty parts" "[a][b] 0" "$(lib_each_status parts)"
assert_eq "lib.sh: sa_each does not expand wildcards" "[*] 0" "$(lib_each_status glob)"
# The called function gets the IFS and noglob from before the call, and they do not change after the call.
lib_each_env() (
    . skills/sandbox-allow/scripts/lib.sh
    IFS=,
    case $1 in noglob) set -f ;; esac
    lib_show() {
        case $- in *f*) printf 'f' ;; *) printf '-' ;; esac
        printf '%s' "$IFS"
    }
    sa_each : lib_show "a"
    printf '|'
    lib_show
)
assert_eq "lib.sh: sa_each restores IFS and noglob for the called function and after the call [without noglob]" "-,|-," "$(lib_each_env plain)"
assert_eq "lib.sh: sa_each restores IFS and noglob for the called function and after the call [with noglob]" "f,|f," "$(lib_each_env noglob)"

# sa_is_printable_ascii is true only from space to ~ (0x20 to 0x7e). sa_has_control is true for control characters.
lib_byte_result() (
    . skills/sandbox-allow/scripts/lib.sh
    value=$(printf "a$1b")
    if "$2" "$value"; then printf true; else printf false; fi
)
while IFS='|' read -r label byte ascii control; do
    [ -n "$label" ] || continue
    assert_eq "lib.sh: sa_is_printable_ascii [$label]" "$ascii" "$(lib_byte_result "$byte" sa_is_printable_ascii)"
    assert_eq "lib.sh: sa_has_control [$label]" "$control" "$(lib_byte_result "$byte" sa_has_control)"
done <<'LIST'
tab|\011|false|true
0x1f|\037|false|true
space|\040|true|false
~|\176|true|false
0x7f|\177|false|true
0x80 or above|\303\251|false|false
LIST

# The fallback definition of skipped_note that the 2 hooks use when lib.sh is missing takes the same arguments as
# the definition in lib.sh.
LIB_SKIPPED=$(sed -n 's/^  def skipped_note(\([^)]*\)).*/\1/p' skills/sandbox-allow/scripts/lib.sh)
assert_eq "lib.sh: the arguments of skipped_note" '$total; $done; $max; $noun' "$LIB_SKIPPED"
for script in deny-prompt-hook.sh detect-hook.sh; do
    assert_eq "lib.sh: the fallback definition of skipped_note in $script takes the same arguments as lib.sh" "$LIB_SKIPPED" \
        "$(sed -n "s/.*SA_JQ_MESSAGE_DEFS='def skipped_note(\([^)]*\)).*/\1/p" "skills/sandbox-allow/scripts/$script")"
done
