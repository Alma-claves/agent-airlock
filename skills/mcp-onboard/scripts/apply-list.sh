#!/bin/sh
# Read a list of allowances and denials of MCP tools, and write them one line at a time with allow.sh add. The user
# runs it in their own terminal. Claude does not run it (only the user changes the settings. Principle 2 in
# docs/architecture.md).
#
# Usage:
#   sh apply-list.sh LIST --server NAME [--dry-run] [--reason TEXT] [--settings PATH] [--home PATH]
#   sh apply-list.sh LIST --server NAME --apply --expect SHA256 [--reason TEXT] [--settings PATH] [--home PATH]
#
#   LIST        The file with the list of allowances and denials
#   --server    The name of the server that the list is for (required). Lines that do not start with mcp__<NAME>__
#               are not accepted
#   --dry-run   Do not write. Show what would be written with allow.sh add --dry-run, show all the lines that --apply
#               uses for writing in entries:, and at the end print the checksum of the list (SHA-256. expect:). This
#               is the default
#   --apply     Write. Needs --expect
#   --expect    The expect: value from the output of --dry-run that the user ran in their own shell. If the checksum
#               of the list does not match, stop without writing anything. The checksum is computed with
#               shasum -a 256 or sha256sum. If neither exists, stop
#   --reason    The reason passed to --reason of allow.sh add. The default says that the allowances and denials were
#               set from an mcp-onboard list
#   --settings  The settings file passed to allow.sh (for tests)
#   --home      The home directory passed to allow.sh (for tests)
#
# Environment variables:
#   SA_SHELL    The shell that runs allow.sh. Only /bin/sh or /bin/dash is accepted. The default is /bin/sh (in tests,
#               tests/run.sh passes TEST_SHELL)
#
# Format of the list:
#   Write one mcpallow <full name> or mcpdeny <full name> per line. The separator is a space or a tab.
#   A full name is mcp__<server>__<tool>, and names are made only of letters, digits, and _ . -. The server name is
#   the part after mcp__ up to the first __, and it must be the same as the name given to --server.
#   Empty lines and lines that start with # are skipped (they are used for descriptions). An indented # line is a line
#   that is not accepted.
#   Every line, including description lines and empty lines, must be written only with printable ASCII characters and
#   tabs. Other lines are not accepted.
#   Lines with mcpserver, other kinds, or mcp__<server>__* are not accepted. An allow for a whole server is added by
#   hand by the user, after reading the reason for the check with allow.sh check.
#
# Behavior:
#   The list is copied to a temporary directory once at the start, and both the checksum and the lines are read from
#   that copy.
#   If even one line is not accepted (a wrong format, a kind that is not accepted, the name of another server, a
#   duplicate of the same name, and so on), stop without writing any line and show the reasons. Every write goes
#   through allow.sh add (check, backup, log). mcpallow gets --yes (because the list is run after it was checked).
#   Lines that allow.sh refuses are not written. The other lines continue, and they are listed at the end.
#
# The output is key: value lines.
# Exit codes: 0 all lines were written (without --apply, they were checked as writable),
#             1 a line was not accepted, a line was refused, or allow.sh failed, 2 wrong usage or a missing tool
set -u
LC_ALL=C
export LC_ALL

DEFAULT_REASON="set from an mcp-onboard list"
USAGE="Usage: sh apply-list.sh LIST --server NAME [--dry-run | --apply --expect SHA256] [--reason TEXT] [--settings PATH] [--home PATH]"

