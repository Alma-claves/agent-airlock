# Check install.sh with a temporary HOME. Does not change the real ~/.claude. Loaded by tests/run.sh.

INSTALL_WORK=$(mktemp -d "${TMPDIR:-/tmp}/install-test.XXXXXX")

install_home_reset() {
    INSTALL_HOME="$INSTALL_WORK/home$1"
    INSTALL_SETTINGS="$INSTALL_HOME/.claude/settings.json"
    mkdir -p "$INSTALL_HOME"
}

install_run() {
    "$TEST_SHELL" install.sh --home "$INSTALL_HOME" "$@"
}

install_field() {
    printf '%s\n' "$1" | sed -n "s/^$2: //p"
}

# A new install.
install_home_reset 1
output=$(install_run --os Linux)
assert_eq "new: succeeds" 0 "$?"
assert_eq "new: creates the settings" true "$(jq -r .sandbox.enabled "$INSTALL_SETTINGS")"
assert_eq "new: adds the deny of the base settings" "$(jq '.permissions.deny | length' config/base.json)" "$(jq '.permissions.deny | length' "$INSTALL_SETTINGS")"
assert_contains "new: shows the added count for each setting" "$output" "  permissions.deny: $(jq '.permissions.deny | length' config/base.json) added"
assert_contains "new: tells that MCP tools stay blocked until allowed" "$output" "MCP tools stay blocked until you allow them"
assert_empty "new: prints no line longer than 120 characters" "$(printf '%s\n' "$output" | grep -v "$INSTALL_HOME" | grep -E '.{121}')"
assert_eq "new: registers the mcp hook" 1 \
    "$(jq '[.hooks.PreToolUse[]? | select(.matcher == "mcp__.*" and (.hooks[0].command | contains("mcp-allow-hook.sh")))] | length' "$INSTALL_SETTINGS")"
if [ -f "$INSTALL_HOME/.claude/skills/sandbox-allow/scripts/mcp-allow-hook.sh" ]; then pass; else fail "new: places the mcp hook"; fi
if [ -f "$INSTALL_HOME/.claude/skills/sandbox-allow/SKILL.md" ]; then pass; else fail "new: places the skill"; fi
if [ -f "$INSTALL_HOME/.claude/skills/sandbox-allow/scripts/allow.sh" ]; then pass; else fail "new: places the script"; fi
if [ -f "$INSTALL_HOME/.claude/skills/sandbox-allow/scripts/publish.sh" ]; then pass; else fail "new: places publish.sh"; fi
# The settings run publish.sh by its path, so that the prompt hook does not read the pattern as one for sh.
if [ -x "$INSTALL_HOME/.claude/skills/sandbox-allow/scripts/publish.sh" ]; then pass; else fail "new: publish.sh can be executed"; fi
if [ -x "$INSTALL_HOME/.claude/skills/sandbox-allow/scripts/run-approved.sh" ]; then pass; else fail "new: run-approved.sh can be executed"; fi
INSTALL_ASK=$(jq -c .permissions.ask config/base.json)
assert_eq "new: adds the ask rule for run-approved.sh" "$INSTALL_ASK" "$(jq -c .permissions.ask "$INSTALL_SETTINGS")"
assert_not_contains "new: does not warn about its own ask rule" "$output" "Warning: permissions.ask"
if [ -f "$INSTALL_HOME/.claude/rules/agent-airlock/sandbox.md" ]; then pass; else fail "new: places the rules"; fi
if [ -f "$INSTALL_HOME/.claude/skills/mcp-onboard/SKILL.md" ]; then pass; else fail "new: places the mcp-onboard skill"; fi
if [ -f "$INSTALL_HOME/.claude/skills/mcp-onboard/scripts/apply-list.sh" ]; then pass; else fail "new: places the script that writes the list"; fi
if [ -f "$INSTALL_HOME/.claude/skills/mcp-onboard/.agent-airlock-managed" ]; then pass; else fail "new: places the marker in the mcp-onboard skill"; fi
assert_contains "new: the MCP notice points to the document" "$output" "docs/allowance-flow.md, section 7"

