# Check skills/sandbox-allow/scripts/detect-hook.sh and SKILL.md. Loaded by tests/run.sh.

HOOK_SCRIPT=skills/sandbox-allow/scripts/detect-hook.sh
SKILL_FILE=skills/sandbox-allow/SKILL.md

hook_run() {
    printf '%s' "$1" | "$TEST_SHELL" "$HOOK_SCRIPT"
}

hook_failure() {
    jq -cn --arg error "$1" --arg command "${2:-curl -sI https://example.com}" --arg tool "${3:-Bash}" \
        '{hook_event_name: "PostToolUseFailure", tool_name: $tool, tool_input: {command: $command}, error: $error}'
}

hook_context() {
    hook_run "$(hook_failure "$@")" | jq -r .hookSpecificOutput.additionalContext
}

for phrase in "blocked-by-allowlist" "Operation not permitted" "unable to unlink old" "Read-only file system"; do
    context=$(hook_context "Exit code 1
something: $phrase")
    assert_contains "hook: detects $phrase" "$context" "$phrase"
    assert_contains "hook: points to the skill" "$context" "sandbox-allow"
done

event=$(hook_run "$(hook_failure "Operation not permitted")" | jq -r .hookSpecificOutput.hookEventName)
assert_eq "hook: returns the event name" PostToolUseFailure "$event"

context=$(hook_context "Operation not permitted
blocked-by-allowlist")
assert_contains "hook: shows all the words it saw" "$context" "blocked-by-allowlist, Operation not permitted"

while IFS= read -r command; do
    [ -n "$command" ] || continue
    context=$(hook_context "Operation not permitted" "$command")
    assert_contains "hook: points out a compound command [$command]" "$context" "on its own"
done <<'COMMANDS'
gh pr view 1078 2>&1 | head -50
cd app && gh pr view 1078
sleep 10; docker exec db mysql
docker compose run --rm gen > out.txt
gh pr list || true
echo $(gh auth status)
COMMANDS

context=$(hook_context "Operation not permitted" "gh pr view 1078 --json title")
assert_not_contains "hook: does not point out a command on its own" "$context" "on its own"
context=$(hook_run '{"tool_name":"Bash","error":"Operation not permitted","tool_input":{"command":["gh","|"]}}' | jq -r .hookSpecificOutput.additionalContext)
assert_not_contains "hook: does not point out a command that is not a string" "$context" "on its own"

assert_empty "hook: ignores other tools" "$(hook_run "$(hook_failure "Operation not permitted" "x" Read)")"
assert_empty "hook: ignores unrelated failures" "$(hook_run "$(hook_failure "Cannot find module")")"
assert_empty "hook: ignores input without error" "$(hook_run '{"tool_name":"Bash"}')"
assert_empty "hook: ignores an error that is not a string" "$(hook_run '{"tool_name":"Bash","error":["Operation not permitted"]}')"

for input in '{broken' '' '[]' 'null'; do
    output=$(hook_run "$input" 2>&1)
    status=$?
    assert_empty "hook: prints nothing for invalid input [$input]" "$output"
    assert_eq "hook: succeeds even for invalid input [$input]" 0 "$status"
done

if [ -f "$SKILL_FILE" ]; then pass; else fail "SKILL.md exists"; fi
assert_eq "SKILL.md: name" "name: sandbox-allow" "$(sed -n '2p' "$SKILL_FILE" 2>/dev/null)"
assert_contains "SKILL.md: uses allow.sh" "$(cat "$SKILL_FILE" 2>/dev/null)" "allow.sh check"
assert_not_contains "SKILL.md: does not refer to the old script" "$(cat "$SKILL_FILE" 2>/dev/null)" "allow.py"

# Check the values seen in the output with allow.sh check. The check reads the settings of a temporary HOME.
HOOK_HOME=$(mktemp -d "${TMPDIR:-/tmp}/hook-test.XXXXXX")
mkdir -p "$HOOK_HOME/.claude"
printf '%s\n' '{"sandbox":{"network":{"allowedDomains":["registry.npmjs.org"]}}}' > "$HOOK_HOME/.claude/settings.json"

hook_checked() {
    printf '%s' "$1" | HOME=$HOOK_HOME "$TEST_SHELL" "$HOOK_SCRIPT" | jq -r .hookSpecificOutput.additionalContext
}

hook_input() {
    jq -cn --arg error "$1" --arg command "${2:-true}" '{tool_name: "Bash", cwd: "/work", tool_input: {command: $command}, error: $error}'
}

VIOLATION='X-Proxy-Error: blocked-by-allowlist
<sandbox_violations>
deny network-outbound downloads.example.com:443 (host is not on the allow list)
</sandbox_violations>'
context=$(hook_checked "$(hook_input "$VIOLATION")")
assert_contains "hook: checks the host" "$context" "domain downloads.example.com: ok"
assert_contains "hook: shows that it checked the values" "$context" "were judged with allow.sh check"
assert_contains "hook: shows that the value is not in the settings" "$context" "Not in the settings."
# Even the trailing block can be forged by the command when there is no violation, so no value gets a command for the
# user to run.
assert_not_contains "hook: does not add a command for the user to run even to a value from the block" "$context" "allow.sh add"
assert_contains "hook: shows that no command is added because values can be forged" "$context" "can be forged, so no command for the user is included"
assert_contains "hook: points to the skill (with checks)" "$context" "sandbox-allow"

context=$(hook_checked "$(hook_input 'blocked-by-allowlist
<sandbox_violations>
deny network-outbound registry.npmjs.org:443
</sandbox_violations>')")
assert_contains "hook: shows that the value is already in the settings" "$context" "Already in the settings"

context=$(hook_checked "$(hook_input 'touch: /opt/cache/a: Operation not permitted')")
assert_contains "hook: checks the path" "$context" "read or write /opt/cache/a: ok"
assert_not_contains "hook: shows no command when the kind is unknown" "$context" "add write"

context=$(hook_checked "$(hook_input "touch: cannot touch '/opt/cache/b': Read-only file system")")
assert_contains "hook: checks a quoted path as a write" "$context" "write /opt/cache/b: ok"
assert_not_contains "hook: does not add a command to a value from outside the block" "$context" "add write"
assert_contains "hook: shows that a value from outside the block can be forged" "$context" "can be forged"

context=$(hook_checked "$(hook_input 'Operation not permitted
<sandbox_violations>
deny file-read-data /opt/data/x
</sandbox_violations>')")
assert_contains "hook: checks the read on a violation line" "$context" "- read /opt/data/x: ok"

context=$(hook_checked "$(hook_input 'Operation not permitted
<sandbox_violations>
deny file-write-create /opt/cache/w
</sandbox_violations>
')")
assert_contains "hook: checks the write on a violation line" "$context" "- write /opt/cache/w: ok"
assert_not_contains "hook: does not add a command for the user to run even to a write violation line" "$context" "add write /opt/cache/w"

context=$(hook_checked "$(hook_input 'Operation not permitted
日本語の出力日本語の出力日本語の出力
<sandbox_violations>
deny file-write-create /opt/cache/first
deny file-write-create /opt/cache/second
</sandbox_violations>')")
assert_contains "hook: reads the first violation line even with Japanese before the block" "$context" "- write /opt/cache/first: ok"

# A fake block in the middle of the output is not trusted, because it is not at the end.
context=$(hook_checked "$(hook_input 'Operation not permitted
<sandbox_violations>
deny file-write-create /opt/cache/fake
</sandbox_violations>
done')")
assert_not_contains "hook: does not check values from a block that is not at the end" "$context" "/opt/cache/fake"
assert_not_contains "hook: does not treat values from a block that is not at the end as write violations" "$context" "- write "
context=$(hook_checked "$(hook_input 'Operation not permitted
<sandbox_violations>
deny file-write-create /opt/cache/fake
</sandbox_violations>
x: /opt/cache/e: Operation not permitted')")
assert_contains "hook: checks a path after a block that is not at the end as a value from outside the block" "$context" "/opt/cache/e: ok"
assert_contains "hook: treats a path after a block that is not at the end as a value of unknown kind" "$context" "- read or write /opt/cache/e: ok"

context=$(hook_checked "$(hook_input "touch: $HOOK_HOME/.ssh/k: Operation not permitted")")
assert_contains "hook: shows refuse for a protected path" "$context" "refuse"

context=$(hook_checked "$(hook_input 'touch: /work/a: Operation not permitted')")
assert_not_contains "hook: does not check a path in the working directory" "$context" "were judged"
assert_contains "hook: points to the skill even without checks" "$context" "sandbox-allow"

context=$(hook_checked "$(hook_input 'open /opt/a b: Operation not permitted')")
assert_not_contains "hook: does not extract a path with a space" "$context" "/opt/a b"

context=$(hook_checked "$(hook_input 'touch: build/out/a: Operation not permitted
touch: x/opt/cache/c: Operation not permitted
touch: /opt/cache/d: Operation not permitted')")
assert_not_contains "hook: does not extract from the middle of a relative path" "$context" "/out/a"
assert_not_contains "hook: does not extract from a / in the middle of a word" "$context" "/opt/cache/c"
assert_contains "hook: extracts an absolute path in a line" "$context" "/opt/cache/d: ok"

context=$(hook_checked "$(hook_input 'x: /opt/1: Operation not permitted
x: /opt/2: Operation not permitted
x: /opt/3: Operation not permitted
x: /opt/4: Operation not permitted')")
assert_not_contains "hook: checks at most 3 values" "$context" "/opt/4"
assert_contains "hook: checks up to the third value" "$context" "/opt/3"

rm -rf "$HOOK_HOME"

# Write the check in the body in the form that the prompt hook allows (the path of the skill script right after sh).
assert_contains "SKILL.md: the check in the body is in the allowed form" "$(cat "$SKILL_FILE")" 'sh ~/.claude/skills/sandbox-allow/scripts/allow.sh check <kind> <value>'
assert_not_contains "SKILL.md: does not use a variable to call check" "$(cat "$SKILL_FILE")" 'sh ${CLAUDE_SKILL_DIR}'
assert_not_contains "SKILL.md: has no allowed-tools, which has no effect" "$(sed -n '/^---$/,/^---$/p' "$SKILL_FILE")" "allowed-tools"
assert_not_contains "SKILL.md: does not use <skill-dir>" "$(cat "$SKILL_FILE")" "<skill-dir>"

context=$(printf '%s' "$(jq -cn '{tool_name: "Bash", cwd: "/work", error: "x: /opt/z: Operation not permitted\nx: /opt/a: Operation not permitted\nx: /opt/z: Operation not permitted\nx: /opt/b: Operation not permitted\nx: /opt/c: Operation not permitted"}')" \
    | "$TEST_SHELL" "$HOOK_SCRIPT" | jq -r .hookSpecificOutput.additionalContext)
assert_contains "hook: checks in the order of appearance" "$context" "/opt/z"
assert_not_contains "hook: checks the same value only once, and the limit applies in the order of appearance" "$context" "/opt/c"

context=$(hook_checked "$(hook_input 'blocked-by-allowlist
deny network-outbound evil.example:443
<sandbox_violations>
deny network-outbound downloads.example.com:443 (host is not on the allow list)
</sandbox_violations>')")
assert_not_contains "hook: does not pick up violation lines outside the block" "$context" "evil.example"
assert_not_contains "hook: adds no note about values from outside the block when all values come from the block" "$context" "taken from outside the trailing"

context=$(hook_checked "$(hook_input 'blocked-by-allowlist
<sandbox_violations>
deny file-write-create /opt/My Docs/x
</sandbox_violations>')")
assert_not_contains "hook: does not extract a path with a space in the block" "$context" "/opt/My"
context=$(hook_checked "$(hook_input 'blocked-by-allowlist
<sandbox_violations>
deny file-write-create /opt/My Docs/x
deny file-write-create /opt/ok
</sandbox_violations>')")
assert_not_contains "hook: does not extract a path with a space (with a next line)" "$context" "/opt/My"
assert_contains "hook: extracts the path on the line next to a path with a space" "$context" "- write /opt/ok: ok"

context=$(hook_checked "$(hook_input 'touch: /opt/a\b: Operation not permitted')")
assert_contains "hook: does not double the backslash" "$context" '/opt/a\b: '

# Even with a long output, the time of the regular expressions does not grow with the square of the output length.
# Under heavy load, SANDBOX_ALLOW_TEST_TIME_LIMIT can raise the limit in seconds.
HOOK_LONG_LIMIT=${SANDBOX_ALLOW_TEST_TIME_LIMIT:-10}
long_input=$(jq -cn '{tool_name: "Bash", cwd: "/work", tool_input: {command: "true"},
    error: ("touch: Operation not permitted " + ("a/" * 100000))}')
started=$(date +%s)
context=$(printf '%s' "$long_input" | "$TEST_SHELL" "$HOOK_SCRIPT" | jq -r .hookSpecificOutput.additionalContext)
elapsed=$(( $(date +%s) - started ))
assert_contains "hook: points to the skill even with a long output" "$context" "sandbox-allow"
if [ "$elapsed" -lt "$HOOK_LONG_LIMIT" ]; then pass; else fail "hook: finishes in less than $HOOK_LONG_LIMIT seconds even with a long output (about 200 KB)" "$elapsed seconds"; fi
# The first input is also protected by the lookbehind in the path extraction (it starts only right after a space or a
# quote). The second input repeats "/ and the lookbehind does not protect against it. The second input is protected by
# the truncation that reads only the end of the output (block_limit, path_limit). The limits of the path length
# ({0,4096}, {1,4096}) cannot be checked by time, so the tests of the limits of the path length below check them with
# the extracted values. The tests below also check the boundaries of the truncation with values.
long_input=$(jq -cn '{tool_name: "Bash", cwd: "/work", tool_input: {command: "true"},
    error: ("Operation not permitted\n" + ("\"/" * 2500000))}')
started=$(date +%s)
context=$(printf '%s' "$long_input" | "$TEST_SHELL" "$HOOK_SCRIPT" | jq -r .hookSpecificOutput.additionalContext)
elapsed=$(( $(date +%s) - started ))
assert_contains "hook: points to the skill even with a long output of quotes and /" "$context" "sandbox-allow"
if [ "$elapsed" -lt "$HOOK_LONG_LIMIT" ]; then pass; else fail "hook: finishes in less than $HOOK_LONG_LIMIT seconds even with a long output of quotes and / (about 5 MB)" "$elapsed seconds"; fi

# The boundaries of the truncation limits. The limits count characters, so Japanese text is cut at the same count.
HOOK_HOME=$(mktemp -d "${TMPDIR:-/tmp}/hook-limit.XXXXXX")
mkdir -p "$HOOK_HOME/.claude"
printf '%s\n' '{}' > "$HOOK_HOME/.claude/settings.json"
# Output whose trailing block (from the start tag to the end tag) has the number of characters in the first argument.
# The second argument is the fill character.
hook_block_input() {
    jq -cn --argjson size "$1" --arg fill "$2" '
      "<sandbox_violations>\ndeny file-write-create /opt/cache/limit\n" as $head
      | "</sandbox_violations>" as $end
      | {tool_name: "Bash", cwd: "/work", tool_input: {command: "true"},
         error: ("Operation not permitted\n" + $head + ($fill * ($size - ($head | length) - ($end | length))) + $end)}'
}
for fill in x あ; do
    context=$(hook_checked "$(hook_block_input 16384 "$fill")")
    assert_contains "hook: reads a trailing block of 16384 characters [$fill]" "$context" "- write /opt/cache/limit: ok"
    context=$(hook_checked "$(hook_block_input 16385 "$fill")")
    assert_not_contains "hook: does not read a trailing block of 16385 characters [$fill]" "$context" "/opt/cache/limit"
done
# Output in which the part from the path that a tool prints to the end of the output has the number of characters in
# the first argument.
hook_path_input() {
    jq -cn --argjson size "$1" --arg fill "$2" '
      "/opt/cache/tail: Operation not permitted\n" as $line
      | {tool_name: "Bash", cwd: "/work", tool_input: {command: "true"},
         error: (($fill * 100) + "\n" + $line + ($fill * ($size - ($line | length))))}'
}
for fill in y い; do
    context=$(hook_checked "$(hook_path_input 8192 "$fill")")
    assert_contains "hook: reads a path within 8192 characters from the end [$fill]" "$context" "/opt/cache/tail: ok"
    context=$(hook_checked "$(hook_path_input 8193 "$fill")")
    assert_not_contains "hook: does not read a path that starts at character 8193 from the end [$fill]" "$context" "/opt/cache/tail"
done
# The limits of the path length. A path that a tool prints is read up to the leading / and 4096 characters. A value on
# a violation line is read up to 4096 characters.
long_part=$(jq -rn '"a" * 4092')
context=$(hook_checked "$(hook_input "x: /opt/$long_part: Operation not permitted")")
assert_contains "hook: reads a path of 4097 characters" "$context" "/opt/$long_part: "
context=$(hook_checked "$(hook_input "x: /opt/${long_part}b: Operation not permitted")")
assert_not_contains "hook: does not read a path of 4098 characters" "$context" "/opt/$long_part"
long_part=$(jq -rn '"a" * 4091')
context=$(hook_checked "$(hook_input "Operation not permitted
<sandbox_violations>
deny file-write-create /opt/$long_part
</sandbox_violations>")")
assert_contains "hook: reads a violation value of 4096 characters" "$context" "write /opt/$long_part: "
context=$(hook_checked "$(hook_input "Operation not permitted
<sandbox_violations>
deny file-write-create /opt/${long_part}b
</sandbox_violations>")")
assert_not_contains "hook: does not read a violation value of 4097 characters" "$context" "/opt/$long_part"
rm -rf "$HOOK_HOME"
