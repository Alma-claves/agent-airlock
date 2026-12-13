# Shared code for allow.sh, install.sh, and the two hooks. Runs in POSIX sh.

# The maximum number of values that a hook checks with allow.sh check at one time.
SA_MAX_CHECKS=3

sa_out() {
    printf '%s: %s\n' "$1" "$2"
}

sa_die() {
    printf 'error: %s\n' "$1" >&2
    exit "${2:-1}"
}

sa_trim() {
    _value=$1
    _value=${_value#"${_value%%[![:space:]]*}"}
    _value=${_value%"${_value##*[![:space:]]}"}
    printf '%s' "$_value"
}

# One newline character. Used as the separator when sa_each splits a list of lines.
SA_NL='
'

# Split the string in argument 3 at the character in argument 1. For each part that is not empty, call the function
# named in argument 2 with that part as its argument.
# If the function returns false even once, stop there and return false. If no part is not empty, return false. A list
# used for a check is empty only when the list could not be built, so an empty list must not lead to the result that
# nothing matches.
# All code that checks the items of a list (separated by newlines or by colons) one by one with a function uses this
# function.
# Code that builds a value while splitting (sa_normalize) does not use this function, because it collects the result
# in a variable.
# This function is built as follows:
# - It does not use a here-document. A here-document silently becomes empty when a temporary file cannot be created,
#   and the check would then err toward allowing.
# - It changes IFS only while splitting and does not expand wildcards (set -f). The called function gets the IFS and
#   noglob from before the call. It runs in a subshell, so it does not change the IFS and noglob of the caller either.
# The called function runs inside the subshell, so changes to variables do not stay in the caller. Return results
# through the output.
sa_each() (
    _sa_each_func=$2
    _sa_each_found=no
    case $- in
        *f*) _sa_each_noglob=yes ;;
        *) _sa_each_noglob=no ;;
    esac
    _sa_each_ifs_set=${IFS+yes}
    _sa_each_ifs=${IFS-}
    set -f
    IFS=$1
    set -- $3
    if [ "$_sa_each_ifs_set" = yes ]; then
        IFS=$_sa_each_ifs
    else
        unset IFS
    fi
    [ "$_sa_each_noglob" = yes ] || set +f
    for _sa_each_part do
        [ -n "$_sa_each_part" ] || continue
        _sa_each_found=yes
        "$_sa_each_func" "$_sa_each_part" || exit 1
    done
    [ "$_sa_each_found" = yes ]
)

# Make only the ASCII letters lowercase. Used to compare protected paths and script paths without regard to case after
# they are resolved. It uses no outside tools, so a tool failure cannot convert only part of the value. Return false if
# it cannot print the output.
# How case is handled (the reference explanation in this repository; other places refer here):
# - The default file system of macOS treats paths that differ only in case as the same place. How Claude Code and the
#   sandbox treat them has not been verified, so ASCII upper and lower case are compared without distinction.
# - Case outside ASCII (such as É and é) and differences in Unicode normalization (NFC and NFD) are not unified here.
#   macOS treats those as the same place too, so comparing them without unifying them can judge the same place to be
#   different places.
# - Resolving symlinks (sa_resolve) does not always unify the spelling to the one the file system holds.
#   It differs by shell: /bin/sh (bash 3.2) returns the spelling of the input, and dash unifies it. macOS treats ſ
#   (U+017F) as the same name as s, so a spelling with characters outside ASCII can point to the same place as a
#   different spelling with only ASCII.
# - Judging the same place to be different places makes every comparison err toward allowing. The prompt hook would
#   allow because the script is outside the places that can be written, and allow.sh would give ok or confirm
#   because the path does not overlap a protected path.
#   So if either side of a comparison has a byte other than printable ASCII characters (space to ~), the comparison
#   is treated as one that cannot be verified. The prompt hook does not allow if such a byte is in the path of the
#   script or its real path, or in any of the resolved writable directories. allow.sh gives refuse if it is in a
#   protected path (including the home directory and its real path) or in the path being checked (before and after
#   resolving). The same holds for values resolved as names: allow.sh also gives refuse if it is in a pattern of
#   excludedCommands or in a rule of --deny or --allow.
sa_lower() (
    LC_ALL=C
    _rest=$1
    _out=
    while :; do
        _before=${_rest%%[A-Z]*}
        _out=$_out$_before
        [ "$_before" != "$_rest" ] || break
        _rest=${_rest#"$_before"}
        _tail=${_rest#?}
        case ${_rest%"$_tail"} in
            A) _out=${_out}a ;; B) _out=${_out}b ;; C) _out=${_out}c ;; D) _out=${_out}d ;;
            E) _out=${_out}e ;; F) _out=${_out}f ;; G) _out=${_out}g ;; H) _out=${_out}h ;;
            I) _out=${_out}i ;; J) _out=${_out}j ;; K) _out=${_out}k ;; L) _out=${_out}l ;;
            M) _out=${_out}m ;; N) _out=${_out}n ;; O) _out=${_out}o ;; P) _out=${_out}p ;;
            Q) _out=${_out}q ;; R) _out=${_out}r ;; S) _out=${_out}s ;; T) _out=${_out}t ;;
            U) _out=${_out}u ;; V) _out=${_out}v ;; W) _out=${_out}w ;; X) _out=${_out}x ;;
            Y) _out=${_out}y ;; Z) _out=${_out}z ;;
            *) exit 1 ;;
        esac
        _rest=$_tail
    done
    printf '%s' "$_out"
)