# Running it again changes nothing.
before=$(cat "$INSTALL_SETTINGS")
output=$(install_run --os Linux)
assert_eq "rerun: succeeds" 0 "$?"
assert_contains "rerun: shows no changes" "$output" "  No changes"
assert_eq "rerun: the settings do not change" "$before" "$(cat "$INSTALL_SETTINGS")"
assert_empty "rerun: no duplicates" "$(jq -r '.permissions.deny | group_by(.) | map(select(length > 1)) | .[][0]' "$INSTALL_SETTINGS")"
assert_eq "rerun: no extra ask rule" "$INSTALL_ASK" "$(jq -c .permissions.ask "$INSTALL_SETTINGS")"
assert_not_contains "rerun: does not warn about its own ask rule" "$output" "Warning: permissions.ask"
assert_eq "rerun: no extra hook" 1 "$(jq '.hooks.PostToolUseFailure | length' "$INSTALL_SETTINGS")"
assert_eq "rerun: no extra prompt hook" 1 "$(jq '.hooks.PermissionRequest | length' "$INSTALL_SETTINGS")"

# Keep the settings installed by an earlier version and the hooks that the user added.
install_home_reset upgrade
mkdir -p "$INSTALL_HOME/.claude"
jq -n '{hooks: {
  PostToolUseFailure: [{matcher: "Bash", hooks: [{type: "command", command: "sh old.sh"}]}],
  PermissionRequest: [{matcher: "Edit", hooks: [{type: "command", command: "sh mine.sh"}]}]
}}' > "$INSTALL_SETTINGS"
install_run --os Linux >/dev/null
assert_eq "update: succeeds" 0 "$?"
assert_eq "update: keeps the earlier hook" true "$(jq '[.hooks.PostToolUseFailure[].hooks[].command] | index("sh old.sh") != null' "$INSTALL_SETTINGS")"
assert_eq "update: keeps the prompt hook of the user" true "$(jq '[.hooks.PermissionRequest[].hooks[].command] | index("sh mine.sh") != null' "$INSTALL_SETTINGS")"
assert_eq "update: adds one prompt hook" 1 "$(jq '[.hooks.PermissionRequest[] | select(.matcher == "Bash")] | length' "$INSTALL_SETTINGS")"

# Replace what is already installed.
touch "$INSTALL_HOME/.claude/skills/sandbox-allow/stale"
install_run --os Linux >/dev/null
if [ -e "$INSTALL_HOME/.claude/skills/sandbox-allow/stale" ]; then fail "rerun: does not keep old files"; else pass; fi

# --dry-run writes nothing.
install_home_reset 2
output=$(install_run --os Linux --dry-run)
assert_eq "dry-run: succeeds" 0 "$?"
assert_contains "dry-run: shows that nothing is written" "$output" "(dry run: nothing will be written)"
assert_contains "dry-run: shows the added values for each setting" "$output" "  sandbox.enabled
    + true"
assert_contains "dry-run: shows all the added values" "$output" "    + Bash(git rebase *)"
assert_contains "dry-run: shows the placement of the mcp-onboard skill" "$output" "  skills/mcp-onboard"
assert_contains "dry-run: shows what to do next" "$output" "Next: run the same command without --dry-run."
if [ -e "$INSTALL_HOME/.claude" ]; then fail "dry-run: creates nothing"; else pass; fi

# Profiles.
install_home_reset 3
install_run --os Linux --profile node,go >/dev/null
assert_contains "profile: adds the hosts" "$(jq -c .sandbox.network.allowedDomains "$INSTALL_SETTINGS")" "registry.npmjs.org"
assert_contains "profile: adds the second one too" "$(jq -c .sandbox.network.allowedDomains "$INSTALL_SETTINGS")" "proxy.golang.org"
assert_contains "profile: keeps the base settings too" "$(jq -c .sandbox.network.allowedDomains "$INSTALL_SETTINGS")" "github.com"
assert_not_contains "OS: leaves out ~/Library on Linux" "$(jq -c .sandbox.filesystem "$INSTALL_SETTINGS")" "Library"
assert_eq "OS: does not add macos on Linux" null "$(jq -c .sandbox.network.allowMachLookup "$INSTALL_SETTINGS")"

install_home_reset 4
install_run --os Darwin --profile node >/dev/null
assert_contains "OS: keeps ~/Library on macOS" "$(jq -c .sandbox.filesystem "$INSTALL_SETTINGS")" "Library"
assert_eq "OS: adds macos automatically on macOS" '["com.apple.trustd.agent"]' "$(jq -c .sandbox.network.allowMachLookup "$INSTALL_SETTINGS")"

