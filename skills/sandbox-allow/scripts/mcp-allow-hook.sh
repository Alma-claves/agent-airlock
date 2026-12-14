#!/bin/sh
# A PreToolUse hook (matcher mcp__.*) that blocks MCP tools the user has not allowed, before they are called.
#
# MCP tools run outside the OS sandbox and can change external state. A tool that is in neither permissions.allow
# nor permissions.deny runs without a question in auto mode, as the classifier decides. This hook blocks such tools
# and makes each operation either one that can run without approval or one that cannot run (docs/architecture.md,
# principle 3).
#
# Only calls whose tool name matches one of these rules in permissions.allow of the user settings or managed
# settings pass:
# - A rule with the full name (mcp__<server>__<tool>)
# - A rule for all tools of a server (mcp__<server>__*)
# allow in the project settings (.claude/settings.json, .claude/settings.local.json) does not count. This is so that
# a cloned repository cannot widen allowances by itself. SANDBOX_ALLOW_EXTRA_MANAGED_DIR, which is for tests, does
# not count either. A call that passes prints nothing and leaves the decision to the permission rules of Claude Code
# (deny rules still apply).
# Anything else gets deny, with the allow.sh add mcpallow and mcpdeny commands that the user runs in their own shell.
# deny is also returned when it cannot be judged, such as when CLAUDE_CONFIG_DIR is not ~/.claude, the settings
# cannot be read or are not JSON, or jq or lib.sh is missing.
# It reads only settings files. It does not write or use the network. Always return exit code 0.

FALLBACK_DENY='{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"Blocked: could not tell whether this MCP tool is allowed. The user should check that the settings file is readable, that jq is installed, and that CLAUDE_CONFIG_DIR does not point away from ~/.claude."}}'

deny_fallback() {
    printf '%s\n' "$FALLBACK_DENY"
    exit 0
}

command -v jq >/dev/null 2>&1 || deny_fallback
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
        [ -f "./$0" ] || deny_fallback
        SCRIPT_DIR=.
        ;;
esac
SCRIPT_DIR=$(CDPATH='' cd -- "${SCRIPT_DIR:-/}" && pwd -P) && [ -n "$SCRIPT_DIR" ] || deny_fallback
# Loading a lib.sh that cannot be read stops the shell, and nothing is returned. Load it only when it can be read.
[ -f "$SCRIPT_DIR/lib.sh" ] && [ -r "$SCRIPT_DIR/lib.sh" ] && . "$SCRIPT_DIR/lib.sh" || deny_fallback

INPUT=$(cat) || deny_fallback
# Take out the tool name. It cannot be judged if the input is not a JSON object or the name is not a string.
TOOL_NAME=$(printf '%s' "$INPUT" | jq -er 'if type == "object" and (.tool_name | type) == "string" then .tool_name else error("no tool name") end' 2>/dev/null) \
    || deny_fallback
# Do not handle tools outside the matcher. This is so that other tools are not blocked when the hook is registered
# wrongly.
case $TOOL_NAME in
    mcp__*) ;;
    *) exit 0 ;;
esac

# Collect the rules of permissions.allow. Print nothing if the file in argument 1 does not exist. Return false if
# it exists but cannot be read or is not JSON, or if it cannot be verified whether it exists (sa_is_absent of
# lib.sh). Also return false when permissions.allow is not an array of strings, so that it is not misread and then
# judged.
ALLOW_FILTER='
  if type != "object" then error("not an object")
  elif .permissions == null then empty
  elif (.permissions | type) != "object" then error("permissions")
  elif .permissions.allow == null then empty
  elif (.permissions.allow | type) != "array" or any(.permissions.allow[]; type != "string") then error("allow")
  else .permissions.allow[] end'
read_allow() {
    if [ -e "$1" ]; then
        [ -f "$1" ] && [ -r "$1" ] || return 1
        jq -cn --slurpfile file "$1" '$file[]' >/dev/null 2>&1 || return 1
        jq -r "$ALLOW_FILTER" "$1" 2>/dev/null
    else
        sa_is_absent "$1"
    fi
}