# Return true if argument 1 is made only of printable ASCII characters (space to ~). It uses no outside tools such
# as tr, so a tool failure cannot produce a wrong result of ASCII only.
sa_is_printable_ascii() (
    LC_ALL=C
    case $1 in
        *[!\ -~]*) exit 1 ;;
    esac
    exit 0
)

# Return true if the path in argument 1 is /System/Volumes/Data of macOS or under it (ASCII case is ignored). Also
# return true if it cannot be made lowercase. A path under /System/Volumes/Data points through a firmlink to the same
# place as the path under / (/System/Volumes/Data/Users is /Users). It is not a symlink, so sa_resolve does not unify
# the spelling, and a string comparison judges the same place to be different places. The prompt hook does not allow
# a value written this way, and allow.sh gives refuse.
sa_is_data_volume_alias() {
    _alias=$(sa_lower "$1") && [ -n "$_alias" ] || return 0
    case $_alias in
        /system/volumes/data | /system/volumes/data/*) return 0 ;;
    esac
    return 1
}

# Return true if the value has a control character.
sa_has_control() {
    case "$1" in
        *[[:cntrl:]]*) return 0 ;;
    esac
    return 1
}

# Make the value into a form that can be pasted as a shell command.
# It uses no outside tools, so a tool failure cannot break the value.
sa_quote() {
    case "$1" in
        "" | *[!A-Za-z0-9_./:=@%+-]*) ;;
        *)
            printf '%s' "$1"
            return
            ;;
    esac
    _quote_rest=$1
    _quote_out=
    while :; do
        case $_quote_rest in
            *\'*)
                _quote_out="$_quote_out${_quote_rest%%\'*}'\\''"
                _quote_rest=${_quote_rest#*\'}
                ;;
            *)
                _quote_out=$_quote_out$_quote_rest
                break
                ;;
        esac
    done
    printf "'%s'" "$_quote_out"
}

# Return true if the path in argument 1 is the path in argument 2 itself or under it.
# contains_path in SA_JQ_PATH_DEFS does the same. When you change one, change both (tests/test_lib.sh compares
# their results for the same input).
sa_is_within() {
    case "$1" in
        "$2" | "${2%/}"/*) return 0 ;;
    esac
    return 1
}

# Resolve . and .. without resolving symlinks. It collects the result part by part, so it splits inside this
# subshell without sa_each.
# normalize in SA_JQ_PATH_DEFS does the same. When you change one, change both.
sa_normalize() {
    (
        result=""
        IFS=/
        set -f
        for part in $1; do
            case "$part" in
                "" | .) ;;
                ..) result=${result%/*} ;;
                *) result="$result/$part" ;;
            esac
        done
        printf '%s\n' "${result:-/}"
    )
}

# Return true if the value has a character that could be expanded ($ % ` \) or has spaces at the start or end. How
# Claude Code reads such values has not been verified, so the prompt hook and allow.sh treat them as values whose
# match cannot be verified.
# unreproducible in SA_JQ_PATH_DEFS does the same. When you change one, change both (tests/test_lib.sh compares
# their results for the same input).
sa_is_unreproducible() {
    case $1 in
        *[\$%\`\\]* | [[:space:]]* | *[[:space:]]) return 0 ;;
    esac
    return 1
}

# sa_normalize and sa_is_within written in jq. deny-prompt-hook.sh uses them to compare paths before symlinks are
# resolved. Put this before the jq filter.
SA_JQ_PATH_DEFS='
  # Resolve . and .. (the same as sa_normalize).
  def normalize:
    reduce (split("/")[] | select(. != "" and . != ".")) as $part ([];
      if $part == ".." then .[:-1] else . + [$part] end)
    | "/" + join("/");
  # Return true if the input directory is $path itself or above it (as sa_is_within, with the arguments reversed).
  def contains_path($path): . as $dir | $path == $dir or ($path | startswith(($dir | rtrimstr("/")) + "/"));
  # Return true if the value has a character that could be expanded ($ % ` \) or has spaces at the start or end
  # (the same as sa_is_unreproducible).
  def unreproducible: test("[$%`\\\\]") or test("^\\s|\\s$");
'

# Resolve symlinks. A trailing part that does not exist is kept as it is.
# Return false if it cannot be resolved. Also return false, as not resolvable, when a parent directory cannot be
# searched (no x permission), because then it cannot be verified whether a name under it is a symlink.
sa_resolve() (
    path=$(sa_normalize "$1") && [ -n "$path" ] || exit 1
    count=0
    while [ -L "$path" ]; do
        count=$((count + 1))
        [ "$count" -le 40 ] || exit 1
        target=$(readlink "$path") && [ -n "$target" ] || exit 1
        case "$target" in
            /*) path=$(sa_normalize "$target") ;;
            *) path=$(sa_normalize "${path%/*}/$target") ;;
        esac || exit 1
        [ -n "$path" ] || exit 1
    done
    if [ "$path" = / ]; then
        printf '/\n'
    elif [ -d "$path" ] && (CDPATH='' cd -P -- "$path" 2>/dev/null); then
        CDPATH='' cd -P -- "$path" && pwd -P
    else
        parent=${path%/*}
        parent_real=$(sa_resolve "${parent:-/}") && [ -n "$parent_real" ] || exit 1
        if [ -d "$parent_real" ] && [ ! -x "$parent_real" ]; then
            exit 1
        fi
        printf '%s/%s\n' "${parent_real%/}" "${path##*/}"
    fi
)