# A profile chosen more than once is used only once.
install_run --os Darwin --profile macos,node,node >/dev/null
assert_eq "profile: records it in the manifest without duplicates" '["node","macos"]' "$(jq -c .profiles "$INSTALL_HOME/.claude/agent-airlock.manifest.json")"

# A relative path in --home. When the settings already exist, the same place is used too.
INSTALL_ROOT=$(pwd -P)
(cd "$INSTALL_WORK" && "$TEST_SHELL" "$INSTALL_ROOT/install.sh" --home "${INSTALL_HOME##*/}" --os Linux --remove-profile macos) >/dev/null
assert_eq "--home: succeeds with a relative path" 0 "$?"
assert_eq "--home: changes the same settings with a relative path" null "$(jq -c .sandbox.network.allowMachLookup "$INSTALL_SETTINGS")"

# The profiles in use are kept. --profile adds, --remove-profile removes some, and --remove-all-profiles removes all.
install_home_reset 15
INSTALL_MANIFEST="$INSTALL_HOME/.claude/agent-airlock.manifest.json"
install_run --os Linux --profile node >/dev/null
output=$(install_run --os Linux)
assert_eq "profiles in use: succeeds without --profile" 0 "$?"
assert_contains "profiles in use: keeps them without --profile" "$output" "Profiles: node"
assert_not_contains "profiles in use: shows no change when nothing changes" "$output" "  Added:"
assert_contains "profiles in use: keeps their values" "$(jq -c .sandbox.network.allowedDomains "$INSTALL_SETTINGS")" "registry.npmjs.org"
output=$(install_run --os Linux --profile go --dry-run)
assert_contains "--profile (dry run): shows the added profile" "$output" "  Added: go"
assert_eq "--profile (dry run): does not change the manifest" '["node"]' "$(jq -c .profiles "$INSTALL_MANIFEST")"
output=$(install_run --os Linux --profile go)
assert_contains "--profile: adds to the profiles in use" "$output" "Profiles: node, go"
assert_eq "--profile: records both in the manifest" '["node","go"]' "$(jq -c .profiles "$INSTALL_MANIFEST")"
output=$(install_run --os Linux --remove-profile node)
assert_contains "--remove-profile: keeps the other profiles" "$output" "Profiles: go"
assert_contains "--remove-profile: shows the removed profile" "$output" "  Removed: node"
assert_not_contains "--remove-profile: removes its values" "$(jq -c .sandbox.network.allowedDomains "$INSTALL_SETTINGS")" "registry.npmjs.org"
assert_contains "--remove-profile: keeps the values of the other profiles" "$(jq -c .sandbox.network.allowedDomains "$INSTALL_SETTINGS")" "proxy.golang.org"
before=$(cat "$INSTALL_SETTINGS")
output=$(install_run --os Linux --remove-profile node 2>&1)
assert_eq "--remove-profile: exit code 2 for a profile not in use" 2 "$?"
assert_contains "--remove-profile: shows the profiles in use" "$output" "(in use: go)"
assert_eq "--remove-profile: changes nothing for a profile not in use" "$before" "$(cat "$INSTALL_SETTINGS")"
output=$(install_run --os Linux --remove-all-profiles --profile node)
assert_contains "--remove-all-profiles with --profile: uses only the added profiles" "$output" "Profiles: node"
assert_contains "--remove-all-profiles with --profile: shows the removed profiles" "$output" "  Removed: go"
output=$(install_run --os Linux --remove-all-profiles)
assert_contains "--remove-all-profiles: uses no profile" "$output" "Profiles: none"
assert_eq "--remove-all-profiles: records no profile" '[]' "$(jq -c .profiles "$INSTALL_MANIFEST")"
assert_not_contains "--remove-all-profiles: removes the values of the profiles" "$(jq -c .sandbox.network.allowedDomains "$INSTALL_SETTINGS")" "registry.npmjs.org"
# A profile in use that no longer exists, and a manifest with an invalid profile name, stop with no change.
install_run --os Linux --profile node >/dev/null
jq '.profiles = ["node", "gone"]' "$INSTALL_MANIFEST" > "$INSTALL_WORK/manifest15.json"
cp "$INSTALL_WORK/manifest15.json" "$INSTALL_MANIFEST"
before=$(cat "$INSTALL_SETTINGS")
output=$(install_run --os Linux 2>&1)
assert_eq "missing profile: exit code 1" 1 "$?"
assert_contains "missing profile: tells how to stop using it" "$output" "run this again with --remove-profile gone"
assert_eq "missing profile: changes nothing" "$before" "$(cat "$INSTALL_SETTINGS")"
install_run --os Linux --remove-profile gone >/dev/null
assert_eq "missing profile: can be removed with --remove-profile" '["node"]' "$(jq -c .profiles "$INSTALL_MANIFEST")"
jq '.profiles = ["../x"]' "$INSTALL_MANIFEST" > "$INSTALL_WORK/manifest15.json"
cp "$INSTALL_WORK/manifest15.json" "$INSTALL_MANIFEST"
install_run --os Linux >/dev/null 2>&1
assert_eq "manifest: exit code 1 for an invalid profile name" 1 "$?"
# Wrong combinations of options are usage errors.
install_run --os Linux --profile go --remove-profile go >/dev/null 2>&1
assert_eq "options: exit code 2 for the same name in --profile and --remove-profile" 2 "$?"
install_run --os Linux --remove-all-profiles --remove-profile go >/dev/null 2>&1
assert_eq "options: exit code 2 for --remove-all-profiles with --remove-profile" 2 "$?"
install_run --os Linux --uninstall --remove-all-profiles >/dev/null 2>&1
assert_eq "options: exit code 2 for --uninstall with --remove-all-profiles" 2 "$?"
install_home_reset 16
install_run --os Darwin >/dev/null
install_run --os Darwin --remove-profile macos >/dev/null 2>&1
assert_eq "macOS: exit code 2 for removing macos" 2 "$?"

