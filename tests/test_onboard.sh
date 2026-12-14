# Test skills/mcp-onboard/scripts/apply-list.sh with a temporary HOME. The real ~/.claude is not changed.
# tests/run.sh loads this file.

ONBOARD_WORK=$(mktemp -d "${TMPDIR:-/tmp}/onboard-test.XXXXXX")
ONBOARD_SCRIPT=skills/mcp-onboard/scripts/apply-list.sh

# Create the settings of the temporary HOME again from the JSON in the first argument.
onboard_reset() {
    ONBOARD_HOME="$ONBOARD_WORK/home$2"
    ONBOARD_SETTINGS="$ONBOARD_HOME/.claude/settings.json"
    ONBOARD_LIST="$ONBOARD_WORK/list$2"
    mkdir -p "$ONBOARD_HOME/.claude"
    printf '%s\n' "$1" > "$ONBOARD_SETTINGS"
}

onboard_run() {
    # Put the log under the temporary HOME, whatever SANDBOX_ALLOW_LOG another test left.
    SANDBOX_ALLOW_LOG="$ONBOARD_HOME/.claude/sandbox-allow.log" \
        "$TEST_SHELL" "$ONBOARD_SCRIPT" "$ONBOARD_LIST" --server example --home "$ONBOARD_HOME" "$@"
}

# Compute the checksum of the list (SHA-256 in hex) separately from the script.
onboard_sum() {
    if command -v shasum >/dev/null 2>&1; then
        shasum -a 256 < "$ONBOARD_LIST" | awk '{ print $1 }'
    else
        sha256sum < "$ONBOARD_LIST" | awk '{ print $1 }'
    fi
}

# Write with the checksum of the current list passed to --expect.
onboard_apply() {
    onboard_run --apply --expect "$(onboard_sum)" "$@"
}

onboard_allow() {
    jq -c '.permissions.allow // []' "$ONBOARD_SETTINGS"
}

onboard_deny() {
    jq -c '.permissions.deny // []' "$ONBOARD_SETTINGS"
}

# By default, nothing is written.
onboard_reset '{}' 1
cat > "$ONBOARD_LIST" <<'LIST'
# mcp-onboard: proposed split for server example
# get_item: Gets one item. annotation: readOnlyHint=true (tool definition)
mcpallow mcp__example__get_item

# create_item: Creates an item. annotation: none. guess: write ("creates")
mcpdeny	mcp__example__create_item
LIST
before=$(cat "$ONBOARD_SETTINGS")
output=$(onboard_run 2>&1)
assert_eq "default: exit code 0" 0 "$?"
assert_eq "default: does not change the settings" "$before" "$(cat "$ONBOARD_SETTINGS")"
assert_contains "default: shows that nothing is written" "$output" "written: no (dry run)"
assert_contains "default: shows that the mcpallow line will be written" "$output" "3 mcpallow mcp__example__get_item: will be written"
assert_contains "default: shows that the mcpdeny line will be written" "$output" "6 mcpdeny mcp__example__create_item: will be written"
if [ -e "$ONBOARD_HOME/.claude/sandbox-allow.log" ]; then fail "default: does not write the log"; else pass; fi
assert_contains "default: shows the checksum of the list at the end" "$output" "expect: $(onboard_sum)"
assert_eq "default: the checksum is SHA-256 in 64 hex characters" 64 "$(printf '%s\n' "$output" | sed -n 's/^expect: //p' | tr -d '\n' | wc -c | tr -d ' ')"
# Show all lines used for writing, then show the checksum on the last line.
assert_contains "default: shows all lines used for writing, then the checksum" "$output" "entries:
  line 3 mcpallow mcp__example__get_item
  line 6 mcpdeny mcp__example__create_item
expect: $(onboard_sum)"
assert_eq "default: the checksum is the last line" "expect: $(onboard_sum)" "$(printf '%s\n' "$output" | tail -n 1)"
output=$(onboard_run --dry-run 2>&1)
assert_eq "--dry-run: does not change the settings" "$before" "$(cat "$ONBOARD_SETTINGS")"

# --apply without --expect stops without writing anything.
output=$(onboard_run --apply 2>&1)
assert_eq "no --expect: exit code 2" 2 "$?"
assert_contains "no --expect: shows the reason" "$output" "--apply needs --expect"
assert_eq "no --expect: does not change the settings" "$before" "$(cat "$ONBOARD_SETTINGS")"

