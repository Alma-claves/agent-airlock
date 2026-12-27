# Check skills/sandbox-allow/scripts/deny-prompt-hook.sh and its registration. Loaded by tests/run.sh.

PROMPT_HOOK=skills/sandbox-allow/scripts/deny-prompt-hook.sh

prompt_run() {
    printf '%s' "$1" | "$TEST_SHELL" "$PROMPT_HOOK"
}

prompt_request() {
    jq -cn --arg mode "$1" --arg tool "${2:-Bash}" \
        '{hook_event_name: "PermissionRequest", permission_mode: $mode, tool_name: $tool, tool_input: {command: "echo ok"}}'
}

output=$(prompt_run "$(prompt_request auto)")
assert_eq "prompt hook: returns the event name" PermissionRequest "$(printf '%s' "$output" | jq -r .hookSpecificOutput.hookEventName)"
assert_eq "prompt hook: denies a Bash prompt in auto mode" deny "$(printf '%s' "$output" | jq -r .hookSpecificOutput.decision.behavior)"

message=$(printf '%s' "$output" | jq -r .hookSpecificOutput.decision.message)
assert_eq "prompt hook: makes the denial message a short fixed message" "Denied instead of showing an approval prompt. Rewrite the command as described in the rules under \"Commands that are denied\", or ask the user to approve it through run-approved.sh." "$message"
assert_contains "prompt hook: shows the section of the rules" "$message" "under \"Commands that are denied\""
assert_contains "prompt hook: points to run-approved.sh" "$message" "approve it through run-approved.sh"
assert_not_contains "prompt hook: does not check without suggestions" "$message" "were judged"
assert_contains "rules: the section that the denial message shows exists" "$(cat rules/sandbox.md)" "### Commands that are denied"
fallback=$(sed -n "s/^FALLBACK_DENY='\(.*\)'\$/\1/p" "$PROMPT_HOOK")
assert_eq "prompt hook: the fixed message also denies" deny "$(printf '%s' "$fallback" | jq -r .hookSpecificOutput.decision.behavior)"
assert_contains "prompt hook: the fixed message also shows the section of the rules" "$(printf '%s' "$fallback" | jq -r .hookSpecificOutput.decision.message)" "under \"Commands that are denied\""
assert_contains "prompt hook: the fixed message shows that the message could not be built" "$fallback" "could not be built"
assert_contains "prompt hook: the fixed message also points to run-approved.sh" "$fallback" "approve it through run-approved.sh"

for mode in default acceptEdits plan dontAsk bypassPermissions; do
    assert_empty "prompt hook: does nothing in $mode" "$(prompt_run "$(prompt_request "$mode")")"
done

assert_empty "prompt hook: ignores other tools" "$(prompt_run "$(prompt_request auto Edit)")"
assert_empty "prompt hook: does nothing without a mode" "$(prompt_run '{"tool_name":"Bash"}')"

for input in '{broken' '' '[]' 'null'; do
    output=$(prompt_run "$input" 2>&1)
    status=$?
    assert_empty "prompt hook: prints nothing for invalid input [$input]" "$output"
    assert_eq "prompt hook: succeeds even for invalid input [$input]" 0 "$status"
done

assert_eq "base.json: registers the prompt hook for Bash" Bash "$(jq -r '.hooks.PermissionRequest[0].matcher' config/base.json)"
assert_contains "base.json: points to the script of the prompt hook" "$(jq -r '.hooks.PermissionRequest[0].hooks[0].command' config/base.json)" "scripts/deny-prompt-hook.sh"

# Check the directory additions that Claude Code suggested with allow.sh check dir.
PROMPT_HOME=$(mktemp -d "${TMPDIR:-/tmp}/prompt-test.XXXXXX")
prompt_suggested() {
    jq -cn --arg home "$PROMPT_HOME" '{tool_name: "Bash", permission_mode: "auto", tool_input: {command: "sh x"},
        permission_suggestions: [
          {type: "addDirectories", directories: [($home + "/.claude/skills/a/scripts"), "/opt/shared"], destination: "session"},
          {type: "addRules", rules: [{toolName: "Bash", ruleContent: "sh x"}], behavior: "allow", destination: "localSettings"}]}' \
        | HOME=$PROMPT_HOME "$TEST_SHELL" "$PROMPT_HOOK"
}
output=$(prompt_suggested)
message=$(printf '%s' "$output" | jq -r .hookSpecificOutput.decision.message)
assert_eq "prompt hook: denies even with suggestions" deny "$(printf '%s' "$output" | jq -r .hookSpecificOutput.decision.behavior)"
assert_contains "prompt hook: shows refuse for a directory of the Claude Code settings" "$message" "/.claude/skills/a/scripts: refuse"
assert_contains "prompt hook: shows confirm for other directories" "$message" "dir /opt/shared: confirm"
output=$(jq -cn '{tool_name: "Bash", permission_mode: "auto", tool_input: {command: "sh x"},
    permission_suggestions: [{type: "addDirectories", directories: ["/opt/d1", "/opt/d2", "/opt/d3", "/opt/d4"]}]}' \
    | HOME=$PROMPT_HOME "$TEST_SHELL" "$PROMPT_HOOK" | jq -r .hookSpecificOutput.decision.message)
assert_contains "prompt hook: checks up to the third suggestion" "$output" "dir /opt/d3:"
assert_not_contains "prompt hook: checks at most 3 suggestions" "$output" "/opt/d4"
assert_contains "prompt hook: shows the number of suggestions not checked" "$output" "1 more suggestion(s) not judged (limit: 3)."
output=$(printf '%s' '{"tool_name":"Bash","permission_mode":"auto","permission_suggestions":"broken"}' | "$TEST_SHELL" "$PROMPT_HOOK")
assert_eq "prompt hook: denies even when the suggestions are malformed" deny "$(printf '%s' "$output" | jq -r .hookSpecificOutput.decision.behavior)"
rm -rf "$PROMPT_HOME"

# Even without the files used for the check, the hook returns the deny.
LONE_DIR=$(mktemp -d "${TMPDIR:-/tmp}/prompt-lone.XXXXXX")
cp "$PROMPT_HOOK" "$LONE_DIR/"
output=$(prompt_request auto | "$TEST_SHELL" "$LONE_DIR/deny-prompt-hook.sh")
assert_eq "prompt hook: denies even without lib.sh" deny "$(printf '%s' "$output" | jq -r .hookSpecificOutput.decision.behavior)"
cp skills/sandbox-allow/scripts/detect-hook.sh "$LONE_DIR/"
context=$(jq -cn '{hook_event_name: "PostToolUseFailure", tool_name: "Bash", tool_input: {command: "true"}, error: "Operation not permitted"}' \
    | "$TEST_SHELL" "$LONE_DIR/detect-hook.sh" | jq -r .hookSpecificOutput.additionalContext)
assert_contains "hook: shows the guidance even without lib.sh" "$context" "sandbox-allow"
rm -rf "$LONE_DIR"

# Allow only simple calls of scripts bundled with a skill.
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

while IFS='|' read -r label command; do
    [ -n "$label" ] || continue
    assert_eq "prompt hook: allows a skill script [$label]" allow "$(skill_behavior "$command")"
done <<LIST
sh and the ~ form|sh ~/.claude/skills/demo/scripts/run.sh check domain example.com
absolute path|sh $SKILL_SCRIPT
bash and a quoted argument|bash ~/.claude/skills/demo/scripts/run.sh --reason 'a b'
python3 and a subfolder|python3 ~/.claude/skills/demo/scripts/sub/tool.py candidates
LIST
assert_eq "prompt hook: allows a skill script [leading and trailing spaces]" allow \
    "$(skill_behavior "$(printf '  \t%s \t ' 'sh ~/.claude/skills/demo/scripts/run.sh')")"

while IFS='|' read -r label command; do
    [ -n "$label" ] || continue
    assert_eq "prompt hook: denies even a skill script [$label]" deny "$(skill_behavior "$command")"