install_home_reset 5
install_run --os Linux --profile nosuch >/dev/null 2>&1
assert_eq "profile: exit code 2 for an unknown name" 2 "$?"
install_run --os Linux --profile ../base >/dev/null 2>&1
assert_eq "profile: exit code 2 for a path" 2 "$?"
if [ -e "$INSTALL_HOME/.claude" ]; then fail "profile: creates nothing on an error"; else pass; fi
output=$("$TEST_SHELL" install.sh --list-profiles)
assert_contains "--list-profiles: shows the list" "$output" "local-server"

# Merge into existing settings.
install_home_reset 6
mkdir -p "$INSTALL_HOME/.claude"
cat > "$INSTALL_SETTINGS" <<'JSON'
{
  "theme": "dark",
  "sandbox": { "network": { "allowedDomains": ["internal.example.com", "github.com"] } },
  "permissions": { "allow": ["Bash(ls *)"], "ask": ["Bash(rm *)"] }
}
JSON
original=$(cat "$INSTALL_SETTINGS")
output=$(install_run --os Linux)
assert_eq "merge: keeps the other keys" dark "$(jq -r .theme "$INSTALL_SETTINGS")"
assert_eq "merge: keeps the existing values first" internal.example.com "$(jq -r '.sandbox.network.allowedDomains[0]' "$INSTALL_SETTINGS")"
assert_eq "merge: does not duplicate the same value" 1 "$(jq '[.sandbox.network.allowedDomains[] | select(. == "github.com")] | length' "$INSTALL_SETTINGS")"
assert_contains "merge: keeps the existing allow" "$(jq -c .permissions.allow "$INSTALL_SETTINGS")" "Bash(ls *)"
assert_contains "merge: warns when another ask exists" "$output" "Warning: permissions.ask has 1 other rule(s)."
assert_eq "merge: keeps the existing ask and adds its own" "$(jq -c '["Bash(rm *)"] + .permissions.ask' config/base.json)" \
    "$(jq -c .permissions.ask "$INSTALL_SETTINGS")"
backup=$(install_field "$output" "  Backup")
assert_eq "merge: the backup keeps the original content" "$original" "$(cat "$backup")"
output=$(install_run --os Linux)
assert_contains "merge: counts only the other ask on a rerun" "$output" "Warning: permissions.ask has 1 other rule(s)."
# A rule that the user removed is put back.
jq '.permissions.ask = ["Bash(rm *)"]' "$INSTALL_SETTINGS" > "$INSTALL_WORK/edited" && cp "$INSTALL_WORK/edited" "$INSTALL_SETTINGS"
install_run --os Linux >/dev/null
assert_eq "merge: puts its own ask back when it was removed" "$(jq -c '["Bash(rm *)"] + .permissions.ask' config/base.json)" \
    "$(jq -c .permissions.ask "$INSTALL_SETTINGS")"
