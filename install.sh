#!/bin/sh
# Install the Claude Code sandbox configuration into the user settings (~/.claude). It can also uninstall it.
#
# Usage:
#   sh install.sh [--profile NAME[,NAME...]] [--remove-profile NAME[,NAME...]] [--remove-all-profiles] [--dry-run]
#                 [--adopt]
#   sh install.sh --uninstall [--dry-run] [--adopt]
#   sh install.sh --list-profiles
#   sh install.sh --version
#
# Options:
#   --profile NAME   Add profiles to the ones in use. It can be repeated, or the names can be separated by commas. You
#                    can choose bundled profiles (config/profiles) and your own profiles
#                    (~/.claude/agent-airlock/profiles, made with the airlock-profile skill)
#   --remove-profile NAME
#                    Stop using profiles. It can be repeated, or the names can be separated by commas
#   --remove-all-profiles
#                    Stop using all profiles. With --profile, the profiles in --profile are added after that
#   --uninstall      Remove from the settings only the values this tool added, and delete the skills and rules
#   --adopt          Adopt an older install that has no manifest. Check the values to adopt with --dry-run
#   --dry-run        Show the changes and write nothing
#   --list-profiles  Show the profiles that can be chosen
#   --version        Show the version of this repository and the installed version
#   --home PATH      The home directory to install into. The default is $HOME
#   --os NAME        The name of the OS (Darwin, Linux, and so on). The default is the result of uname -s
#
# Without the options for profiles, install or update agent-airlock and keep the profiles in use. The profiles in use
# are the ones recorded in the manifest at the last install. On macOS, macos is always in use.
# The values this tool added are recorded in the manifest (~/.claude/agent-airlock.manifest.json).
# When you install again, the values that are in the manifest but not in the new configuration are removed. Values
# the user added and values the user changed are not touched.
# If some entries have conflicting values, or the manifest cannot be read, it exits without writing anything.
# Exit codes: 0 success, 1 a state that cannot be installed, 2 wrong usage or a required tool is missing
set -u

ROOT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
. "$ROOT_DIR/skills/sandbox-allow/scripts/lib.sh"

MANAGED_MARKER=.agent-airlock-managed
PROFILES_DIR="$ROOT_DIR/config/profiles"
LEGACY_FILE="$ROOT_DIR/config/legacy.json"
VERSION_FILE="$ROOT_DIR/VERSION"
OWNERSHIP_DEFS=$(cat "$ROOT_DIR/lib/ownership.jq") || { printf '%s\n' "error: cannot read lib/ownership.jq" >&2; exit 2; }

# Lay the base settings over the current settings. Keep the existing values and their order, and add to arrays only
# the elements that are missing.
MERGE_DEFS='
  def union($a; $b): $a + ($b | map(select(. as $item | any($a[]; . == $item) | not)));
  def deep($a; $b):
    if $a == null then $b
    elif ($a | type) == "object" and ($b | type) == "object" then
      reduce ($b | keys_unsorted[]) as $key ($a; .[$key] = deep($a[$key]; $b[$key]))
    elif ($a | type) == "array" and ($b | type) == "array" then union($a; $b)
    else $a
    end;
  def conflicts($a; $b; $path):
    if $a == null then empty
    elif ($a | type) == "object" and ($b | type) == "object" then
      $b | keys_unsorted[] as $key | conflicts($a[$key]; $b[$key]; $path + [$key])
    elif ($a | type) == "array" and ($b | type) == "array" then
      $b[] | select(type == "object" and (has("path") or has("name"))) as $item
      | $a[] | select(type == "object" and .path == $item.path and .name == $item.name and . != $item)
      | "\($path | join(".")): \(.path // .name) (current: \(tojson), expected: \($item | tojson))"
    elif $a == $b then empty
    else "\($path | join(".")): current \($a | tojson), expected \($b | tojson)"
    end;
'

usage_error() {
    sa_die "$1" 2
}

