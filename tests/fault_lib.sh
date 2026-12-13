# Tools that make failures happen in the middle of the checks. Loaded by tests/run.sh before the tests.
#
# The fake tools (fault_tool) and the copies with the functions of lib.sh wrapped (fault_scripts) count calls in
# $FAULT_STATE/count, and make calls FAULT_FROM to FAULT_TO fail. Other calls are passed to the real ones.
# If FAULT_MODE is empty, a wrapped function prints nothing and returns success on a call made to fail (to check
# that the caller looks at an empty output). Otherwise, it prints nothing and returns false.

FAULT_NEVER=1000000
FAULT_WORK=$(mktemp -d "${TMPDIR:-/tmp}/fault.XXXXXX")
FAULT_WORK=$(CDPATH='' cd -P -- "$FAULT_WORK" && pwd -P)
FAULT_STATE="$FAULT_WORK/state"
mkdir -p "$FAULT_STATE"
FAULT_MODE=fail

# Put a fake tool named by the second argument in the directory of the first argument. The exit code of a call
# made to fail is FAULT_STATUS if it is set, and 1 otherwise.
fault_tool() {
    fault_real=$(command -v "$2") || return 1
    printf '%s\n' '#!/bin/sh' \
        'n=0' \
        'read -r n < "$FAULT_STATE/count" || n=0' \
        'n=$((n + 1))' \
        'printf "%s\n" "$n" > "$FAULT_STATE/count"' \
        '[ "$n" -lt "$FAULT_FROM" ] || [ "$n" -gt "$FAULT_TO" ] || exit "${FAULT_STATUS:-1}"' \
        "exec '$fault_real' \"\$@\"" > "$1/$2"
    chmod +x "$1/$2"
}