install_run --uninstall >/dev/null
assert_eq "merge: uninstall removes only its own ask" '["Bash(rm *)"]' "$(jq -c .permissions.ask "$INSTALL_SETTINGS")"
# Rules that differ only a little from its own one are counted as other rules, and are kept.
install_home_reset ask-close
mkdir -p "$INSTALL_HOME/.claude"
jq '{permissions: {ask: (.permissions.ask[0] | [sub(" \\*\\)$"; ")"), sub("^Bash\\("; "Bash(sh ")])}}' config/base.json > "$INSTALL_SETTINGS"
assert_eq "close ask: the rules without the last * and with sh in front" \
    '["Bash(~/.claude/skills/sandbox-allow/scripts/run-approved.sh)","Bash(sh ~/.claude/skills/sandbox-allow/scripts/run-approved.sh *)"]' \
    "$(jq -c .permissions.ask "$INSTALL_SETTINGS")"
INSTALL_CLOSE_ASK=$(jq -c .permissions.ask "$INSTALL_SETTINGS")
output=$(install_run --os Linux)
assert_contains "close ask: warns about both" "$output" "Warning: permissions.ask has 2 other rule(s)."
assert_eq "close ask: adds its own rule next to them" "$(jq -c --argjson close "$INSTALL_CLOSE_ASK" '$close + .permissions.ask' config/base.json)" \
    "$(jq -c .permissions.ask "$INSTALL_SETTINGS")"
install_run --uninstall >/dev/null
assert_eq "close ask: uninstall keeps them" "$INSTALL_CLOSE_ASK" "$(jq -c .permissions.ask "$INSTALL_SETTINGS")"
install_home_reset ask-only
install_run --os Linux >/dev/null
install_run --uninstall >/dev/null
assert_eq "uninstall: leaves no ask that this tool created" null "$(jq -c .permissions.ask "$INSTALL_SETTINGS")"

# Stop when values conflict.
install_home_reset 7
mkdir -p "$INSTALL_HOME/.claude"
printf '%s\n' '{"sandbox":{"enabled":false}}' > "$INSTALL_SETTINGS"
output=$(install_run --os Linux 2>&1)
assert_eq "value conflict: exit code 1" 1 "$?"
assert_contains "value conflict: shows the setting" "$output" "sandbox.enabled"
assert_eq "value conflict: does not change the settings" '{"sandbox":{"enabled":false}}' "$(jq -c . "$INSTALL_SETTINGS")"
if [ -e "$INSTALL_HOME/.claude/skills" ]; then fail "value conflict: does not place files either"; else pass; fi

install_home_reset 8
mkdir -p "$INSTALL_HOME/.claude"
printf '%s\n' '{"sandbox":{"credentials":{"files":[{"path":"~/.ssh","mode":"mask"}]}}}' > "$INSTALL_SETTINGS"
output=$(install_run --os Linux 2>&1)
assert_eq "value conflict: exit code 1 for the mode of credentials" 1 "$?"
assert_contains "value conflict: shows the path of the credentials" "$output" "~/.ssh"

# Invalid settings.
install_home_reset 9
mkdir -p "$INSTALL_HOME/.claude"
printf 'not json\n' > "$INSTALL_SETTINGS"
install_run --os Linux >/dev/null 2>&1
assert_eq "invalid: exit code 1 when not JSON" 1 "$?"
assert_eq "invalid: does not change" "not json" "$(cat "$INSTALL_SETTINGS")"
printf '[1]\n' > "$INSTALL_SETTINGS"
install_run --os Linux >/dev/null 2>&1
assert_eq "invalid: exit code 1 when not an object" 1 "$?"

# Do not replace files that this tool did not place.
install_home_reset 10
mkdir -p "$INSTALL_HOME/.claude/skills/sandbox-allow"
printf 'mine\n' > "$INSTALL_HOME/.claude/skills/sandbox-allow/SKILL.md"
output=$(install_run --os Linux 2>&1)
assert_eq "conflict: exit code 1" 1 "$?"
assert_contains "conflict: shows the place" "$output" "skills/sandbox-allow"
assert_eq "conflict: does not change the existing file" mine "$(cat "$INSTALL_HOME/.claude/skills/sandbox-allow/SKILL.md")"
if [ -e "$INSTALL_SETTINGS" ]; then fail "conflict: does not create the settings either"; else pass; fi

