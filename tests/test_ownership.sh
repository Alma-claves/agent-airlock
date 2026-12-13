# Check that install.sh adds and removes only the values that this tool added.
# Uses a temporary HOME and a temporary copy of the repository. Does not change the real ~/.claude. Loaded by
# tests/run.sh.

OWN_WORK=$(mktemp -d "${TMPDIR:-/tmp}/ownership-test.XXXXXX")

own_reset() {
    OWN_HOME="$OWN_WORK/home$1"
    OWN_SETTINGS="$OWN_HOME/.claude/settings.json"
    OWN_MANIFEST="$OWN_HOME/.claude/agent-airlock.manifest.json"
    mkdir -p "$OWN_HOME"
}

own_run() {
    "$TEST_SHELL" install.sh --home "$OWN_HOME" --os Linux "$@"
}

# Copy the repository and run install.sh of the copy. Used to check the behavior when the base settings change.
own_copy_repo() {
    OWN_REPO="$OWN_WORK/repo$1"
    mkdir -p "$OWN_REPO"
    cp -R install.sh VERSION config skills rules lib "$OWN_REPO/"
}

own_run_copy() {
    "$TEST_SHELL" "$OWN_REPO/install.sh" --home "$OWN_HOME" --os Linux "$@"
}

own_json() {
    jq -S -c . "$1"
}

# 1. When a value is taken out of the base settings and the tool is installed again, that value is removed.
own_reset 1
own_copy_repo 1
own_run_copy >/dev/null
assert_contains "base settings change: the value is there before the install" "$(jq -c .sandbox.excludedCommands "$OWN_SETTINGS")" "git fetch --all --prune"
jq '.sandbox.excludedCommands -= ["git fetch --all --prune"]' "$OWN_REPO/config/base.json" > "$OWN_WORK/base1.json"
cp "$OWN_WORK/base1.json" "$OWN_REPO/config/base.json"
own_run_copy >/dev/null
assert_eq "base settings change: succeeds" 0 "$?"
assert_not_contains "base settings change: removes the value taken out" "$(jq -c .sandbox.excludedCommands "$OWN_SETTINGS")" "git fetch --all --prune"
assert_contains "base settings change: keeps the other values" "$(jq -c .sandbox.excludedCommands "$OWN_SETTINGS")" "git fetch origin"
assert_eq "base settings change: also takes it out of the manifest" 0 "$(jq '[.values[] | select(.path == ["sandbox", "excludedCommands"] and .element == "git fetch --all --prune")] | length' "$OWN_MANIFEST")"

# 2. When a profile is removed with --remove-profile, only the values of that profile are removed.
own_reset 2
own_run --profile node >/dev/null
assert_contains "profile removal: the value is there before the install" "$(jq -c .sandbox.network.allowedDomains "$OWN_SETTINGS")" "registry.npmjs.org"
own_run --remove-profile node >/dev/null
assert_not_contains "profile removal: removes the values of the profile" "$(jq -c .sandbox.network.allowedDomains "$OWN_SETTINGS")" "registry.npmjs.org"
assert_contains "profile removal: keeps the values of the base settings" "$(jq -c .sandbox.network.allowedDomains "$OWN_SETTINGS")" "github.com"
# Only the value of the base settings (the denial of writes to ~/.claude/skills) stays.
assert_eq "profile removal: also removes the cache locations" '{"denyWrite":["~/.claude/skills"]}' "$(jq -c .sandbox.filesystem "$OWN_SETTINGS")"

# 3. Values that the user had before the install stay after uninstall.
own_reset 3
mkdir -p "$OWN_HOME/.claude"
printf '%s\n' '{"sandbox":{"network":{"allowedDomains":["github.com","mine.example.com"]}}}' > "$OWN_SETTINGS"
own_run >/dev/null
assert_not_contains "existing values: not put in the manifest" "$(jq -c '.values[] | select(.element == "github.com")' "$OWN_MANIFEST")" "github.com"
own_run --uninstall >/dev/null
assert_eq "existing values: uninstall succeeds" 0 "$?"
assert_eq "existing values: kept after uninstall" '["github.com","mine.example.com"]' "$(jq -c .sandbox.network.allowedDomains "$OWN_SETTINGS")"

