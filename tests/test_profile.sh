# Check skills/airlock-profile with a temporary HOME. The real ~/.claude is not changed. Loaded by tests/run.sh.

PROFILE_WORK=$(mktemp -d "${TMPDIR:-/tmp}/profile-test.XXXXXX")
PROFILE_SCRIPT=skills/airlock-profile/scripts/profile.sh
PROFILE_DRAFT="$PROFILE_WORK/rust.json"
PROFILE_RUST='{"sandbox":{"filesystem":{"allowRead":["~/.cargo/registry"],"allowWrite":["~/.cargo/registry"]},"network":{"allowedDomains":["index.crates.io","static.crates.io"]}}}'

profile_home_reset() {
    PROFILE_HOME="$PROFILE_WORK/home$1"
    PROFILE_SAVED="$PROFILE_HOME/.claude/agent-airlock/profiles/rust.json"
    mkdir -p "$PROFILE_HOME/.claude"
}

profile_run() {
    "$TEST_SHELL" "$PROFILE_SCRIPT" "$@" --home "$PROFILE_HOME"
}

profile_field() {
    printf '%s\n' "$1" | sed -n "s/^$2: //p"
}

# check: a correct profile.
profile_home_reset 1
printf '%s\n' "$PROFILE_RUST" > "$PROFILE_DRAFT"
output=$(profile_run check "$PROFILE_DRAFT")
assert_eq "check: exit code 0 when correct" 0 "$?"
assert_eq "check: the result is ok" ok "$(profile_field "$output" result)"
assert_eq "check: shows the number of settings to add" '`allowedDomains` 2, `allowRead` 1, `allowWrite` 1' "$(profile_field "$output" settings)"
if [ -e "$PROFILE_HOME/.claude/agent-airlock" ]; then fail "check: does not write anything"; else pass; fi

# check: values that need confirmation.
while IFS='|' read -r label json; do
    [ -n "$label" ] || continue
    printf '%s\n' "$json" > "$PROFILE_DRAFT"
    output=$(profile_run check "$PROFILE_DRAFT")
    assert_eq "confirm (${label}): exit code 0" 0 "$?"
    assert_eq "confirm (${label}): the result is confirm" confirm "$(profile_field "$output" result)"
done <<'LIST'
command that runs outside the sandbox|{"sandbox":{"excludedCommands":["terraform plan *"]},"permissions":{"allow":["Bash(terraform plan *)"],"deny":["Bash(terraform apply*)"]}}
wildcard host|{"sandbox":{"network":{"allowedDomains":["*.example.com"]}}}
localhost|{"sandbox":{"network":{"allowLocalBinding":true}}}
Mach service|{"sandbox":{"network":{"allowMachLookup":["com.apple.trustd.agent"]}}}
LIST

# check: refused values and errors in the form.
while IFS='|' read -r label json expected; do
    [ -n "$label" ] || continue
    printf '%s\n' "$json" > "$PROFILE_DRAFT"
    output=$(profile_run check "$PROFILE_DRAFT" 2>&1)
    assert_eq "refuse (${label}): exit code 1" 1 "$?"
    assert_eq "refuse (${label}): the result is refuse" refuse "$(profile_field "$output" result)"
    assert_contains "refuse (${label}): shows the reason" "$output" "$expected"