# Print the version of this repository. If the version tag (v and VERSION) is not on the current commit, add the
# commit to mark it as a development version. Unset GIT_DIR and other environment variables inside a subshell, so that
# another repository is not read even if they point to it.
source_version() (
    unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
    number=$(cat "$VERSION_FILE" 2>/dev/null) && [ -n "$number" ] || sa_die "cannot read VERSION" 2
    if [ ! -e "$ROOT_DIR/.git" ]; then
        printf '%s' "$number"
        return
    fi
    if ! commit=$(git -C "$ROOT_DIR" rev-parse HEAD 2>/dev/null) \
        || ! short=$(git -C "$ROOT_DIR" rev-parse --short HEAD 2>/dev/null); then
        printf '%s+unknown' "$number"
        return
    fi
    tagged=$(git -C "$ROOT_DIR" rev-parse -q --verify "refs/tags/v$number^{commit}" 2>/dev/null) || tagged=""
    dirty=""
    git -C "$ROOT_DIR" diff --quiet HEAD -- 2>/dev/null || dirty=.dirty
    if [ "$tagged" = "$commit" ] && [ -z "$dirty" ]; then
        printf '%s' "$number"
    else
        printf '%s+%s%s' "$number" "$short" "$dirty"
    fi
)

# Print the installed version recorded in the manifest. When the manifest cannot be seen, such as inside the sandbox,
# [ -e ] gives the same result as when it does not exist. So tell them apart by the error message of ls, and print
# none only when it is confirmed that the manifest does not exist.
installed_version() {
    _manifest="$HOME_DIR/.claude/agent-airlock.manifest.json"
    if [ ! -e "$_manifest" ]; then
        case $(LC_ALL=C ls -d "$_manifest" 2>&1) in
            *"No such file"*) printf 'none' ;;
            *) printf 'unknown' ;;
        esac
        return
    fi
    _installed=$(jq -r '.version // empty' "$_manifest" 2>/dev/null) || _installed=""
    printf '%s' "${_installed:-unknown}"
}

list_profiles() {
    for file in "$PROFILES_DIR"/*.json; do
        name=${file##*/}
        printf '%s\n' "${name%.json}"
    done
    for file in "$USER_PROFILES_DIR"/*.json; do
        [ -f "$file" ] || continue
        name=${file##*/}
        printf '%s\n' "${name%.json} (own)"
    done
}

# Print the path of the profile file for a name. Stop on a name that is both bundled and your own, and on a name that
# is in neither.
profile_path() {
    if [ -f "$PROFILES_DIR/$1.json" ]; then
        [ ! -e "$USER_PROFILES_DIR/$1.json" ] || usage_error "both a bundled profile and your own are named $1 (rename $USER_PROFILES_DIR/$1.json)"
        printf '%s' "$PROFILES_DIR/$1.json"
    elif [ -f "$USER_PROFILES_DIR/$1.json" ]; then
        printf '%s' "$USER_PROFILES_DIR/$1.json"
    else
        usage_error "no such profile: $1 (see --list-profiles)"
    fi
}

# Check that the chosen profiles exist, and check the contents of your own profiles before they are laid over the
# settings.
check_profiles() {
    for name in $PROFILES; do
        path=$(profile_path "$name") || exit 2
        [ "$path" = "$USER_PROFILES_DIR/$name.json" ] || continue
        if ! report=$("${SA_SHELL:-/bin/sh}" "$ROOT_DIR/skills/airlock-profile/scripts/profile.sh" check "$path" --home "$HOME_DIR" 2>&1); then
            printf '%s\n' "$report" >&2
            sa_die "your profile $name has values that cannot be installed. Nothing was changed"
        fi
        printf '%s\n' "$report" | sed -n "s/^confirm: /  $name: /p" >> "$WORK_DIR/confirm"
    done
}

# Check the names separated by commas in the second argument, and add them to the variable named by the first
# argument.
add_names() {
    remaining=$2,
    while [ -n "$remaining" ]; do
        name=${remaining%%,*}
        remaining=${remaining#*,}
        case "$name" in
            "" | *[!a-z0-9-]*) usage_error "invalid profile name: $name" ;;
        esac
        add_name "$1" "$name"
    done
}