# Do not replace an mcp-onboard that this tool did not place either.
install_home_reset 10b
mkdir -p "$INSTALL_HOME/.claude/skills/mcp-onboard"
printf 'mine\n' > "$INSTALL_HOME/.claude/skills/mcp-onboard/SKILL.md"
output=$(install_run --os Linux 2>&1)
assert_eq "conflict (mcp-onboard): exit code 1" 1 "$?"
assert_contains "conflict (mcp-onboard): shows the place" "$output" "skills/mcp-onboard"
assert_eq "conflict (mcp-onboard): does not change the existing file" mine "$(cat "$INSTALL_HOME/.claude/skills/mcp-onboard/SKILL.md")"
if [ -e "$INSTALL_SETTINGS" ]; then fail "conflict (mcp-onboard): does not create the settings either"; else pass; fi

# A settings file that is a symlink.
install_home_reset 11
mkdir -p "$INSTALL_HOME/.claude" "$INSTALL_HOME/dot"
printf '{}\n' > "$INSTALL_HOME/dot/settings.json"
ln -s "$INSTALL_HOME/dot/settings.json" "$INSTALL_SETTINGS"
install_run --os Linux >/dev/null
if [ -L "$INSTALL_SETTINGS" ]; then pass; else fail "symlink: keeps the symlink"; fi
assert_eq "symlink: writes to the real path" true "$(jq -r .sandbox.enabled "$INSTALL_HOME/dot/settings.json")"

# Show guidance when jq is missing.
install_home_reset 12
mkdir -p "$INSTALL_WORK/bin"
ln -s "$(command -v dirname)" "$INSTALL_WORK/bin/dirname"
output=$(PATH="$INSTALL_WORK/bin" "$TEST_SHELL" install.sh --home "$INSTALL_HOME" 2>&1)
assert_eq "no jq: exit code 2" 2 "$?"
assert_contains "no jq: shows guidance" "$output" "jq"

# Uninstall removes mcp-onboard.
install_home_reset 13
install_run --os Linux >/dev/null
output=$(install_run --uninstall --dry-run)
assert_contains "uninstall dry-run: shows that mcp-onboard is removed" "$output" "  - skills/mcp-onboard"
assert_contains "uninstall dry-run: shows all the removed values" "$output" "    - Bash(git rebase *)"
if [ -d "$INSTALL_HOME/.claude/skills/mcp-onboard" ]; then pass; else fail "uninstall dry-run: keeps mcp-onboard"; fi
output=$(install_run --uninstall)
assert_eq "uninstall: succeeds" 0 "$?"
assert_contains "uninstall: shows that mcp-onboard was removed" "$output" "  - skills/mcp-onboard"
assert_contains "uninstall: shows the removed count" "$output" "  permissions.deny: $(jq '.permissions.deny | length' config/base.json) removed"
if [ -e "$INSTALL_HOME/.claude/skills/mcp-onboard" ]; then fail "uninstall: removes mcp-onboard"; else pass; fi
if [ -e "$INSTALL_HOME/.claude/skills/sandbox-allow" ]; then fail "uninstall: removes sandbox-allow too"; else pass; fi

# Uninstall keeps an mcp-onboard without the marker.
install_home_reset 14
install_run --os Linux >/dev/null
rm -f "$INSTALL_HOME/.claude/skills/mcp-onboard/.agent-airlock-managed"
output=$(install_run --uninstall --dry-run 2>&1)
assert_contains "uninstall dry-run: shows that mcp-onboard without the marker is kept" "$output" "skills/mcp-onboard was not installed by this tool, so it is kept"
assert_not_contains "uninstall dry-run: does not show mcp-onboard without the marker as removed" "$output" "  - skills/mcp-onboard"
output=$(install_run --uninstall 2>&1)
assert_contains "uninstall: shows that mcp-onboard without the marker is kept" "$output" "skills/mcp-onboard was not installed by this tool, so it is kept"
if [ -f "$INSTALL_HOME/.claude/skills/mcp-onboard/SKILL.md" ]; then pass; else fail "uninstall: keeps mcp-onboard without the marker"; fi

rm -rf "$INSTALL_WORK"