# If the list changed after it was checked, --apply stops without writing anything. The added line is a valid line
# that is not a duplicate (so that no other reason stops it, and the test fails if the match check is removed).
old_sum=$(onboard_sum)
cp "$ONBOARD_LIST" "$ONBOARD_WORK/list1.orig"
printf 'mcpdeny mcp__example__delete_item\n' >> "$ONBOARD_LIST"
output=$(onboard_run --apply --expect "$old_sum" 2>&1)
assert_eq "--expect mismatch: exit code 1" 1 "$?"
assert_contains "--expect mismatch: shows the reason" "$output" "does not match --expect (${old_sum})"
assert_contains "--expect mismatch: shows that nothing was written" "$output" "written: no"
assert_eq "--expect mismatch: does not change the settings" "$before" "$(cat "$ONBOARD_SETTINGS")"
if [ -e "$ONBOARD_HOME/.claude/sandbox-allow.log" ]; then fail "--expect mismatch: does not write the log"; else pass; fi
cp "$ONBOARD_WORK/list1.orig" "$ONBOARD_LIST"

# --apply writes mcpallow and mcpdeny.
output=$(onboard_apply 2>&1)
assert_eq "--apply: exit code 0" 0 "$?"
assert_eq "--apply: writes mcpallow to allow" '["mcp__example__get_item"]' "$(onboard_allow)"
assert_eq "--apply: writes mcpdeny to deny" '["mcp__example__create_item"]' "$(onboard_deny)"
assert_contains "--apply: shows that it was written" "$output" "written: yes"
assert_contains "--apply: logs the default reason" "$(cat "$ONBOARD_HOME/.claude/sandbox-allow.log")" "set from an mcp-onboard list"
if ls "$ONBOARD_HOME/.claude/" | grep -q 'settings.json.bak'; then pass; else fail "--apply: allow.sh add makes a backup"; fi

# Running again does not add duplicates.
output=$(onboard_apply 2>&1)
assert_eq "run again: exit code 0" 0 "$?"
assert_contains "run again: shows that it is already present" "$output" "mcp__example__get_item: already present"
assert_eq "run again: allow does not grow" '["mcp__example__get_item"]' "$(onboard_allow)"

# --reason is passed to allow.sh.
onboard_reset '{}' 2
printf 'mcpdeny mcp__example__delete_item\n' > "$ONBOARD_LIST"
onboard_apply --reason "delete tickets" >/dev/null 2>&1
assert_contains "--reason: logs the reason" "$(cat "$ONBOARD_HOME/.claude/sandbox-allow.log")" "delete tickets"

# A last line without a newline at the end is also read.
onboard_reset '{}' 2b
printf 'mcpallow mcp__example__get_item\nmcpdeny mcp__example__a' > "$ONBOARD_LIST"
output=$(onboard_apply 2>&1)
assert_eq "no final newline: exit code 0" 0 "$?"
assert_eq "no final newline: writes the last line to deny" '["mcp__example__a"]' "$(onboard_deny)"

# A line of another server is not accepted, and no line is written.
onboard_reset '{}' 2c
before=$(cat "$ONBOARD_SETTINGS")
printf 'mcpdeny mcp__example__create_item\nmcpallow mcp__other__get_item\n' > "$ONBOARD_LIST"
output=$(onboard_apply 2>&1)
assert_eq "other server: exit code 1" 1 "$?"
assert_contains "other server: shows the reason" "$output" "invalid: line 2: mcp__other__get_item is a tool of server other"
assert_eq "other server: writes no line" "$before" "$(cat "$ONBOARD_SETTINGS")"
# A server whose name only starts with the --server name (examplex) is also treated as another server.
printf 'mcpdeny mcp__examplex__get_item\n' > "$ONBOARD_LIST"
output=$(onboard_apply 2>&1)
assert_contains "other server (name with the same start): not accepted" "$output" "is a tool of server examplex"
assert_eq "other server (name with the same start): does not write" "$before" "$(cat "$ONBOARD_SETTINGS")"

