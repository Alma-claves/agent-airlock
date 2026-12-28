#!/bin/sh
# Check whether a sandbox allowance may be added to the user settings of Claude Code, and add it when the user runs
# add in their own shell.
#
# Usage:
#   sh allow.sh check KIND VALUE [--settings PATH] [--home PATH]
#   sh allow.sh add KIND VALUE --reason TEXT [--deny PATTERN]... [--allow PATTERN]...
#                  [--yes] [--dry-run] [--settings PATH] [--home PATH]
#
# KIND:
#   domain      sandbox.network.allowedDomains
#   read        sandbox.filesystem.allowRead
#   write       sandbox.filesystem.allowWrite
#   dir         permissions.additionalDirectories
#   exclude     sandbox.excludedCommands
#   machlookup  sandbox.network.allowMachLookup
#   mcpallow    MCP tools in permissions.allow (mcp__<server>__<tool> or mcp__<server>__*)
#   mcpdeny     MCP tools in permissions.deny (mcp__<server>__<tool>)
#   mcpserver   remote MCP servers in allowedMcpServers (an https:// URL, added in the form {"serverUrl": URL})
#               stdio servers (serverCommand) are not handled, because an exact match of the command and its
#               arguments cannot be received safely in one argument. The user writes them in the settings file directly
#
# Environment variables:
#   SANDBOX_ALLOW_LOG              The file that logs changes. The default is ~/.claude/sandbox-allow.log
#   SANDBOX_ALLOW_EXTRA_PROTECTED  More paths to protect. Paths relative to the home directory, separated by colons
#
# Results:
#   refuse   does not write
#   confirm  writes only when --yes is given
#   ok       writes
#
# The output is key: value lines. check returns exit code 0 whenever it has judged, whatever the result. When it
# cannot judge, it prints no result and returns a non-zero code: 1 when the home path needed for the check cannot be
# read (it has a control character, for example), and 2 for a usage error (a value with a control character, for
# example), when jq is missing, or when the location of the script or lib.sh cannot be read.
# add returns 1 when it refuses and when it cannot write, and 2 for usage errors and the like, the same as check.
set -u
LC_ALL=C
export LC_ALL

# Find the location of the script without outside tools (dirname). If a tool failed, the lib.sh in the working
# directory would be loaded. This runs before lib.sh is loaded, so it cannot be shared: allow.sh, deny-prompt-hook.sh,
# detect-hook.sh, mcp-allow-hook.sh, publish.sh, and apply-list.sh of the mcp-onboard skill have the same code. When
# you change it, change all 6 places.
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
. "$SCRIPT_DIR/lib.sh" || exit 2

CREDENTIAL_PATHS=".ssh:.gnupg:.aws:.azure:.config/gcloud:.config/gh:.docker:.kube:.netrc:.npmrc:.pypirc"
CREDENTIAL_PATHS="$CREDENTIAL_PATHS:.git-credentials:.config/op:Library/Keychains"
CREDENTIAL_PATHS="$CREDENTIAL_PATHS:.okta:.vault-token:.terraformrc:.terraform.d/credentials.tfrc.json"
STARTUP_PATHS=".zshrc:.zshenv:.zprofile:.zlogin:.zlogout:.bashrc:.bash_profile:.bash_login:.bash_logout:.profile:Library/LaunchAgents:.config/autostart:.config/systemd"
# Files that the user shell or tools that run outside the sandbox (such as git) load and that can start code from
# there, and places that are likely to be in PATH.
STARTUP_PATHS="$STARTUP_PATHS:.config/fish:.inputrc:.vimrc:.gitconfig:.config/git:.local/bin"
PROTECTED_PATHS="$CREDENTIAL_PATHS:$STARTUP_PATHS:.claude:.claude.json:${SANDBOX_ALLOW_EXTRA_PROTECTED:-}"
# System places outside the home directory that write and dir refuse (lowercase). Being able to write there would
# allow changing programs and settings that the user or the system runs.
SYSTEM_PATHS="/etc:/private/etc:/usr:/bin:/sbin:/system:/library:/applications:/opt/homebrew:/opt/local"
USAGE_MESSAGE="Usage: allow.sh check|add KIND VALUE [options]"
# The reason when a step used for the check fails.
CANNOT_JUDGE="A step needed for the check failed, so it cannot be verified"

RESULT=""
REASON=""
# The checked value (hosts in lowercase, and values other than paths with spaces removed at both ends). add writes
# this value.
JUDGED_VALUE=""

verdict() {
    RESULT=$1
    REASON=$2
}

key_path() {
    case "$1" in
        domain) printf '%s' '["sandbox","network","allowedDomains"]' ;;
        read) printf '%s' '["sandbox","filesystem","allowRead"]' ;;
        write) printf '%s' '["sandbox","filesystem","allowWrite"]' ;;
        dir) printf '%s' '["permissions","additionalDirectories"]' ;;
        exclude) printf '%s' '["sandbox","excludedCommands"]' ;;
        machlookup) printf '%s' '["sandbox","network","allowMachLookup"]' ;;
        mcpallow) printf '%s' '["permissions","allow"]' ;;
        mcpdeny) printf '%s' '["permissions","deny"]' ;;
        mcpserver) printf '%s' '["allowedMcpServers"]' ;;
        *) return 1 ;;
    esac
}