done <<'LIST'
not JSON|not json|not valid JSON
not an object|[]|must be a JSON object
empty|{}|no values
null|{"sandbox":null}|null is not allowed
unknown key|{"hooks":{}}|hooks cannot be set in a profile
safety key|{"sandbox":{"enabled":false}}|sandbox.enabled cannot be set in a profile
additional directories|{"permissions":{"additionalDirectories":["~/work"]}}|permissions.additionalDirectories cannot be set in a profile
setting that asks for approval|{"permissions":{"ask":["Bash(rm *)"]}}|permissions.ask cannot be set in a profile
not an array|{"sandbox":{"network":{"allowedDomains":"example.com"}}}|must be an array of strings
key that is not an object|{"sandbox":{"network":[]}}|sandbox.network must be an object
duplicate|{"sandbox":{"network":{"allowedDomains":["example.com","example.com"]}}}|more than once
surrounding spaces|{"sandbox":{"network":{"allowedDomains":[" example.com"]}}}|surrounding spaces
false|{"sandbox":{"network":{"allowLocalBinding":false}}}|can only be true
MCP allowance|{"permissions":{"allow":["mcp__example__get_item"]}}|is not a Bash(...) rule
broad deny|{"permissions":{"deny":["Bash(*)"]}}|is too broad
unrelated allowance|{"sandbox":{"excludedCommands":["terraform plan *"]},"permissions":{"allow":["Bash(terraform plan *)","Bash(rm *)"]}}|is not an operation of a command in excludedCommands
command without a rule|{"sandbox":{"excludedCommands":["terraform plan *"]}}|has no allow or deny rule
form of a git deny|{"permissions":{"deny":["Bash(git stash *)"]}}|needs Bash(git * stash *) next to it
IP address|{"sandbox":{"network":{"allowedDomains":["192.0.2.1"]}}}|refuse: domain 192.0.2.1
credentials|{"sandbox":{"filesystem":{"allowRead":["~/.ssh"]}}}|refuse: read ~/.ssh
interpreter|{"sandbox":{"excludedCommands":["python3 *"]},"permissions":{"allow":["Bash(python3 *)"]}}|refuse: exclude python3 *
inside Gradle|{"sandbox":{"filesystem":{"allowWrite":["~/.gradle/caches"]}}}|could replace a program
all of npm|{"sandbox":{"filesystem":{"allowWrite":["~/.npm"]}}}|could replace a program
pnpm home|{"sandbox":{"filesystem":{"allowWrite":["~/Library/pnpm"]}}}|could replace a program
Playwright browsers (macOS)|{"sandbox":{"filesystem":{"allowWrite":["~/Library/Caches/ms-playwright"]}}}|could replace a program
Playwright browsers (Linux)|{"sandbox":{"filesystem":{"allowWrite":["~/.cache/ms-playwright/chromium-1"]}}}|could replace a program
LIST

# check: refuse writes to a place in PATH.
printf '%s\n' '{"sandbox":{"filesystem":{"allowWrite":["~/.cargo"]}}}' > "$PROFILE_DRAFT"
output=$(PATH="$PATH:$PROFILE_HOME/.cargo/bin" profile_run check "$PROFILE_DRAFT")
assert_eq "PATH: exit code 1" 1 "$?"
assert_contains "PATH: shows the reason" "$output" "is a PATH directory or contains one"

# check: names.
for name in node Rust; do
    printf '%s\n' "$PROFILE_RUST" > "$PROFILE_WORK/$name.json"
    profile_run check "$PROFILE_WORK/$name.json" >/dev/null
    assert_eq "name (${name}): exit code 1" 1 "$?"
done
assert_eq "name: the list of bundled names matches config/profiles" \
    "$(for file in config/profiles/*.json; do basename "$file" .json; done | tr '\n' ' ' | sed 's/ $//')" \
    "$(sed -n 's/^BUNDLED_NAMES="\(.*\)"$/\1/p' "$PROFILE_SCRIPT")"