# 4. Values that the user added after the install stay after uninstall.
own_reset 4
own_run >/dev/null
jq '.sandbox.network.allowedDomains += ["added.example.com"] | .theme = "dark"' "$OWN_SETTINGS" > "$OWN_WORK/s4.json"
cp "$OWN_WORK/s4.json" "$OWN_SETTINGS"
own_run --uninstall >/dev/null
assert_eq "values added later: keeps the host" '["added.example.com"]' "$(jq -c .sandbox.network.allowedDomains "$OWN_SETTINGS")"
assert_eq "values added later: keeps the other keys" dark "$(jq -r .theme "$OWN_SETTINGS")"
assert_eq "values added later: removes the values of this tool" null "$(jq -c .sandbox.enabled "$OWN_SETTINGS")"

# 5. Values of this tool that the user changed stay after uninstall.
own_reset 5
own_run >/dev/null
jq '.sandbox.failIfUnavailable = false' "$OWN_SETTINGS" > "$OWN_WORK/s5.json"
cp "$OWN_WORK/s5.json" "$OWN_SETTINGS"
output=$(own_run --uninstall 2>&1)
assert_eq "changed value: uninstall succeeds" 0 "$?"
assert_eq "changed value: kept" false "$(jq -c .sandbox.failIfUnavailable "$OWN_SETTINGS")"
assert_contains "changed value: reported" "$output" "sandbox.failIfUnavailable"

# 6. Install and uninstall without other changes give back the same content as before the install.
own_reset 6
mkdir -p "$OWN_HOME/.claude"
cat > "$OWN_SETTINGS" <<'JSON'
{
  "theme": "dark",
  "permissions": { "allow": ["Bash(ls *)"], "deny": ["Bash(git push *)"] },
  "hooks": { "PermissionRequest": [{ "matcher": "Edit", "hooks": [{ "type": "command", "command": "sh mine.sh" }] }] }
}
JSON
before=$(own_json "$OWN_SETTINGS")
own_run --profile node,docker >/dev/null
own_run --uninstall >/dev/null
assert_eq "round trip: back to the original content" "$before" "$(own_json "$OWN_SETTINGS")"

# 7. Install and uninstall with no settings leave nothing.
own_reset 7
own_run --profile jvm >/dev/null
own_run --uninstall >/dev/null
assert_eq "round trip (new): back to an empty object" '{}' "$(own_json "$OWN_SETTINGS")"

# 8. When the manifest is broken, nothing is written.
own_reset 8
own_run >/dev/null
printf 'not json\n' > "$OWN_MANIFEST"
before=$(cat "$OWN_SETTINGS")
own_run >/dev/null 2>&1
assert_eq "broken manifest: exit code 1" 1 "$?"
assert_eq "broken manifest: does not change the settings" "$before" "$(cat "$OWN_SETTINGS")"
own_run --uninstall >/dev/null 2>&1
assert_eq "broken manifest: uninstall also exits with code 1" 1 "$?"
assert_eq "broken manifest: uninstall also does not change the settings" "$before" "$(cat "$OWN_SETTINGS")"
printf '%s\n' '{"v":1,"values":"x","containers":[]}' > "$OWN_MANIFEST"
own_run >/dev/null 2>&1
assert_eq "manifest of the wrong shape: exit code 1" 1 "$?"

# 9. An earlier install without a manifest is not changed without --adopt.
own_reset 9
own_run >/dev/null
rm "$OWN_MANIFEST"
before=$(cat "$OWN_SETTINGS")
output=$(own_run 2>&1)
assert_eq "no manifest: exit code 1" 1 "$?"
assert_contains "no manifest: points to --adopt" "$output" "--adopt"
assert_eq "no manifest: does not change the settings" "$before" "$(cat "$OWN_SETTINGS")"
own_run --uninstall >/dev/null 2>&1
assert_eq "no manifest: uninstall also exits with code 1" 1 "$?"

# 10. Adopt with --adopt removes the values of the earlier version and keeps the values of the user.
own_reset 10
own_run >/dev/null
rm "$OWN_MANIFEST"
jq '.sandbox.excludedCommands += ["gh *", "mine *"]' "$OWN_SETTINGS" > "$OWN_WORK/s10.json"
cp "$OWN_WORK/s10.json" "$OWN_SETTINGS"
output=$(own_run --adopt --dry-run)
assert_contains "adopt (dry run): shows the values to adopt" "$output" "gh *"
assert_contains "adopt (dry run): does not write" "$(jq -c .sandbox.excludedCommands "$OWN_SETTINGS")" "gh *"
if [ -e "$OWN_MANIFEST" ]; then fail "adopt (dry run): does not create the manifest"; else pass; fi
own_run --adopt >/dev/null
assert_eq "adopt: succeeds" 0 "$?"
assert_not_contains "adopt: removes the values of the earlier version" "$(jq -c .sandbox.excludedCommands "$OWN_SETTINGS")" '"gh *"'
assert_contains "adopt: keeps the values of the user" "$(jq -c .sandbox.excludedCommands "$OWN_SETTINGS")" "mine *"
if [ -f "$OWN_MANIFEST" ]; then pass; else fail "adopt: creates the manifest"; fi
own_run --uninstall >/dev/null
assert_eq "uninstall after adopt: keeps only the values of the user" '["mine *"]' "$(jq -c .sandbox.excludedCommands "$OWN_SETTINGS")"