# Add the name in the second argument to the variable named by the first argument. Use the same name only once. The
# first argument is always one of the fixed variable names in this file, and the name is checked before, so eval
# runs no other code.
add_name() {
    eval "_names=\$$1"
    case " $_names " in
        *" $2 "*) ;;
        *) eval "$1=\"\$_names \$2\"" ;;
    esac
}

# Print the names in the first argument that are not in the second argument, separated by a comma and a space.
names_not_in() {
    _out=""
    for _name in $1; do
        case " $2 " in
            *" $_name "*) ;;
            *) _out="$_out${_out:+, }$_name" ;;
        esac
    done
    printf '%s' "$_out"
}

# Decide the profiles to use (PROFILES): the profiles in the manifest (none with --remove-all-profiles), without the
# ones in --remove-profile, and with the ones in --profile added. On macOS, macos is added at the end. Stop if a name
# to remove is not in use, or if a profile in use no longer exists.
resolve_profiles() {
    recorded=$(jq -r '.profiles // [] | .[]' "$OLD_MANIFEST") || sa_die "cannot read the profiles in $MANIFEST"
    PREVIOUS=""
    for name in $recorded; do
        case "$name" in
            "" | *[!a-z0-9-]*) sa_die "$MANIFEST has an invalid profile name: $name. Nothing was changed" ;;
        esac
        add_name PREVIOUS "$name"
    done
    for name in $REMOVE_PROFILES; do
        if [ "$OS_NAME" = Darwin ] && [ "$name" = macos ]; then
            usage_error "macos is always used on macOS, so it cannot be removed"
        fi
        case " $PREVIOUS " in
            *" $name "*) ;;
            *)
                in_use=$(names_not_in "$PREVIOUS" "")
                usage_error "the profile $name is not in use, so it cannot be removed (in use: ${in_use:-none})"
                ;;
        esac
    done
    PROFILES=""
    if [ "$REMOVE_ALL" -eq 0 ]; then
        for name in $PREVIOUS; do
            case " $REMOVE_PROFILES " in
                *" $name "*) continue ;;
            esac
            if [ ! -f "$PROFILES_DIR/$name.json" ] && [ ! -f "$USER_PROFILES_DIR/$name.json" ]; then
                sa_die "the profile $name is in use but no longer exists. Nothing was changed. To stop using it, run this again with --remove-profile $name"
            fi
            add_name PROFILES "$name"
        done
    fi
    for name in $ADD_PROFILES; do
        add_name PROFILES "$name"
    done
    [ "$OS_NAME" != Darwin ] || add_name PROFILES macos
}

parse_options() {
    while [ $# -gt 0 ]; do
        case "$1" in
            --profile | --remove-profile | --home | --os)
                [ $# -ge 2 ] || usage_error "$1 needs a value"
                case "$1" in
                    --profile) add_names ADD_PROFILES "$2" ;;
                    --remove-profile) add_names REMOVE_PROFILES "$2" ;;
                    --home) HOME_DIR=$2 ;;
                    --os) OS_NAME=$2 ;;
                esac
                shift 2
                ;;
            --remove-all-profiles) REMOVE_ALL=1; shift ;;
            --dry-run) DRY_RUN=1; shift ;;
            --uninstall) UNINSTALL=1; shift ;;
            --adopt) ADOPT=1; shift ;;
            --list-profiles) LIST_PROFILES=1; shift ;;
            --version) SHOW_VERSION=1; shift ;;
            *) usage_error "unknown argument: $1" ;;
        esac
    done
    if [ "$UNINSTALL" -eq 1 ] && { [ -n "$ADD_PROFILES" ] || [ -n "$REMOVE_PROFILES" ] || [ "$REMOVE_ALL" -eq 1 ]; }; then
        usage_error "--uninstall cannot be used with --profile, --remove-profile, or --remove-all-profiles"
    fi
    if [ "$REMOVE_ALL" -eq 1 ] && [ -n "$REMOVE_PROFILES" ]; then
        usage_error "--remove-all-profiles and --remove-profile cannot be used together"
    fi
    for name in $REMOVE_PROFILES; do
        case " $ADD_PROFILES " in
            *" $name "*) usage_error "the profile $name is in both --profile and --remove-profile" ;;
        esac
    done
}