# --server is required, and the form of the name is checked.
output=$(SANDBOX_ALLOW_LOG="$ONBOARD_HOME/.claude/sandbox-allow.log" "$TEST_SHELL" "$ONBOARD_SCRIPT" "$ONBOARD_LIST" --home "$ONBOARD_HOME" 2>&1)
assert_eq "no --server: exit code 2" 2 "$?"
assert_contains "no --server: shows the reason" "$output" "name the server with --server"
for bad_server in 'a__b' 'ex ample' 'ex*'; do
    "$TEST_SHELL" "$ONBOARD_SCRIPT" "$ONBOARD_LIST" --server "$bad_server" --home "$ONBOARD_HOME" >/dev/null 2>&1
    assert_eq "--server form (${bad_server}): exit code 2" 2 "$?"
done
assert_eq "bad --server: does not write" "$before" "$(cat "$ONBOARD_SETTINGS")"

# SA_SHELL accepts only /bin/sh or /bin/dash.
printf 'mcpdeny mcp__example__create_item\n' > "$ONBOARD_LIST"
output=$(SA_SHELL=/bin/bash onboard_apply 2>&1)
assert_eq "SA_SHELL check: exit code 2" 2 "$?"
assert_contains "SA_SHELL check: shows the reason" "$output" "SA_SHELL must be /bin/sh or /bin/dash"
assert_eq "SA_SHELL check: does not write" "$before" "$(cat "$ONBOARD_SETTINGS")"
# --apply works with both allowed shells, /bin/sh and /bin/dash (skipped where /bin/dash does not exist).
for allowed_shell in /bin/sh /bin/dash; do
    if [ ! -x "$allowed_shell" ]; then
        pass
        continue
    fi
    onboard_reset '{}' "sa${allowed_shell##*/}"
    printf 'mcpdeny mcp__example__create_item\n' > "$ONBOARD_LIST"
    output=$(SA_SHELL=$allowed_shell onboard_apply 2>&1)
    assert_eq "SA_SHELL=${allowed_shell}: exit code 0" 0 "$?"
    assert_eq "SA_SHELL=${allowed_shell}: writes" '["mcp__example__create_item"]' "$(onboard_deny)"
done

# If neither checksum tool (shasum or sha256sum) exists, stop without writing anything.
onboard_reset '{}' nosha
before=$(cat "$ONBOARD_SETTINGS")
printf 'mcpdeny mcp__example__create_item\n' > "$ONBOARD_LIST"
mkdir -p "$ONBOARD_WORK/nosha-bin"
for tool in jq mktemp cp rm tr awk sed head cat; do
    tool_path=$(command -v "$tool") && ln -sf "$tool_path" "$ONBOARD_WORK/nosha-bin/$tool"
done
output=$(PATH="$ONBOARD_WORK/nosha-bin" SANDBOX_ALLOW_LOG="$ONBOARD_HOME/.claude/sandbox-allow.log" \
    "$TEST_SHELL" "$ONBOARD_SCRIPT" "$ONBOARD_LIST" --server example --home "$ONBOARD_HOME" \
    --apply --expect 0000000000000000000000000000000000000000000000000000000000000000 2>&1)
assert_eq "no checksum tool: exit code 2" 2 "$?"
assert_contains "no checksum tool: shows the reason" "$output" "neither shasum nor sha256sum was found"
assert_eq "no checksum tool: does not write" "$before" "$(cat "$ONBOARD_SETTINGS")"

# Comment lines and blank lines also get the character check. If one fails it, no line is written.
onboard_reset '{}' comment
before=$(cat "$ONBOARD_SETTINGS")
for bad_line in '# ctrl \001 here' '# 説明' ' \r'; do
    printf "mcpdeny mcp__example__create_item\n${bad_line}\nmcpdeny mcp__example__delete_item\n" > "$ONBOARD_LIST"
    output=$(onboard_apply 2>&1)
    assert_eq "comment line characters (${bad_line}): exit code 1" 1 "$?"
    assert_contains "comment line characters (${bad_line}): shows the reason" "$output" "invalid: line 2: has a control character or a non-ASCII character"
    assert_eq "comment line characters (${bad_line}): writes no line" "$before" "$(cat "$ONBOARD_SETTINGS")"
done