# Print the allow rules of the managed settings directory in argument 1.
read_managed_allow() {
    read_allow "$1/managed-settings.json" || return 1
    if [ -e "$1/managed-settings.d" ]; then
        # If its contents cannot be listed, some settings would stay unread, so treat it as not judgeable.
        [ -d "$1/managed-settings.d" ] && [ -r "$1/managed-settings.d" ] && [ -x "$1/managed-settings.d" ] || return 1
        # It has not been verified whether Claude Code reads files whose names start with a dot, so read those too.
        for file in "$1/managed-settings.d"/*.json "$1/managed-settings.d"/.[!.]*.json "$1/managed-settings.d"/..?*.json; do
            read_allow "$file" || return 1
        done
    else
        sa_is_absent "$1/managed-settings.d"
    fi
}

# The user settings are in .claude under the home directory. If CLAUDE_CONFIG_DIR is set and its normalized value
# is not that place, stop, because the settings to read cannot be verified (the same condition as
# deny-prompt-hook.sh. docs/architecture.md, 4.5).
HOME_DIR=$(sa_normalize "${HOME:-/}") && [ -n "$HOME_DIR" ] && [ "$HOME_DIR" != / ] || deny_fallback
if [ -n "${CLAUDE_CONFIG_DIR:-}" ]; then
    CONFIG_DIR=$(sa_normalize "$CLAUDE_CONFIG_DIR") && [ "$CONFIG_DIR" = "$HOME_DIR/.claude" ] || deny_fallback
fi
CONFIG_DIR=$HOME_DIR/.claude
# Locations of the managed settings. The tests copy this script and replace the two values with temporary
# directories. There is no way to change the location with environment variables or similar, because it would be a
# way to widen allowances.
MANAGED_DIR_MACOS="/Library/Application Support/ClaudeCode"
MANAGED_DIR_LINUX=/etc/claude-code
RULES=$(
    read_allow "$CONFIG_DIR/settings.json" || exit 1
    read_managed_allow "$MANAGED_DIR_MACOS" || exit 1
    read_managed_allow "$MANAGED_DIR_LINUX" || exit 1
) || deny_fallback

# Compare the rules with the tool name. A full-name rule must have no wildcards or parentheses. A server rule must
# have the form mcp__<server>__*, with a server name that is not empty and has no wildcards, parentheses, or __. The
# server name runs up to the first __ after mcp__ (read the same way as mcp_rule_form of allow.sh), so mcp__a__b__*
# reads as a rule for tool b__* of server a and does not count as all tools of server a__b.
# Other forms (mcp__*, mcp__<server>, a wildcard in the middle of a tool name, rules with parentheses) do not count.
MATCH_FILTER='
  def plain: test("^[^*?()\\[\\]{}\\s]+$");
  [ $rules | split("\n")[] | select(length > 0)
    | . as $rule
    | select(
        ($rule | plain) and $rule == $tool
        or (($rule | startswith("mcp__")) and ($rule | endswith("__*"))
            and ($rule[5:-3] as $server | ($server | length) > 0 and ($server | plain)
                 and ($server | contains("__") | not))
            and ($tool | startswith($rule[:-1]))
            and ($tool | length) > ($rule | length) - 1) ) ]
  | length > 0'
MATCHED=$(jq -nr --arg rules "$RULES" --arg tool "$TOOL_NAME" "$MATCH_FILTER" 2>/dev/null) || deny_fallback
[ "$MATCHED" = true ] && exit 0
[ "$MATCHED" = false ] || deny_fallback

# The tool name goes into a command that the user pastes, so make it safe to paste into a shell.
QUOTED_TOOL=$(sa_quote "$TOOL_NAME") && [ -n "$QUOTED_TOOL" ] || deny_fallback
ALLOW_COMMAND="sh ~/.claude/skills/sandbox-allow/scripts/allow.sh add"
jq -cn --arg tool "$TOOL_NAME" --arg allow_cmd "$ALLOW_COMMAND mcpallow $QUOTED_TOOL --reason \"<reason>\" --yes" \
    --arg deny_cmd "$ALLOW_COMMAND mcpdeny $QUOTED_TOOL --reason \"<reason>\"" \
    '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny",
  permissionDecisionReason: ("Blocked: MCP tool " + $tool + " is not in permissions.allow of the user or managed settings."
    + "\n\nIf the tool only reads, the user can allow it from their own terminal:\n  "
    + $allow_cmd
    + "\n\nIf the tool changes anything, deny it and do that work in the service itself:\n  " + $deny_cmd
    + "\n\nThe user decides which. Rules in a project .claude/settings.json do not count. Do not retry this call; tell the user.")}}' \
    2>/dev/null || deny_fallback
