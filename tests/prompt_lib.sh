# Helpers shared by the tests of skills/sandbox-allow/scripts/deny-prompt-hook.sh. Each of these tests loads this file.
# It creates a home with skill scripts in SKILL_HOME. The test that loads it deletes that home at the end.

PROMPT_HOOK=skills/sandbox-allow/scripts/deny-prompt-hook.sh
SKILL_HOME=$(mktemp -d "${TMPDIR:-/tmp}/skill-home.XXXXXX")
SKILL_HOME=$(CDPATH='' cd -P -- "$SKILL_HOME" && pwd -P)
mkdir -p "$SKILL_HOME/.claude/skills/demo/scripts/sub" "$SKILL_HOME/work/sub" "$SKILL_HOME/elsewhere/scripts" \
    "$SKILL_HOME/managed/managed-settings.d"
: > "$SKILL_HOME/.claude/skills/demo/scripts/run.sh"
: > "$SKILL_HOME/.claude/skills/demo/scripts/sub/tool.py"
: > "$SKILL_HOME/elsewhere/scripts/run.sh"
ln -s "$SKILL_HOME/elsewhere" "$SKILL_HOME/.claude/skills/linked"
# The rules that deny writes to ~/.claude/skills (one of the conditions to allow). Settings written to the user
# settings always get them when they can be added without breaking the form (SKILL_DENY_MERGE). This is so that
# each test is denied only for the reason it checks. The rules in the managed settings for tests
# (SANDBOX_ALLOW_EXTRA_MANAGED_DIR) do not count for the condition, so they are not put there.
SKILL_DENY='{"sandbox":{"filesystem":{"denyWrite":["~/.claude/skills"]}},"permissions":{"deny":["Edit(~/.claude/skills/**)"]}}'
SKILL_DENY_MERGE='
  if type == "object" and ((.sandbox // {}) | type == "object") and ((.sandbox.filesystem // {}) | type == "object")
     and ((.permissions // {}) | type == "object") and ((.sandbox.filesystem.denyWrite // []) | type == "array")
     and ((.permissions.deny // []) | type == "array")
  then .sandbox.filesystem.denyWrite += ["~/.claude/skills"] | .permissions.deny += ["Edit(~/.claude/skills/**)"]
  else . end'
# Add the deny rules to the settings in argument 1 and write the result to the file in argument 2. If the settings
# cannot be read as JSON, write them as they are.
skill_write_with_deny() {
    printf '%s\n' "$1" | jq -c "$SKILL_DENY_MERGE" > "$2" 2>/dev/null || printf '%s\n' "$1" > "$2"
}
SKILL_OK='{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false,"excludedCommands":["gh pr view *"]}}'
skill_settings() {
    skill_write_with_deny "$1" "$SKILL_HOME/.claude/settings.json"
}
# Argument 1 is the command, argument 2 is the cwd, argument 3 is the project root, and argument 4 is HOME.
# SKILL_EXTRA is added to tool_input.
SKILL_EXTRA='{}'
skill_request() {
    jq -cn --arg command "$1" --arg cwd "${2-$SKILL_HOME/work}" --argjson extra "$SKILL_EXTRA" \
        '{tool_name: "Bash", permission_mode: "auto", cwd: $cwd, tool_input: ({command: $command} + $extra)}'
}
skill_behavior() {
    skill_request "$@" | HOME=${4:-$SKILL_HOME} CLAUDE_PROJECT_DIR=${3-$SKILL_HOME/work} \
        SANDBOX_ALLOW_EXTRA_MANAGED_DIR=$SKILL_HOME/managed "$TEST_SHELL" "$PROMPT_HOOK" \
        | jq -r .hookSpecificOutput.decision.behavior
}
SKILL_SCRIPT="$SKILL_HOME/.claude/skills/demo/scripts/run.sh"
skill_settings "$SKILL_OK"
# The characters with a meaning for the shell that the hook does not accept in a command, one per line. A newline and a
# carriage return are also not accepted.
PROMPT_DENIED_CHARACTERS=';
&
|
<
>
$
`
(
)
\
*
?
[
]
{
}'
