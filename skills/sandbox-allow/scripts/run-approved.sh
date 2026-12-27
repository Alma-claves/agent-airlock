#!/bin/sh
# Run one command outside the sandbox after the user has approved this call in the approval prompt. It takes the place
# of asking the user to run the command with !, which does not work from Remote Control.
#
# The base settings list this script in sandbox.excludedCommands and permissions.ask, so every call shows the approval
# prompt, and the approved call runs outside the sandbox. deny-prompt-hook.sh leaves the prompt alone only for a call
# of this script by its path (4.5 of docs/architecture.md). Any command is accepted, including the ones that
# permissions.deny blocks, because the approval of the user is the check.
#
# Usage:
#   ~/.claude/skills/sandbox-allow/scripts/run-approved.sh --what TEXT --impact TEXT [--sha256 VALUE] -- COMMAND [ARG...]
#
#   --what    What the command does, for the user to read in the approval prompt
#   --impact  The files and services it changes, and whether that can be undone
#   --sha256  The SHA-256 of the file that the command runs. Required when there is a file to compare, and refused when
#             there is none
#
# The file to compare is the regular file that the first word of the command names with a / in it, or, when the first
# word is an interpreter, the first argument that is a regular file. The script does not check whether --what and
# --impact are true, and does not look inside commands that wrap or start others (section 11 of docs/architecture.md).
#
# The output and the exit code are those of the command. When it runs nothing, it says why on the standard error.
# Exit codes when it runs nothing: 1 the file could not be confirmed, 2 wrong usage
set -u

# The names of all variables start with _ so that a variable that the command inherits is not changed.
_usage="Usage: run-approved.sh --what TEXT --impact TEXT [--sha256 VALUE] -- COMMAND [ARG...]"

usage_error() {
    printf 'error: %s. Nothing was run\n%s\n' "$1" "$_usage" >&2
    exit 2
}

refuse() {
    printf 'refused: %s. Nothing was run\n' "$1" >&2
    exit 1
}

is_blank() {
    case $1 in
        *[![:space:]]*) return 1 ;;
        *) return 0 ;;
    esac
}

# Return true if argument 1 is the name of an interpreter, which reads the program from a file in its arguments. Only
# python3 is also accepted with a version (python3.12). is_interpreter of allow.sh has another purpose and another list:
# it finds the commands that can run anything, including env and sudo. Do not make the two the same.
is_interpreter() {
    case $1 in
        sh | bash | zsh | dash | ksh | fish | python | python3 | node | bun | deno | ruby | perl | osascript) return 0 ;;
        python3.*[!0-9.]*) return 1 ;;
        python3.[0-9]*) return 0 ;;
        *) return 1 ;;
    esac
}

# Set _file to the file to compare for the command in the arguments. Return false when there is none.
file_to_compare() {
    _file=
    if is_interpreter "${1##*/}"; then
        shift
        for _argument do
            if [ -f "$_argument" ]; then
                _file=$_argument
                return 0
            fi
        done
        return 1
    fi
    case $1 in
        */*) [ -f "$1" ] && _file=$1 ;;
        *) return 1 ;;
    esac
}

# Print the SHA-256 of the file in argument 1. Return false when it cannot be read or calculated. The file is passed as
# the standard input, because the tools change the form of the output for some file names.
file_sha256() {
    [ -r "$1" ] || return 1
    _line=$(shasum -a 256 2>/dev/null < "$1") || _line=$(sha256sum 2>/dev/null < "$1") || return 1
    _line=${_line%% *}
    case $_line in
        *[!0123456789abcdef]*) return 1 ;;
    esac
    [ "${#_line}" -eq 64 ] || return 1
    printf '%s' "$_line"
}

_what=
_impact=
_expected=
_has_what=no
_has_impact=no
_has_sha256=no
_has_separator=no
while [ $# -gt 0 ]; do
    case $1 in
        --)
            _has_separator=yes
            shift
            break
            ;;
        --what | --impact | --sha256) [ $# -ge 2 ] || usage_error "$1 needs a value" ;;
        *) usage_error "unknown argument: $1" ;;
    esac
    case $1 in
        --what)
            [ "$_has_what" = no ] || usage_error "--what is given twice"
            _has_what=yes
            _what=$2
            ;;
        --impact)
            [ "$_has_impact" = no ] || usage_error "--impact is given twice"
            _has_impact=yes
            _impact=$2
            ;;
        --sha256)
            [ "$_has_sha256" = no ] || usage_error "--sha256 is given twice"
            _has_sha256=yes
            _expected=$2
            ;;
    esac
    shift 2
done
! is_blank "$_what" || usage_error "--what is missing or blank"
! is_blank "$_impact" || usage_error "--impact is missing or blank"
[ "$_has_separator" = yes ] || usage_error "-- and the command are missing"
# exec could read a first word that starts with - as an option of its own.
case ${1:-} in
    "" | -*) usage_error "the command after -- is missing" ;;
esac

if file_to_compare "$@"; then
    [ "$_has_sha256" = yes ] || refuse "--sha256 is required, because the command runs the file $_file"
    _actual=$(file_sha256 "$_file") || refuse "the SHA-256 of $_file could not be calculated"
    [ "$_actual" = "$_expected" ] || refuse "the SHA-256 of $_file does not match --sha256. Read the file again before asking for approval"
elif [ "$_has_sha256" = yes ]; then
    refuse "--sha256 is given, but there is no file to compare"
fi

exec "$@"
