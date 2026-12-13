#!/bin/sh
# Run the tests with the shell that runs this script.
# Usage: at the root of the repository, TEST_SHELL=/bin/dash /bin/dash tests/run.sh [test file...]
#   Example: sh tests/run.sh tests/test_install.sh tests/test_release.sh
# Without files, run them all.
#
# Environment variables:
#   TEST_SHELL  The shell that runs the scripts in the tests. The default is /bin/sh
#   TEST_JOBS   The number of processes to run at the same time in one check (fault_lib.sh). The default is the
#               number of CPUs
#
# Each file runs at the same time in its own subshell. Variables, functions, and the work directories of the fault
# checks are not shared between files. The output is shown after all have finished, in the order of the file names.
set -u

TEST_SHELL=${TEST_SHELL:-/bin/sh}
# The shell with which the prompt hook runs allow.sh (sa_check_json of lib.sh) is also TEST_SHELL.
SA_SHELL=$TEST_SHELL
export SA_SHELL

TEST_JOBS=${TEST_JOBS:-$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)}
# Running at the same time makes each process slower, so widen the limit of the test of time limits
# (test_hook.sh).
SANDBOX_ALLOW_TEST_TIME_LIMIT=${SANDBOX_ALLOW_TEST_TIME_LIMIT:-30}

TEST_COUNT=0
FAIL_COUNT=0

pass() {
    TEST_COUNT=$((TEST_COUNT + 1))
}

fail() {
    TEST_COUNT=$((TEST_COUNT + 1))
    FAIL_COUNT=$((FAIL_COUNT + 1))
    printf 'FAIL: %s\n' "$1"
    if [ -n "${2:-}" ]; then
        printf '%s\n' "$2" | sed 's/^/  /'
    fi
}

# Pass if the second argument (expected) and the third argument (actual) are equal.
assert_eq() {
    if [ "$2" = "$3" ]; then
        pass
    else
        fail "$1" "expected: $2 / actual: $3"
    fi
}

# Pass if the third argument is in the string of the second argument.
assert_contains() {
    case "$2" in
        *"$3"*) pass ;;
        *) fail "$1" "missing \"$3\": $2" ;;
    esac
}

# Pass if the third argument is not in the string of the second argument.
assert_not_contains() {
    case "$2" in
        *"$3"*) fail "$1" "unexpected \"$3\": $2" ;;
        *) pass ;;
    esac
}

# Pass if the output in the second argument is empty.
assert_empty() {
    if [ -z "$2" ]; then
        pass
    else
        fail "$1" "$2"
    fi
}

command -v jq >/dev/null 2>&1 || {
    echo "jq was not found" >&2
    exit 2
}
# The prompt hook checks the directories of PATH where the interpreter is looked for, and does not allow anything
# it cannot check. So that the results do not depend on the PATH of the person running the tests (which may include
# unreadable directories or places that can be rewritten), set PATH to only the locations of jq, bash, and python3
# and the standard locations of the OS. The locations of bash and python3 are included because the tests of the
# allow checks assume that sh, bash, and python3 can be found in PATH.
TEST_PATH=""
for test_tool in jq bash python3; do
    test_tool_path=$(command -v "$test_tool") || {
        echo "$test_tool was not found (the tests of the allow checks need it)" >&2
        exit 2
    }
    case ":$TEST_PATH:" in
        *":${test_tool_path%/*}:"*) ;;
        *) TEST_PATH="$TEST_PATH${TEST_PATH:+:}${test_tool_path%/*}" ;;
    esac
done
PATH="$TEST_PATH:/usr/bin:/bin:/usr/sbin:/sbin"
export PATH

# Run the test file of the first argument, and write the number of tests, the number of failures, and the seconds to
# the file of the second argument. If the run stops before the end, nothing is written, and the caller treats it as
# a failure.
run_file() (
    run_result=$2
    run_started=$(date +%s)
    . ./tests/fault_lib.sh
    # Delete the work directory of the fault checks even if a test stops before the end. Restore permissions first,
    # so that directories whose permissions were removed can be deleted too.
    fault_cleanup() {
        chmod -R u+rwx "$FAULT_WORK" 2>/dev/null
        rm -rf "$FAULT_WORK"
    }
    trap fault_cleanup EXIT
    . "./$1"
    printf '%s %s %s\n' "$TEST_COUNT" "$FAIL_COUNT" "$(($(date +%s) - run_started))" > "$run_result"
)

[ $# -gt 0 ] || set -- tests/test_*.sh
for test_file do
    [ -f "$test_file" ] || {
        echo "test file not found: $test_file" >&2
        exit 2
    }
done

RUN_WORK=$(mktemp -d "${TMPDIR:-/tmp}/run-tests.XXXXXX") || exit 2
trap 'rm -rf "$RUN_WORK"' EXIT
for test_file do
    run_file "$test_file" "$RUN_WORK/${test_file##*/}.result" > "$RUN_WORK/${test_file##*/}.output" 2>&1 &
done
wait

for test_file do
    name=${test_file##*/}
    cat "$RUN_WORK/$name.output"
    if read -r count failures seconds 2>/dev/null < "$RUN_WORK/$name.result"; then
        printf '%s: %d tests, %d failures (%ds)\n' "$name" "$count" "$failures" "$seconds"
        TEST_COUNT=$((TEST_COUNT + count))
        FAIL_COUNT=$((FAIL_COUNT + failures))
    else
        fail "$name stopped before the end"
    fi
done

printf '%d tests, %d failures\n' "$TEST_COUNT" "$FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