# check --bundled: every bundled profile passes, and values that a bundled profile cannot have are refused.
for file in config/profiles/*.json; do
    profile_run check "$file" --bundled >/dev/null
    assert_eq "bundled: $file passes the check" 0 "$?"
done
for json in '{"sandbox":{"network":{"allowedDomains":["*.example.com"]}}}' '{"sandbox":{"filesystem":{"allowRead":["/opt/example"]}}}'; do
    printf '%s\n' "$json" > "$PROFILE_DRAFT"
    profile_run check "$PROFILE_DRAFT" >/dev/null
    assert_eq "your own: the conditions only for bundled profiles do not apply [$json]" 0 "$?"
    profile_run check "$PROFILE_DRAFT" --bundled >/dev/null
    assert_eq "bundled: exit code 1 for a value it cannot have [$json]" 1 "$?"
done

# save: by default it does not write, and it saves only when the checksum matches.
profile_home_reset 2
printf '%s\n' "$PROFILE_RUST" > "$PROFILE_DRAFT"
output=$(profile_run save "$PROFILE_DRAFT")
assert_eq "save dry run: exit code 0" 0 "$?"
assert_eq "save dry run: shows that it does not write" "no (dry run)" "$(profile_field "$output" written)"
assert_contains "save dry run: shows the diff" "$output" "  +$PROFILE_RUST"
if [ -e "$PROFILE_SAVED" ]; then fail "save dry run: does not save"; else pass; fi
expect=$(profile_field "$output" expect)
profile_run save "$PROFILE_DRAFT" --apply >/dev/null 2>&1
assert_eq "save: exit code 2 without --expect" 2 "$?"
profile_run save "$PROFILE_DRAFT" --apply --expect 0000 >/dev/null 2>&1
assert_eq "save: exit code 1 when the checksum differs" 1 "$?"
if [ -e "$PROFILE_SAVED" ]; then fail "save: does not save when the checksum differs"; else pass; fi
printf '%s\n' '{"v":1,"profiles":["node","macos"],"values":[],"containers":[]}' > "$PROFILE_HOME/.claude/agent-airlock.manifest.json"
output=$(profile_run save "$PROFILE_DRAFT" --apply --expect "$expect")
assert_eq "save: exit code 0" 0 "$?"
assert_eq "save: saves the same content" "$(cat "$PROFILE_DRAFT")" "$(cat "$PROFILE_SAVED")"
assert_contains "save: shows the install command that adds the new profile" "$output" "  sh install.sh --dry-run --profile rust"
printf '%s\n' '{"v":1,"profiles":["node","rust"],"values":[],"containers":[]}' > "$PROFILE_HOME/.claude/agent-airlock.manifest.json"
output=$(profile_run save "$PROFILE_DRAFT" --apply --expect "$expect")
assert_contains "save: shows the install command without --profile for a profile in use" "$output" "  sh install.sh --dry-run
  sh install.sh"

# save: an update keeps a backup of the previous content.
before=$(cat "$PROFILE_SAVED")
jq '.sandbox.network.allowedDomains += ["*.example.com"]' "$PROFILE_SAVED" > "$PROFILE_DRAFT"
output=$(profile_run save "$PROFILE_DRAFT")
assert_contains "save update: shows that --yes is needed" "$(profile_field "$output" notice)" "--yes"
expect=$(profile_field "$output" expect)
profile_run save "$PROFILE_DRAFT" --apply --expect "$expect" >/dev/null 2>&1
assert_eq "save update: exit code 1 without --yes" 1 "$?"
assert_eq "save update: does not change without --yes" "$before" "$(cat "$PROFILE_SAVED")"
output=$(profile_run save "$PROFILE_DRAFT" --apply --expect "$expect" --yes)
assert_eq "save update: exit code 0" 0 "$?"
assert_eq "save update: writes the new content" "$(cat "$PROFILE_DRAFT")" "$(cat "$PROFILE_SAVED")"
assert_eq "save update: keeps the previous content in the backup" "$before" "$(cat "$(profile_field "$output" backup)")"

# A relative path given to --home uses the same place, relative to the working directory.
PROFILE_ROOT=$(pwd -P)
output=$(cd "$PROFILE_HOME/.." && "$TEST_SHELL" "$PROFILE_ROOT/$PROFILE_SCRIPT" show rust --home "${PROFILE_HOME##*/}")
assert_eq "--home: reads the same place with a relative path" "$(cat "$PROFILE_SAVED")" "$output"

# save: does not save when there is a refused value.
printf '%s\n' '{"sandbox":{"filesystem":{"allowRead":["~/.ssh"]}}}' > "$PROFILE_DRAFT"
before=$(cat "$PROFILE_SAVED")
output=$(profile_run save "$PROFILE_DRAFT")
assert_eq "save refused: exit code 1" 1 "$?"
assert_not_contains "save refused: does not show the checksum" "$output" "expect:"
assert_eq "save refused: does not change" "$before" "$(cat "$PROFILE_SAVED")"

# show.
assert_eq "show: shows the saved content" "$before" "$(profile_run show rust)"
profile_run show nosuch >/dev/null 2>&1
assert_eq "show: exit code 1 when missing" 1 "$?"
profile_run show ../rust >/dev/null 2>&1
assert_eq "show: exit code 2 for a path" 2 "$?"