# If a line has a wrong form, no line is written.
onboard_reset '{}' 3
before=$(cat "$ONBOARD_SETTINGS")
while IFS='|' read -r label line expected; do
    [ -n "$label" ] || continue
    printf 'mcpallow mcp__example__get_item\n%s\nmcpdeny mcp__example__create_item\n' "$line" > "$ONBOARD_LIST"
    output=$(onboard_apply 2>&1)
    assert_eq "wrong form (${label}): exit code 1" 1 "$?"
    assert_eq "wrong form (${label}): writes no line" "$before" "$(cat "$ONBOARD_SETTINGS")"
    assert_contains "wrong form (${label}): shows the line" "$output" "invalid: line 2: "
    assert_contains "wrong form (${label}): shows the reason" "$output" "$expected"
    assert_contains "wrong form (${label}): shows that nothing was written" "$output" "written: no"
done <<'LIST'
one field|mcpallow|not two fields
three fields|mcpallow mcp__example__get_item extra|not two fields
server only|mcpdeny mcp__example|not a full name
empty tool|mcpdeny mcp__example__|not a full name
no mcp__|mcpdeny example__get_item|not a full name
wildcard inside the name|mcpdeny mcp__example__get*|not a full name
parentheses|mcpdeny mcp__example__get(x)|not a full name
non-ASCII|mcpdeny mcp__example__取得|has a control character or a non-ASCII
duplicate|mcpdeny mcp__example__get_item|appears on another line
indented comment|  # note line|not two fields
LIST

printf 'mcpallow mcp__example__get_item\nmcpdeny mcp__example__a\001b\n' > "$ONBOARD_LIST"
output=$(onboard_apply 2>&1)
assert_eq "wrong form (control character): exit code 1" 1 "$?"
assert_eq "wrong form (control character): writes no line" "$before" "$(cat "$ONBOARD_SETTINGS")"

# Lines of mcpserver, other kinds, and mcp__<server>__* are not written.
while IFS='|' read -r label line expected; do
    [ -n "$label" ] || continue
    printf 'mcpdeny mcp__example__create_item\n%s\n' "$line" > "$ONBOARD_LIST"
    output=$(onboard_apply 2>&1)
    assert_eq "line not accepted (${label}): exit code 1" 1 "$?"
    assert_eq "line not accepted (${label}): writes no line" "$before" "$(cat "$ONBOARD_SETTINGS")"
    assert_contains "line not accepted (${label}): shows the reason" "$output" "invalid: line 2: $expected"
done <<'LIST'
mcpserver|mcpserver https://mcp.example.com/mcp|mcpserver is not accepted
other kind domain|domain example.com|kind domain is not accepted
other kind exclude|exclude gh|kind exclude is not accepted
whole-server allow|mcpallow mcp__example__*|whole-server entry mcp__example__* is not accepted
whole-server deny|mcpdeny mcp__example__*|whole-server entry mcp__example__* is not accepted
LIST

# A list with no accepted line stops.
printf '# comments only\n\n' > "$ONBOARD_LIST"
output=$(onboard_apply 2>&1)
assert_eq "empty list: exit code 1" 1 "$?"
assert_contains "empty list: shows the reason" "$output" "the list has no mcpallow or mcpdeny line"
assert_eq "empty list: does not write" "$before" "$(cat "$ONBOARD_SETTINGS")"
if [ -e "$ONBOARD_HOME/.claude/sandbox-allow.log" ]; then fail "empty list: does not write the log"; else pass; fi

# A line that allow.sh refuses is not written. The other lines are written, and the refused lines are listed at the end.
onboard_reset '{"permissions":{"deny":["mcp__example__update_item"]}}' 4
cat > "$ONBOARD_LIST" <<'LIST'
mcpallow mcp__example__update_item
mcpallow mcp__example__get_item
mcpdeny mcp__example__create_item
LIST
output=$(onboard_run 2>&1)
assert_eq "refuse (default): exit code 1" 1 "$?"
assert_contains "refuse (default): lists the refused lines" "$output" "line 1 mcpallow mcp__example__update_item: The same name is already in permissions.deny"
assert_eq "refuse (default): does not write" '[]' "$(onboard_allow)"
output=$(onboard_apply 2>&1)
assert_eq "refuse: exit code 1" 1 "$?"
assert_contains "refuse: shows that the line was skipped" "$output" "1 mcpallow mcp__example__update_item: refuse (not written)"
assert_contains "refuse: lists them at the end" "$output" "refused:
  line 1 mcpallow mcp__example__update_item"