# Find the location of the script without outside tools (dirname). If a tool failed, allow.sh would be looked
# for relative to the working directory. allow.sh, deny-prompt-hook.sh, detect-hook.sh, mcp-allow-hook.sh, and
# publish.sh of the sandbox-allow skill and this apply-list.sh have the same code.
# When you change it, change all 6 places.
# Only the way to stop on a failure differs by the role of the script (exit 2 in allow.sh, apply-list.sh, and
# publish.sh, exit 0 in detect-hook.sh and deny-prompt-hook.sh, deny_fallback in mcp-allow-hook.sh).
# $0 has no / when a script in the working directory was run by its name alone. It also has no / when the shell
# found it in PATH, so stop if the script is not in the working directory.
case $0 in
    */*) SCRIPT_DIR=${0%/*} ;;
    *)
        [ -f "./$0" ] || exit 2
        SCRIPT_DIR=.
        ;;
esac
SCRIPT_DIR=$(CDPATH='' cd -- "${SCRIPT_DIR:-/}" && pwd -P) && [ -n "$SCRIPT_DIR" ] || exit 2
# After installation, ~/.claude/skills/mcp-onboard/scripts and ~/.claude/skills/sandbox-allow/scripts are side by side.
# In the repository, they are side by side under skills/ in the same way.
ALLOW_SH="$SCRIPT_DIR/../../sandbox-allow/scripts/allow.sh"

out() {
    printf '%s: %s\n' "$1" "$2"
}

die() {
    printf 'error: %s\n' "$1" >&2
    exit "${2:-1}"
}

usage_error() {
    die "$1
$USAGE" 2
}

# Return true if the first argument is made only of printable ASCII characters (including spaces) and tabs.
is_printable() {
    _rest=$(printf '%s' "$1" | tr -d ' -~	') || return 1
    [ -z "$_rest" ]
}

# Print the SHA-256 of the file in the first argument as 64 hexadecimal characters. Use shasum -a 256 or sha256sum,
# whichever exists. If neither exists, or the result is not 64 hexadecimal characters, return false (do not fall back
# to a weak value such as cksum, so that it also holds against a list changed on purpose to match the checksum).
sha256_of() {
    if command -v shasum >/dev/null 2>&1; then
        _sum=$(shasum -a 256 < "$1") || return 1
    elif command -v sha256sum >/dev/null 2>&1; then
        _sum=$(sha256sum < "$1") || return 1
    else
        printf 'error: %s\n' "neither shasum nor sha256sum was found" >&2
        return 1
    fi
    _sum=${_sum%%[ 	]*}
    case "$_sum" in
        *[!0-9a-f]* | "") return 1 ;;
    esac
    [ "${#_sum}" -eq 64 ] || return 1
    printf '%s' "$_sum"
}

# Return true if the first argument is a full name (mcp__<server>__<tool>). The server name is the part after mcp__
# up to the first __ (the same reading as mcp_rule_form in allow.sh).
is_full_name() {
    case "$1" in
        mcp__*__*) ;;
        *) return 1 ;;
    esac
    _rest=${1#mcp__}
    _server=${_rest%%__*}
    _tool=${_rest#*__}
    [ -n "$_server" ] && [ -n "$_tool" ] || return 1
    case "$_server$_tool" in
        *[!A-Za-z0-9_.-]*) return 1 ;;
    esac
    return 0
}

# Check one line. If it is not accepted, print the reason and return false. If it is accepted, print kind name.
check_line() {
    is_printable "$1" || { printf 'has a control character or a non-ASCII character'; return 1; }
    # Split at spaces. set -- changes the positional parameters, so use it inside the function. Do not expand
    # wildcards.
    set -f
    # shellcheck disable=SC2086
    set -- $1
    set +f
    if [ $# -ne 2 ]; then
        printf 'not two fields "<kind> <full name>" (fields: %s)' "$#"
        return 1
    fi
    case "$1" in
        mcpallow | mcpdeny) ;;
        mcpserver)
            printf 'mcpserver is not accepted. Read the reason from allow.sh check mcpserver <URL>, then add the server by hand'
            return 1
            ;;
        *)
            printf 'kind %s is not accepted. Only mcpallow and mcpdeny are' "$1"
            return 1
            ;;
    esac
    case "$2" in
        mcp__*__\*)
            printf 'whole-server entry %s is not accepted. Read the reason from allow.sh check mcpallow, then add it by hand' "$2"
            return 1
            ;;
    esac
    if ! is_full_name "$2"; then
        printf '%s is not a full name (mcp__<server>__<tool>; names use only letters, digits, _ . and -)' "$2"
        return 1
    fi
    # Read the server name as the part after mcp__ up to the first __, the same as is_full_name.
    _line_server=${2#mcp__}
    _line_server=${_line_server%%__*}
    if [ "$_line_server" != "$SERVER" ]; then
        printf '%s is a tool of server %s, but this list is for --server %s' "$2" "$_line_server" "$SERVER"
        return 1
    fi
    printf '%s %s' "$1" "$2"
}

# Read and check the list, and write the accepted lines to ENTRIES as line-number kind name. If some lines are not
# accepted, show all of them and then stop.
read_list() {
    errors=0
    number=0
    : > "$ENTRIES"
    while IFS= read -r line || [ -n "$line" ]; do
        number=$((number + 1))
        # Apply the same character check to every line, including description lines and empty lines. Description lines
        # do not appear in the output of the default run, so if they could hold characters that cannot be printed,
        # the list could contain content that the user cannot see.
        if ! is_printable "$line"; then
            out invalid "line ${number}: has a control character or a non-ASCII character (comment lines and blank lines also use only printable ASCII and tabs)"
            errors=$((errors + 1))
            continue
        fi
        case "$line" in
            "#"*) continue ;;
        esac
        trimmed=$(printf '%s' "$line" | tr -d ' 	')
        [ -n "$trimmed" ] || continue
        if ! entry=$(check_line "$line"); then
            out invalid "line ${number}: ${entry}"
            errors=$((errors + 1))
            continue
        fi
        name=${entry#* }
        if awk -v name="$name" '$3 == name { found = 1 } END { exit !found }' "$ENTRIES"; then
            out invalid "line ${number}: ${name} appears on another line. Write each name once"
            errors=$((errors + 1))
            continue
        fi
        printf '%s %s\n' "$number" "$entry" >> "$ENTRIES"
    done < "$SNAPSHOT"
    if [ "$errors" -gt 0 ]; then
        out written no
        die "the list has ${errors} invalid line(s). Nothing was written. Fix the list and run this again"
    fi
    [ -s "$ENTRIES" ] || die "the list has no mcpallow or mcpdeny line. Nothing was written"
}

# Print the value of the key in the first argument from the output of allow.sh add.
field() {
    sed -n "s/^$1: //p" "$OUTPUT" | head -n 1
}

# Pass one line to allow.sh add. Return true if it was written or checked as writable. On refuse, add it to REFUSED
# and return true. On other failures, return false.
apply_entry() {
    number=$1
    kind=$2
    name=$3
    set -- add "$kind" "$name" --reason "$REASON"
    [ "$kind" = mcpallow ] && set -- "$@" --yes
    [ "$APPLY" -eq 1 ] || set -- "$@" --dry-run
    [ -n "$SETTINGS" ] && set -- "$@" --settings "$SETTINGS"
    [ -n "$HOME_DIR" ] && set -- "$@" --home "$HOME_DIR"
    "$SA_SHELL" "$ALLOW_SH" "$@" > "$OUTPUT" 2>&1
    status=$?
    result=$(field result)
    if [ "$result" = refuse ]; then
        printf '%s\t%s\t%s\t%s\n' "$number" "$kind" "$name" "$(field reason)" >> "$REFUSED"
        out line "${number} ${kind} ${name}: refuse (not written)"
        return 0
    fi
    if [ "$status" -ne 0 ]; then
        out line "${number} ${kind} ${name}: failed (exit code ${status})"
        sed 's/^/  /' "$OUTPUT" >&2
        return 1
    fi
    if [ "$(field already_present)" = yes ]; then
        out line "${number} ${kind} ${name}: already present"
    elif [ "$APPLY" -eq 1 ]; then
        [ "$(field written)" = yes ] || { out line "${number} ${kind} ${name}: the write could not be verified"; return 1; }
        out line "${number} ${kind} ${name}: written"
    else
        out line "${number} ${kind} ${name}: will be written (with --apply)"
    fi
    return 0
}

apply_entries() {
    failed=0
    while read -r number kind name; do
        if ! apply_entry "$number" "$kind" "$name"; then
            failed=1
            break
        fi
    done < "$ENTRIES"
    if [ -s "$REFUSED" ]; then
        printf 'refused:\n'
        while IFS='	' read -r number kind name reason; do
            printf '  line %s %s %s: %s\n' "$number" "$kind" "$name" "$reason"
        done < "$REFUSED"
    fi
    if [ "$failed" -eq 1 ]; then
        die "allow.sh failed, so the remaining lines were not written"
    fi
    if [ "$APPLY" -ne 1 ]; then
        out written "no (dry run)"
        # Show all the lines that --apply passes to allow.sh add, in the order of the list. The user checks what will be
        # written with this list, and then passes the expect: value below to --apply.
        printf 'entries:\n'
        while read -r number kind name; do
            printf '  line %s %s %s\n' "$number" "$kind" "$name"
        done < "$ENTRIES"
        # This value lets --apply check that the list did not change after the user checked this output.
        out expect "$CHECKSUM"
    elif [ -s "$REFUSED" ]; then
        out written "partial (everything except the refused lines)"
    else
        out written yes
    fi
    [ -s "$REFUSED" ] && return 1
    return 0
}

parse_options() {
    while [ $# -gt 0 ]; do
        case "$1" in
            --reason | --settings | --home | --server | --expect)
                [ $# -ge 2 ] || usage_error "$1 needs a value"
                case "$1" in
                    --reason) REASON=$2 ;;
                    --settings) SETTINGS=$2 ;;
                    --home) HOME_DIR=$2 ;;
                    --server) SERVER=$2 ;;
                    --expect) EXPECT=$2 ;;
                esac
                shift 2
                ;;
            --apply) APPLY=1; shift ;;
            --dry-run) APPLY=0; shift ;;
            -*) usage_error "unknown argument: $1" ;;
            *)
                [ -z "$LIST" ] || usage_error "give only one list file: $1"
                LIST=$1
                shift
                ;;
        esac
    done
}

main() {
    LIST=""
    APPLY=0
    REASON=$DEFAULT_REASON
    SETTINGS=""
    HOME_DIR=""
    SERVER=""
    EXPECT=""
    parse_options "$@"
    [ -n "$LIST" ] || usage_error "no list file was given"
    [ -n "$SERVER" ] || usage_error "name the server with --server"
    # In a full name, the server name is read as the part after mcp__ up to the first __, so a name that contains __
    # cannot be given.
    case "$SERVER" in
        *[!A-Za-z0-9_.-]* | *__*) usage_error "the --server name uses only letters, digits, _ . and -, without __: $SERVER" ;;
    esac
    if [ "$APPLY" -eq 1 ] && [ -z "$EXPECT" ]; then
        usage_error "--apply needs --expect. Run without --apply first, check the output, and pass its expect: value"
    fi
    [ -f "$LIST" ] && [ -r "$LIST" ] || die "cannot read the list file: $LIST" 2
    [ -f "$ALLOW_SH" ] || die "allow.sh was not found: ${ALLOW_SH} (install the sandbox-allow skill)" 2
    command -v jq >/dev/null 2>&1 || die "jq was not found" 2
    # The shell that runs allow.sh can be changed with SA_SHELL (tests/run.sh passes TEST_SHELL), but only /bin/sh and
    # /bin/dash are accepted. This script writes settings in the shell of the user, so it does not let another sh found
    # earlier in PATH, or any program passed in an environment variable, run allow.sh.
    SA_SHELL=${SA_SHELL:-/bin/sh}
    case "$SA_SHELL" in
        /bin/sh | /bin/dash) ;;
        *) die "SA_SHELL must be /bin/sh or /bin/dash: $SA_SHELL" 2 ;;
    esac

    WORK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/mcp-onboard.XXXXXX") || die "cannot create a temporary directory" 2
    trap 'rm -rf "$WORK_DIR"' EXIT
    SNAPSHOT="$WORK_DIR/list"
    ENTRIES="$WORK_DIR/entries"
    REFUSED="$WORK_DIR/refused"
    OUTPUT="$WORK_DIR/output"
    : > "$REFUSED"

    # Read the list only once, and take both the checksum and the lines from the same copy. With --apply, check with
    # the checksum that it is the same list that the user checked in the output of --dry-run, and then write.
    cp "$LIST" "$SNAPSHOT" || die "cannot copy the list file: $LIST" 2
    CHECKSUM=$(sha256_of "$SNAPSHOT") || die "cannot compute the checksum of the list. Nothing was written" 2
    if [ "$APPLY" -eq 1 ] && [ "$EXPECT" != "$CHECKSUM" ]; then
        out written no
        die "the checksum of the list (${CHECKSUM}) does not match --expect (${EXPECT}). The list has changed, so nothing was written. Run without --apply again and check it"
    fi

    read_list
    apply_entries
}

main "$@"
