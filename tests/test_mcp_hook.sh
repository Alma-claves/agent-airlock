# Check skills/sandbox-allow/scripts/mcp-allow-hook.sh and its registration. Loaded by tests/run.sh.

MCP_HOOK=skills/sandbox-allow/scripts/mcp-allow-hook.sh
MCP_WORK=$(mktemp -d "${TMPDIR:-/tmp}/mcp-hook.XXXXXX")
MCP_WORK=$(CDPATH='' cd -P -- "$MCP_WORK" && pwd -P)
MCP_HOME="$MCP_WORK/home"
MCP_PROJECT="$MCP_WORK/project"
MCP_MANAGED_MAC="$MCP_WORK/managed-mac"
MCP_MANAGED_LINUX="$MCP_WORK/managed-linux"
mkdir -p "$MCP_HOME/.claude" "$MCP_PROJECT/.claude" "$MCP_MANAGED_MAC" "$MCP_MANAGED_LINUX"

# The hook reads managed settings from fixed locations. So that the managed settings of the machine that runs the
# tests do not change the results, and so that the path through managed settings can be checked, copy the scripts and
# replace the 2 locations with temporary directories. A way to change the locations in the original script would be a
# path to widen the allowances, so replace them in the copy.
MCP_SCRIPTS="$MCP_WORK/scripts"
mkdir -p "$MCP_SCRIPTS"
cp skills/sandbox-allow/scripts/*.sh "$MCP_SCRIPTS/"
sed -e "s|^MANAGED_DIR_MACOS=.*|MANAGED_DIR_MACOS=\"$MCP_MANAGED_MAC\"|" \
    -e "s|^MANAGED_DIR_LINUX=.*|MANAGED_DIR_LINUX=\"$MCP_MANAGED_LINUX\"|" \
    "$MCP_HOOK" > "$MCP_SCRIPTS/mcp-allow-hook.sh"
assert_eq "mcp hook: the locations of managed settings in the copy are replaced" 2 \
    "$(grep -c "^MANAGED_DIR_[A-Z]*=\"$MCP_WORK/managed-" "$MCP_SCRIPTS/mcp-allow-hook.sh")"
MCP_TEST_HOOK="$MCP_SCRIPTS/mcp-allow-hook.sh"

# The hook blocks when CLAUDE_CONFIG_DIR is not ~/.claude. So that the tests do not read the real settings of the
# person who runs them, make the home a temporary directory and point CLAUDE_CONFIG_DIR to its .claude. Restore it at
# the end of this file so that it does not stay for the other test files.
MCP_SAVED_CONFIG_DIR=${CLAUDE_CONFIG_DIR-unset}
CLAUDE_CONFIG_DIR=$MCP_HOME/.claude
export CLAUDE_CONFIG_DIR

# Run the hook with the tool name in the first argument and MCP_HOME as the home, and return the output.
mcp_run() {
    jq -cn --arg tool "$1" --arg cwd "$MCP_PROJECT" '{hook_event_name: "PreToolUse", tool_name: $tool, tool_input: {}, cwd: $cwd}' \
        | (cd "$MCP_PROJECT" && HOME=$MCP_HOME CLAUDE_PROJECT_DIR=$MCP_PROJECT "$TEST_SHELL" "$MCP_TEST_HOOK")
}

# Return the decision in the output. When there is no output, return pass.
mcp_decision() {
    output=$(mcp_run "$1")
    if [ -z "$output" ]; then
        printf 'pass\n'
    else
        printf '%s' "$output" | jq -r '.hookSpecificOutput.permissionDecision'
    fi
}

printf '%s\n' '{"permissions": {"allow": ["mcp__demo__get_item", "mcp__wide__*", "mcp__*", "mcp__glob__get_*", "mcp__paren__tool(x)", "mcp__a__b__*"]}}' \
    > "$MCP_HOME/.claude/settings.json"
assert_eq "mcp hook: allows a full name in allow of the user settings" pass "$(mcp_decision mcp__demo__get_item)"
assert_eq "mcp hook: mcp__<server>__* in the user settings allows the tools of that server" pass "$(mcp_decision mcp__wide__anything)"
assert_eq "mcp hook: blocks a tool that is not in allow" deny "$(mcp_decision mcp__demo__create_item)"
assert_eq "mcp hook: does not allow by the rule mcp__*" deny "$(mcp_decision mcp__other__tool)"
assert_eq "mcp hook: does not count a wildcard in the middle of a tool name" deny "$(mcp_decision mcp__glob__get_a)"
assert_eq "mcp hook: does not count a rule with parentheses" deny "$(mcp_decision 'mcp__paren__tool(x)')"
assert_eq "mcp hook: does not allow by a prefix match of the server name" deny "$(mcp_decision mcp__wider__tool)"
assert_eq "mcp hook: does not allow a name without a tool name" deny "$(mcp_decision mcp__wide__)"
assert_eq "mcp hook: the rule mcp__a__b__* with __ in the server name does not allow mcp__a__b__c" deny "$(mcp_decision mcp__a__b__c)"
assert_empty "mcp hook: does not handle a tool that is not MCP" "$(mcp_run Bash)"

reason=$(mcp_run mcp__demo__create_item | jq -r '.hookSpecificOutput.permissionDecisionReason')
assert_contains "mcp hook: shows the tool name in the reason" "$reason" "mcp__demo__create_item"
assert_contains "mcp hook: shows in the reason to add it to allow of the user settings" "$reason" "permissions.allow"
assert_contains "mcp hook: shows the command allow.sh add mcpallow in the reason" "$reason" \
    'sh ~/.claude/skills/sandbox-allow/scripts/allow.sh add mcpallow mcp__demo__create_item --reason "<reason>" --yes'
assert_contains "mcp hook: shows the command allow.sh add mcpdeny in the reason" "$reason" \
    'sh ~/.claude/skills/sandbox-allow/scripts/allow.sh add mcpdeny mcp__demo__create_item --reason "<reason>"'
reason=$(mcp_run "mcp__demo__it's;rm" | jq -r '.hookSpecificOutput.permissionDecisionReason')
assert_contains "mcp hook: the tool name in the command has a form that is safe to paste into a shell" "$reason" \
    "add mcpallow 'mcp__demo__it'\\''s;rm' --reason"
assert_eq "mcp hook: returns the event name" PreToolUse "$(mcp_run mcp__demo__create_item | jq -r '.hookSpecificOutput.hookEventName')"

# When a value that allow.sh gives confirm (allow.sh check mcpallow) is put in allow, the hook allows the tool. Check
# through both that the 2 implementations (mcp_rule_form of allow.sh and MATCH_FILTER of the hook) accept the same
# forms. The value and the tool name that it should then allow are separated by |.
while IFS='|' read -r rule tool; do
    [ -n "$rule" ] || continue
    verdict=$("$TEST_SHELL" skills/sandbox-allow/scripts/allow.sh check mcpallow "$rule" --home "$MCP_HOME" \
        --settings "$MCP_WORK/none.json" | sed -n 's/^result: //p')
    assert_eq "allow.sh and hook: $rule is confirm in allow.sh" confirm "$verdict"
    jq -cn --arg rule "$rule" '{permissions: {allow: [$rule]}}' > "$MCP_HOME/.claude/settings.json"
    assert_eq "allow.sh and hook: with $rule that allow.sh gives confirm, the hook allows $tool" pass "$(mcp_decision "$tool")"
done <<'LIST'
mcp__example__get_item|mcp__example__get_item
mcp__example__*|mcp__example__anything
mcp__my-server.v2__list_items|mcp__my-server.v2__list_items
mcp__my-server.v2__*|mcp__my-server.v2__list_items
LIST

# allow in the project settings does not count.
printf '%s\n' '{"permissions": {"allow": ["mcp__demo__get_item"]}}' > "$MCP_HOME/.claude/settings.json"
printf '%s\n' '{"permissions": {"allow": ["mcp__project__tool", "mcp__projwide__*"]}}' > "$MCP_PROJECT/.claude/settings.json"
printf '%s\n' '{"permissions": {"allow": ["mcp__local__tool"]}}' > "$MCP_PROJECT/.claude/settings.local.json"
assert_eq "mcp hook: does not allow by allow in settings.json of the project" deny "$(mcp_decision mcp__project__tool)"
assert_eq "mcp hook: does not allow by mcp__<server>__* of the project either" deny "$(mcp_decision mcp__projwide__tool)"
assert_eq "mcp hook: does not allow by allow in settings.local.json of the project" deny "$(mcp_decision mcp__local__tool)"

# allow in managed settings counts. The hook also reads the files in managed-settings.d and files whose names start
# with a dot.
printf '%s\n' '{"permissions": {"allow": ["mcp__managed__tool"]}}' > "$MCP_MANAGED_MAC/managed-settings.json"
mkdir -p "$MCP_MANAGED_LINUX/managed-settings.d"
printf '%s\n' '{"permissions": {"allow": ["mcp__dropin__tool"]}}' > "$MCP_MANAGED_LINUX/managed-settings.d/10-mcp.json"
printf '%s\n' '{"permissions": {"allow": ["mcp__dotfile__*"]}}' > "$MCP_MANAGED_LINUX/managed-settings.d/.20-mcp.json"
assert_eq "mcp hook: allows by allow in managed-settings.json of managed settings" pass "$(mcp_decision mcp__managed__tool)"
assert_eq "mcp hook: allows by allow in managed-settings.d of managed settings" pass "$(mcp_decision mcp__dropin__tool)"
assert_eq "mcp hook: also allows by allow in a file of managed-settings.d whose name starts with a dot" pass "$(mcp_decision mcp__dotfile__tool)"
assert_eq "mcp hook: allows by allow of the user settings too when it can read managed settings" pass "$(mcp_decision mcp__demo__get_item)"
printf '%s\n' '{broken' > "$MCP_MANAGED_MAC/managed-settings.json"
assert_eq "mcp hook: blocks when managed settings are not JSON" deny "$(mcp_decision mcp__demo__get_item)"
printf '%s\n' '{"permissions": {"allow": ["mcp__managed__tool"]}}' > "$MCP_MANAGED_MAC/managed-settings.json"
printf '%s\n' '{"permissions": {"allow": {}}}' > "$MCP_MANAGED_LINUX/managed-settings.d/30-broken.json"
assert_eq "mcp hook: blocks when allow in managed-settings.d is not an array" deny "$(mcp_decision mcp__demo__get_item)"
rm -f "$MCP_MANAGED_LINUX/managed-settings.d/30-broken.json"
chmod 000 "$MCP_MANAGED_MAC/managed-settings.json"
if [ -r "$MCP_MANAGED_MAC/managed-settings.json" ]; then
    pass  # Cannot check this when the file is readable without the permissions, as for root
else
    assert_eq "mcp hook: blocks when it cannot read managed settings" deny "$(mcp_decision mcp__demo__get_item)"
fi
chmod 600 "$MCP_MANAGED_MAC/managed-settings.json"
chmod 000 "$MCP_MANAGED_LINUX/managed-settings.d"
if [ -r "$MCP_MANAGED_LINUX/managed-settings.d" ]; then
    pass
else
    assert_eq "mcp hook: blocks when it cannot list managed-settings.d" deny "$(mcp_decision mcp__demo__get_item)"
fi
chmod 700 "$MCP_MANAGED_LINUX/managed-settings.d"
assert_eq "mcp hook: allows when the permissions of managed settings are restored" pass "$(mcp_decision mcp__dropin__tool)"
rm -rf "$MCP_MANAGED_MAC"/* "$MCP_MANAGED_LINUX/managed-settings.d"

# The environment variable for the location of managed settings in tests (SANDBOX_ALLOW_EXTRA_MANAGED_DIR, which the
# prompt hook reads) has no effect on this hook.
MCP_EXTRA="$MCP_WORK/extra"
mkdir -p "$MCP_EXTRA"
printf '%s\n' '{"permissions": {"allow": ["mcp__extra__tool"]}}' > "$MCP_EXTRA/managed-settings.json"
output=$(jq -cn '{tool_name: "mcp__extra__tool"}' | HOME=$MCP_HOME SANDBOX_ALLOW_EXTRA_MANAGED_DIR=$MCP_EXTRA "$TEST_SHELL" "$MCP_TEST_HOOK" \
    | jq -r '.hookSpecificOutput.permissionDecision')
assert_eq "mcp hook: SANDBOX_ALLOW_EXTRA_MANAGED_DIR has no effect, and allow under it does not allow" deny "$output"

# When CLAUDE_CONFIG_DIR is not ~/.claude, the hook cannot confirm which settings to read, so it blocks.
MCP_OTHER_CONFIG="$MCP_WORK/other-config"
mkdir -p "$MCP_OTHER_CONFIG"
printf '%s\n' '{"permissions": {"allow": ["mcp__demo__get_item"]}}' > "$MCP_OTHER_CONFIG/settings.json"
output=$(jq -cn '{tool_name: "mcp__demo__get_item"}' | HOME=$MCP_HOME CLAUDE_CONFIG_DIR=$MCP_OTHER_CONFIG "$TEST_SHELL" "$MCP_TEST_HOOK" \
    | jq -r '.hookSpecificOutput.permissionDecision')
assert_eq "mcp hook: blocks when CLAUDE_CONFIG_DIR is another location" deny "$output"
output=$(jq -cn '{tool_name: "mcp__demo__get_item"}' | HOME=$MCP_HOME CLAUDE_CONFIG_DIR=$MCP_HOME/./.claude/ "$TEST_SHELL" "$MCP_TEST_HOOK")
assert_empty "mcp hook: allows when CLAUDE_CONFIG_DIR is ~/.claude with a trailing / or ." "$output"
output=$(jq -cn '{tool_name: "mcp__demo__get_item"}' | env -u CLAUDE_CONFIG_DIR HOME=$MCP_HOME "$TEST_SHELL" "$MCP_TEST_HOOK")
assert_empty "mcp hook: reads ~/.claude and allows when CLAUDE_CONFIG_DIR is not set" "$output"

# Block when the hook cannot decide.
printf '%s\n' '{broken' > "$MCP_HOME/.claude/settings.json"
assert_eq "mcp hook: blocks when the user settings are not JSON" deny "$(mcp_decision mcp__demo__get_item)"
printf '%s\n' '{"permissions": {"allow": "mcp__demo__get_item"}}' > "$MCP_HOME/.claude/settings.json"
assert_eq "mcp hook: blocks when allow is not an array" deny "$(mcp_decision mcp__demo__get_item)"
printf '%s\n' '{"permissions": {"allow": ["mcp__demo__get_item"]}}' > "$MCP_HOME/.claude/settings.json"
chmod 000 "$MCP_HOME/.claude/settings.json"
if [ -r "$MCP_HOME/.claude/settings.json" ]; then
    pass  # Cannot check this when the file is readable without the permissions, as for root
else
    assert_eq "mcp hook: blocks when it cannot read the user settings" deny "$(mcp_decision mcp__demo__get_item)"
fi
chmod 600 "$MCP_HOME/.claude/settings.json"
chmod 000 "$MCP_HOME/.claude"
if [ -x "$MCP_HOME/.claude" ]; then
    pass
else
    assert_eq "mcp hook: blocks when it cannot confirm whether the user settings exist" deny "$(mcp_decision mcp__demo__get_item)"
fi
chmod 700 "$MCP_HOME/.claude"
assert_eq "mcp hook: allows when the permissions are restored" pass "$(mcp_decision mcp__demo__get_item)"
rm -f "$MCP_HOME/.claude/settings.json"
assert_eq "mcp hook: blocks when there are no user settings" deny "$(mcp_decision mcp__demo__get_item)"

for input in '{broken' '' '[]' 'null' '{"tool_name": 1}'; do
    output=$(printf '%s' "$input" | HOME=$MCP_HOME "$TEST_SHELL" "$MCP_TEST_HOOK" 2>&1)
    status=$?
    assert_eq "mcp hook: blocks on invalid input [$input]" deny "$(printf '%s' "$output" | jq -r '.hookSpecificOutput.permissionDecision')"
    assert_eq "mcp hook: succeeds on invalid input too [$input]" 0 "$status"
done

# Block when something needed for the decision is missing.
printf '%s\n' '{"permissions": {"allow": ["mcp__demo__get_item"]}}' > "$MCP_HOME/.claude/settings.json"
MCP_LONE="$MCP_WORK/lone"
mkdir -p "$MCP_LONE"
cp "$MCP_TEST_HOOK" "$MCP_LONE/"
output=$(jq -cn '{tool_name: "mcp__demo__get_item"}' | HOME=$MCP_HOME "$TEST_SHELL" "$MCP_LONE/mcp-allow-hook.sh" \
    | jq -r '.hookSpecificOutput.permissionDecision')
assert_eq "mcp hook: blocks when lib.sh is missing" deny "$output"
MCP_NOJQ="$MCP_WORK/nojq"
mkdir -p "$MCP_NOJQ"
output=$(printf '%s' '{"tool_name":"mcp__demo__get_item"}' | HOME=$MCP_HOME PATH=$MCP_NOJQ "$TEST_SHELL" "$MCP_TEST_HOOK")
assert_contains "mcp hook: blocks when jq is missing" "$output" '"permissionDecision":"deny"'

chmod -R u+rwx "$MCP_WORK" 2>/dev/null
rm -rf "$MCP_WORK"
if [ "$MCP_SAVED_CONFIG_DIR" = unset ]; then
    unset CLAUDE_CONFIG_DIR
else
    CLAUDE_CONFIG_DIR=$MCP_SAVED_CONFIG_DIR
fi

# Find the registration by its matcher, wherever it is in the array, and check it.
MCP_ENTRY_FILTER='[.hooks.PreToolUse[]? | select(.matcher == "mcp__.*")]'
assert_eq "base.json: registers one mcp hook for mcp__.*" 1 "$(jq "$MCP_ENTRY_FILTER | length" config/base.json)"
assert_contains "base.json: points to the script of the mcp hook" "$(jq -r "$MCP_ENTRY_FILTER | .[0].hooks[0].command" config/base.json)" \
    "sh ~/.claude/skills/sandbox-allow/scripts/mcp-allow-hook.sh"