# candidates: shows only the values that are not in the manifest, in the form of a profile.
profile_home_reset 3
"$TEST_SHELL" install.sh --home "$PROFILE_HOME" --os Linux --profile node >/dev/null
output=$(profile_run candidates)
assert_eq "candidates: empty when nothing was added" '{}' "$(printf '%s\n' "$output" | sed '$d' | jq -c .)"
jq '.sandbox.network.allowedDomains += ["static.crates.io"]
    | .sandbox.excludedCommands += ["terraform plan *"]
    | .permissions.allow += ["Bash(terraform plan *)", "mcp__example__get_item"]
    | .permissions.additionalDirectories = ["~/work"]' "$PROFILE_HOME/.claude/settings.json" > "$PROFILE_WORK/settings.json"
cp "$PROFILE_WORK/settings.json" "$PROFILE_HOME/.claude/settings.json"
output=$(profile_run candidates)
assert_eq "candidates: shows only the allowances added one by one" \
    '{"permissions":{"allow":["Bash(terraform plan *)"]},"sandbox":{"excludedCommands":["terraform plan *"],"network":{"allowedDomains":["static.crates.io"]}}}' \
    "$(printf '%s\n' "$output" | sed '$d' | jq -S -c .)"
assert_contains "candidates: shows the number of values of kinds a profile cannot have" "$(profile_field "$output" skipped)" "2 ("
assert_eq "candidates: does not change the settings" "$(cat "$PROFILE_WORK/settings.json")" "$(cat "$PROFILE_HOME/.claude/settings.json")"
profile_home_reset 4
profile_run candidates >/dev/null 2>&1
assert_eq "candidates: exit code 1 when the settings cannot be read" 1 "$?"

# Usage errors.
for arguments in "" "nosuch" "check" "check $PROFILE_WORK/nosuch.json" "check $PROFILE_DRAFT --apply" "save $PROFILE_DRAFT --bundled" "candidates extra"; do
    # shellcheck disable=SC2086
    "$TEST_SHELL" "$PROFILE_SCRIPT" $arguments >/dev/null 2>&1
    assert_eq "usage: exit code 2 [${arguments#* }]" 2 "$?"
done

# bash 3.2 reads a non-ASCII byte right after a variable name as part of the name (the same check as test_allow.sh).
assert_empty "profile.sh: has no non-ASCII character right after a variable" \
    "$(LC_ALL=C grep -nE '\$[A-Za-z_][A-Za-z0-9_]*[^ -~]' "$PROFILE_SCRIPT" | LC_ALL=C grep -vE '^[0-9]+:[[:space:]]*#')"

# install.sh: adds your own profile, and removes it with --remove-profile.
profile_install() {
    "$TEST_SHELL" install.sh --home "$PROFILE_HOME" --os Linux "$@"
}
profile_home_reset 5
mkdir -p "$PROFILE_HOME/.claude/agent-airlock/profiles"
printf '%s\n' "$PROFILE_RUST" > "$PROFILE_SAVED"
assert_contains "install: shows your own profile in the list" "$("$TEST_SHELL" install.sh --list-profiles --home "$PROFILE_HOME")" "rust (own)"
output=$(profile_install --profile node,rust)
assert_eq "install: succeeds with your own profile" 0 "$?"
assert_contains "install: shows your own profile as your own" "$output" "Profiles: node, rust (own)"
domains=$(jq -c .sandbox.network.allowedDomains "$PROFILE_HOME/.claude/settings.json")
assert_contains "install: adds the values of your own profile" "$domains" "static.crates.io"
assert_contains "install: also adds the bundled values" "$domains" "registry.npmjs.org"
assert_eq "install: records the names in the manifest" '["node","rust"]' "$(jq -c .profiles "$PROFILE_HOME/.claude/agent-airlock.manifest.json")"
if [ -f "$PROFILE_HOME/.claude/skills/airlock-profile/SKILL.md" ] && [ -f "$PROFILE_HOME/.claude/skills/airlock-profile/.agent-airlock-managed" ]; then
    pass