# 11. Uninstall removes the skill, the rules, and the manifest.
own_reset 11
own_run >/dev/null
own_run --uninstall >/dev/null
if [ -e "$OWN_HOME/.claude/skills/sandbox-allow" ]; then fail "uninstall: removes the skill"; else pass; fi
if [ -e "$OWN_HOME/.claude/rules/agent-airlock" ]; then fail "uninstall: removes the rules"; else pass; fi
if [ -e "$OWN_MANIFEST" ]; then fail "uninstall: removes the manifest"; else pass; fi

# 12. --uninstall --dry-run writes nothing.
own_reset 12
own_run >/dev/null
before=$(cat "$OWN_SETTINGS")
own_run --uninstall --dry-run >/dev/null
assert_eq "uninstall (dry run): succeeds" 0 "$?"
assert_eq "uninstall (dry run): does not change the settings" "$before" "$(cat "$OWN_SETTINGS")"
if [ -f "$OWN_MANIFEST" ]; then pass; else fail "uninstall (dry run): keeps the manifest"; fi
if [ -d "$OWN_HOME/.claude/skills/sandbox-allow" ]; then pass; else fail "uninstall (dry run): keeps the skill"; fi

# 13. Installing again does not change the manifest.
own_reset 13
own_run --profile node >/dev/null
before=$(own_json "$OWN_MANIFEST")
own_run --profile node >/dev/null
assert_eq "rerun: the manifest does not change" "$before" "$(own_json "$OWN_MANIFEST")"

# 14. Uninstall and then install again give the same settings.
own_reset 14
own_run --profile node >/dev/null
first=$(own_json "$OWN_SETTINGS")
own_run --uninstall >/dev/null
own_run --profile node >/dev/null
assert_eq "install after uninstall: gives the same settings" "$first" "$(own_json "$OWN_SETTINGS")"

# 15. Uninstall with --adopt of an earlier install without a manifest also removes the values of the base settings
# and the profiles.
own_reset 15
own_run --profile node >/dev/null
rm "$OWN_MANIFEST"
jq '.theme = "dark"' "$OWN_SETTINGS" > "$OWN_WORK/s15.json"
cp "$OWN_WORK/s15.json" "$OWN_SETTINGS"
output=$(own_run --uninstall --adopt --dry-run)
assert_contains "uninstall with adopt (dry run): adopts the values of the base settings" "$output" "  sandbox.enabled = true"
assert_not_contains "uninstall with adopt (dry run): does not show that it removes a manifest that does not exist" "$output" "manifest.json"
own_run --uninstall --adopt >/dev/null
assert_eq "uninstall with adopt: succeeds" 0 "$?"
assert_eq "uninstall with adopt: removes the values of the base settings" null "$(jq -c .sandbox.enabled "$OWN_SETTINGS")"
assert_not_contains "uninstall with adopt: removes the values of the profile" "$(jq -c . "$OWN_SETTINGS")" "registry.npmjs.org"
assert_not_contains "uninstall with adopt: removes the hooks" "$(jq -c . "$OWN_SETTINGS")" "deny-prompt-hook.sh"
assert_eq "uninstall with adopt: keeps the values of the user" dark "$(jq -r .theme "$OWN_SETTINGS")"
if [ -e "$OWN_HOME/.claude/skills/sandbox-allow" ]; then fail "uninstall with adopt: removes the skill"; else pass; fi

# 16. Adopt with --adopt also adopts and removes the values of profiles that were not chosen this time.
own_reset 16
own_run --profile node >/dev/null
rm "$OWN_MANIFEST"
own_run --adopt >/dev/null
assert_eq "adopt (profile change): succeeds" 0 "$?"
assert_not_contains "adopt (profile change): removes the values of the profile that was not chosen" "$(jq -c .sandbox.network.allowedDomains "$OWN_SETTINGS")" "registry.npmjs.org"
assert_contains "adopt (profile change): keeps the values of the base settings" "$(jq -c .sandbox.network.allowedDomains "$OWN_SETTINGS")" "github.com"

rm -rf "$OWN_WORK"