key_name() {
    key_path "$1" | jq -r 'join(".")'
}

# --- Checks ---------------------------------------------------------------------------------

# Print a protected path (relative to the home directory) as the path under the home directory and as the real path
# of its symlinks, one per line, in lowercase (ASCII letters only). Argument 1 is the home directory, argument 2 is
# that in lowercase, argument 3 is the relative path, and argument 4 is that in lowercase. Lowercasing is done only
# once each for the home directory and the relative path, and for the real path only when it differs from the path
# under the home directory (lowercasing the whole list one character at a time is slow). Return false if the real
# path cannot be resolved or made lowercase.
protected_entry_under() {
    _path="$1/$3"
    _real=$(sa_resolve "$_path") && [ -n "$_real" ] || return 1
    printf '%s\n' "$2/$4" || return 1
    [ "$_real" != "$_path" ] || return 0
    _real_lower=$(sa_lower "$_real") && [ -n "$_real_lower" ] || return 1
    printf '%s\n' "$_real_lower"
}

# Print one protected path under each of HOME_DIR and REAL_HOME. If the two are the same, print it only once.
# Prepare HOME_LOWER and REAL_HOME_LOWER first (prepare_protected).
protected_entry() {
    _rel_lower=$(sa_lower "$1") && [ -n "$_rel_lower" ] || return 1
    protected_entry_under "$HOME_DIR" "$HOME_LOWER" "$1" "$_rel_lower" || return 1
    [ "$REAL_HOME" = "$HOME_DIR" ] || protected_entry_under "$REAL_HOME" "$REAL_HOME_LOWER" "$1" "$_rel_lower"
}

# Print the list of protected paths in lowercase. If even one cannot be built, return false, so that no check runs
# on a partial list.
protected_list() {
    sa_each : protected_entry "$PROTECTED_PATHS"
}

# Prepare the list of protected paths (PROTECTED_LIST) and the home directory and its real path in lowercase
# (HOME_LOWER, REAL_HOME_LOWER). For how case is handled, see the explanation of sa_lower in lib.sh. If they cannot
# be prepared, set refuse with verdict and return false.
prepare_protected() {
    if [ -z "$REAL_HOME" ]; then
        verdict refuse "Cannot resolve the symlinks of the home directory"
        return 1
    fi
    if ! HOME_LOWER=$(sa_lower "$HOME_DIR") || [ -z "$HOME_LOWER" ] \
        || ! REAL_HOME_LOWER=$(sa_lower "$REAL_HOME") || [ -z "$REAL_HOME_LOWER" ]; then
        verdict refuse "$CANNOT_JUDGE"
        return 1
    fi
    if ! PROTECTED_LIST=$(protected_list) || [ -z "$PROTECTED_LIST" ]; then
        verdict refuse "Cannot build the list of protected paths"
        return 1
    fi
    # If a protected path has a character outside ASCII, the overlap comparison cannot be verified. The list is built
    # from the home directory and its real path, so a home path with a character outside ASCII is also refused here.
    # Lowercasing does not change bytes outside ASCII, so the lowercase list is checked.
    if ! sa_each "$SA_NL" sa_is_printable_ascii "$PROTECTED_LIST"; then
        verdict refuse "A protected path (including the home directory and its real path) has a character outside printable ASCII, so overlap cannot be ruled out"
        return 1
    fi
}

# Return true if argument 1 (a lowercase path) overlaps a protected path (PROTECTED_LIST). If the list is empty,
# treat it as not built and return true (sa_each of lib.sh returns false for an empty list).
touches_protected() (
    target=$1
    is_apart() {
        ! sa_is_within "$target" "$1" && ! sa_is_within "$1" "$target"
    }
    ! sa_each "$SA_NL" is_apart "$PROTECTED_LIST"
)

# Return true if the path in argument 1 overlaps any of SYSTEM_PATHS (is inside it or contains it). Also return true
# if it cannot be made lowercase.
touches_system() (
    target=$(sa_lower "$1") && [ -n "$target" ] || exit 0
    is_apart() {
        ! sa_is_within "$target" "$1" && ! sa_is_within "$1" "$target"
    }
    ! sa_each : is_apart "$SYSTEM_PATHS"
)

# Examine the path in argument 1. To refuse it, set RESULT and REASON to refuse with verdict and return true. Also
# refuse when a step of the examination fails.
path_is_refused() {
    if ! lowered=$(sa_lower "$1") || [ -z "$lowered" ]; then
        verdict refuse "$CANNOT_JUDGE"
        return 0
    fi
    if touches_protected "$lowered"; then
        verdict refuse "Touches credentials, startup files, or Claude Code settings ($1)"
        return 0
    fi
    for home in "$HOME_LOWER" "$REAL_HOME_LOWER"; do
        if sa_is_within "$home" "$lowered"; then
            verdict refuse "Too broad (the whole home directory or a parent of it)"
            return 0
        fi
    done
    return 1
}