assert_contains "refuse: shows that only part was written" "$output" "written: partial"
assert_eq "refuse: does not write the refused line to allow" '["mcp__example__get_item"]' "$(onboard_allow)"
assert_eq "refuse: writes the other lines" '["mcp__example__update_item","mcp__example__create_item"]' "$(onboard_deny)"

# If allow.sh fails, stop without calling allow.sh for the remaining lines. With settings where permissions.allow is
# not an array, only the mcpallow on line 1 fails (exit code 1, not refuse), and the mcpdeny on line 2 could be written
# if it were called. So the test checks that line 2 was not called: line 2 is not written and has no result line.
onboard_reset '{"permissions":{"allow":"x"}}' 5
before=$(cat "$ONBOARD_SETTINGS")
printf 'mcpallow mcp__example__get_item\nmcpdeny mcp__example__create_item\n' > "$ONBOARD_LIST"
output=$(onboard_apply 2>&1)
assert_eq "allow.sh failure: exit code 1" 1 "$?"
assert_contains "allow.sh failure: shows the failure on line 1" "$output" "line: 1 mcpallow mcp__example__get_item: failed"
assert_contains "allow.sh failure: shows that it stopped" "$output" "the remaining lines were not written"
assert_not_contains "allow.sh failure: does not call allow.sh for line 2" "$output" "line: 2 "
assert_eq "allow.sh failure: does not write line 2 to deny" "$before" "$(cat "$ONBOARD_SETTINGS")"

# Usage errors.
"$TEST_SHELL" "$ONBOARD_SCRIPT" >/dev/null 2>&1
assert_eq "usage: exit code 2 without a list" 2 "$?"
"$TEST_SHELL" "$ONBOARD_SCRIPT" "$ONBOARD_WORK/nosuch" --server example >/dev/null 2>&1
assert_eq "usage: exit code 2 for a list that cannot be read" 2 "$?"
onboard_run --yes >/dev/null 2>&1
assert_eq "usage: exit code 2 for an unknown option" 2 "$?"
onboard_run "$ONBOARD_LIST" >/dev/null 2>&1
assert_eq "usage: exit code 2 for two lists" 2 "$?"
output=$("$TEST_SHELL" "$ONBOARD_SCRIPT" 2>&1)
assert_contains "usage: the usage shown on an error has --server and --expect" "$output" "LIST --server NAME [--dry-run | --apply --expect SHA256]"

# bash 3.2 reads a non-ASCII byte right after a variable name as part of the name (the same check as test_allow.sh).
assert_empty "apply-list.sh: no non-ASCII character right after a variable" \
    "$(LC_ALL=C grep -nE '\$[A-Za-z_][A-Za-z0-9_]*[^ -~]' "$ONBOARD_SCRIPT" | LC_ALL=C grep -vE '^[0-9]+:[[:space:]]*#')"

# The skill document.
ONBOARD_SKILL=$(cat skills/mcp-onboard/SKILL.md)
for stage in "Stage 1: Trust review" "Stage 2: Add and authenticate" "Stage 3: List of what to allow and deny" "Stage 4: Write them all at once" "Stage 5: Verify"; do
    assert_contains "SKILL.md: has $stage" "$ONBOARD_SKILL" "## $stage"
done
assert_contains "SKILL.md: has the section on the basic flow (allow or deny when used)" "$ONBOARD_SKILL" "## Basic flow: allow or deny when used"
assert_contains "SKILL.md: in the basic flow, a blocked tool is allowed or denied with the command in the denial reason" "$ONBOARD_SKILL" "allow.sh add mcpallow mcp__example__get_item"
assert_contains "SKILL.md: the end of stage 2 shows that they can be set all at once" "$ONBOARD_SKILL" "ask \"Sort them all at once with mcp-onboard. example\""
assert_contains "SKILL.md: in the basic flow, Claude does not decide which one" "$ONBOARD_SKILL" "Claude does not decide which one"
assert_contains "SKILL.md: in the basic flow, an unclear tool gets mcpdeny" "$ONBOARD_SKILL" "If it is unclear, use \`mcpdeny\`"
assert_contains "SKILL.md: in the basic flow, the description comes from the tool definition" "$ONBOARD_SKILL" "the description in the tool definition"
assert_contains "SKILL.md: has the section on the steps to set them all at once" "$ONBOARD_SKILL" "## Set them all at once (only when chosen)"
assert_contains "SKILL.md: the steps to set them all at once go on only when chosen" "$ONBOARD_SKILL" "Go on only when the user chose these steps. Otherwise, do not go on to stage 3"
# The order of the sections is stage 2, the basic flow, the steps to set them all at once, and stage 3.
assert_eq "SKILL.md: the basic flow is between stage 2 and the steps to set them all at once" \
    "## Stage 2: Add and authenticate (the user)|## Basic flow: allow or deny when used|## Set them all at once (only when chosen)|## Stage 3: List of what to allow and deny" \
    "$(printf '%s\n' "$ONBOARD_SKILL" | grep -E '^## (Stage [23]|Basic flow|Set them all)' | tr '\n' '|' | sed 's/|$//')"