require_jq() {
    command -v jq >/dev/null 2>&1 && return 0
    sa_die "jq was not found. It comes with macOS 15 and later. On older macOS run brew install jq; on Linux run apt install jq or similar" 2
}

# Combine the base settings and the chosen profiles into one JSON.
build_desired() {
    set -- "$ROOT_DIR/config/base.json"
    for name in $PROFILES; do
        path=$(profile_path "$name") || exit 2
        set -- "$@" "$path"
    done
    jq -s --arg os "$OS_NAME" "$MERGE_DEFS"'
      reduce .[] as $item ({}; deep(.; $item))
      | if $os == "Darwin" then . else
          walk(if type == "array" then map(select((type == "string" and startswith("~/Library/")) | not)) else . end)
        end' "$@" > "$DESIRED"
}

read_current() {
    if [ -e "$SETTINGS" ]; then
        jq -e 'type == "object"' "$SETTINGS" >/dev/null 2>&1 \
            || sa_die "$SETTINGS is not a JSON object. Check its content"
        jq . "$SETTINGS" > "$CURRENT"
    else
        printf '{}\n' > "$CURRENT"
    fi
}

has_marker() {
    [ -f "$SKILL_DESTINATION/$MANAGED_MARKER" ] || [ -f "$ONBOARD_DESTINATION/$MANAGED_MARKER" ] \
        || [ -f "$PROFILE_DESTINATION/$MANAGED_MARKER" ] || [ -f "$RULE_DESTINATION/$MANAGED_MARKER" ]
}