# Check how the path to be checked is written, and put it with ~ expanded in EXPANDED. If it is not written
# correctly, set refuse with verdict and return false.
expand_path() {
    case "$1" in
        *\** | *\?* | *\[* | *\]* | *\{* | *\}*)
            verdict refuse "Wildcards are not allowed in a path"
            return 1
            ;;
    esac
    case "/$1/" in
        */../*)
            verdict refuse ".. is not allowed in a path"
            return 1
            ;;
    esac
    # For a value with a character that could be expanded or with spaces at either end, how Claude Code reads it has
    # not been verified, so overlap with protected paths cannot be verified (the same set as the prompt hook.
    # sa_is_unreproducible of lib.sh).
    if sa_is_unreproducible "$1"; then
        verdict refuse "The path has a character that could be expanded (\$ % \` \\) or surrounding spaces, so overlap with protected paths cannot be ruled out"
        return 1
    fi
    case "$1" in
        "~") EXPANDED=$HOME_DIR ;;
        "~/"*) EXPANDED="$HOME_DIR/${1#"~/"}" ;;
        /*) EXPANDED=$1 ;;
        *)
            verdict refuse "Write an absolute path starting with / or a home path starting with ~/"
            return 1
            ;;
    esac
}

judge_path() {
    expand_path "$2" || return
    if ! normalized=$(sa_normalize "$EXPANDED") || [ -z "$normalized" ]; then
        verdict refuse "$CANNOT_JUDGE"
        return
    fi
    if ! resolved=$(sa_resolve "$EXPANDED") || [ -z "$resolved" ]; then
        verdict refuse "Cannot resolve the symlinks"
        return
    fi
    # If the path to check has a character outside ASCII, the overlap comparison with protected paths cannot be
    # verified (see the explanation of sa_lower in lib.sh).
    if ! sa_is_printable_ascii "$normalized" || ! sa_is_printable_ascii "$resolved"; then
        verdict refuse "The path has a character outside printable ASCII, so overlap with protected paths cannot be ruled out"
        return
    fi
    # A path under /System/Volumes/Data points to the same place as one under /, written differently
    # (sa_is_data_volume_alias of lib.sh).
    if sa_is_data_volume_alias "$normalized" || sa_is_data_volume_alias "$resolved"; then
        verdict refuse "Paths under /System/Volumes/Data are aliases of paths under /, so overlap with protected paths cannot be ruled out. Write the path under /"
        return
    fi
    prepare_protected || return
    for candidate in "$normalized" "$resolved"; do
        path_is_refused "$candidate" && return
        if [ "$1" != read ] && touches_system "$candidate"; then
            verdict refuse "Touches a system location (${candidate}). Write access would allow replacing programs and settings that you or the system run"
            return
        fi
    done
    if [ "$1" = dir ]; then
        verdict confirm "Sandboxed commands can also write to an added directory. If reading is enough, add it with read"
    else
        verdict ok "Matches nothing that is refused"
    fi
}

is_valid_host() {
    case "$1" in
        "" | *[!a-z0-9.-]* | .* | *. | *..* | -* | *- | *.-* | *-.*) return 1 ;;
    esac
    return 0
}

judge_domain() {
    if ! host=$(sa_trim "$1") || ! host=$(sa_lower "$host"); then
        verdict refuse "$CANNOT_JUDGE"
        return
    fi
    JUDGED_VALUE=$host
    case "$host" in
        *://* | */* | *:*)
            verdict refuse "Write only the host name (no scheme, path, or port)"
            return
            ;;
        "" | "*")
            verdict refuse "Would allow every host"
            return
            ;;
        localhost)
            verdict refuse "localhost is controlled by allowLocalBinding"
            return
            ;;
        *[!0-9.]*) ;;
        *)
            verdict refuse "Write a host name, not an IP address"
            return
            ;;
    esac
    name=${host#"*."}
    if ! is_valid_host "$name"; then
        verdict refuse "Not a valid host name (a wildcard is allowed only as a leading *.)"
        return
    fi
    if [ "${name%.*}" = "$name" ] && [ "$name" = "$host" ]; then
        verdict refuse "A name without a dot can resolve to an internal host through the search domain"
        return
    fi
    last_label=${name##*.}
    case "$last_label" in
        localhost)
            verdict refuse "localhost is controlled by allowLocalBinding"
            return
            ;;
        internal | local | localdomain | lan | home | intranet | corp | arpa)
            verdict refuse "An internal name (.${last_label}) can point to cloud metadata or a private host"
            return
            ;;
        0x*)
            verdict refuse "Write a host name, not an IP address"
            return
            ;;
        *[!0-9]*) ;;
        *)
            verdict refuse "Write a host name, not an IP address"
            return
            ;;
    esac
    if [ "$name" = "$host" ]; then
        verdict ok "Matches nothing that is refused"
    elif [ "${name%.*}" = "$name" ]; then
        verdict refuse "*.$name would allow a whole top-level domain"
    elif is_shared_hosting "$name"; then
        verdict confirm "Allows every subdomain of $name. Anyone can get a subdomain on this shared hosting, so it can be used to leak data"
    else
        verdict confirm "Allows every subdomain of $name"
    fi
}

