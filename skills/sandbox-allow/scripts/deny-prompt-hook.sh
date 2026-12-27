#!/bin/sh
# A PermissionRequest hook. Just before Bash shows an approval prompt in auto mode, it returns allow or deny in place
# of the prompt. The only prompt it leaves alone is the one for run-approved.sh.
#
# Apart from run-approved.sh, an operation either runs without approval or cannot run. The hook does not receive the
# reason for the prompt, so it allows only a simple command of the form
# sh|bash|python3 ~/.claude/skills/<name>/scripts/<file> [args...] that runs inside the sandbox, and denies everything
# else. For a simple call of run-approved.sh by its path, it returns nothing, and the user decides in the prompt. It
# never allows run-approved.sh, in any form. In other modes the prompt is the normal way to confirm, so the hook
# returns nothing.
#
# The table in 4.5 of docs/architecture.md in the repository is the source of truth for the conditions to allow and
# their reasons. The conditions are written only in that table and are not copied here. If any one of them cannot be
# confirmed, the hook does not allow.
# The settings it reads are the user settings, .claude/settings.json and .claude/settings.local.json in the project
# root (CLAUDE_PROJECT_DIR) and in the cwd, and the managed settings (managed-settings.json and
# managed-settings.d/*.json).
# The values it reads from the settings are enabled, failIfUnavailable, allowUnsandboxedCommands, excludedCommands,
# filesystem.allowWrite, and filesystem.denyWrite of sandbox, and additionalDirectories, allow (the rules of tools that
# edit files, such as Edit), and deny of permissions. It also checks the PATH used to find the interpreter.
# When SANDBOX_ALLOW_EXTRA_MANAGED_DIR is set, the hook also reads the managed settings under it (for tests). This only
# adds settings to read. It never loosens the conditions to allow.
# When Claude Code suggests adding a directory (permission_suggestions in the input), the hook checks that directory
# with allow.sh check dir and adds the result to the denial message. The check only reads settings files. It does not
# write anything or use the network.
# When jq is missing or the input is invalid, the hook also returns nothing, and Claude Code behaves as usual. If the
# hook cannot build the denial message after it knows that the input is a Bash prompt in auto mode, it returns a deny
# with a fixed message. It always exits with code 0.

command -v jq >/dev/null 2>&1 || exit 0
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
        [ -f "./$0" ] || exit 0
        SCRIPT_DIR=.
        ;;
esac
SCRIPT_DIR=$(CDPATH='' cd -- "${SCRIPT_DIR:-/}" && pwd -P) && [ -n "$SCRIPT_DIR" ] || exit 0
ALLOW_SCRIPT="$SCRIPT_DIR/allow.sh"
# lib.sh is used only for the check. When it is missing, the hook skips the check and returns only the guidance.
HAS_LIB=no
# Loading an unreadable lib.sh stops the shell, and the hook returns nothing. Load it only when it is readable.
if [ -f "$SCRIPT_DIR/lib.sh" ] && [ -r "$SCRIPT_DIR/lib.sh" ] && . "$SCRIPT_DIR/lib.sh"; then
    HAS_LIB=yes
fi
# So that the guidance message can be built even without lib.sh, the note on the number of unchecked items is empty
# (no check runs either). It takes the same arguments as skipped_note in SA_JQ_MESSAGE_DEFS of lib.sh (tests/test_lib.sh
# compares them).
[ -n "${SA_JQ_MESSAGE_DEFS:-}" ] || SA_JQ_MESSAGE_DEFS='def skipped_note($total; $done; $max; $noun): "";'
# Definitions for the form of a command, shared by APPROVED_COMMAND_FILTER and SKILL_COMMAND_FILTER.
COMMAND_FORM_DEFS='
  # Running outside the sandbox is accepted only when the setting is explicitly false or not given.
  def stays_in_sandbox: (has("dangerouslyDisableSandbox") | not) or .dangerouslyDisableSandbox == false;
  # Characters that the shell gives a meaning to are not accepted, even inside quotes.
  def has_shell_syntax: test("[;&|<>`$()\\\\*?\\[\\]{}\\n\\r]");'
# Print approved if the command is a simple call of run-approved.sh, written with the same path as in
# sandbox.excludedCommands and permissions.ask of the base settings. For other input, print other.
# Characters that are invisible or change the direction of the text (Cf, Zl, and Zp of Unicode) are also not accepted,
# because the user could see a different command in the prompt from the one that runs.
APPROVED_COMMAND_FILTER='
  if (.tool_input | type == "object" and stays_in_sandbox)
     and (.tool_input.command
          | type == "string"
            and (has_shell_syntax or test("[[:cntrl:]\\p{Cf}\\p{Zl}\\p{Zp}]") | not)
            and split(" ")[0] == "~/.claude/skills/sandbox-allow/scripts/run-approved.sh")
  then "approved" else "other" end'