# Copy the check scripts to the directory of the first argument, and wrap the function named by the second argument
# in the copied lib.sh. Return false if there is no such function (so that wrapping a function no longer used does
# not look like a check).
fault_scripts() {
    mkdir -p "$1" && cp skills/sandbox-allow/scripts/*.sh "$1/" || return 1
    [ -n "${2:-}" ] || return 0
    sed "s/^$2() /${2}__fault_real() /" "$1/lib.sh" > "$1/lib.sh.new" && mv "$1/lib.sh.new" "$1/lib.sh" || return 1
    grep -q "^${2}__fault_real() " "$1/lib.sh" || return 1
    printf '%s\n' "$2() {" \
        '    _fault_n=0' \
        '    read -r _fault_n < "$FAULT_STATE/count" || _fault_n=0' \
        '    _fault_n=$((_fault_n + 1))' \
        '    printf "%s\n" "$_fault_n" > "$FAULT_STATE/count"' \
        '    if [ "$_fault_n" -ge "$FAULT_FROM" ] && [ "$_fault_n" -le "$FAULT_TO" ]; then' \
        '        [ "$FAULT_MODE" = empty ]' \
        '        return' \
        '    fi' \
        "    ${2}__fault_real \"\$@\"" \
        '}' >> "$1/lib.sh"
}

# Run the command after the second argument, with calls FAULT_FROM (first argument) to FAULT_TO (second argument)
# made to fail.
fault_once() {
    printf '0\n' > "$FAULT_STATE/count"
    (
        FAULT_FROM=$1
        FAULT_TO=$2
        export FAULT_STATE FAULT_FROM FAULT_TO FAULT_MODE
        shift 2
        "$@"
    )
}

# Run the command in the arguments without making anything fail.
fault_none() {
    fault_once "$FAULT_NEVER" "$FAULT_NEVER" "$@"
}

# Print the ways to make the lib.sh function named by the first argument fail. For a function that prints output,
# try both printing nothing and returning false (fail) and printing nothing and returning true (empty). For a
# function that only returns true or false, try fail only.
fault_modes_for() {
    case $1 in
        sa_lower | sa_normalize | sa_resolve | sa_trim | sa_backup) printf '%s' "fail empty" ;;
        *) printf '%s' fail ;;
    esac
}

# Run the command in the arguments without making anything fail, and print the number of calls.
fault_calls() {
    fault_none "$@" >/dev/null
    read -r fault_count < "$FAULT_STATE/count"
    printf '%s' "$fault_count"
}

# The largest number of calls for which fault_sweep tries every n (FAULT_ALL_MAX). Above it, try FAULT_EDGE calls
# at the start and at the end, and FAULT_MIDDLE calls between them. Many calls come from loops such as the list of
# protected paths, and the calls between come from the same place as the first ones. Fewer calls than the limit
# often come from different code at each place, so try them all (it used to try only some above 16 calls, and
# missed the last place in the prompt hook).
FAULT_ALL_MAX=40
FAULT_EDGE=6
FAULT_MIDDLE=4

# Of the number of calls in the first argument, print the n that fault_sweep tries, one per line.
fault_points() {
    if [ "$1" -le "$FAULT_ALL_MAX" ]; then
        fault_p=1
        while [ "$fault_p" -le "$1" ]; do
            printf '%s\n' "$fault_p"
            fault_p=$((fault_p + 1))
        done
        return
    fi
    fault_p=1
    while [ "$fault_p" -le "$FAULT_EDGE" ]; do
        printf '%s\n%s\n' "$fault_p" $(($1 - fault_p + 1))
        fault_p=$((fault_p + 1))
    done
    fault_p=1
    while [ "$fault_p" -le "$FAULT_MIDDLE" ]; do
        printf '%s\n' $((FAULT_EDGE + fault_p * ($1 - FAULT_EDGE * 2) / (FAULT_MIDDLE + 1)))
        fault_p=$((fault_p + 1))
    done
}

# Return true if the first argument matches one of the case patterns separated by | in the second argument. A |
# inside a variable does not separate case patterns, so compare them one by one.
fault_matches() {
    fault_rest=$2
    while :; do
        fault_alt=${fault_rest%%|*}
        case $1 in
            $fault_alt) return 0 ;;
        esac
        [ "$fault_alt" != "$fault_rest" ] || return 1
        fault_rest=${fault_rest#*|}
    done
}

# The first argument is the name of the check, the second is the case pattern the output must match (several can
# be written, separated by |), and the arguments after them are the command.
# Run the command without making anything fail, count the calls C, and check that C is 1 or more. Then, for each n
# of fault_points, run the command with only call n made to fail and with call n and all later calls made to fail,
# and check that the output matches the pattern. With n = 1 and all later calls made to fail, every call fails.
# If FAULT_FIRST_EXPECTED is set, the output must match that pattern instead, only when the first call is made to
# fail. This is for code where only the first call gives a different result (such as returning nothing on a failure
# before the input is read).
# Run up to TEST_JOBS commands at the same time. The calls are counted in a separate directory (FAULT_STATE) for
# each run. A command that rewrites files uses only files under FAULT_STATE.
fault_sweep() {
    fault_label=$1
    fault_expected=$2
    shift 2
    fault_total=$(fault_calls "$@")
    if [ "${fault_total:-0}" -lt 1 ]; then
        fail "$fault_label" "no call to make fail"
        return
    fi
    fault_dir=$(mktemp -d "$FAULT_WORK/sweep.XXXXXX") || { fail "$fault_label" "cannot create the work directory"; return; }
    fault_list=$(fault_points "$fault_total")
    fault_running=0
    for fault_i in $fault_list; do
        for fault_to in "$fault_i" "$FAULT_NEVER"; do
            (
                FAULT_STATE="$fault_dir/$fault_i-$fault_to"
                mkdir "$FAULT_STATE" || exit 1
                fault_once "$fault_i" "$fault_to" "$@" > "$FAULT_STATE/output"
                : > "$FAULT_STATE/done"
            ) &
            fault_running=$((fault_running + 1))
            if [ "$fault_running" -ge "$TEST_JOBS" ]; then
                wait
                fault_running=0
            fi
        done
    done
    wait
    fault_bad=""
    fault_tried=0
    for fault_i in $fault_list; do
        fault_tried=$((fault_tried + 1))
        fault_want=$fault_expected
        if [ "$fault_i" -eq 1 ] && [ -n "${FAULT_FIRST_EXPECTED:-}" ]; then
            fault_want=$FAULT_FIRST_EXPECTED
        fi
        for fault_to in "$fault_i" "$FAULT_NEVER"; do
            if [ -f "$fault_dir/$fault_i-$fault_to/done" ]; then
                fault_out=$(cat "$fault_dir/$fault_i-$fault_to/output")
            else
                fault_out="(the run stopped before the end)"
            fi
            fault_matches "$fault_out" "$fault_want" || fault_bad="$fault_bad [$fault_i..$fault_to: $fault_out]"
        done
    done
    # With many calls, only some n are tried, so the name also shows how many n were tried.
    assert_empty "${fault_label} (${fault_tried} points of $fault_total calls)" "$fault_bad"
}