done <<LIST
;|sh ~/.claude/skills/demo/scripts/run.sh; rm -rf ~
&&|sh ~/.claude/skills/demo/scripts/run.sh && rm x
pipe|sh ~/.claude/skills/demo/scripts/run.sh | sh
redirect|sh ~/.claude/skills/demo/scripts/run.sh > ~/.zshrc
command substitution|sh ~/.claude/skills/demo/scripts/run.sh \$(cat x)
backticks|sh ~/.claude/skills/demo/scripts/run.sh \`id\`
variable|sh ~/.claude/skills/demo/scripts/run.sh \$HOME
wildcard|sh ~/.claude/skills/demo/scripts/run.sh *
backslash|sh ~/.claude/skills/demo/scripts/run.sh a\\b
-c|sh -c ~/.claude/skills/demo/scripts/run.sh
option first|bash -x ~/.claude/skills/demo/scripts/run.sh
another interpreter|node ~/.claude/skills/demo/scripts/run.sh
environment variable assignment|X=1 sh ~/.claude/skills/demo/scripts/run.sh
outside scripts|sh ~/.claude/skills/demo/run.sh
..|sh ~/.claude/skills/demo/scripts/../../../../elsewhere/scripts/run.sh
.|sh ~/.claude/skills/demo/./scripts/run.sh
missing file|sh ~/.claude/skills/demo/scripts/missing.sh
folder|sh ~/.claude/skills/demo/scripts/sub
symlink|sh ~/.claude/skills/linked/scripts/run.sh
quoted path|sh '~/.claude/skills/demo/scripts/run.sh'
LIST

newline_command=$(printf 'sh ~/.claude/skills/demo/scripts/run.sh\nrm -rf ~')
assert_eq "prompt hook: denies even a skill script [newline]" deny "$(skill_behavior "$newline_command")"

# Running outside the sandbox is allowed only when it is set to false explicitly or not given.
SKILL_EXTRA='{"dangerouslyDisableSandbox":false}'
assert_eq "prompt hook: allows when dangerouslyDisableSandbox is false" allow "$(skill_behavior "sh $SKILL_SCRIPT")"
for value in true null '"false"' 0 '{}'; do
    SKILL_EXTRA="{\"dangerouslyDisableSandbox\":$value}"
    assert_eq "prompt hook: denies when dangerouslyDisableSandbox is $value" deny "$(skill_behavior "sh $SKILL_SCRIPT")"
done
SKILL_EXTRA='{}'

while IFS='|' read -r label settings; do
    [ -n "$label" ] || continue
    skill_settings "$settings"
    assert_eq "prompt hook: denies by the user settings [$label]" deny "$(skill_behavior "sh $SKILL_SCRIPT")"
done <<'LIST'
sandbox disabled|{"sandbox":{"enabled":false,"failIfUnavailable":true,"allowUnsandboxedCommands":false}}
sandbox enabled cannot be confirmed|{"sandbox":{"failIfUnavailable":true,"allowUnsandboxedCommands":false}}
allowUnsandboxedCommands is true|{"sandbox":{"enabled":true,"allowUnsandboxedCommands":true}}
allowUnsandboxedCommands missing (default is true)|{"sandbox":{"enabled":true}}
may match excludedCommands|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false,"excludedCommands":["sh *"]}}
may match the old form of excludedCommands|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false,"excludedCommands":["sh:*"]}}
excludedCommands is not an array|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false,"excludedCommands":"sh *"}}
inside an added directory|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false},"permissions":{"additionalDirectories":["~/.claude/skills"]}}
added directory in the $HOME form|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false},"permissions":{"additionalDirectories":["$HOME/.claude/skills"]}}
added directory in the ${HOME} form|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false},"permissions":{"additionalDirectories":["${HOME}/.claude/skills"]}}
added directory in the %HOME% form|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false},"permissions":{"additionalDirectories":["%HOME%/.claude/skills"]}}
added directory with backticks|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false},"permissions":{"additionalDirectories":["`echo ~`/.claude/skills"]}}
leading space in an added directory|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false},"permissions":{"additionalDirectories":[" ~/.claude/skills"]}}
backslash in an added directory|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false},"permissions":{"additionalDirectories":["~/.claude/skills/de\\mo"]}}
~ of an added directory also read as a path relative to the working directory|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false},"permissions":{"additionalDirectories":["~/../../.claude/skills"]}}
added directory that differs only in case|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false},"permissions":{"additionalDirectories":["~/.claude/Skills"]}}
added directory in the ~name form|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false},"permissions":{"additionalDirectories":["~nobody/x"]}}
failIfUnavailable missing|{"sandbox":{"enabled":true,"allowUnsandboxedCommands":false}}
failIfUnavailable is false|{"sandbox":{"enabled":true,"failIfUnavailable":false,"allowUnsandboxedCommands":false}}
unreadable|not json
LIST
skill_settings '{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false},"permissions":{"additionalDirectories":["~/.claude/skills/other", "/opt/shared"]}}'
assert_eq "prompt hook: allows when the added directories do not contain the script" allow "$(skill_behavior "sh $SKILL_SCRIPT")"
rm -f "$SKILL_HOME/.claude/settings.json"
assert_eq "prompt hook: denies without user settings" deny "$(skill_behavior "sh $SKILL_SCRIPT")"

skill_settings "$SKILL_OK"
assert_eq "prompt hook: allows when the old form of excludedCommands does not match" allow \
    "$(skill_settings '{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false,"excludedCommands":["gh:*"]}}'; skill_behavior "sh $SKILL_SCRIPT")"
skill_settings '{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false,"excludedCommands":["python3:*"]}}'
assert_eq "prompt hook: denies when python3:* of excludedCommands may match" deny \
    "$(skill_behavior "python3 ~/.claude/skills/demo/scripts/sub/tool.py candidates")"

# Relative added directories use both the working directory and the project root as bases.
# For each base, use a form that contains the script only with that base.
skill_settings "$SKILL_OK"
assert_eq "prompt hook: allows when the working directory is under the root and the other conditions are met" allow \
    "$(skill_behavior "sh $SKILL_SCRIPT" "$SKILL_HOME/work/sub" "$SKILL_HOME/work")"
assert_eq "prompt hook: allows when the project root is under the working directory and the other conditions are met" allow \
    "$(skill_behavior "sh $SKILL_SCRIPT" "$SKILL_HOME/work" "$SKILL_HOME/work/sub")"
skill_settings '{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false},"permissions":{"additionalDirectories":["../.claude/skills"]}}'
assert_eq "prompt hook: a relative added directory uses the project root as a base" deny \
    "$(skill_behavior "sh $SKILL_SCRIPT" "$SKILL_HOME/work/sub" "$SKILL_HOME/work")"
assert_eq "prompt hook: a relative added directory uses the working directory as a base" deny \
    "$(skill_behavior "sh $SKILL_SCRIPT" "$SKILL_HOME/work" "$SKILL_HOME/work/sub")"

skill_settings "$SKILL_OK"
assert_eq "prompt hook: denies inside the working directory" deny "$(skill_behavior "sh $SKILL_SCRIPT" "$SKILL_HOME/.claude")"
assert_eq "prompt hook: denies inside the project root" deny "$(skill_behavior "sh $SKILL_SCRIPT" "$SKILL_HOME/work" "$SKILL_HOME")"
# / contains every absolute path (how sa_is_within treats /). Only this test passes / as the cwd.
assert_eq "prompt hook: denies when the working directory is /" deny "$(skill_behavior "sh $SKILL_SCRIPT" "/")"
assert_eq "prompt hook: denies without cwd" deny \
    "$(jq -cn --arg command "sh $SKILL_SCRIPT" '{tool_name: "Bash", permission_mode: "auto", tool_input: {command: $command}}' \
        | HOME=$SKILL_HOME CLAUDE_PROJECT_DIR=$SKILL_HOME/work "$TEST_SHELL" "$PROMPT_HOOK" | jq -r .hookSpecificOutput.decision.behavior)"
assert_eq "prompt hook: denies when cwd is not an absolute path" deny "$(skill_behavior "sh $SKILL_SCRIPT" "work")"
assert_eq "prompt hook: denies when the project root is unknown" deny "$(skill_behavior "sh $SKILL_SCRIPT" "$SKILL_HOME/work" "")"
assert_eq "prompt hook: denies when the project root is not an absolute path" deny "$(skill_behavior "sh $SKILL_SCRIPT" "$SKILL_HOME/work" "work")"
skill_config_dir() {
    skill_request "sh $SKILL_SCRIPT" | HOME=$SKILL_HOME CLAUDE_PROJECT_DIR=$SKILL_HOME/work CLAUDE_CONFIG_DIR=$1 \
        SANDBOX_ALLOW_EXTRA_MANAGED_DIR=$SKILL_HOME/managed "$TEST_SHELL" "$PROMPT_HOOK" | jq -r .hookSpecificOutput.decision.behavior
}
assert_eq "prompt hook: denies when CLAUDE_CONFIG_DIR is another place" deny "$(skill_config_dir "$SKILL_HOME/other")"
assert_eq "prompt hook: allows when CLAUDE_CONFIG_DIR is ~/.claude" allow "$(skill_config_dir "$SKILL_HOME/.claude")"
assert_eq "prompt hook: allows when CLAUDE_CONFIG_DIR is ~/.claude with a trailing / or .." allow \
    "$(skill_config_dir "$SKILL_HOME/work/../.claude/")"

# Deny if the places where writes are allowed (sandbox.filesystem.allowWrite and the allow rules of tools that edit
# files) may contain the script. Allow if the value points only to other skills.
mkdir -p "$SKILL_HOME/.claude/skills/other/scripts"
skill_write_settings() {
    jq -cn --argjson write "$1" --argjson allow "$2" \
        '{sandbox: {enabled: true, failIfUnavailable: true, allowUnsandboxedCommands: false, filesystem: {allowWrite: $write}},
          permissions: {allow: $allow}}' | jq -c "$SKILL_DENY_MERGE" > "$SKILL_HOME/.claude/settings.json"
}
while IFS='|' read -r label write allow expected; do
    [ -n "$label" ] || continue
    skill_write_settings "$write" "$allow"
    assert_eq "prompt hook: places where writes are allowed [$label]" "$expected" "$(skill_behavior "sh $SKILL_SCRIPT")"
done <<LIST
no allowWrite|[]|[]|allow
allowWrite is ~/.claude/skills|["~/.claude/skills"]|[]|deny
allowWrite is the parent ~/.claude|["~/.claude"]|[]|deny
allowWrite is ~|["~"]|[]|deny
allowWrite is ~/|["~/"]|[]|deny
allowWrite is that skill|["~/.claude/skills/demo"]|[]|deny
allowWrite is that script|["~/.claude/skills/demo/scripts/run.sh"]|[]|deny
allowWrite with a trailing /|["~/.claude/skills/"]|[]|deny
allowWrite is an absolute path|["$SKILL_HOME/.claude/skills/demo"]|[]|deny
allowWrite is an absolute path with //|["/$SKILL_HOME/.claude"]|[]|deny
allowWrite is /|["/"]|[]|deny
allowWrite is relative to the user settings|["skills"]|[]|deny
allowWrite is a relative path with ./|["./skills/demo"]|[]|deny
allowWrite is relative to the project|["../.claude/skills"]|[]|deny
wildcard in allowWrite|["~/.claude/skills/*/scripts"]|[]|deny
trailing /** in allowWrite|["~/.claude/skills/demo/**"]|[]|deny
.. after a wildcard in allowWrite|["/opt/*/../..$SKILL_HOME"]|[]|deny
/ of allowWrite also read as a path from the user settings|["/skills"]|[]|deny
allowWrite in the \$HOME form|["\$HOME/.claude/skills"]|[]|deny
allowWrite in the \${HOME} form (denied because { is a wildcard)|["\${HOME}/.claude/skills"]|[]|deny
allowWrite in the %HOME% form|["%HOME%/.claude/skills"]|[]|deny
allowWrite with backticks|["\`echo ~\`/.claude/skills"]|[]|deny
backslash in allowWrite|["~/.claude/skills/de\\\\mo"]|[]|deny
braces in allowWrite|["~/.claude/skills/d{emo,}"]|[]|deny
leading space in allowWrite|[" ~/.claude/skills"]|[]|deny
trailing space in allowWrite|["~/.claude/skills/demo "]|[]|deny
allowWrite is the script differing only in case|["~/.claude/skills/demo/scripts/RUN.sh"]|[]|deny
allowWrite is a folder differing only in case|["~/.claude/SKILLS/demo"]|[]|deny
allowWrite is another skill|["~/.claude/skills/other"]|[]|allow
allowWrite is a wildcard of another skill|["~/.claude/skills/other/**"]|[]|allow
allowWrite is outside the home|["/opt/cache", "~/.cache"]|[]|allow
allowWrite under /System/Volumes/Data (may point to the same place in another spelling)|["/System/Volumes/Data/opt/cache"]|[]|deny
no Edit|[]|["Read(~/.claude/**)", "Bash(git status)"]|allow
Edit without a pattern|[]|["Edit"]|deny
Write without a pattern|[]|["Write"]|deny
Edit(*)|[]|["Edit(*)"]|deny
Edit(**)|[]|["Edit(**)"]|deny
Edit with an empty pattern|[]|["Edit()"]|deny
Edit is ~/.claude/skills|[]|["Edit(~/.claude/skills/**)"]|deny
Edit is the parent ~/.claude|[]|["Edit(~/.claude/**)"]|deny
Edit is ~|[]|["Edit(~)"]|deny
Edit is that skill|[]|["Edit(~/.claude/skills/demo/**)"]|deny
Edit is that script|[]|["Edit(~/.claude/skills/demo/scripts/run.sh)"]|deny
Write is that skill|[]|["Write(~/.claude/skills/demo/**)"]|deny
MultiEdit is that skill|[]|["MultiEdit(~/.claude/skills/demo/**)"]|deny
NotebookEdit is that skill|[]|["NotebookEdit(~/.claude/skills/demo/**)"]|deny
Edit is an absolute path with //|[]|["Edit(/$SKILL_HOME/.claude/skills/**)"]|deny
Edit is a / path from the user settings|[]|["Edit(/skills/**)"]|deny
Edit is relative to the working directory|[]|["Edit(../.claude/skills/**)"]|deny
wildcard in the middle of Edit|[]|["Edit(~/.claude/*/demo/**)"]|deny
.. after a wildcard in Edit|[]|["Edit(~/x/**/../../.claude/**)"]|deny
negation in Edit|[]|["Edit(!~/.claude/skills/other/**)"]|deny
backslash in Edit|[]|["Edit(~/.claude/skills/de\\\\mo/**)"]|deny
/ of Edit also read as an absolute path|[]|["Edit($SKILL_HOME/.claude/skills/**)"]|deny
Edit in the \$HOME form|[]|["Edit(\$HOME/.claude/skills/**)"]|deny
Edit in the \${HOME} form (denied because { is a wildcard)|[]|["Edit(\${HOME}/.claude/skills/**)"]|deny
Edit in the %HOME% form|[]|["Edit(%HOME%/.claude/skills/**)"]|deny
Edit with backticks|[]|["Edit(\`echo ~\`/.claude/skills/**)"]|deny
braces in Edit|[]|["Edit(~/.claude/skills/d{emo,}/**)"]|deny
leading space in Edit|[]|["Edit( ~/.claude/skills/**)"]|deny
trailing space in Edit|[]|["Edit(~/.claude/skills/demo )"]|deny
leading space in the rule|[]|[" Edit(~/.claude/skills/**)"]|deny
leading tab in the rule|[]|["\tEdit(~/.claude/skills/**)"]|deny
leading space in the rule (denied even for another skill, because it cannot be extracted)|[]|[" Edit(~/.claude/skills/other/**)"]|deny
lowercase tool name in the rule|[]|["edit(~/.claude/skills/**)"]|deny
tool name with mixed case in the rule|[]|["eDiT(~/.claude/skills/demo/**)"]|deny
Write name with mixed case in the rule|[]|["wRITE(~/.claude/skills/demo/**)"]|deny
rule with a lowercase tool name for another skill|[]|["edit(~/.claude/skills/other/**)"]|allow
malformed Edit|[]|["Edit(~/.claude/skills/other/**"]|deny
Edit is a folder differing only in case|[]|["Edit(~/.Claude/Skills/demo/**)"]|deny
Edit is another skill|[]|["Edit(~/.claude/skills/other/**)"]|allow
Edit inside the working directory|[]|["Edit(src/**)", "Edit(./docs/**)", "Edit(*.md)"]|allow
Edit outside the home|[]|["Edit(//opt/cache/**)"]|allow
LIST
while IFS='|' read -r label settings; do
    [ -n "$label" ] || continue
    skill_write_with_deny "$settings" "$SKILL_HOME/.claude/settings.json"
    assert_eq "prompt hook: denies when a value of the write allowances is malformed [$label]" deny "$(skill_behavior "sh $SKILL_SCRIPT")"
done <<'LIST'
allowWrite is a string|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false,"filesystem":{"allowWrite":"/opt"}}}
element that is not a string in allowWrite|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false,"filesystem":{"allowWrite":[1]}}}
permissions.allow is a string|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false},"permissions":{"allow":"Edit"}}
allowWrite is an object|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false,"filesystem":{"allowWrite":{"a":"/opt"}}}}
permissions.allow is an object|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false},"permissions":{"allow":{"a":"Bash(ls)"}}}
element that is not a string in permissions.allow|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false},"permissions":{"allow":[{"Edit":"x"}]}}
LIST
# When filesystem is not an object, the deny rules cannot be added to the same file. Put the deny rules in the user
# settings and the malformed value in the project settings, and check that the form check alone denies.
skill_settings "$SKILL_OK"
mkdir -p "$SKILL_HOME/work/.claude"
printf '%s\n' '{"sandbox":{"filesystem":[]}}' > "$SKILL_HOME/work/.claude/settings.json"
assert_eq "prompt hook: denies when a value of the write allowances is malformed [filesystem of the project is not an object]" deny \
    "$(skill_behavior "sh $SKILL_SCRIPT")"
rm -f "$SKILL_HOME/work/.claude/settings.json"
assert_eq "prompt hook: allows after the malformed project settings are removed" allow "$(skill_behavior "sh $SKILL_SCRIPT")"
# Check the bases for relative paths (the project root and the working directory) one at a time. With ~/.claude and
# absolute paths as the base, the values do not contain the script (they point to .claude in the parent of the
# home). Pass different values for the working directory and the project root. The first pair contains the script
# only with the root as the base, and the second pair only with the working directory as the base.
# When both get the same value, no base contains the script, so the hook allows.
while IFS='|' read -r label write allow; do
    [ -n "$label" ] || continue
    skill_write_settings "$write" "$allow"
    assert_eq "prompt hook: denies with the project root as the base [$label]" deny \
        "$(skill_behavior "sh $SKILL_SCRIPT" "$SKILL_HOME/work" "$SKILL_HOME/work/sub")"
    assert_eq "prompt hook: denies with the working directory as the base [$label]" deny \
        "$(skill_behavior "sh $SKILL_SCRIPT" "$SKILL_HOME/work/sub" "$SKILL_HOME/work")"
    assert_eq "prompt hook: allows when no base contains the script [$label]" allow \
        "$(skill_behavior "sh $SKILL_SCRIPT" "$SKILL_HOME/work" "$SKILL_HOME/work")"
done <<'LIST'
relative path in allowWrite|["../../.claude/skills"]|[]
relative path with ./ in allowWrite|["./../../.claude/skills"]|[]
/ path in allowWrite|["/../../.claude/skills"]|[]
relative path in Edit|[]|["Edit(../../.claude/skills/**)"]
relative path with ./ in Edit|[]|["Edit(./../../.claude/skills/**)"]
/ path in Edit|[]|["Edit(/../../.claude/skills/**)"]
LIST
# Also check the rules of the project settings. The values contain the script only with the working directory
# (work/sub) as the base.
skill_settings "$SKILL_OK"
mkdir -p "$SKILL_HOME/work/.claude"
printf '%s\n' '{"sandbox":{"filesystem":{"allowWrite":["../../.claude/skills/demo"]}}}' > "$SKILL_HOME/work/.claude/settings.json"
assert_eq "prompt hook: denies when a relative path in allowWrite of the project contains the script" deny \
    "$(skill_behavior "sh $SKILL_SCRIPT" "$SKILL_HOME/work/sub" "$SKILL_HOME/work")"
printf '%s\n' '{"permissions":{"allow":["Edit(/../../.claude/skills/**)"]}}' > "$SKILL_HOME/work/.claude/settings.json"
assert_eq "prompt hook: denies when a / path in Edit of the project contains the script" deny \
    "$(skill_behavior "sh $SKILL_SCRIPT" "$SKILL_HOME/work/sub" "$SKILL_HOME/work")"
rm -f "$SKILL_HOME/work/.claude/settings.json"
assert_eq "prompt hook: allows after the project settings are removed" allow \
    "$(skill_behavior "sh $SKILL_SCRIPT" "$SKILL_HOME/work/sub" "$SKILL_HOME/work")"
# Values through a symlink are compared again after resolution.
ln -s "$SKILL_HOME/.claude/skills" "$SKILL_HOME/skills-link"
skill_write_settings '["~/skills-link/demo"]' '[]'
assert_eq "prompt hook: denies even an allowWrite through a symlink" deny "$(skill_behavior "sh $SKILL_SCRIPT")"
skill_write_settings '[]' '["Edit(~/skills-link/demo/**)"]'
assert_eq "prompt hook: denies even an Edit rule through a symlink" deny "$(skill_behavior "sh $SKILL_SCRIPT")"
# The comparison after resolution also ignores case. The string before resolution does not contain the script, and
# after resolution it becomes a path that differs only in case.
skill_write_settings '["~/skills-link/demo/scripts/RUN.sh"]' '[]'
assert_eq "prompt hook: denies even an allowWrite that becomes the script differing only in case after resolution" deny "$(skill_behavior "sh $SKILL_SCRIPT")"
rm -f "$SKILL_HOME/skills-link"
skill_settings "$SKILL_OK"
# If the script has a hard link, its content could be edited through another name, so do not allow.
ln "$SKILL_SCRIPT" "$SKILL_HOME/run-hardlink.sh"
assert_eq "prompt hook: denies when the script has a hard link" deny "$(skill_behavior "sh $SKILL_SCRIPT")"
rm -f "$SKILL_HOME/run-hardlink.sh"
assert_eq "prompt hook: allows after the hard link is removed" allow "$(skill_behavior "sh $SKILL_SCRIPT")"

# The project settings are read from the root even after cd.
mkdir -p "$SKILL_HOME/work/.claude"
printf '%s\n' '{"sandbox":{"enabled":false}}' > "$SKILL_HOME/work/.claude/settings.local.json"
assert_eq "prompt hook: denies when the project settings disable the sandbox" deny "$(skill_behavior "sh $SKILL_SCRIPT")"
assert_eq "prompt hook: reads the settings of the root even after cd to a subdirectory" deny "$(skill_behavior "sh $SKILL_SCRIPT" "$SKILL_HOME/work/sub")"
printf '%s\n' '{"sandbox":{"excludedCommands":["bash ~/.claude/skills/*"]}}' > "$SKILL_HOME/work/.claude/settings.local.json"
assert_eq "prompt hook: denies when excludedCommands of the project may match" deny "$(skill_behavior "bash ~/.claude/skills/demo/scripts/run.sh")"
printf '%s\n' '{"sandbox":{"allowUnsandboxedCommands":true}}' > "$SKILL_HOME/work/.claude/settings.local.json"
assert_eq "prompt hook: denies when allowUnsandboxedCommands is true in the project settings" deny "$(skill_behavior "sh $SKILL_SCRIPT")"
printf '%s\n' 'not json' > "$SKILL_HOME/work/.claude/settings.local.json"
assert_eq "prompt hook: denies when the project settings cannot be read" deny "$(skill_behavior "sh $SKILL_SCRIPT")"
rm -f "$SKILL_HOME/work/.claude/settings.local.json"
mkdir -p "$SKILL_HOME/work/sub/.claude"
printf '%s\n' '{"sandbox":{"enabled":false}}' > "$SKILL_HOME/work/sub/.claude/settings.json"
assert_eq "prompt hook: also reads the settings of the cwd" deny "$(skill_behavior "sh $SKILL_SCRIPT" "$SKILL_HOME/work/sub")"
rm -rf "$SKILL_HOME/work/sub/.claude"
assert_eq "prompt hook: allows after the settings are restored" allow "$(skill_behavior "sh $SKILL_SCRIPT")"

# Deny if the managed settings have a value that breaks the conditions.
while IFS='|' read -r label file settings; do
    [ -n "$label" ] || continue
    printf '%s\n' "$settings" > "$SKILL_HOME/managed/$file"
    assert_eq "prompt hook: denies by the managed settings [$label]" deny "$(skill_behavior "sh $SKILL_SCRIPT")"
    rm -f "$SKILL_HOME/managed/$file"
done <<'LIST'
enabled is false in managed-settings.json|managed-settings.json|{"sandbox":{"enabled":false}}
allowUnsandboxedCommands is true in managed-settings.json|managed-settings.json|{"sandbox":{"allowUnsandboxedCommands":true}}
failIfUnavailable is false in managed-settings.json|managed-settings.json|{"sandbox":{"failIfUnavailable":false}}
excludedCommands in managed-settings.d|managed-settings.d/10-x.json|{"sandbox":{"excludedCommands":["sh *"]}}
additionalDirectories in managed-settings.d|managed-settings.d/20-x.json|{"permissions":{"additionalDirectories":["~/.claude"]}}
unreadable settings in managed-settings.d|managed-settings.d/30-x.json|not json
LIST
printf '%s\n' '{"sandbox":{"enabled":true}}' > "$SKILL_HOME/managed/managed-settings.d/40-ok.json"
assert_eq "prompt hook: allows when the managed settings meet the conditions" allow "$(skill_behavior "sh $SKILL_SCRIPT")"
# When managed-settings.d cannot be read or listed, some settings stay unread, so deny.
# root can read regardless of permissions, so this is not checked as root.
if [ "$(id -u)" != 0 ]; then
    for mode in 000 300 600; do
        chmod "$mode" "$SKILL_HOME/managed/managed-settings.d"
        assert_eq "prompt hook: denies when the permissions of managed-settings.d are $mode" deny "$(skill_behavior "sh $SKILL_SCRIPT")"
        chmod 755 "$SKILL_HOME/managed/managed-settings.d"
    done
fi
rm -f "$SKILL_HOME/managed/managed-settings.d/40-ok.json"
rmdir "$SKILL_HOME/managed/managed-settings.d"
: > "$SKILL_HOME/managed/managed-settings.d"
assert_eq "prompt hook: denies when managed-settings.d is not a folder" deny "$(skill_behavior "sh $SKILL_SCRIPT")"
rm -f "$SKILL_HOME/managed/managed-settings.d"
mkdir "$SKILL_HOME/managed/managed-settings.d"

# Even if HOME is under a symlink, allow when there is no link below the home.
ln -s "$SKILL_HOME" "$SKILL_HOME/../$(basename "$SKILL_HOME")-link"
LINK_HOME="$(dirname "$SKILL_HOME")/$(basename "$SKILL_HOME")-link"
assert_eq "prompt hook: allows even when HOME is under a symlink" allow \
    "$(skill_behavior "sh ~/.claude/skills/demo/scripts/run.sh" "$SKILL_HOME/work" "$SKILL_HOME/work" "$LINK_HOME")"
assert_eq "prompt hook: denies inside the working directory at the real path even when HOME is under a symlink" deny \
    "$(skill_behavior "sh ~/.claude/skills/demo/scripts/run.sh" "$SKILL_HOME/.claude" "$SKILL_HOME/work" "$LINK_HOME")"
assert_eq "prompt hook: denies inside the working directory on the link side even when HOME is under a symlink" deny \
    "$(skill_behavior "sh $SKILL_SCRIPT" "$LINK_HOME/.claude" "$SKILL_HOME/work" "$SKILL_HOME")"
rm -f "$LINK_HOME"

# If the path of the script or its real path has characters other than ASCII (bytes 0x80 or above), deny even when
# the other conditions are met. The comparison after resolution matches only ASCII upper and lower case. It does
# not match non-ASCII upper and lower case or differences in Unicode normalization (see the description of sa_lower
# in lib.sh). Every home is created under SKILL_HOME and removed in the cleanup at the end.
# Argument 1 is the name of the home folder. Create the home and print its real path.
make_skill_home() {
    mkdir -p "$SKILL_HOME/$1/.claude/skills/demo/scripts" "$SKILL_HOME/$1/work"
    : > "$SKILL_HOME/$1/.claude/skills/demo/scripts/run.sh"
    skill_write_with_deny "$SKILL_OK" "$SKILL_HOME/$1/.claude/settings.json"
    CDPATH='' cd -P -- "$SKILL_HOME/$1" && pwd -P
}
# Argument 1 is the home. Call the script in the ~ form, and use work in the home as the working directory and the
# project root.
home_behavior() {
    skill_behavior "sh ~/.claude/skills/demo/scripts/run.sh" "$1/work" "$1/work" "$1"
}
NFC_HOME=$(make_skill_home "home-é")
NFD_HOME=$(make_skill_home "$(printf 'home-e\314\201')")
ASCII_HOME=$(make_skill_home home-ascii)
assert_eq "prompt hook: denies a script under a home with characters other than ASCII (NFC é)" deny "$(home_behavior "$NFC_HOME")"
assert_eq "prompt hook: denies a script under a home with characters other than ASCII (NFD é)" deny "$(home_behavior "$NFD_HOME")"
# HOME is ASCII only, and its real path is in a place with characters other than ASCII.
ln -s "$NFC_HOME" "$SKILL_HOME/ascii-link"
assert_eq "prompt hook: denies a script whose real path has characters other than ASCII" deny \
    "$(skill_behavior "sh ~/.claude/skills/demo/scripts/run.sh" "$NFC_HOME/work" "$NFC_HOME/work" "$SKILL_HOME/ascii-link")"
assert_eq "prompt hook: allows a path of only ASCII when the other conditions are met" allow "$(home_behavior "$ASCII_HOME")"
# The check for characters other than ASCII and the lowercasing do not use outside tools. They used tr before. A
# failure of tr -d made the result fall to ASCII only, and a failure of tr 'A-Z' 'a-z' from the second call on
# allowed. Check that the result does not change both when tr fails on every call and when it fails only from the
# second call on (this catches a regression back to the form that uses tr).
# Failures of the code that uses tr are checked by tests/test_faults.sh, which makes the functions of lib.sh fail.
mkdir -p "$SKILL_HOME/fake-bin"
fault_tool "$SKILL_HOME/fake-bin" tr
for from in 1 2; do
    assert_eq "prompt hook: denies a script under a home with characters other than ASCII even when tr fails from call $from on (catches a regression back to tr)" deny \
        "$(PATH="$SKILL_HOME/fake-bin:$PATH"; export PATH; fault_once "$from" "$FAULT_NEVER" home_behavior "$NFC_HOME")"
    assert_eq "prompt hook: allows a path of only ASCII even when tr fails from call $from on (catches a regression back to tr)" allow \
        "$(PATH="$SKILL_HOME/fake-bin:$PATH"; export PATH; fault_once "$from" "$FAULT_NEVER" home_behavior "$ASCII_HOME")"
done
assert_eq "prompt hook: never calls tr" 0 "$(PATH="$SKILL_HOME/fake-bin:$PATH"; export PATH; fault_calls home_behavior "$ASCII_HOME")"

# Deny if the first word of a pattern of excludedCommands can match the interpreter name. It is not confirmed
# whether Claude Code compares patterns by exact match or by prefix, so a pattern of only a word, such as python3,
# is also treated as one that can match a command with arguments. Before, the hook turned the whole pattern into a
# regular expression for an exact match, compared with it, and allowed.
while IFS='|' read -r label excluded command expected; do
    [ -n "$label" ] || continue
    skill_settings "{\"sandbox\":{\"enabled\":true,\"failIfUnavailable\":true,\"allowUnsandboxedCommands\":false,\"excludedCommands\":$excluded}}"
    assert_eq "prompt hook: first word of excludedCommands [$label]" "$expected" "$(skill_behavior "$command")"
done <<'LIST'
only python3|["python3"]|python3 ~/.claude/skills/demo/scripts/sub/tool.py candidates|deny
only sh|["sh"]|sh ~/.claude/skills/demo/scripts/run.sh|deny
only bash|["bash"]|bash ~/.claude/skills/demo/scripts/run.sh|deny
pattern with other arguments|["sh ~/other"]|sh ~/.claude/skills/demo/scripts/run.sh|deny
differs only in case|["SH"]|sh ~/.claude/skills/demo/scripts/run.sh|deny
leading space|["  sh"]|sh ~/.claude/skills/demo/scripts/run.sh|deny
word that is an absolute path|["/bin/sh"]|sh ~/.claude/skills/demo/scripts/run.sh|deny
* in the word|["py*"]|python3 ~/.claude/skills/demo/scripts/sub/tool.py|deny
? in the word|["ba?h"]|bash ~/.claude/skills/demo/scripts/run.sh|deny
only *|["*"]|sh ~/.claude/skills/demo/scripts/run.sh|deny
word with [|["[s]h"]|sh ~/.claude/skills/demo/scripts/run.sh|deny
empty pattern|[""]|sh ~/.claude/skills/demo/scripts/run.sh|deny
old form|["python3:*"]|python3 ~/.claude/skills/demo/scripts/sub/tool.py|deny
word of another interpreter|["bash"]|sh ~/.claude/skills/demo/scripts/run.sh|allow
words of other tools|["gh pr view *", "shellcheck"]|sh ~/.claude/skills/demo/scripts/run.sh|allow
only part of the word is the same|["python3.12"]|python3 ~/.claude/skills/demo/scripts/sub/tool.py|allow
word with {|["{s}h"]|sh ~/.claude/skills/demo/scripts/run.sh|deny
word with \|["s\\h"]|sh ~/.claude/skills/demo/scripts/run.sh|deny
quoted word|["\"sh\" *"]|sh ~/.claude/skills/demo/scripts/run.sh|deny
words separated by a newline|["sh\n*"]|sh ~/.claude/skills/demo/scripts/run.sh|deny
may match the whole command (the first word does not match)|["*run.sh"]|sh ~/.claude/skills/demo/scripts/run.sh|deny
LIST
skill_settings "$SKILL_OK"

# The interpreter is found in PATH, so deny if the directories from the start of PATH up to the one where the
# interpreter is found, or the real path of the interpreter, are in a place that can be edited (here the working
# directory). Before, the hook checked only the location of the script, and also allowed an sh placed in the
# working directory.
mkdir -p "$SKILL_HOME/work/bin" "$SKILL_HOME/work/empty-bin" "$SKILL_HOME/safe-bin" "$SKILL_HOME/link-bin" "$SKILL_HOME/no-sh" \
    "$SKILL_HOME/noexec-bin"
: > "$SKILL_HOME/noexec-bin/sh"
ln -s "$SKILL_HOME/work/empty-bin" "$SKILL_HOME/dir-link"
SYSTEM_SH=$(command -v sh)
printf '#!/bin/sh\nexit 0\n' > "$SKILL_HOME/work/bin/sh"
chmod +x "$SKILL_HOME/work/bin/sh"
cp "$SKILL_HOME/work/bin/sh" "$SKILL_HOME/safe-bin/sh"
ln -s "$SKILL_HOME/work/bin/sh" "$SKILL_HOME/link-bin/sh"
# Find jq and the tools other than sh in the original PATH.
JQ_DIR=$(command -v jq)
JQ_DIR=${JQ_DIR%/*}
# A directory with only the tools that the hook uses, other than sh.
mkdir -p "$SKILL_HOME/tools"
for tool in cat find jq readlink; do
    ln -s "$(command -v "$tool")" "$SKILL_HOME/tools/$tool"
done
# Argument 1 is PATH, and argument 2 is the command.
skill_path_behavior() {
    skill_request "$2" | HOME=$SKILL_HOME CLAUDE_PROJECT_DIR=$SKILL_HOME/work PATH=$1 \
        SANDBOX_ALLOW_EXTRA_MANAGED_DIR=$SKILL_HOME/managed "$TEST_SHELL" "$PROMPT_HOOK" \
        | "$JQ_DIR/jq" -r .hookSpecificOutput.decision.behavior
}
while IFS='|' read -r label path expected; do
    [ -n "$label" ] || continue
    assert_eq "prompt hook: location of the interpreter [$label]" "$expected" "$(skill_path_behavior "$path" "sh $SKILL_SCRIPT")"
done <<LIST
sh in the working directory is found first|$SKILL_HOME/work/bin:$PATH|deny
working directory before the found place (sh can be put there later)|$SKILL_HOME/work/empty-bin:$PATH|deny
real path of sh in a place that cannot be edited is in the working directory|$SKILL_HOME/link-bin:$PATH|deny
relative part comes first|bin:$PATH|deny
empty part|:$PATH|deny
sh not found|$SKILL_HOME/no-sh:$SKILL_HOME/tools|deny
sh in a place that cannot be edited is found first|$SKILL_HOME/safe-bin:$PATH|allow
working directory after the place where sh is found|${SYSTEM_SH%/*}:$SKILL_HOME/work/bin:$PATH|allow
relative part after the found place is not checked|${SYSTEM_SH%/*}:bin:$PATH|allow
sh that cannot be run is skipped|$SKILL_HOME/noexec-bin:$PATH|allow
directory that is a symlink to the working directory comes first|$SKILL_HOME/dir-link:$PATH|deny
trailing empty part|$PATH:|deny
empty part in the middle|${SYSTEM_SH%/*}::$PATH|deny
directory under /System/Volumes/Data comes first|/System/Volumes/Data${SYSTEM_SH%/*}:$PATH|deny
LIST
assert_eq "prompt hook: location of the interpreter [contains a control character]" deny \
    "$(skill_path_behavior "$(printf '%s\001:%s' "$SKILL_HOME/safe-bin" "$PATH")" "sh $SKILL_SCRIPT")"
# Directories of PATH are also compared with the places other than the working directory that can be edited.
mkdir -p "$SKILL_HOME/wbin"
while IFS='|' read -r label settings; do
    [ -n "$label" ] || continue
    skill_settings "$settings"
    assert_eq "prompt hook: location of the interpreter [$label]" deny "$(skill_path_behavior "$SKILL_HOME/wbin:$PATH" "sh $SKILL_SCRIPT")"
done <<'LIST'
directory inside allowWrite comes first|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false,"filesystem":{"allowWrite":["~/wbin"]}}}
directory inside additionalDirectories comes first|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false},"permissions":{"additionalDirectories":["~/wbin"]}}
directory inside an Edit rule comes first|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false},"permissions":{"allow":["Edit(~/wbin/**)"]}}
LIST
skill_settings "$SKILL_OK"
assert_eq "prompt hook: location of the interpreter [allows the same directory when it is not a place that can be edited]" allow \
    "$(skill_path_behavior "$SKILL_HOME/wbin:$PATH" "sh $SKILL_SCRIPT")"
rmdir "$SKILL_HOME/wbin"
if [ "$(id -u)" != 0 ]; then
    chmod 000 "$SKILL_HOME/no-sh"
    assert_eq "prompt hook: location of the interpreter [a directory that cannot be searched comes first]" deny \
        "$(skill_path_behavior "$SKILL_HOME/no-sh:$PATH" "sh $SKILL_SCRIPT")"
    assert_eq "prompt hook: location of the interpreter [a directory that cannot be searched comes after the place where sh is found]" allow \
        "$(skill_path_behavior "${SYSTEM_SH%/*}:$SKILL_HOME/no-sh:$PATH" "sh $SKILL_SCRIPT")"
    chmod 755 "$SKILL_HOME/no-sh"
fi
# python3 and bash are found in the same way.
mkdir -p "$SKILL_HOME/work/py-bin"
printf '#!/bin/sh\nexit 0\n' > "$SKILL_HOME/work/py-bin/python3"
cp "$SKILL_HOME/work/py-bin/python3" "$SKILL_HOME/work/py-bin/bash"
chmod +x "$SKILL_HOME/work/py-bin/python3" "$SKILL_HOME/work/py-bin/bash"
assert_eq "prompt hook: location of the interpreter [python3 in the working directory]" deny \
    "$(skill_path_behavior "$SKILL_HOME/work/py-bin:$PATH" "python3 ~/.claude/skills/demo/scripts/sub/tool.py")"
assert_eq "prompt hook: location of the interpreter [bash in the working directory]" deny \
    "$(skill_path_behavior "$SKILL_HOME/work/py-bin:$PATH" "bash $SKILL_SCRIPT")"
rm -rf "$SKILL_HOME/work/bin" "$SKILL_HOME/work/empty-bin" "$SKILL_HOME/work/py-bin" "$SKILL_HOME/safe-bin" \
    "$SKILL_HOME/link-bin" "$SKILL_HOME/no-sh" "$SKILL_HOME/tools" "$SKILL_HOME/noexec-bin" "$SKILL_HOME/dir-link"

# Deny unless the user settings or the managed settings have both a sandbox write deny (denyWrite) for
# ~/.claude/skills and an Edit permission deny. Deny rules take precedence over allowances that routes the hook
# cannot see (such as --add-dir and --settings) add. Only values in the ~ form, written in the fixed way, are
# counted.
printf '%s\n' "$SKILL_OK" > "$SKILL_HOME/.claude/settings.json"
assert_eq "prompt hook: denies without the deny rules" deny "$(skill_behavior "sh $SKILL_SCRIPT")"
# Argument 1 is the denyWrite array, and argument 2 is the permissions.deny array. Write them to the user settings.
skill_deny_settings() {
    jq -cn --argjson write "$1" --argjson deny "$2" \
        '{sandbox: {enabled: true, failIfUnavailable: true, allowUnsandboxedCommands: false, filesystem: {denyWrite: $write}},
          permissions: {deny: $deny}}' > "$SKILL_HOME/.claude/settings.json"
}
while IFS='|' read -r label write deny expected; do
    [ -n "$label" ] || continue
    skill_deny_settings "$write" "$deny"
    assert_eq "prompt hook: deny rules of the user settings [$label]" "$expected" "$(skill_behavior "sh $SKILL_SCRIPT")"
done <<LIST
both present|["~/.claude/skills"]|["Edit(~/.claude/skills/**)"]|allow
parent ~/.claude|["~/.claude"]|["Edit(~/.claude/**)"]|allow
home|["~"]|["Edit(~/**)"]|allow
with a trailing /|["~/.claude/skills/"]|["Bash(git push *)", "Edit(~/.claude/skills/**)"]|allow
only denyWrite|["~/.claude/skills"]|[]|deny
only the Edit deny|[]|["Edit(~/.claude/skills/**)"]|deny
denyWrite is another skill|["~/.claude/skills/other"]|["Edit(~/.claude/skills/**)"]|deny
Edit deny is another skill|["~/.claude/skills"]|["Edit(~/.claude/skills/other/**)"]|deny
denyWrite is an absolute path (not counted)|["$SKILL_HOME/.claude/skills"]|["Edit(~/.claude/skills/**)"]|deny
wildcard in denyWrite (not counted)|["~/.claude/skills/**"]|["Edit(~/.claude/skills/**)"]|deny
Edit deny without /** (not counted)|["~/.claude/skills"]|["Edit(~/.claude/skills)"]|deny
lowercase tool name in the Edit deny (not counted)|["~/.claude/skills"]|["edit(~/.claude/skills/**)"]|deny
Write deny (not counted)|["~/.claude/skills"]|["Write(~/.claude/skills/**)"]|deny
LIST
printf '%s\n' "$SKILL_OK" > "$SKILL_HOME/.claude/settings.json"
mkdir -p "$SKILL_HOME/work/.claude"
printf '%s\n' "$SKILL_DENY" > "$SKILL_HOME/work/.claude/settings.json"
assert_eq "prompt hook: does not count deny rules only in the project settings" deny "$(skill_behavior "sh $SKILL_SCRIPT")"
rm -f "$SKILL_HOME/work/.claude/settings.json"
# Rules in the managed settings for tests (the place an environment variable points to) are not counted either.
# This is so that rules in a place an environment variable can point to cannot meet the condition. Counting the
# managed settings in the fixed place is not checked, because tests cannot write there.
printf '%s\n' "$SKILL_DENY" > "$SKILL_HOME/managed/managed-settings.d/50-deny.json"
assert_eq "prompt hook: does not count deny rules in the managed settings for tests" deny "$(skill_behavior "sh $SKILL_SCRIPT")"
printf '%s\n' "$SKILL_DENY" > "$SKILL_HOME/managed/managed-settings.json"
assert_eq "prompt hook: does not count deny rules in managed-settings.json of the managed settings for tests either" deny "$(skill_behavior "sh $SKILL_SCRIPT")"
rm -f "$SKILL_HOME/managed/managed-settings.d/50-deny.json" "$SKILL_HOME/managed/managed-settings.json"
skill_settings "$SKILL_OK"
while IFS='|' read -r label settings; do
    [ -n "$label" ] || continue
    mkdir -p "$SKILL_HOME/work/.claude"
    printf '%s\n' "$settings" > "$SKILL_HOME/work/.claude/settings.json"
    assert_eq "prompt hook: denies when a value of the deny rules is malformed [$label]" deny "$(skill_behavior "sh $SKILL_SCRIPT")"
    rm -f "$SKILL_HOME/work/.claude/settings.json"
done <<'LIST'
denyWrite is a string|{"sandbox":{"filesystem":{"denyWrite":"~/.claude/skills"}}}
element that is not a string in permissions.deny|{"permissions":{"deny":[1]}}
LIST
assert_eq "prompt hook: allows after the deny rules are restored" allow "$(skill_behavior "sh $SKILL_SCRIPT")"

# The base settings (config/base.json) alone meet the conditions to allow.
skill_settings "$(cat config/base.json)"
assert_eq "prompt hook: allows a skill script with the base settings alone" allow "$(skill_behavior "sh $SKILL_SCRIPT")"
printf '%s\n' "$(cat config/base.json)" > "$SKILL_HOME/.claude/settings.json"
assert_eq "prompt hook: the base settings contain the deny rules (allows without adding them)" allow "$(skill_behavior "sh $SKILL_SCRIPT")"
skill_settings "$SKILL_OK"

# Deny if an environment variable that changes the files the interpreter loads or the places it searches is in the
# environment of the hook or in the env of the settings. DYLD_* is not checked. macOS SIP removes DYLD_* from the
# environment when it starts the protected /bin/sh or /bin/zsh, so it reaches neither the hook nor the children
# of the shell of the Bash tool.
for name in BASH_ENV ENV PYTHONPATH PYTHONSTARTUP LD_PRELOAD SHELLOPTS; do
    assert_eq "prompt hook: denies when $name is in the environment of the hook" deny \
        "$(skill_request "sh $SKILL_SCRIPT" | env "$name=/x" HOME=$SKILL_HOME CLAUDE_PROJECT_DIR=$SKILL_HOME/work \
            SANDBOX_ALLOW_EXTRA_MANAGED_DIR=$SKILL_HOME/managed "$TEST_SHELL" "$PROMPT_HOOK" | jq -r .hookSpecificOutput.decision.behavior)"
done
while IFS='|' read -r label env expected; do
    [ -n "$label" ] || continue
    skill_settings "{\"sandbox\":{\"enabled\":true,\"failIfUnavailable\":true,\"allowUnsandboxedCommands\":false},\"env\":$env}"
    assert_eq "prompt hook: env of the settings [$label]" "$expected" "$(skill_behavior "sh $SKILL_SCRIPT")"
done <<'LIST'
BASH_ENV|{"BASH_ENV":"/tmp/x"}|deny
PYTHONPATH|{"PYTHONPATH":""}|deny
PATH|{"PATH":"/usr/bin:/bin"}|deny
another variable|{"FOO":"1"}|allow
not an object|["BASH_ENV"]|deny
LIST
skill_settings "$SKILL_OK"

# A simple call of run-approved.sh by its path gets no answer, so Claude Code shows the approval prompt to the user.
# Every other form is denied, and no form is allowed.
APPROVED_PATH='~/.claude/skills/sandbox-allow/scripts/run-approved.sh'
assert_eq "prompt hook: the path of run-approved.sh is the one in the base settings" "$APPROVED_PATH *|Bash($APPROVED_PATH *)" \
    "$(jq -r '[(.sandbox.excludedCommands[] | select(contains("run-approved"))), .permissions.ask[]] | join("|")' config/base.json)"
APPROVED_CALL="$APPROVED_PATH --what 'Rebase the branch' --impact 'Local commits'"
mkdir -p "$SKILL_HOME/.claude/skills/sandbox-allow/scripts" "$SKILL_HOME/.claude/skills/other/scripts"
cp skills/sandbox-allow/scripts/run-approved.sh "$SKILL_HOME/.claude/skills/sandbox-allow/scripts/"
cp skills/sandbox-allow/scripts/run-approved.sh "$SKILL_HOME/.claude/skills/sandbox-allow/scripts/publish.sh"
cp skills/sandbox-allow/scripts/run-approved.sh "$SKILL_HOME/.claude/skills/other/scripts/"
# With the settings that meet the conditions to allow, so that a denial comes from the form of the command.
skill_settings "$(cat config/base.json)"
while IFS='|' read -r label command; do
    [ -n "$label" ] || continue
    assert_empty "prompt hook: leaves the prompt of run-approved.sh to the user [$label]" "$(skill_request "$command" \
        | HOME=$SKILL_HOME CLAUDE_PROJECT_DIR=$SKILL_HOME/work "$TEST_SHELL" "$PROMPT_HOOK")"
done <<LIST
command in permissions.deny|$APPROVED_CALL -- git rebase origin/main
file with --sha256|$APPROVED_CALL --sha256 0123 -- sh /tmp/x.sh
double quotes|$APPROVED_PATH --what "a b" --impact "c" -- git status
characters outside ASCII|$APPROVED_PATH --what 'é' --impact 'ü' -- git status
no arguments|$APPROVED_PATH
LIST
SKILL_EXTRA='{"dangerouslyDisableSandbox":false,"description":"x"}'
assert_empty "prompt hook: leaves the prompt of run-approved.sh to the user [dangerouslyDisableSandbox is false]" \
    "$(skill_behavior "$APPROVED_CALL -- git status")"
for value in true null '"false"' 0; do
    SKILL_EXTRA="{\"dangerouslyDisableSandbox\":$value}"
    assert_eq "prompt hook: denies run-approved.sh [dangerouslyDisableSandbox is $value]" deny \
        "$(skill_behavior "$APPROVED_CALL -- git status")"
done
SKILL_EXTRA='{}'
while IFS='|' read -r label command; do
    [ -n "$label" ] || continue
    assert_eq "prompt hook: denies run-approved.sh [$label]" deny "$(skill_behavior "$command")"
done <<LIST
;|$APPROVED_CALL -- git status; rm x
; in quotes|$APPROVED_PATH --what 'a; b' --impact c -- git status
&&|$APPROVED_CALL -- git status && rm x
background|$APPROVED_CALL -- git status &
redirect|$APPROVED_CALL -- git status > x
redirect of the input|$APPROVED_CALL -- cat < x
command substitution|$APPROVED_CALL -- echo \$(id)
backticks|$APPROVED_CALL -- echo \`id\`
variable|$APPROVED_CALL -- echo \$HOME
variable in quotes|$APPROVED_CALL -- echo '\$HOME'
*|$APPROVED_CALL -- ls *
* in quotes|$APPROVED_CALL -- echo '*.example.com'
?|$APPROVED_CALL -- ls a?
[|$APPROVED_CALL -- ls [a]
{|$APPROVED_CALL -- echo {a,b}
backslash|$APPROVED_CALL -- echo a\\b
sh in front|sh $APPROVED_CALL -- git rebase x
bash in front|bash $APPROVED_CALL -- git rebase x
python3 in front|python3 $APPROVED_CALL -- git rebase x
sh and the absolute path|sh $SKILL_HOME/.claude/skills/sandbox-allow/scripts/run-approved.sh --what a --impact b -- git rebase x
sh and a path that differs only in case|sh ~/.claude/skills/sandbox-allow/scripts/RUN-approved.sh --what a --impact b -- git rebase x
absolute path|$SKILL_HOME/.claude/skills/sandbox-allow/scripts/run-approved.sh --what a --impact b -- git status
quoted path|'$APPROVED_PATH' --what a --impact b -- git status
path with ..|~/.claude/skills/sandbox-allow/scripts/../scripts/run-approved.sh --what a --impact b -- git status
path with //|~/.claude/skills/sandbox-allow/scripts//run-approved.sh --what a --impact b -- git status
another skill|~/.claude/skills/other/scripts/run-approved.sh --what a --impact b -- git status
another script|~/.claude/skills/sandbox-allow/scripts/publish.sh --what a --impact b -- git status
longer name|${APPROVED_PATH}x --what a --impact b -- git status
upper case|~/.claude/skills/sandbox-allow/scripts/Run-Approved.sh --what a --impact b -- git status
relative path|./run-approved.sh --what a --impact b -- git status
name only|run-approved.sh --what a --impact b -- git status
variable assignment in front|X=1 $APPROVED_CALL -- git status
env in front|env $APPROVED_CALL -- git status
path as an argument|echo $APPROVED_PATH
LIST
# A | cannot be in the table above.
assert_eq "prompt hook: denies run-approved.sh [pipe]" deny "$(skill_behavior "$APPROVED_CALL -- git status | sh")"
assert_eq "prompt hook: denies run-approved.sh [leading space]" deny "$(skill_behavior " $APPROVED_CALL -- git status")"
for code in 012 015 011 001 033 177; do
    # The x keeps a trailing newline from being dropped by command substitution.
    character=$(printf "\\${code}x")
    assert_eq "prompt hook: denies run-approved.sh [control character $code]" deny \
        "$(skill_behavior "$APPROVED_CALL -- echo a${character%x}b")"
done
# Characters that make the command look different in the prompt: right-to-left override, zero width space, zero width
# no-break space, line separator, and paragraph separator.
for code in 202e 200b feff 2028 2029; do
    character=$(printf '"\\u%s"' "$code" | jq -r .)
    assert_eq "prompt hook: denies run-approved.sh [U+$code]" deny "$(skill_behavior "$APPROVED_CALL -- echo a${character}b")"
done
assert_eq "prompt hook: denies run-approved.sh [tab after the path]" deny \
    "$(skill_behavior "$APPROVED_PATH$(printf '\t')--what a --impact b -- git status")"
assert_eq "prompt hook: denies run-approved.sh [NUL]" deny \
    "$(jq -cn --arg command "$APPROVED_CALL -- git status" '{tool_name: "Bash", permission_mode: "auto", tool_input: {command: ($command + "\u0000")}}' \
        | HOME=$SKILL_HOME "$TEST_SHELL" "$PROMPT_HOOK" | jq -r .hookSpecificOutput.decision.behavior)"
assert_eq "prompt hook: denies run-approved.sh [the command is not a string]" deny \
    "$(jq -cn --arg command "$APPROVED_CALL" '{tool_name: "Bash", permission_mode: "auto", tool_input: {command: [$command]}}' \
        | HOME=$SKILL_HOME "$TEST_SHELL" "$PROMPT_HOOK" | jq -r .hookSpecificOutput.decision.behavior)"
# Other scripts of the same skill are judged as before.
assert_eq "prompt hook: still allows another script of the same skill with sh in front" allow \
    "$(skill_behavior "sh ~/.claude/skills/sandbox-allow/scripts/publish.sh push")"
# When the check of the form fails (call 2 of jq), the hook denies. Call 1 finds out that it is a prompt to deny.
mkdir -p "$SKILL_HOME/fake-jq"
fault_tool "$SKILL_HOME/fake-jq" jq
approved_hook() {
    printf '%s' "$APPROVED_REQUEST" | HOME=$SKILL_HOME CLAUDE_PROJECT_DIR=$SKILL_HOME/work PATH="$SKILL_HOME/fake-jq:$PATH" \
        "$TEST_SHELL" "$PROMPT_HOOK"
}
APPROVED_REQUEST=$(skill_request "$APPROVED_CALL -- git status")
assert_empty "prompt hook: leaves the prompt of run-approved.sh to the user [jq that counts its calls]" "$(fault_none approved_hook)"
for to in 2 "$FAULT_NEVER"; do
    assert_eq "prompt hook: denies run-approved.sh when the check of the form fails [calls 2 to $to]" deny \
        "$(fault_once 2 "$to" approved_hook | jq -r .hookSpecificOutput.decision.behavior)"
done
skill_settings "$SKILL_OK"

output=$(jq -cn --arg command "sh $SKILL_SCRIPT" '{tool_name: "Bash", permission_mode: "default", cwd: "/w", tool_input: {command: $command}}' \
    | HOME=$SKILL_HOME CLAUDE_PROJECT_DIR=$SKILL_HOME/work "$TEST_SHELL" "$PROMPT_HOOK")
assert_empty "prompt hook: does nothing for a skill script either in modes other than auto mode" "$output"
rm -rf "$SKILL_HOME"