# If the command has a form that may be allowed, print the interpreter name and the script path (with ~ expanded). For
# other input, print nothing.
SKILL_COMMAND_FILTER='
  select(.tool_input | type == "object")
  | select(.tool_input | stays_in_sandbox)
  | .tool_input.command as $command
  | select(($command | type) == "string")
  | select($command | has_shell_syntax | not)
  # Control characters other than tab (such as NUL) are not accepted. They can be dropped when the output of jq -r is
  # read by command substitution, so the value cannot be reproduced exactly.
  | select($command | gsub("\t"; "") | test("[[:cntrl:]]") | not)
  | ($command | capture("^[ \\t]*(?<interpreter>sh|bash|python3)[ \\t]+(?<path>[^ \\t\\x27\\x22]+)(?:[ \\t].*)?$")) as $parts
  | ($parts.path | if startswith("~/") then $home + .[1:] else . end) as $path
  | select($path | startswith($home + "/.claude/skills/"))
  | ($path | ltrimstr($home + "/.claude/skills/")) as $rest
  | select($rest | test("^[A-Za-z0-9_.+-]+/scripts/[A-Za-z0-9_.+/-]+$"))
  | select($rest | split("/") | all(. != "" and . != "." and . != ".."))
  # Print the interpreter name on line 1 and the script path on line 2. Neither contains a newline.
  | $parts.interpreter, $path'

