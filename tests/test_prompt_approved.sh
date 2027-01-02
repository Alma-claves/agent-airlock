# Check how skills/sandbox-allow/scripts/deny-prompt-hook.sh handles calls of run-approved.sh. Loaded by tests/run.sh.

. ./tests/prompt_lib.sh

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
# Where the file system tells upper case from lower case, put a file with the other spelling, so that the comparison
# denies it and not the missing file.
APPROVED_OTHER_CASE="$SKILL_HOME/.claude/skills/sandbox-allow/scripts/RUN-approved.sh"
[ -e "$APPROVED_OTHER_CASE" ] || cp skills/sandbox-allow/scripts/run-approved.sh "$APPROVED_OTHER_CASE"
# With the settings that meet the conditions to allow, so that a denial comes from the form of the command.
skill_settings "$(cat config/base.json)"
# Pass the call in argument 2 also to run-approved.sh, with a harmless command after --, and check that it runs that
# command. When the first word of the command has a / or is the name of an interpreter, or is the x that stands for any
# command with --sha256 in the skill, the harmless command also runs a file, and the value of --sha256 is replaced with
# the one of that file. A call that lacks --sha256 there, or has it without a file, is refused, so the test fails. Add
# other words that run no file to the branch of git. A word that no branch names fails, so that no call is missed.
APPROVED_RAN="$SKILL_HOME/work/ran"
printf ': > "$1"\n' > "$SKILL_HOME/work/harmless.sh"
APPROVED_HARMLESS_SHA=$({ shasum -a 256 < "$SKILL_HOME/work/harmless.sh" 2>/dev/null || sha256sum < "$SKILL_HOME/work/harmless.sh"; } | cut -d ' ' -f 1)
approved_accepts() {
    rm -f "$APPROVED_RAN"
    first_word=${2#* -- }
    first_word=${first_word%% *}
    # python3.12-config and the like are not interpreters, as in is_interpreter of run-approved.sh.
    case $first_word in
        python3.*[!0-9.]*) harmless= ;;
        */* | x | sh | bash | zsh | dash | ksh | fish | python | python3 | python3.[0-9]* | node | bun | deno | ruby | perl | osascript)
            harmless="sh harmless.sh ran"
            ;;
        git) harmless="touch ran" ;;
        *) harmless= ;;
    esac
    if [ -z "$harmless" ]; then
        fail "$1: the test knows whether the first word runs a file [$first_word]"
        return
    fi
    options=$(printf '%s\n' "${2%% -- *}" | sed "s/ --sha256 [^ ]*/ --sha256 $APPROVED_HARMLESS_SHA/")
    approved_output=$(cd "$SKILL_HOME/work" && HOME=$SKILL_HOME "$TEST_SHELL" -c "$TEST_SHELL $options -- $harmless" 2>&1)
    assert_eq "$1: run-approved.sh accepts the call" "0 " "$? $approved_output"
    if [ -e "$APPROVED_RAN" ]; then pass; else fail "$1: run-approved.sh runs the command" "$2"; fi
}
while IFS='|' read -r label command; do
    [ -n "$label" ] || continue
    assert_empty "prompt hook: leaves the prompt of run-approved.sh to the user [$label]" "$(skill_request "$command" \
        | HOME=$SKILL_HOME CLAUDE_PROJECT_DIR=$SKILL_HOME/work "$TEST_SHELL" "$PROMPT_HOOK")"
    # Without arguments the hook has nothing to deny, but the script needs them.
    [ "$label" = "no arguments" ] || approved_accepts "call [$label]" "$command"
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
# Each character alone, in the command and in the summary.
while IFS= read -r character; do
    assert_eq "prompt hook: denies run-approved.sh [only $character in the command]" deny \
        "$(skill_behavior "$APPROVED_CALL -- echo a${character}b")"
    assert_eq "prompt hook: denies run-approved.sh [only $character in --impact]" deny \
        "$(skill_behavior "$APPROVED_PATH --what a --impact 'b ${character}c' -- git status")"
done <<LIST
$PROMPT_DENIED_CHARACTERS
LIST
# The rules list the same characters (a backquote is written in words).
for rule in rules/sandbox.md docs/ja/rules/sandbox.md; do
    listed=$(grep -F '`]`' "$rule" | grep -F '`{`')
    listed=$(printf '%s\n' "$listed" | grep -oE '`(\\\||[^`A-Za-z0-9])`' | sed -e 's/^`//' -e 's/`$//' -e 's/^\\|$/|/' | LC_ALL=C sort)
    assert_eq "$rule: lists the characters that the hook denies" \
        "$(printf '%s\n' "$PROMPT_DENIED_CHARACTERS" | grep -vF '`' | LC_ALL=C sort)" "$listed"
done
# The calls in the documents are in the form that the hook leaves to the user. Fill in the parts in <> and [].
for document in rules/sandbox.md skills/sandbox-allow/SKILL.md skills/airlock-profile/SKILL.md \
    docs/ja/rules/sandbox.md docs/ja/skills/sandbox-allow.md docs/ja/skills/airlock-profile.md; do
    calls=$(grep -F "$APPROVED_PATH --" "$document" | grep '^~' | sed -e 's/<[^>]*>/x/g' -e 's/[][]//g')
    if [ -n "$calls" ]; then pass; else fail "$document: has a call of run-approved.sh"; fi
    while IFS= read -r command; do
        assert_empty "$document: the hook leaves the call to the user [$command]" "$(skill_behavior "$command")"
        approved_accepts "$document [$command]" "$command"
    done <<LIST
$calls
LIST
done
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

rm -rf "$SKILL_HOME"