# Read the manifest. If there is no manifest and an install of an older version is found, adopt it only with --adopt.
read_manifest() {
    MANIFEST_EXISTED=no
    if [ -e "$MANIFEST" ] || [ -L "$MANIFEST" ]; then
        jq -e "$OWNERSHIP_DEFS"' valid_manifest' "$MANIFEST" >/dev/null 2>&1 \
            || sa_die "cannot read $MANIFEST as a manifest. Nothing was changed. Check its content"
        jq . "$MANIFEST" > "$OLD_MANIFEST"
        MANIFEST_EXISTED=yes
        [ "$ADOPT" -eq 1 ] && printf 'Warning: --adopt is ignored because a manifest already exists.\n'
        return 0
    fi
    if has_marker; then
        if [ "$ADOPT" -ne 1 ]; then
            sa_die "an earlier install was found without a manifest, so this tool cannot tell which values it added. Nothing was changed. Check the values with sh install.sh --adopt --dry-run, then run with --adopt"
        fi
        # The candidates to adopt are all the values this tool can add, whatever profiles were chosen.
        jq -s . "$ROOT_DIR/config/base.json" "$PROFILES_DIR"/*.json "$LEGACY_FILE" > "$WORK_DIR/sources" \
            || sa_die "cannot read the values to adopt"
        jq -n --slurpfile current "$CURRENT" --slurpfile sources "$WORK_DIR/sources" \
            "$OWNERSHIP_DEFS"' adopt($current[0]; $sources[0])' > "$OLD_MANIFEST"
        jq -r "$OWNERSHIP_DEFS"' .values[] | "  \(entry_text(.))"' "$OLD_MANIFEST" > "$WORK_DIR/adopted"
        return 0
    fi
    if [ "$UNINSTALL" -eq 1 ]; then
        sa_die "there is no manifest, so this tool cannot tell which values to remove. Nothing was changed"
    fi
    printf '%s\n' '{"v":1,"profiles":[],"values":[],"containers":[]}' > "$OLD_MANIFEST"
}

# Remove the values that are in the manifest but not in the new configuration.
prune_settings() {
    jq -n --slurpfile current "$CURRENT" --slurpfile desired "$DESIRED" --slurpfile manifest "$OLD_MANIFEST" \
        "$OWNERSHIP_DEFS"' prune($current[0]; $desired[0]; $manifest[0].values; $manifest[0].containers)' > "$PRUNED"
    jq '.settings' "$PRUNED" > "$CLEAN"
    jq -r "$OWNERSHIP_DEFS"' .changed[] | "Kept: \(path_text(.path)) (you changed it, so this tool no longer manages it)"' "$PRUNED" >&2
}

stop_on_conflicts() {
    found=$(jq -r -n --slurpfile current "$CLEAN" --slurpfile desired "$DESIRED" "$MERGE_DEFS"'
      conflicts($current[0]; $desired[0]; [])')
    [ -z "$found" ] && return 0
    printf '%s\n' "error: these settings differ from the values this tool needs. Nothing was changed. Check them and run this again." >&2
    printf '%s\n' "$found" | sed 's/^/  /' >&2
    exit 1
}

# Stop if the install target was not placed by this tool.
check_destination() {
    [ -e "$1" ] || [ -L "$1" ] || return 0
    if [ -L "$1" ] || [ ! -f "$1/$MANAGED_MARKER" ]; then
        sa_die "$1 was not installed by this tool. Move or delete it, then run this again"
    fi
}

merge_settings() {
    jq -n --slurpfile current "$CLEAN" --slurpfile desired "$DESIRED" "$MERGE_DEFS"'
      deep($current[0]; $desired[0])' > "$MERGED"
}

build_manifest() {
    profiles_json=$(printf '%s\n' $PROFILES | jq -R . | jq -s 'map(select(length > 0))')
    jq -n --slurpfile clean "$CLEAN" --slurpfile merged "$MERGED" --slurpfile desired "$DESIRED" \
        --slurpfile pruned "$PRUNED" --slurpfile manifest "$OLD_MANIFEST" --argjson profiles "$profiles_json" \
        --arg version "$SOURCE_VERSION" \
        "$OWNERSHIP_DEFS"' next_manifest($clean[0]; $merged[0]; $desired[0]; $pruned[0].kept; $manifest[0].containers; $profiles)
          | .version = $version' \
        > "$NEW_MANIFEST"
}

# --- Output -------------------------------------------------------------------------------------

# Print the heading in the first argument. With --dry-run, add that nothing is written.
print_title() {
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '%s (dry run: nothing will be written)\n' "$1"
    else
        printf '%s\n' "$1"
    fi
}

# Print the heading in the first argument and the location in the second argument.
print_section() {
    printf '\n%s  %s\n' "$1" "$2"
}

print_profiles() {
    labels=""
    for name in $PROFILES; do
        label=$name
        [ -f "$PROFILES_DIR/$name.json" ] || label="$name (own)"
        labels="$labels${labels:+, }$label"
    done
    printf 'Profiles: %s\n' "${labels:-none}"
    if [ "$MANIFEST_EXISTED" = yes ]; then
        added=$(names_not_in "$PROFILES" "$PREVIOUS")
        removed=$(names_not_in "$PREVIOUS" "$PROFILES")
        [ -z "$added" ] || printf '  Added: %s\n' "$added"
        [ -z "$removed" ] || printf '  Removed: %s\n' "$removed"
    fi
    if [ -s "$WORK_DIR/confirm" ]; then
        printf '\nCheck these values of your own profiles:\n'
        cat "$WORK_DIR/confirm"
    fi
}

# Show the values to adopt (--adopt). With --dry-run, print all of them. In a real run, print only the count.
print_adopted() {
    [ -s "$WORK_DIR/adopted" ] || return 0
    print_section "Adopted" "existing values this tool will manage from now on"
    if [ "$DRY_RUN" -eq 1 ]; then
        cat "$WORK_DIR/adopted"
    else
        printf '  %s values\n' "$(wc -l < "$WORK_DIR/adopted" | tr -d ' ')"
    fi
}

# Compare the settings before the change (CURRENT) with the settings after the change in the first argument, entry by
# entry, and show the result. With --dry-run, print all the values that change. In a real run, print only the count.
print_changes() {
    print_section "Settings" "$SETTINGS"
    jq -r -n --slurpfile before "$CURRENT" --slurpfile after "$1" --argjson full "$DRY_RUN" "$OWNERSHIP_DEFS"'
      def value_text($entry):
        (if is_element($entry) then $entry.element else $entry.value end)
        | if type == "string" and (test("[[:cntrl:]]") | not) then . else tojson end;
      entries_of($before[0]) as $old
      | entries_of($after[0]) as $new
      | ([$old[] | select(. as $entry | contains_entry($new; $entry) | not) | {sign: "-", entry: .}]
         + [$new[] | select(. as $entry | contains_entry($old; $entry) | not) | {sign: "+", entry: .}]) as $changes
      | def count($group; $sign; $word):
          ([$group[] | select(.sign == $sign)] | length) as $n | if $n > 0 then "\($n) \($word)" else empty end;
        if ($changes | length) == 0 then "  No changes"
        else
          (reduce ($changes[] | .entry.path) as $path ([]; if any(.[]; . == $path) then . else . + [$path] end))[] as $path
          | [$changes[] | select(.entry.path == $path)] as $group
          | if $full == 1 then "  \(path_text($path))", ($group[] | "    \(.sign) \(value_text(.entry))")
            else "  \(path_text($path)): " + ([count($group; "+"; "added"), count($group; "-"; "removed")] | join(", "))
            end
        end'
}

# The MCP hook (mcp-allow-hook.sh) blocks tools that are not in permissions.allow of the user settings or the managed
# settings. After installation, even the MCP tools in use now are blocked until they are listed in allow, so tell the
# user on every install.
notice_mcp_hook() {
    printf 'Note: MCP tools stay blocked until you allow them. See docs/allowance-flow.md, section 7.\n'
}

# The only rule that asks for approval is the one for run-approved.sh in the base settings. Do not count it.
warn_ask_rules() {
    count=$(jq --slurpfile base "$ROOT_DIR/config/base.json" \
        '(.permissions.ask // []) - $base[0].permissions.ask | length' "$CURRENT")
    if [ "$count" -gt 0 ]; then
        printf 'Warning: permissions.ask has %s other rule(s). Move each one to allow or deny.\n' "$count"
    fi
}

# Write the settings. Keep the state before the write in SETTINGS_RESTORE, so that it can be restored if writing the
# manifest fails.
write_settings() {
    mkdir -p "$HOME_DIR/.claude" || sa_die "cannot create $HOME_DIR/.claude"
    SETTINGS_RESTORE=""
    if [ -e "$SETTINGS" ]; then
        SETTINGS_TARGET=$(sa_resolve "$SETTINGS") || sa_die "cannot resolve the symlinks of $SETTINGS"
        backup=$(sa_backup "$SETTINGS_TARGET") || sa_die "cannot back up $SETTINGS_TARGET"
        BACKUP=$backup
        cp -p "$SETTINGS_TARGET" "$WORK_DIR/restore" || sa_die "cannot copy $SETTINGS_TARGET"
        SETTINGS_RESTORE="$WORK_DIR/restore"
    else
        SETTINGS_TARGET=$SETTINGS
    fi
    sa_write_atomic "$SETTINGS_TARGET" "$1" || sa_die "cannot write to $SETTINGS_TARGET. Run this in your own terminal"
    if ! jq empty "$SETTINGS_TARGET" 2>/dev/null; then
        restore_settings
        sa_die "the write could not be verified, so the settings were restored"
    fi
}

restore_settings() {
    if [ -n "$SETTINGS_RESTORE" ]; then
        sa_write_atomic "$SETTINGS_TARGET" "$SETTINGS_RESTORE"
    else
        rm -f "$SETTINGS_TARGET"
    fi
}

# Write the manifest. If it fails, restore the settings to the state before they were written.
write_manifest() {
    if sa_write_atomic "$MANIFEST" "$1" && jq -e "$OWNERSHIP_DEFS"' valid_manifest' "$MANIFEST" >/dev/null 2>&1; then
        return 0
    fi
    [ "$SETTINGS_WRITTEN" = yes ] && restore_settings
    sa_die "cannot write to $MANIFEST, so the settings were restored"
}

install_directory() {
    source_dir=$1
    destination=$2
    staging="$destination.new.$$"
    mkdir -p "$(dirname "$destination")" || sa_die "cannot create $(dirname "$destination")"
    rm -rf "$staging"
    cp -R "$source_dir" "$staging" || sa_die "cannot install $destination"
    : > "$staging/$MANAGED_MARKER"
    rm -rf "$destination"
    mv "$staging" "$destination" || sa_die "cannot install $destination"
}

# Delete a folder that this tool placed, and note it. With --dry-run, only note it without deleting it.
remove_directory() {
    [ -e "$1" ] || [ -L "$1" ] || return 0
    if [ -L "$1" ] || [ ! -f "$1/$MANAGED_MARKER" ]; then
        printf 'Warning: %s was not installed by this tool, so it is kept.\n' "$1"
        return 0
    fi
    [ "$DRY_RUN" -eq 1 ] || rm -rf "$1" || sa_die "cannot delete $1"
    delete_note "$1"
}

same_json() {
    [ "$(jq -S -c . "$1")" = "$(jq -S -c . "$2")" ]
}

run_install() {
    SOURCE_VERSION=$(source_version) || exit 2
    read_current
    check_destination "$SKILL_DESTINATION"
    check_destination "$ONBOARD_DESTINATION"
    check_destination "$PROFILE_DESTINATION"
    check_destination "$RULE_DESTINATION"
    read_manifest
    resolve_profiles
    check_profiles
    build_desired
    prune_settings
    stop_on_conflicts
    merge_settings
    build_manifest

    if cmp -s "$CURRENT" "$MERGED"; then CHANGED=no; else CHANGED=yes; fi
    MANIFEST_CHANGED=yes
    if [ "$MANIFEST_EXISTED" = yes ] && same_json "$OLD_MANIFEST" "$NEW_MANIFEST"; then MANIFEST_CHANGED=no; fi
    print_title "Install agent-airlock $SOURCE_VERSION"
    print_profiles
    if [ "$DRY_RUN" -eq 1 ]; then
        show_install
        printf '\nNext: run the same command without --dry-run.\n'
        return 0
    fi

    # Place the skills before writing the settings. The hooks in the settings call the scripts of the skills, so if
    # the order were reversed and placing the skills failed, hooks without scripts would remain in the settings.
    install_directory "$ROOT_DIR/skills/sandbox-allow" "$SKILL_DESTINATION"
    install_directory "$ROOT_DIR/skills/mcp-onboard" "$ONBOARD_DESTINATION"
    install_directory "$ROOT_DIR/skills/airlock-profile" "$PROFILE_DESTINATION"
    install_directory "$ROOT_DIR/rules" "$RULE_DESTINATION"
    SETTINGS_WRITTEN=no
    if [ "$CHANGED" = yes ]; then
        write_settings "$MERGED"
        SETTINGS_WRITTEN=yes
    fi
    if [ "$MANIFEST_CHANGED" = yes ]; then
        write_manifest "$NEW_MANIFEST"
    fi
    show_install
    printf '\nDone. Restart Claude Code and check the Config tab of /sandbox.\n'
}

# Show the result of the install (the plan with --dry-run). In a real run, call it after the writes, so that it does
# not look finished when a write failed partway.
show_install() {
    print_adopted
    print_changes "$MERGED"
    [ -z "$BACKUP" ] || printf '  Backup: %s\n' "$BACKUP"
    print_section "Files" "$HOME_DIR/.claude"
    printf '  %s\n' skills/sandbox-allow skills/mcp-onboard skills/airlock-profile rules/agent-airlock
    printf '\n'
    warn_ask_rules
    notice_mcp_hook
}

run_uninstall() {
    printf '{}\n' > "$DESIRED"
    read_current
    read_manifest
    prune_settings

    if cmp -s "$CURRENT" "$CLEAN"; then CHANGED=no; else CHANGED=yes; fi
    print_title "Uninstall agent-airlock"
    : > "$WORK_DIR/deleted"
    if [ "$DRY_RUN" -eq 1 ]; then
        [ "$MANIFEST_EXISTED" = yes ] && delete_note "$MANIFEST"
        for directory in "$SKILL_DESTINATION" "$ONBOARD_DESTINATION" "$PROFILE_DESTINATION" "$RULE_DESTINATION"; do
            remove_directory "$directory"
        done
        show_uninstall
        printf '\nNext: run the same command without --dry-run.\n'
        return 0
    fi

    SETTINGS_WRITTEN=no
    if [ "$CHANGED" = yes ]; then
        write_settings "$CLEAN"
        SETTINGS_WRITTEN=yes
    fi
    if [ "$MANIFEST_EXISTED" = yes ]; then
        rm -f "$MANIFEST" || sa_die "cannot delete $MANIFEST"
        delete_note "$MANIFEST"
    fi
    remove_directory "$SKILL_DESTINATION"
    remove_directory "$ONBOARD_DESTINATION"
    remove_directory "$PROFILE_DESTINATION"
    remove_directory "$RULE_DESTINATION"
    show_uninstall
    printf '\nDone. Restart Claude Code.\n'
}

# Note a location that was deleted (that will be deleted with --dry-run) as a path from ~/.claude.
delete_note() {
    printf '  - %s\n' "${1#"$HOME_DIR/.claude/"}" >> "$WORK_DIR/deleted"
}

# Show the result of the uninstall (the plan with --dry-run). In a real run, call it after the writes.
show_uninstall() {
    print_adopted
    print_changes "$CLEAN"
    [ -z "$BACKUP" ] || printf '  Backup: %s\n' "$BACKUP"
    print_section "Files" "$HOME_DIR/.claude"
    if [ -s "$WORK_DIR/deleted" ]; then cat "$WORK_DIR/deleted"; else printf '  No changes\n'; fi
    # Your own profiles were made by the user, so do not delete them. Tell the user where they are.
    [ ! -d "$USER_PROFILES_DIR" ] || printf '\nKept your own profiles: %s\n' "$USER_PROFILES_DIR"
}

main() {
    HOME_DIR=${HOME:-}
    OS_NAME=""
    PROFILES=""
    ADD_PROFILES=""
    REMOVE_PROFILES=""
    REMOVE_ALL=0
    PREVIOUS=""
    DRY_RUN=0
    UNINSTALL=0
    ADOPT=0
    LIST_PROFILES=0
    SHOW_VERSION=0
    BACKUP=""
    parse_options "$@"
    # The code that resolves paths reads a relative path as a path from /.
    case $HOME_DIR in
        "" | /*) ;;
        *) HOME_DIR="$(pwd)/$HOME_DIR" ;;
    esac
    if [ "$SHOW_VERSION" -eq 1 ]; then
        SOURCE_VERSION=$(source_version) || exit 2
        sa_out version "$SOURCE_VERSION"
        sa_out installed "$(installed_version)"
        exit 0
    fi
    USER_PROFILES_DIR="$HOME_DIR/.claude/agent-airlock/profiles"
    if [ "$LIST_PROFILES" -eq 1 ]; then
        list_profiles
        exit 0
    fi
    require_jq
    # If HOME is empty, the install target becomes /.claude.
    { [ -n "$HOME_DIR" ] && [ -d "$HOME_DIR" ]; } || sa_die "HOME is empty or not a directory"

    OS_NAME=${OS_NAME:-$(uname -s)}
    SETTINGS="$HOME_DIR/.claude/settings.json"
    MANIFEST="$HOME_DIR/.claude/agent-airlock.manifest.json"
    SKILL_DESTINATION="$HOME_DIR/.claude/skills/sandbox-allow"
    ONBOARD_DESTINATION="$HOME_DIR/.claude/skills/mcp-onboard"
    PROFILE_DESTINATION="$HOME_DIR/.claude/skills/airlock-profile"
    RULE_DESTINATION="$HOME_DIR/.claude/rules/agent-airlock"
    WORK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/agent-airlock.XXXXXX") || sa_die "cannot create a temporary directory"
    trap 'rm -rf "$WORK_DIR"' EXIT
    DESIRED="$WORK_DIR/desired"
    CURRENT="$WORK_DIR/current"
    CLEAN="$WORK_DIR/clean"
    PRUNED="$WORK_DIR/pruned"
    MERGED="$WORK_DIR/merged"
    OLD_MANIFEST="$WORK_DIR/old-manifest"
    NEW_MANIFEST="$WORK_DIR/new-manifest"

    if [ "$UNINSTALL" -eq 1 ]; then
        run_uninstall
    else
        run_install
    fi
}

main "$@"