assert_contains "SKILL.md: comment lines of the list add a guess" "$ONBOARD_SKILL" "\`guess: read\` (reads as a read)"
assert_contains "SKILL.md: the guess does not change the entry" "$ONBOARD_SKILL" "Write the guess only in the comment line, and do not change the entry itself"
assert_contains "SKILL.md: the top of the list says that the guess is only a guess" "$ONBOARD_SKILL" "# guess: Claude's reading of the description. it is not a reason to allow."
# In the example list, a line whose guess is read still stays mcpdeny.
assert_contains "SKILL.md: in the example, a line that reads as a read stays mcpdeny" "$ONBOARD_SKILL" "guess: read (\"gets one item\")
mcpdeny mcp__example__get_item"
# Every line of the list file is written in ASCII. The example list (in the code block) also has no non-ASCII character.
assert_contains "SKILL.md: the list file is written only in ASCII" "$ONBOARD_SKILL" "Write every line of the list file, including comment lines and blank lines, with only printable ASCII characters and tabs"
assert_empty "SKILL.md: the example list is only ASCII" \
    "$(printf '%s\n' "$ONBOARD_SKILL" | sed -n '/^# mcp-onboard: proposed split/,/^\`\`\`$/p' | LC_ALL=C grep -n '[^ -~	]')"
# Stage 4: the value of expect comes from the output of the default run that the user ran in their own terminal.
assert_contains "SKILL.md: the value of expect comes from the output of the default run by the user" "$ONBOARD_SKILL" "with the value of \`expect:\` from the output of the first line that the user ran in their own terminal"
assert_contains "SKILL.md: Claude does not show the value of expect" "$ONBOARD_SKILL" "Claude does not show the value of \`expect:\`"

# The note that gives the number of copies of the code that finds the location lists 6 places.
assert_empty "scripts: no note says there are 5 copies" \
    "$(grep -n 'change all 5 places' skills/sandbox-allow/scripts/*.sh "$ONBOARD_SCRIPT")"
for script in skills/sandbox-allow/scripts/allow.sh skills/sandbox-allow/scripts/deny-prompt-hook.sh \
    skills/sandbox-allow/scripts/detect-hook.sh skills/sandbox-allow/scripts/mcp-allow-hook.sh \
    skills/sandbox-allow/scripts/publish.sh "$ONBOARD_SCRIPT"; do
    assert_contains "${script}: says there are 6 copies" "$(cat "$script")" "change all 6 places"
done

for aspect in "Operator and implementation" "Type" "Authentication" "Write tools" "Outside input" "Annotations"; do
    assert_contains "SKILL.md: has the trust review aspect $aspect" "$ONBOARD_SKILL" "| $aspect |"
done
# The script is called in the simple form that the prompt hook allows (Commands that are denied in rules/sandbox.md).
assert_empty "SKILL.md: apply-list.sh is called in the simple form" \
    "$(printf '%s\n' "$ONBOARD_SKILL" | grep 'apply-list.sh' | grep '^sh ' | grep -v '^sh ~/.claude/skills/mcp-onboard/scripts/apply-list.sh [^|;&$<>*]*$')"
assert_contains "SKILL.md: shows how to call apply-list.sh" "$ONBOARD_SKILL" "sh ~/.claude/skills/mcp-onboard/scripts/apply-list.sh /"

rm -rf "$ONBOARD_WORK"