# Return true if argument 1 (a lowercase host name) is the name of a shared hosting service where anyone can have a
# subdomain, or is under it.
is_shared_hosting() {
    case "$1" in
        github.io | *.github.io | githubusercontent.com | *.githubusercontent.com | vercel.app | *.vercel.app \
            | netlify.app | *.netlify.app | pages.dev | *.pages.dev | workers.dev | *.workers.dev \
            | herokuapp.com | *.herokuapp.com | web.app | *.web.app | firebaseapp.com | *.firebaseapp.com \
            | azurewebsites.net | *.azurewebsites.net | cloudfront.net | *.cloudfront.net \
            | amazonaws.com | *.amazonaws.com | blob.core.windows.net | *.blob.core.windows.net \
            | glitch.me | *.glitch.me | onrender.com | *.onrender.com | fly.dev | *.fly.dev \
            | ngrok.io | *.ngrok.io | ngrok-free.app | *.ngrok-free.app | trycloudflare.com | *.trycloudflare.com)
            return 0
            ;;
    esac
    return 1
}

is_interpreter() {
    case "$1" in
        bash | sh | zsh | dash | ksh | csh | tcsh | fish | pwsh | busybox)
            return 0
            ;;
        python | python3 | node | nodejs | npx | bun | deno | ruby | perl | php | lua | osascript)
            return 0
            ;;
        env | sudo | su | doas | exec | eval | command | nohup | time | nice | timeout | watch)
            return 0
            ;;
        xargs | find | awk | gawk | sed | ssh | open)
            return 0
            ;;
        python[0-9]* | ruby[0-9]* | perl[0-9]* | node[0-9]* | php[0-9]*)
            case "$1" in
                *[0-9.]) return 0 ;;
            esac
            ;;
    esac
    return 1
}

# Return true if the command name in argument 1 is a tool that can run steps from config files or build definitions
# in the working directory.
runs_project_code() {
    case "$1" in
        make | gmake | cmake | npm | yarn | pnpm | git | java | mvn | gradle | cargo | go | rake | bundle | pip | pip3 | uv | poetry | tox)
            return 0
            ;;
    esac
    return 1
}