else
    fail "install: places the airlock-profile skill and the marker"
fi
"$TEST_SHELL" "$PROFILE_HOME/.claude/skills/airlock-profile/scripts/profile.sh" check "$PROFILE_SAVED" --home "$PROFILE_HOME" >/dev/null
assert_eq "install: the installed script runs" 0 "$?"
profile_install --remove-profile rust >/dev/null
assert_not_contains "install: removes the values of your own profile that was removed" "$(jq -c .sandbox.network.allowedDomains "$PROFILE_HOME/.claude/settings.json")" "static.crates.io"

# install.sh: changes nothing for your own profile with a refused value, or with the same name as a bundled profile.
before=$(cat "$PROFILE_HOME/.claude/settings.json")
printf '%s\n' '{"sandbox":{"filesystem":{"allowRead":["~/.ssh"]}}}' > "$PROFILE_SAVED"
output=$(profile_install --profile rust 2>&1)
assert_eq "install: exit code 1 when there is a refused value" 1 "$?"
assert_contains "install: shows the refused value" "$output" "refuse: read ~/.ssh"
assert_eq "install: does not change the settings when there is a refused value" "$before" "$(cat "$PROFILE_HOME/.claude/settings.json")"
printf '%s\n' "$PROFILE_RUST" > "$PROFILE_HOME/.claude/agent-airlock/profiles/node.json"
output=$(profile_install --profile node 2>&1)
assert_eq "install: exit code 2 for the same name as a bundled profile" 2 "$?"
assert_contains "install: shows the name in conflict" "$output" "both a bundled profile and your own are named node"
rm "$PROFILE_HOME/.claude/agent-airlock/profiles/node.json"

# uninstall: removes the skill and keeps your own profiles.
output=$(profile_install --uninstall)
assert_eq "uninstall: shows the place of your own profiles" "$PROFILE_HOME/.claude/agent-airlock/profiles" "$(profile_field "$output" "Kept your own profiles")"
if [ -f "$PROFILE_SAVED" ]; then pass; else fail "uninstall: keeps your own profiles"; fi
if [ -e "$PROFILE_HOME/.claude/skills/airlock-profile" ]; then fail "uninstall: removes the airlock-profile skill"; else pass; fi

# Do not replace an airlock-profile that this tool did not place.
profile_home_reset 6
mkdir -p "$PROFILE_HOME/.claude/skills/airlock-profile"
printf 'mine\n' > "$PROFILE_HOME/.claude/skills/airlock-profile/SKILL.md"
profile_install >/dev/null 2>&1
assert_eq "conflict (airlock-profile): exit code 1" 1 "$?"
assert_eq "conflict (airlock-profile): does not change the existing file" mine "$(cat "$PROFILE_HOME/.claude/skills/airlock-profile/SKILL.md")"

# The skill document.
PROFILE_SKILL=$(cat skills/airlock-profile/SKILL.md 2>/dev/null)
assert_eq "SKILL.md (airlock-profile): name" "name: airlock-profile" "$(sed -n '2p' skills/airlock-profile/SKILL.md 2>/dev/null)"
for stage in "Stage 1: Decide the target" "Stage 2: Gather material" "Stage 3: Write a draft" "Stage 4: Check the draft" "Stage 5: Save and install (the user)" "Stage 6: Verify"; do
    assert_contains "SKILL.md (airlock-profile): has $stage" "$PROFILE_SKILL" "## $stage"
done
for command in "check /" "save /" "show " "candidates"; do
    assert_contains "SKILL.md (airlock-profile): shows how to call $command" "$PROFILE_SKILL" "sh ~/.claude/skills/airlock-profile/scripts/profile.sh $command"
done
assert_contains "SKILL.md (airlock-profile): Claude does not show the value of expect" "$PROFILE_SKILL" "Claude does not show the value of \`expect:\`"
for file in config/profiles/*.json; do
    name=$(basename "$file" .json)
    assert_contains "SKILL.md (airlock-profile): lists $name as a name that cannot be used" "$(printf '%s\n' "$PROFILE_SKILL" | grep 'cannot use a bundled name')" "\`$name\`"
done

rm -rf "$PROFILE_WORK"