# Return true if it can be verified that no file exists at the path in argument 1. Return false when it cannot be
# verified whether the file exists, because a parent directory cannot be searched (no x permission). [ -e ] also
# returns false when it cannot verify, so code that skips missing files uses this function when [ -e ] is false.
# Take only absolute paths. Return false for a relative path (following the parents would never reach /).
sa_is_absent() {
    case $1 in
        /*) ;;
        *) return 1 ;;
    esac
    [ ! -e "$1" ] && [ ! -L "$1" ] || return 1
    _sa_parent=${1%/*}
    _sa_parent=${_sa_parent:-/}
    if [ -d "$_sa_parent" ]; then
        [ -x "$_sa_parent" ]
        return
    fi
    # If the parent is not a directory (a file or a broken symlink), nothing is under it.
    if [ -e "$_sa_parent" ] || [ -L "$_sa_parent" ]; then
        return 0
    fi
    sa_is_absent "$_sa_parent"
}

# Make the backup of the day only once, and print its path.
sa_backup() {
    _day=$(date +%Y%m%d) && [ -n "$_day" ] || return 1
    _backup="$1.bak-$_day"
    [ -e "$_backup" ] || cp -p "$1" "$_backup" || return 1
    printf '%s\n' "$_backup"
}

# Write to a temporary file, then replace. The original file is not broken even if a step fails.
sa_write_atomic() {
    # Create it in the same directory as the file to replace. Do not use outside tools (dirname).
    case $1 in
        */*) _dir=${1%/*} ;;
        *) _dir=. ;;
    esac
    _tmp=$(mktemp "${_dir:-/}/.settings-XXXXXX" 2>/dev/null) && [ -n "$_tmp" ] || return 1
    if { [ ! -e "$1" ] || cp -p "$1" "$_tmp"; } 2>/dev/null \
        && cat "$2" > "$_tmp" 2>/dev/null \
        && mv -f "$_tmp" "$1" 2>/dev/null; then
        return 0
    fi
    rm -f "$_tmp"
    return 1
}

# Run allow.sh check, and print its key: value lines as a JSON object.
# Argument 1 is the path of allow.sh, argument 2 is the kind, and argument 3 is the value. Print {} if it cannot run.
# The shell that runs allow.sh can be changed with SA_SHELL (the tests pass TEST_SHELL).
# The standard error of allow.sh is discarded, because it has much output unrelated to the check, such as warnings
# from cd when resolving paths in places that cannot be read. When the check fails, the result is {}, and the message
# of the hook says that it could not be judged.
sa_check_json() {
    _result=$("${SA_SHELL:-sh}" "$1" check "$2" "$3" 2>/dev/null) || _result=""
    printf '%s' "$_result" | jq -R -s -c '
      split("\n") | map(capture("^(?<key>[a-z_]+): (?<value>.*)$")?) | map({key, value}) | from_entries' 2>/dev/null \
        || printf '{}'
}

# jq definitions used in the messages of the two hooks. Put them before MESSAGE_FILTER.
SA_JQ_MESSAGE_DEFS='
  # Only the first SA_MAX_CHECKS items are checked. When only $done of $total items were checked, print a sentence
  # saying that the other items were not checked (an empty string when all were checked). $noun is a word such as
  # proposal or value.
  def skipped_note($total; $done; $max; $noun):
    if $total > $done then "\n\($total - $done) more \($noun)(s) not judged (limit: \($max))." else "" end;
'

# Check the first SA_MAX_CHECKS items of the JSON array of values to check (argument 2) with allow.sh check, and
# print an array in which the check result is added to each item. Argument 1 is the path of allow.sh. Each item has
# check (the kind used for the check) and value. check is removed from the output, and the other keys are kept as
# they are. A key of an item takes priority over the key of the same name in the check result.
# If the array cannot be read, or the result cannot be built for even one item, return false instead of printing an
# array with missing parts.
sa_check_targets() (
    allow_script=$1
    items=$(printf '%s' "$2" | jq -c --argjson max "$SA_MAX_CHECKS" \
        '.[:$max][] | select(type == "object" and (.check | type) == "string" and (.value | type) == "string")' \
        2>/dev/null) || exit 1
    if [ -z "$items" ]; then
        printf '[]\n'
        exit 0
    fi
    # jq -c prints one item per line.
    check_item() {
        # Take out the kind and the value with one jq run, the kind on line 1 and the value on line 2. Control
        # characters such as NUL can be dropped by command substitution, so the value to check could not be passed
        # exactly. If there are any, make jq fail and return false. With no control characters (including newlines),
        # the output splits into two at the newline. Command substitution drops trailing newlines, so take the value
        # with a dot added after it, then remove the dot.
        _pair=$(printf '%s' "$1" | jq -r 'if (.check + .value) | test("[[:cntrl:]]") then error("control")
            else .check, .value + "." end' 2>/dev/null) || return 1
        case $_pair in
            *"$SA_NL"*) ;;
            *) return 1 ;;
        esac
        _kind=${_pair%%"$SA_NL"*}
        _check_value=${_pair#*"$SA_NL"}
        _check_value=${_check_value%.}
        _parsed=$(sa_check_json "$allow_script" "$_kind" "$_check_value") && [ -n "$_parsed" ] || return 1
        printf '%s' "$_parsed" | jq -c --argjson item "$1" '. + ($item | del(.check))' 2>/dev/null
    }
    checks=$(sa_each "$SA_NL" check_item "$items") || exit 1
    printf '%s\n' "$checks" | jq -s -c . 2>/dev/null
)