# Definitions that turn setting values into directories where a script must not be. Put them after SA_JQ_PATH_DEFS
# (lib.sh) and before SKILL_SETTINGS_FILTER (see the comment before SKILL_SETTINGS_FILTER for how to join them).
# A form whose value cannot be reproduced exactly becomes /, which contains every script, so the hook does not allow.
SKILL_SCOPE_DEFS='
  # The names of tools that edit files. Rule detection (edits_files) and pattern extraction (edit_scope) are built
  # from this list only.
  def edit_tools: ["Edit", "Write", "MultiEdit", "NotebookEdit"] | join("|");
  # The bases for paths relative to the location of the settings. For the user settings it is ~/.claude. For project
  # settings it is the project root or the working directory. The hook does not tell which settings a value came
  # from, so it compares with all of them.
  def settings_bases: [$home + "/.claude", $project, $cwd];
  # The check for forms whose value cannot be reproduced exactly (unreproducible) uses the definition in
  # SA_JQ_PATH_DEFS (lib.sh).
  # Turn a value that starts with ~ or ~/ into {bases, rest}. Turn ~name into null. Use other for any other value.
  def tilde_or(other):
    if . == "~" then {bases: [$home], rest: ""}
    elif startswith("~/") then {bases: [$home], rest: .[2:]}
    elif startswith("~") then null
    else other end;
  # Turn a value that starts with / into paths from the absolute root and from each base in extra. The empty base
  # stands for an absolute path. Joining the empty base, a /, and the rest does not give a double leading /.
  def slash_scope(extra): {bases: ([""] + extra), rest: .[1:]};
  # Split the path at each / and keep only the parts before the first part with a wildcard (* ? [ {). Every path that
  # can match the pattern is under that. If .. comes after the wildcard, matches are not limited to below it, so
  # return null.
  def glob_base:
    split("/") as $parts
    | ([range(0; $parts | length) | select($parts[.] | test("[*?\\[{]"))] | first // ($parts | length)) as $i
    | if any($parts[$i:][]; . == "..") then null else $parts[:$i] | join("/") end;
  # Turn {bases, rest} (the candidate bases and the pattern from them) into directories that contain every path that
  # can match. Turn null (a form whose match cannot be confirmed) into /.
  def scope_dirs:
    if . == null then "/"
    else (.rest | glob_base) as $base
      | if $base == null then "/" else .bases[] + "/" + $base end
    end;
  # The bases for paths relative to the working directory. Compare with both the cwd after cd and the project root
  # where the session started.
  def cwd_bases: [$cwd, $project];
  # Turn values that start with ~, ~/, or / and relative paths into {bases, rest}. A value with a leading / is read
  # both as an absolute path and from the location of the settings. A relative path uses relative_bases as its base.
  # allowWrite and rules such as Edit differ only in the base for relative paths.
  def scoped(relative_bases):
    tilde_or(if startswith("/") then slash_scope(settings_bases) else {bases: relative_bases, rest: ltrimstr("./")} end);
  # Values of permissions.additionalDirectories. They are not read as wildcards. ~ and ~/ use the home as the base,
  # but in case they are read as relative paths without expansion, also compare with the working directory and the
  # project root as bases.
  # Do not use scoped. scoped also reads a leading / from the location of the settings and removes a leading ./ from
  # relative paths, but in additionalDirectories a leading / is read only as an absolute path, and ./ is joined to the
  # base without removal (normalize of SA_JQ_PATH_DEFS resolves the .).
  def additional_dir_scope:
    if unreproducible then "/"
    else (tilde_or(if startswith("/") then slash_scope([]) else {bases: cwd_bases, rest: .} end),
          (select(. == "~" or startswith("~/")) | {bases: cwd_bases, rest: .}))
      | if . == null then "/" else .bases[] + "/" + .rest end
    end;
  # Values of sandbox.filesystem.allowWrite. In the official documentation, / and // are absolute paths, ~/ is the
  # home, and anything else is based on the location of the settings. The / case cannot be confirmed either, so also
  # compare with the reading based on the location of the settings.
  def write_scope:
    if unreproducible then null else scoped(settings_bases) end
    | scope_dirs;
  # Rules in permissions.allow for tools that edit files. Patterns use the gitignore syntax. In the official
  # documentation, // is an absolute path, ~/ is the home, / is the location of the settings, and anything else is
  # based on the current directory.
  # A leading / may be written to mean an absolute path, so also compare it as one. These forms become null, because
  # their match cannot be confirmed:
  # a rule without a pattern, an empty pattern, a pattern of only *, a negation (!), a pattern with characters that
  # can be expanded or with leading or trailing spaces (unreproducible), and malformed rules, such as a rule where (
  # does not follow the tool name directly or a rule that starts with a space.
  # It is not confirmed whether Claude Code trims spaces around a rule or whether it tells upper case from lower case
  # in tool names, so rule detection allows leading spaces and ignores case. A detected rule becomes / if its pattern
  # cannot be extracted.
  def edits_files: test("^\\s*(" + edit_tools + ")([^A-Za-z0-9_]|$)"; "i");
  def edit_scope:
    (first(capture("^(" + edit_tools + ")\\((?<pattern>.*)\\)$"; "i")) // null) as $rule
    | if $rule == null then null
      else $rule.pattern
        | if . == "" or test("^[*]+$") or startswith("!") or unreproducible then null
          elif startswith("//") then {bases: [""], rest: .[2:]}
          else scoped(cwd_bases)
          end
      end
    | scope_dirs;
'

# Read the array of settings (the first one is the user settings). If the conditions to allow are met, print ok on
# line 1, and from line 2 print the directories to compare again after resolving symlinks. If they are not met, print
# nothing. The directories where a script must not be are the directories that contain the working directory, the
# project root, additionalDirectories, allowWrite, and the places that the allow rules of tools that edit files can
# write to. If a string before resolution contains the script or is /, deny without resolving.
# It does not run alone. Pass jq "$SA_JQ_PATH_DEFS $SKILL_SCOPE_DEFS $SKILL_SETTINGS_FILTER" joined together, and pass
# the variables $all (the array of all settings read), $trusted (the array of the user and managed settings among
# them), $home, $cwd, $project (absolute paths with . and .. resolved), $command (the command without leading and
# trailing spaces), $interpreter (sh, bash, or python3), $script (the script path), and $real (its real path) with
# --arg and --argjson (see skill_script_allowed).
SKILL_SETTINGS_FILTER='
  # Turn a pattern of excludedCommands into a regular expression. A trailing :* of the old form means the same as a
  # space followed by *. A space followed by * matches broadly, including the case with no arguments.
  def pattern_regex:
    sub(":\\*$"; " *")
    | gsub("(?<c>[.^$|?+()\\[\\]{}\\\\])"; "\\\(.c)")
    | gsub(" \\*$"; "( .*)?")
    | gsub("\\*"; ".*")
    | "^" + . + "$";
  # The first word of a pattern of excludedCommands (without leading spaces, and with the old :* turned into a space
  # followed by *). Words are separated by any whitespace, including newlines.
  def rule_head: sub(":\\*$"; " *") | sub("^\\s+"; "") | capture("^(?<head>\\S*)").head;
  # Return true if the first word of a pattern can match the interpreter name ($word). It is not confirmed whether
  # Claude Code compares excludedCommands by exact match or by prefix, so a pattern whose first word can match is
  # treated as one that can match the whole command. So that a misreading falls on the side of not allowing, match
  # broadly as follows: ignore case. Read * and ? as wildcards. Treat a word with [ ] { } \ or quotes, and an empty
  # word, as one that can match.
  # For a word that contains / (such as /bin/sh), also compare its last part.
  def head_may_match($word):
    if . == "" or test("[\\[\\]{}\\\\\"\\x27]") then true
    else any(., (split("/") | last);
        (ascii_downcase | gsub("(?<c>[.^$|+()])"; "\\\(.c)") | gsub("\\*"; ".*") | gsub("\\?"; ".") | "^" + . + "$") as $re
        | $word | ascii_downcase | test($re))
    end;
  # Values and rules that deny writes to ~/.claude/skills. Only the ~ forms whose expansion and reading can be
  # confirmed are counted (the table in 4.5 of docs/architecture.md).
  def skills_write_denied: . as $value | any("~", "~/", "~/.claude", "~/.claude/", "~/.claude/skills", "~/.claude/skills/"; . == $value);
  def skills_edit_denied: . as $rule | any("Edit(~/**)", "Edit(~/.claude/**)", "Edit(~/.claude/skills/**)"; . == $rule);
  def strings_or_absent: . == null or (type == "array" and all(.[]; type == "string"));
  # Do not allow unless the user settings and managed settings ($trusted) have both a sandbox write deny for
  # ~/.claude/skills and an Edit permission deny. Deny rules take precedence over allowances that other routes (such
  # as --add-dir and --settings) add, so even if there is a route that the hook cannot see, the script cannot be edited.
  select($trusted | type == "array" and length > 0 and all(.[]; type == "object"))
  | select(any($trusted[]; .sandbox.filesystem.denyWrite | if type == "array" then .[] else empty end | select(type == "string") | skills_write_denied)
           and any($trusted[]; .permissions.deny | if type == "array" then .[] else empty end | select(type == "string") | skills_edit_denied))
  | $all
  | select(type == "array" and length > 0 and all(.[]; type == "object"))
  | select(all(.[]; (.sandbox // {}) | type == "object"))
  | select(all(.[]; (.sandbox.filesystem // {}) | type == "object"))
  | select(all(.[]; (.permissions // {}) | type == "object"))
  | select(.[0].sandbox.enabled == true and all(.[]; .sandbox.enabled != false))
  | select(.[0].sandbox.failIfUnavailable == true and all(.[]; .sandbox.failIfUnavailable | . == null or . == true))
  | select(.[0].sandbox.allowUnsandboxedCommands == false
           and all(.[]; .sandbox.allowUnsandboxedCommands | . == null or . == false))
  | select(all(.[]; [.sandbox.excludedCommands, .sandbox.filesystem.allowWrite, .sandbox.filesystem.denyWrite,
                     .permissions.additionalDirectories, .permissions.allow, .permissions.deny] | all(.[]; strings_or_absent)))
  # Do not allow if the env of a setting has a variable that changes the files the interpreter loads or the places
  # it searches (RISKY_ENV_NAMES and PATH).
  | select(all(.[]; (.env // {}) | type == "object" and (keys | any(. as $name | $risky | index($name)) | not)))
  | [ .[] | .sandbox.excludedCommands // [] | .[] ] as $excluded
  | select(any($excluded[]; . as $pattern | ($command | test($pattern | pattern_regex)) or ($pattern | rule_head | head_may_match($interpreter))) | not)
  | [ $cwd, $project,
      (.[] | .permissions.additionalDirectories // [] | .[] | additional_dir_scope),
      (.[] | .sandbox.filesystem.allowWrite // [] | .[] | write_scope),
      (.[] | .permissions.allow // [] | .[] | select(edits_files) | edit_scope) ] as $raw
  # A value with control characters cannot be reproduced exactly in the form of one directory per line, so do not
  # allow.
  | select(all($raw[]; test("[[:cntrl:]]") | not))
  | [ $raw[] | normalize ] | unique as $directories
  # Spellings that differ only in upper and lower case are not compared here. After resolution,
  # is_outside_directory compares every directory again, ignoring case.
  | select(any($directories[]; . == "/" or contains_path($script) or contains_path($real)) | not)
  | "ok", $directories[]'

# The deny returned when the guidance message cannot be built. It is a fixed message, so it can be printed without jq.
FALLBACK_DENY='{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"Denied instead of showing an approval prompt (the full message could not be built). Rewrite the command as described in the rules under \"Commands that are denied\", or ask the user to approve it through run-approved.sh."}}}'

# For input to deny, print the array of suggested directories (an empty array when there are none). For other input,
# print nothing.
SELECT_FILTER='
  select(type == "object" and .tool_name == "Bash" and .permission_mode == "auto")
  | [ (.permission_suggestions // [])
      | if type == "array" then .[] else empty end
      | select(type == "object")
      | (.directories // []) | if type == "array" then .[] else empty end
      | select(type == "string" and length > 0) ]
  | unique'

MESSAGE_FILTER='
  def denial:
    "Denied instead of showing an approval prompt. Rewrite the command as described in the rules under \"Commands that are denied\", or ask the user to approve it through run-approved.sh.";
  def check_line:
    "- dir \(.value): \(.result // "could not be judged") (\(.reason // "the output of allow.sh check could not be read"))";
  {
    hookSpecificOutput: {
      hookEventName: "PermissionRequest",
      decision: {
        behavior: "deny",
        message: (
          denial
          + (if $judged | not then
               "\nThe directories Claude Code suggested adding could not be judged with allow.sh check (settings unchanged)."
             elif length > 0 then
               "\nThe directories Claude Code suggested adding were judged with allow.sh check (settings unchanged):\n"
               + (map(check_line) | join("\n"))
               + skipped_note($total; length; $max; "suggestion")
               + "\nDo not suggest refused directories. Even for ok or confirm, sandboxed commands can write to an added directory, so try rewriting the command first."
             else "" end)
        )
      }
    }
  }'

# Print the settings files to read as JSON: {"all": the array of all settings, "trusted": the array of the user and
# managed settings}. In both arrays the user settings come first. Argument 1 is the home, argument 2 is the project
# root, and argument 3 is the working directory. Missing files are skipped. Return false if a file exists but cannot
# be read, is not JSON, or cannot be confirmed to exist or not (sa_is_absent of lib.sh).
# The user settings must be exactly one JSON value (they are the basis of the conditions to allow). Another file that
# is empty means no settings, and another file with two or more values has all of them added. The values of the other
# files can only make the conditions stricter, so even if the hook reads more than Claude Code, it does not lean
# toward allowing. If the hook misses a file, it may lean toward allowing, so forms that may be missed (unreadable,
# not listable, existence not confirmable) are not allowed.
read_settings() (
    settings=$(jq -c -n --slurpfile user "$1/.claude/settings.json" \
        'if ($user | length) == 1 then {all: $user, trusted: $user} else error("user settings") end' 2>/dev/null) || exit 1
    # Add the file in argument 1. If argument 2 is trusted, also add it to the trusted array.
    add() {
        if [ -e "$1" ]; then
            settings=$(printf '%s' "$settings" | jq -c --slurpfile file "$1" --arg scope "$2" \
                '.all += $file | if $scope == "trusted" then .trusted += $file else . end' 2>/dev/null)
        else
            sa_is_absent "$1"
        fi
    }
    for dir in "$2" "$3"; do
        add "$dir/.claude/settings.json" project || exit 1
        add "$dir/.claude/settings.local.json" project || exit 1
    done
    # Read the managed settings directory in argument 1. Argument 2 is argument 2 of add.
    add_managed() {
        add "$1/managed-settings.json" "$2" || return 1
        if [ -e "$1/managed-settings.d" ]; then
            # If the contents cannot be listed, some settings stay unread, so do not allow.
            [ -d "$1/managed-settings.d" ] && [ -r "$1/managed-settings.d" ] && [ -x "$1/managed-settings.d" ] || return 1
            # It is not confirmed whether Claude Code reads files whose names start with a dot, so read them too
            # (this only adds settings to read and does not loosen the conditions).
            for file in "$1/managed-settings.d"/*.json "$1/managed-settings.d"/.[!.]*.json "$1/managed-settings.d"/..?*.json; do
                add "$file" "$2" || return 1
            done
        else
            sa_is_absent "$1/managed-settings.d"
        fi
    }
    add_managed "/Library/Application Support/ClaudeCode" trusted || exit 1
    add_managed /etc/claude-code trusted || exit 1
    # A directory given for tests is read only as settings that make the conditions stricter. It does not count for
    # the condition on deny rules (trusted). This is so that rules in a place an environment variable can point to
    # cannot meet that condition.
    if [ -n "${SANDBOX_ALLOW_EXTRA_MANAGED_DIR:-}" ]; then
        add_managed "$SANDBOX_ALLOW_EXTRA_MANAGED_DIR" extra || exit 1
    fi
    printf '%s\n' "$settings"
)

# Return true if none of the targets to compare (TARGETS) is inside the writable directory in argument 1 (with . and
# .. resolved) or inside that directory with symlinks resolved. Return false if it cannot be resolved or lowercased,
# if the directory (before or after resolution) has characters other than printable ASCII, or if it is under
# /System/Volumes/Data (sa_is_data_volume_alias of lib.sh).
# ASCII upper and lower case are compared as the same (see the description of sa_lower in lib.sh for the reason).
# TARGETS lists lowercased absolute paths, one per line. It is already set in the subshell of the caller,
# skill_script_allowed (because sa_each of lib.sh can pass only one argument). The targets are the script and its
# real path, the directories of PATH used to find the interpreter (before and after resolution), and the real path
# of the interpreter.
is_outside_directory() {
    _dir=$1
    sa_is_printable_ascii "$_dir" || return 1
    _dir=$(sa_lower "$_dir") && [ -n "$_dir" ] || return 1
    _resolved=$(sa_resolve "$1") && [ -n "$_resolved" ] || return 1
    sa_is_printable_ascii "$_resolved" || return 1
    _resolved=$(sa_lower "$_resolved") && [ -n "$_resolved" ] || return 1
    ! sa_is_data_volume_alias "$_dir" && ! sa_is_data_volume_alias "$_resolved" || return 1
    sa_each "$SA_NL" is_target_outside "$TARGETS"
}

# Return true if the target in argument 1 is in neither _dir nor _resolved of is_outside_directory. If the target is
# under /System/Volumes/Data, it may point to the same place in another spelling, so return false.
is_target_outside() {
    ! sa_is_data_volume_alias "$1" || return 1
    if sa_is_within "$1" "$_dir" || sa_is_within "$1" "$_resolved"; then
        return 1
    fi
    return 0
}

# Print a part of PATH (argument 1) as one marked line. Put + in front if INTERPRETER is an executable regular file
# there, - if it is not there, and ? if its absence cannot be confirmed (for example, the parent directory cannot be
# searched).
# A relative part is based on the working directory of the shell that runs the command, so print it with - without
# checking it here (if it comes before the directory where the interpreter was found, path_dir_targets denies it).
# Parts after the interpreter was found are not checked, and nothing is printed for them (_path_found. sa_each runs
# the called function again and again in the same subshell, so the value stays for the next call).
# Never returns false.
path_entry() {
    [ "$_path_found" = no ] || return 0
    case $1 in
        /*) ;;
        *)
            printf -- '-%s\n' "$1"
            return 0
            ;;
    esac
    if [ -f "$1/$INTERPRETER" ] && [ -x "$1/$INTERPRETER" ]; then
        _path_found=yes
        printf '+%s\n' "$1"
    elif [ -e "$1/$INTERPRETER" ] || [ -L "$1/$INTERPRETER" ] || sa_is_absent "$1/$INTERPRETER"; then
        printf -- '-%s\n' "$1"
    else
        printf '?%s\n' "$1"
    fi
}

# Print the directory of a line marked by path_entry (argument 1) as two lines: the lowercased paths before and after
# resolution. Return false for a ? line (existence cannot be confirmed), when it is not an absolute path, when it
# cannot be resolved, or when it has characters other than printable ASCII.
path_dir_targets() {
    case $1 in
        [-+]/*) ;;
        *) return 1 ;;
    esac
    _path_dir=$(sa_normalize "${1#?}") && [ -n "$_path_dir" ] || return 1
    _path_real=$(sa_resolve "$_path_dir") && [ -n "$_path_real" ] || return 1
    sa_is_printable_ascii "$_path_dir" && sa_is_printable_ascii "$_path_real" || return 1
    _path_dir=$(sa_lower "$_path_dir") && [ -n "$_path_dir" ] || return 1
    _path_real=$(sa_lower "$_path_real") && [ -n "$_path_real" ] || return 1
    printf '%s\n%s\n' "$_path_dir" "$_path_real"
}

# Find the interpreter (INTERPRETER) in PATH, and print the targets to compare, one per line: every directory from the
# start of PATH up to the directory where the interpreter was found (before and after resolution), and the real path
# of the interpreter. Directories before the found one are included because a file with the same name placed there
# would be found first. Parts after the found directory are not checked. Return false when PATH is not set, when it
# has an empty part (which means the working directory) or control characters, or when the interpreter is not found.
interpreter_targets() {
    [ -n "${PATH:-}" ] || return 1
    ! sa_has_control "$PATH" || return 1
    case :$PATH: in
        *::*) return 1 ;;
    esac
    _path_found=no
    _listing=$(sa_each : path_entry "$PATH") && [ -n "$_listing" ] || return 1
    _listing=$SA_NL$_listing
    case $_listing in
        *"$SA_NL+"*) ;;
        *) return 1 ;;
    esac
    # The lines up to the found directory. The last line is the found directory.
    _after=${_listing#*"$SA_NL+"}
    _found=${_after%%"$SA_NL"*}
    _upto=${_listing%%"$SA_NL+"*}$SA_NL+$_found
    sa_each "$SA_NL" path_dir_targets "$_upto" || return 1
    _found_real=$(sa_resolve "$_found/$INTERPRETER") && [ -n "$_found_real" ] || return 1
    sa_is_printable_ascii "$_found_real" || return 1
    _found_real=$(sa_lower "$_found_real") && [ -n "$_found_real" ] || return 1
    printf '%s\n' "$_found_real"
}

# Names of environment variables that change the files the interpreter loads or the places it searches. If any of
# them is in the environment of the hook or in the env of the settings, do not allow (whatever the value). The
# interpreter that runs an allowed script could load a file that can be edited.
RISKY_ENV_NAMES='BASH_ENV ENV SHELLOPTS BASHOPTS PYTHONPATH PYTHONHOME PYTHONSTARTUP PYTHONUSERBASE PYTHONPLATLIBDIR DYLD_INSERT_LIBRARIES DYLD_LIBRARY_PATH DYLD_FRAMEWORK_PATH DYLD_FALLBACK_LIBRARY_PATH LD_PRELOAD LD_LIBRARY_PATH'

# Return true if none of RISKY_ENV_NAMES is in the environment of the hook (exported variables). Some names, such as
# SHELLOPTS of bash, exist as shell variables without export, so check the output of export -p, not whether the
# variable exists.
# If a value contains a string of the same form, the result only leans toward not allowing.
has_no_risky_env() {
    _exported=$(export -p) || return 1
    _exported=$SA_NL$_exported$SA_NL
    for _name in $RISKY_ENV_NAMES; do
        case $_exported in
            *" $_name="* | *" $_name$SA_NL"*) return 1 ;;
        esac
    done
    return 0
}

# Return true if the input is a call of a skill script that may be allowed. Argument 1 is the hook input.
# Run in a subshell so that no variables are left in the caller.
skill_script_allowed() (
    [ "$HAS_LIB" = yes ] || exit 1
    home=$(sa_normalize "${HOME:-/}") && [ -n "$home" ] && [ "$home" != / ] || exit 1
    # When the location of the user settings is changed, the settings to read cannot be confirmed.
    if [ -n "${CLAUDE_CONFIG_DIR:-}" ]; then
        config_dir=$(sa_normalize "$CLAUDE_CONFIG_DIR") && [ "$config_dir" = "$home/.claude" ] || exit 1
    fi
    has_no_risky_env || exit 1
    parsed=$(printf '%s' "$1" | jq -r --arg home "$home" "$COMMAND_FORM_DEFS $SKILL_COMMAND_FILTER" 2>/dev/null) || exit 1
    case $parsed in
        *"$SA_NL"*) ;;
        *) exit 1 ;;
    esac
    INTERPRETER=${parsed%%"$SA_NL"*}
    script=${parsed#*"$SA_NL"}
    case $INTERPRETER in
        sh | bash | python3) ;;
        *) exit 1 ;;
    esac
    [ -n "$script" ] && [ -f "$script" ] || exit 1
    # If any part of the path is a symlink, the real file may be in a place that can be edited, so do not allow.
    real_home=$(sa_resolve "$home") && [ -n "$real_home" ] || exit 1
    real=$(sa_resolve "$script") && [ -n "$real" ] || exit 1
    [ "$real" = "$real_home/${script#"$home"/}" ] || exit 1
    # With a hard link, the same content could be edited through another name, because deny rules compare paths. An
    # installed script has a link count of 1, so do not allow if it is not 1.
    links=$(find "$real" -prune -links 1 -print 2>/dev/null) && [ "$links" = "$real" ] || exit 1
    # Limit the paths of the script and its real path to printable ASCII characters (see the description of sa_lower
    # in lib.sh for the reason). SKILL_COMMAND_FILTER limits the part after ~/.claude/skills/ to letters, digits, and
    # _.+-, so characters other than ASCII can only be in the home part.
    sa_is_printable_ascii "$script" && sa_is_printable_ascii "$real" || exit 1
    script_lower=$(sa_lower "$script") && [ -n "$script_lower" ] || exit 1
    real_lower=$(sa_lower "$real") && [ -n "$real_lower" ] || exit 1
    # run-approved.sh runs only after the user has approved the call. With an interpreter in front, it would run any
    # command without the approval prompt, so do not allow it.
    case $real_lower in
        */sandbox-allow/scripts/run-approved.sh) exit 1 ;;
    esac
    # The interpreter is also found in PATH, so, as with the script, confirm that it is not in a place that can be
    # edited.
    interpreter=$(interpreter_targets) && [ -n "$interpreter" ] || exit 1
    TARGETS="$script_lower$SA_NL$real_lower$SA_NL$interpreter"
    cwd=$(printf '%s' "$1" | jq -r '.cwd | if type == "string" and startswith("/") and (test("[[:cntrl:]]") | not) then . else empty end' 2>/dev/null) \
        && [ -n "$cwd" ] || exit 1
    cwd=$(sa_normalize "$cwd") && [ -n "$cwd" ] || exit 1
    # Claude Code reads the project settings from the directory where the session started. They cannot be found from
    # the cwd after cd.
    case "${CLAUDE_PROJECT_DIR:-}" in
        *"
"*) exit 1 ;;
        /*) project=$(sa_normalize "$CLAUDE_PROJECT_DIR") && [ -n "$project" ] || exit 1 ;;
        *) exit 1 ;;
    esac
    command=$(printf '%s' "$1" | jq -r '.tool_input.command | sub("^[ \t]+"; "") | sub("[ \t]+$"; "")' 2>/dev/null) || exit 1
    settings=$(read_settings "$home" "$project" "$cwd") || exit 1
    verdict=$(jq -n -r --argjson settings "$settings" --arg home "$home" --arg cwd "$cwd" --arg project "$project" \
        --arg command "$command" --arg interpreter "$INTERPRETER" --arg script "$script" --arg real "$real" \
        --arg risky "$RISKY_ENV_NAMES PATH" \
        '$settings.all as $all | $settings.trusted as $trusted | ($risky | split(" ")) as $risky | '"$SA_JQ_PATH_DEFS $SKILL_SCOPE_DEFS $SKILL_SETTINGS_FILTER" \
        2>/dev/null) || exit 1
    # Line 1 is ok, and the lines from line 2 are the writable directories (the working directory, the project root,
    # added directories, and the places where writes are allowed). The working directory is always there, so if there
    # are no directories, the check is treated as failed (sa_each of lib.sh returns false for an empty list).
    case $verdict in
        "ok$SA_NL"?*) ;;
        *) exit 1 ;;
    esac
    sa_each "$SA_NL" is_outside_directory "${verdict#"ok$SA_NL"}" || exit 1
    exit 0
)

input=$(cat) || exit 0
selected=$(printf '%s' "$input" | jq -c "$SELECT_FILTER" 2>/dev/null) || exit 0
[ -n "$selected" ] || exit 0
# Leave the approval prompt of run-approved.sh to the user. If the check of the form fails, neither do that nor allow.
form=$(printf '%s' "$input" | jq -r "$COMMAND_FORM_DEFS $APPROVED_COMMAND_FILTER" 2>/dev/null) || form=failed
[ "$form" != approved ] || exit 0
if [ "$form" = other ] && skill_script_allowed "$input"; then
    printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}'
    exit 0
fi

# checks is the array of check results. If the suggestions could not be checked, judged is set to false to show that.
checks='[]'
judged=true
if [ -f "$ALLOW_SCRIPT" ] && [ "$HAS_LIB" = yes ]; then
    if ! targets=$(printf '%s' "$selected" | jq -c 'map({check: "dir", value: .})' 2>/dev/null) \
        || ! checks=$(sa_check_targets "$ALLOW_SCRIPT" "$targets") || [ -z "$checks" ]; then
        checks='[]'
        judged=false
    fi
fi

printf '%s' "$checks" | jq -c --argjson total "$selected" --argjson max "${SA_MAX_CHECKS:-0}" --argjson judged "$judged" \
    '($total | length) as $total | '"${SA_JQ_MESSAGE_DEFS:-} $MESSAGE_FILTER" 2>/dev/null || printf '%s\n' "$FALLBACK_DENY"

exit 0