judge_exclude() {
    if ! pattern=$(sa_trim "$1"); then
        verdict refuse "$CANNOT_JUDGE"
        return
    fi
    JUDGED_VALUE=$pattern
    # macOS treats ſ (U+017F) as the same name as s, so for a command name with a character outside ASCII, it cannot
    # be verified whether it is an interpreter (see the explanation of sa_lower in lib.sh).
    if ! sa_is_printable_ascii "$pattern"; then
        verdict refuse "The pattern has a character outside printable ASCII, so the command cannot be identified"
        return
    fi
    case "$pattern" in
        "" | "*")
            verdict refuse "Would run every command outside the sandbox"
            return
            ;;
        *\'* | *\"* | *\`* | *\$* | *\;* | *\|* | *\&* | *\<* | *\>* | *\(* | *\)* | *\\*)
            verdict refuse "Not readable as a command pattern (do not use quotes or shell symbols)"
            return
            ;;
    esac
    first=${pattern%% *}
    if ! command_name=$(sa_lower "${first##*/}"); then
        verdict refuse "$CANNOT_JUDGE"
        return
    fi
    case "$first" in
        *\** | *\?* | *\[* | *\]* | *\{* | *\}*)
            verdict refuse "Wildcards are not allowed in the command name"
            return
            ;;
        *=*)
            verdict refuse "Do not start with an environment variable"
            return
            ;;
    esac
    if [ -z "$command_name" ]; then
        verdict refuse "Not readable as a command pattern"
        return
    fi
    if is_interpreter "$command_name"; then
        verdict refuse "$command_name can run anything, so it must stay inside the sandbox"
        return
    fi
    case "$first" in
        */*)
            verdict confirm "$first is a file given by path. If it is in a writable place such as the working directory, a sandboxed command could rewrite it and then run it outside the sandbox. Check that it cannot be rewritten"
            return
            ;;
    esac
    if runs_project_code "$command_name"; then
        verdict confirm "$command_name runs steps written in config or build files of the working directory, so those steps would also run outside the sandbox"
        return
    fi
    # A command that runs outside the sandbox has no file or network limits. Tools whose host can be changed by
    # arguments (such as curl) and tools that can start other programs (such as vim and tar) are too many to list,
    # so a command that is not in the list does not get ok either.
    verdict confirm "$command_name would run outside the sandbox with no file or network limits. Check that its arguments cannot change the destination or start other programs. Put write and publish operations in --deny and the rest in --allow"
}

judge_machlookup() {
    if ! name=$(sa_trim "$1"); then
        verdict refuse "$CANNOT_JUDGE"
        return
    fi
    JUDGED_VALUE=$name
    case "$name" in
        *.*) ;;
        *)
            verdict refuse "Write one service name such as com.apple.trustd.agent"
            return
            ;;
    esac
    case "$name" in
        *[!A-Za-z0-9.-]* | .* | *. | *..* | -* | *.-*)
            verdict refuse "Write one service name such as com.apple.trustd.agent (no wildcards)"
            return
            ;;
    esac
    verdict confirm "The sandbox cannot limit what $name does"
}

# --- MCP ------------------------------------------------------------------------------------

MCP_FORM_REFUSAL="Write one MCP tool as mcp__<server>__<tool> or mcp__<server>__* (names use only letters, digits, _ . and -; no mcp__*, mcp__<server>, wildcards inside a name, parentheses, or spaces)"

# If argument 1 has a form accepted as an MCP tool rule, print full for a full name or server for all tools of a
# server, and return true. Return false for other forms. Only forms that MATCH_FILTER of mcp-allow-hook.sh counts and
# whose names have only letters, digits, and _ . - are accepted (so that forms the hook does not count cannot be
# added). The server name runs up to the first __ after mcp__.
mcp_rule_form() {
    case "$1" in
        mcp__*) ;;
        *) return 1 ;;
    esac
    _mcp_rest=${1#mcp__}
    case "$_mcp_rest" in
        *__*) ;;
        *) return 1 ;;
    esac
    _mcp_server=${_mcp_rest%%__*}
    _mcp_tool=${_mcp_rest#*__}
    [ -n "$_mcp_server" ] && [ -n "$_mcp_tool" ] || return 1
    case "$_mcp_server" in
        *[!A-Za-z0-9_.-]*) return 1 ;;
    esac
    if [ "$_mcp_tool" = "*" ]; then
        printf server
        return 0
    fi
    case "$_mcp_tool" in
        *[!A-Za-z0-9_.-]*) return 1 ;;
    esac
    printf full
}

# Print the result of examining the item of the settings file at argument 1 (an array of JSON path parts) with the
# jq expression in argument 2. The expression receives the value of the item (null when it is missing) and can use
# argument 3 as $value. If the settings file does not exist, print the result for null. If it cannot be read (when
# run from inside the sandbox, for example) or it cannot be verified whether it exists, print unknown. If it can be
# read but is not JSON, or if the expression fails, return false (cannot be judged).
setting_query() {
    if [ ! -e "$SETTINGS" ]; then
        if sa_is_absent "$SETTINGS"; then
            jq -rn --arg value "${3:-}" "null | $2" 2>/dev/null
            return
        fi
        printf unknown
        return 0
    fi
    if ! cat "$SETTINGS" >/dev/null 2>&1; then
        printf unknown
        return 0
    fi
    jq -r --argjson key "$1" --arg value "${3:-}" "getpath(\$key) | $2" "$SETTINGS" 2>/dev/null
}

judge_mcpallow() {
    JUDGED_VALUE=$1
    if ! form=$(mcp_rule_form "$1"); then
        verdict refuse "$MCP_FORM_REFUSAL"
        return
    fi
    if ! in_deny=$(setting_query '["permissions","deny"]' \
        'if . == null then "no" elif type == "array" then (if any(.[]; . == $value) then "yes" else "no" end) else error("not an array") end' "$1"); then
        verdict refuse "$CANNOT_JUDGE"
        return
    fi
    case "$in_deny" in
        yes)
            verdict refuse "The same name is already in permissions.deny. deny is evaluated before allow, so adding it to allow has no effect. The user decides in the settings file whether to remove it from deny"
            return
            ;;
        no) deny_note="" ;;
        unknown) deny_note=". Could not read the settings to see whether the same name is in permissions.deny (add will check)" ;;
        *)
            verdict refuse "$CANNOT_JUDGE"
            return
            ;;
    esac
    if [ "$form" = server ]; then
        # mcp_rule_form runs in a command substitution (a subshell), so the server name is taken out here.
        server=${1#mcp__}
        server=${server%%__*}
        verdict confirm "Lets every tool of server ${server} run without approval, including write tools the server adds later. Use it only after checking on the server side that there are no write tools (docs/allowance-flow.md, 7.4)${deny_note}"
        return
    fi
    verdict confirm "Before adding $1, check its description in /mcp to be sure it only reads. Add a tool that changes anything with mcpdeny instead${deny_note}"
}

judge_mcpdeny() {
    JUDGED_VALUE=$1
    if ! form=$(mcp_rule_form "$1"); then
        verdict refuse "$MCP_FORM_REFUSAL"
        return
    fi
    if [ "$form" = server ]; then
        verdict refuse "Denying a whole server would also block the read tools you allowed (docs/sandbox-rules.md, principle 16). Add each tool that changes anything by its full name"
        return
    fi
    verdict ok "This narrows access. Calls to $1 will be denied, and the user does that work in the service itself"
}

judge_mcpserver() {
    url=$1
    JUDGED_VALUE=$url
    if ! sa_is_printable_ascii "$url"; then
        verdict refuse "The URL has a character outside printable ASCII"
        return
    fi
    case "$url" in
        *" "* | *\'* | *\"* | *\`* | *\\* | *\$* | *\<* | *\>* | *\{* | *\}* | *\|*)
            verdict refuse "Do not use spaces, quotes, or the symbols \` \\ \$ < > { } | in the URL"
            return
            ;;
        https://*) ;;
        *)
            verdict refuse "Only remote server URLs starting with https:// are accepted. http:// is not encrypted, and another program on the machine could listen on a localhost port. For a stdio server (serverCommand), the user edits the settings file directly"
            return
            ;;
    esac
    host=${url#https://}
    host=${host%%/*}
    case "$host" in
        "" | "*" | *@*)
            verdict refuse "The host in the URL must not be only a wildcard and must not include user information (@)"
            return
            ;;
    esac
    # After all leading *. are removed, if the name without the port has no dot, it matches a whole top-level domain
    # (the same as *.TLD for domain). A name of wildcards only, such as *.*, is also refused as a name with no dot.
    name=$host
    while :; do
        case "$name" in
            \*.*) name=${name#\*.} ;;
            *) break ;;
        esac
    done
    name=${name%%:*}
    case "$name" in
        *.*) ;;
        *)
            verdict refuse "$host matches a whole top-level domain or every host"
            return
            ;;
    esac
    if ! count=$(setting_query '["allowedMcpServers"]' \
        'if . == null then 0 elif type == "array" then length else error("not an array") end'); then
        verdict refuse "$CANNOT_JUDGE"
        return
    fi
    case "$count" in
        0) list_note="allowedMcpServers is missing or empty, so once this is added every other MCP server stops connecting. Add the other servers you use as well" ;;
        unknown) list_note="Could not read the settings to see whether allowedMcpServers exists. If it does not, or is empty, every other MCP server stops connecting once this is added. Add the other servers you use as well" ;;
        *[!0-9]* | "")
            verdict refuse "$CANNOT_JUDGE"
            return
            ;;
        *) list_note="Adds this server to the ${count} already in allowedMcpServers" ;;
    esac
    case "$url" in
        *\**) range_note="* matches any text, so every URL that matches $url can be used. " ;;
        *) range_note="" ;;
    esac
    verdict confirm "Allows connecting to the MCP server at $url. ${range_note}${list_note}"
}

# Check, and put the results in RESULT, REASON, and JUDGED_VALUE. If the check function returns without setting a
# result, set refuse.
# The value to write is the checked value itself, so the value is not built again after the check.
judge() {
    RESULT=""
    REASON=""
    JUDGED_VALUE=$2
    case "$1" in
        read | write | dir) judge_path "$1" "$2" ;;
        domain) judge_domain "$2" ;;
        exclude) judge_exclude "$2" ;;
        machlookup) judge_machlookup "$2" ;;
        mcpallow) judge_mcpallow "$2" ;;
        mcpdeny) judge_mcpdeny "$2" ;;
        mcpserver) judge_mcpserver "$2" ;;
    esac
    case "$RESULT" in
        ok | confirm | refuse) ;;
        *) verdict refuse "$CANNOT_JUDGE" ;;
    esac
}

# --- check ----------------------------------------------------------------------------------

# Print the JSON of the item to write. For mcpserver it is {"serverUrl": value}, otherwise the value as a string.
setting_item() {
    if [ "$KIND" = mcpserver ]; then
        jq -cn --arg value "$JUDGED_VALUE" '{serverUrl: $value}'
    else
        jq -cn --arg value "$JUDGED_VALUE" '$value'
    fi
}

present_in_settings() {
    # For mcpserver, decide by whether an item with the same serverUrl exists.
    answer=$(jq -r --arg value "$JUDGED_VALUE" --arg kind "$KIND" --argjson key "$(key_path "$KIND")" '
        getpath($key) | if type == "array" then
                          (if $kind == "mcpserver" then any(.[]; type == "object" and .serverUrl == $value)
                           else any(.[]; . == $value) end)
                        elif . == null then false
                        else error("not an array") end' "$SETTINGS" 2>/dev/null) || answer=""
    case "$answer" in
        true) printf 'yes' ;;
        false) printf 'no' ;;
        *) printf 'unknown' ;;
    esac
}

script_display_path() {
    script="$SCRIPT_DIR/allow.sh"
    for home in "$REAL_HOME" "$HOME_DIR"; do
        [ -n "$home" ] || continue
        case "$script" in
            "$home"/*)
                printf '~/%s' "$(sa_quote "${script#"$home"/}")"
                return
                ;;
        esac
    done
    sa_quote "$script"
}

add_command() {
    printf 'sh %s add %s %s --reason %s' "$(script_display_path)" "$KIND" "$(sa_quote "$VALUE")" "$(sa_quote '<reason>')"
    if [ "$KIND" = exclude ]; then
        printf ' --deny %s --allow %s' "$(sa_quote '<pattern to deny>')" "$(sa_quote '<pattern to allow>')"
    fi
    if [ "$RESULT" = confirm ]; then
        printf ' --yes'
    fi
}

run_check() {
    judge "$KIND" "$VALUE"
    sa_out kind "$KIND"
    sa_out value "$VALUE"
    sa_out result "$RESULT"
    sa_out reason "$REASON"
    sa_out present "$(present_in_settings)"
    if [ "$RESULT" != refuse ]; then
        sa_out command "$(add_command)"
    fi
    return 0
}

# --- add ------------------------------------------------------------------------------------

permission_rule() {
    rule=$(sa_trim "$1") || return 1
    case "$rule" in
        [A-Za-z]*\(*\)) printf '%s' "$rule" ;;
        *) printf 'Bash(%s)' "$rule" ;;
    esac
}

# Validate the --deny and --allow rules. If there is a problem, put the reason in RULE_ERROR.
check_rule() {
    case "$2" in
        Bash\(*\)) ;;
        *)
            RULE_ERROR="$1 takes a Bash(...) rule or a command pattern: $2"
            return
            ;;
    esac
    body=${2#Bash(}
    if ! body=$(sa_trim "${body%)}"); then
        RULE_ERROR="cannot read the $1 rule (${CANNOT_JUDGE}): $2"
        return
    fi
    # For a rule with a character outside ASCII, it cannot be verified whether Claude Code matches it to real
    # commands. With --deny, excludedCommands would be written together with a rule that has no effect, so refuse.
    if ! sa_is_printable_ascii "$body"; then
        RULE_ERROR="the $1 rule has a character outside printable ASCII, so it cannot be verified to match: $2"
        return
    fi
    case "$body" in
        "" | "*")
            RULE_ERROR="the $1 rule is too broad: $2"
            return
            ;;
    esac
    if [ "$1" = --allow ]; then
        judge_exclude "$body"
        if [ "$RESULT" = refuse ]; then
            RULE_ERROR="this rule cannot be used with $1 (${REASON}): $2"
            return
        fi
        # --allow is limited to operations of the command that goes outside with it. Do not let an unrelated broad
        # rule (such as Bash(rm *)) slip into permissions.allow along with the addition to exclude.
        if [ "$KIND" = exclude ]; then
            if ! excluded=$(sa_trim "$VALUE"); then
                RULE_ERROR="cannot compare the $1 rule with the command that runs outside the sandbox (${CANNOT_JUDGE}): $2"
                return
            fi
            prefix=${excluded%" *"}
            case "$body" in
                "$prefix" | "$prefix "*) ;;
                *)
                    RULE_ERROR="$1 takes only operations of the command that runs outside the sandbox (${excluded}): $2"
                    return
                    ;;
            esac
        fi
    fi
}

json_append() {
    printf '%s' "$1" | jq -c --arg item "$2" '. + [$item]'
}

# If there is a reason not to write, print it and return false. Otherwise print nothing and return true. Even if
# printing the reason fails, return false, so nothing is written.
refusal_reason() {
    if [ "$RESULT" = refuse ]; then
        printf '%s' "$REASON"
    elif [ "$RESULT" = confirm ] && [ "$YES" -eq 0 ]; then
        printf 'Needs confirmation (%s). Add --yes to write it' "$REASON"
    elif [ -n "$RULE_ERROR" ]; then
        printf '%s' "$RULE_ERROR"
    elif [ "$KIND" != exclude ] && { [ "$DENY_RULES" != '[]' ] || [ "$ALLOW_RULES" != '[]' ]; }; then
        printf -- '--deny and --allow can be used only with exclude'
    elif [ "$HAS_ASK" -eq 1 ]; then
        printf 'No rule that asks for approval can be added (the only one is for run-approved.sh, in the base settings). Put operations to block in --deny and operations to run without approval in --allow'
    elif [ "$KIND" = exclude ] && [ "$DENY_RULES" = '[]' ]; then
        printf 'For a command that runs outside the sandbox, name the operations to block with --deny'
    elif [ -z "$(sa_trim "$REASON_TEXT")" ]; then
        printf -- 'Say what it is for with --reason'
    else
        return 0
    fi
    return 1
}

UPDATE_FILTER='
  def add_value($path; $value):
    getpath($path) as $current
    | if $current == null then setpath($path; [$value])
      elif ($current | type) != "array" then error(($path | join(".")) + " is not an array")
      elif any($current[]; . == $value) then .
      else setpath($path; $current + [$value])
      end;
  add_value($key; $item)
  | reduce $deny[] as $rule (.; add_value(["permissions", "deny"]; $rule))
  | reduce $allow[] as $rule (.; add_value(["permissions", "allow"]; $rule))'

prepare_change() {
    CANNOT_READ="cannot read $SETTINGS. Check that it exists and run this in your own terminal (outside the sandbox)"
    cat "$SETTINGS" > "$BEFORE_RAW" 2>/dev/null || sa_die "$CANNOT_READ"
    jq -e 'type == "object"' "$BEFORE_RAW" >/dev/null 2>&1 \
        || sa_die "$SETTINGS is not a JSON object"
    jq . "$BEFORE_RAW" > "$BEFORE" 2>/dev/null || sa_die "cannot format $SETTINGS"
    item=$(setting_item) && [ -n "$item" ] || sa_die "cannot build the value to write to $SETTINGS"
    jq --argjson item "$item" --argjson key "$(key_path "$KIND")" \
        --argjson deny "$DENY_RULES" --argjson allow "$ALLOW_RULES" \
        "$UPDATE_FILTER" "$BEFORE_RAW" > "$AFTER" 2>"$WORK_DIR/error" \
        || sa_die "cannot update $SETTINGS ($(cat "$WORK_DIR/error"))"
}

write_change() {
    # If the settings file is a symlink, write to its real path to keep the link.
    target=$(sa_resolve "$SETTINGS") && [ -n "$target" ] || sa_die "cannot resolve the symlinks of $SETTINGS"
    if ! backup=$(sa_backup "$target") || [ -z "$backup" ]; then
        sa_die "cannot back up $target. Run this in your own terminal (outside the sandbox)"
    fi
    sa_out backup "$backup"
    sa_write_atomic "$target" "$AFTER" \
        || sa_die "cannot write to $target. Run this in your own terminal (outside the sandbox)"
    if ! jq empty "$target" 2>/dev/null; then
        if sa_write_atomic "$target" "$BEFORE_RAW"; then
            sa_die "the write could not be verified, so the file was restored"
        fi
        sa_die "the write could not be verified and the file could not be restored. Restore it from the backup (${backup}). The backup holds the content before the first write of the day, without values added later that day"
    fi
    sa_out written yes
}

# Build a log line. Return false if the date or the name of the setting cannot be built. The value of --reason
# has no control characters (parse_options).
change_record() {
    _day=$(date +%Y-%m-%d) && [ -n "$_day" ] || return 1
    _key=$(key_name "$KIND") && [ -n "$_key" ] || return 1
    _reason=$(sa_trim "$REASON_TEXT") || return 1
    printf '%s\t%s\t%s\t%s\tdeny=%s\tallow=%s' "$_day" "$_key" "$JUDGED_VALUE" "$_reason" "$DENY_RULES" "$ALLOW_RULES"
}

record_change() {
    log=${SANDBOX_ALLOW_LOG:-$HOME_DIR/.claude/sandbox-allow.log}
    if ! text=$(change_record); then
        sa_out log_written no
        sa_out warning "could not build the log line. Added $JUDGED_VALUE to $(key_path "$KIND") (--reason: ${REASON_TEXT})"
        return
    fi
    if (printf '%s\n' "$text" >> "$log") 2>/dev/null; then
        sa_out log_written yes
    else
        sa_out log_written no
        sa_out warning "could not write to $log. The line was: $text"
    fi
}

run_add() {
    judge "$KIND" "$VALUE"
    sa_out kind "$KIND"
    sa_out value "$VALUE"
    sa_out result "$RESULT"
    if ! reason=$(refusal_reason); then
        sa_out written no
        sa_out reason "$reason"
        return 1
    fi

    WORK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/sandbox-allow.XXXXXX") || sa_die "cannot create a temporary directory"
    trap 'rm -rf "$WORK_DIR"' EXIT
    BEFORE_RAW="$WORK_DIR/raw"
    BEFORE="$WORK_DIR/before"
    AFTER="$WORK_DIR/after"
    prepare_change

    # cmp returns 0 if the files are the same, 1 if they differ, and 2 if they cannot be compared.
    cmp -s "$BEFORE" "$AFTER"
    case $? in
        0)
            sa_out already_present yes
            sa_out written no
            return 0
            ;;
        1) ;;
        *) sa_die "cannot compare $SETTINGS before and after the change" ;;
    esac
    sa_out already_present no
    # diff returns 1 if the files differ. 2 or more means a failure.
    diff -u "$BEFORE" "$AFTER" > "$WORK_DIR/diff"
    [ "$?" -le 1 ] || sa_die "cannot build the diff of $SETTINGS"
    printf 'diff:\n'
    sed -e '1,2d' -e 's/^/  /' "$WORK_DIR/diff" || sa_die "cannot show the diff of $SETTINGS"
    if [ "$DRY_RUN" -eq 1 ]; then
        sa_out written "no (dry run)"
        return 0
    fi
    write_change
    record_change
}

# --- Arguments ------------------------------------------------------------------------------

usage_error() {
    sa_die "$1
$USAGE_MESSAGE" 2
}

parse_options() {
    while [ $# -gt 0 ]; do
        case "$1" in
            --settings | --home | --reason | --deny | --allow | --ask)
                [ $# -ge 2 ] || usage_error "$1 needs a value"
                ! sa_has_control "$2" || usage_error "the value of $1 has a control character"
                case "$1" in
                    --settings) SETTINGS=$2 ;;
                    --home) HOME_DIR=$2 ;;
                    --reason) REASON_TEXT=$2 ;;
                    --deny | --allow)
                        rule=$(permission_rule "$2") || sa_die "cannot read the $1 rule (${CANNOT_JUDGE})"
                        check_rule "$1" "$rule"
                        if [ "$1" = --deny ]; then
                            DENY_RULES=$(json_append "$DENY_RULES" "$rule") || sa_die "cannot add the $1 rule"
                        else
                            ALLOW_RULES=$(json_append "$ALLOW_RULES" "$rule") || sa_die "cannot add the $1 rule"
                        fi
                        ;;
                    --ask) HAS_ASK=1 ;;
                esac
                shift 2
                ;;
            --yes) YES=1; shift ;;
            --dry-run) DRY_RUN=1; shift ;;
            *) usage_error "unknown argument: $1" ;;
        esac
    done
}

main() {
    [ $# -ge 3 ] || usage_error "missing arguments"
    COMMAND=$1
    KIND=$2
    VALUE=$3
    shift 3
    case "$COMMAND" in
        check | add) ;;
        *) usage_error "unknown command: $COMMAND" ;;
    esac
    key_path "$KIND" >/dev/null || usage_error "unknown kind: $KIND"
    ! sa_has_control "$VALUE" || usage_error "the value has a control character"
    command -v jq >/dev/null 2>&1 || sa_die "jq was not found" 2

    HOME_DIR=${HOME:-}
    SETTINGS=""
    REASON_TEXT=""
    DENY_RULES='[]'
    ALLOW_RULES='[]'
    HAS_ASK=0
    RULE_ERROR=""
    YES=0
    DRY_RUN=0
    parse_options "$@"

    ! sa_has_control "$HOME_DIR" || sa_die "the home directory path has a control character"
    HOME_DIR=$(sa_normalize "$HOME_DIR") && [ -n "$HOME_DIR" ] || sa_die "cannot read the home directory path"
    # If it cannot be resolved, leave it empty. The path check then gives refuse (judge_path).
    REAL_HOME=$(sa_resolve "$HOME_DIR") || REAL_HOME=""
    SETTINGS=${SETTINGS:-$HOME_DIR/.claude/settings.json}
    if [ "$COMMAND" = check ]; then
        run_check
    else
        run_add
    fi
}

main "$@"
