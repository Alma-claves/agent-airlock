# Check the sample settings in config/. Loaded by tests/run.sh.

REQUIRED_PROFILES="node python go jvm docker macos local-server"

if [ -f config/base.json ]; then pass; else fail "config/base.json exists"; fi

for profile in $REQUIRED_PROFILES; do
    if [ -f "config/profiles/$profile.json" ]; then
        pass
    else
        fail "profile $profile exists"
    fi
done

# A deny for `git <operation>` needs the form `git * <operation>`, which blocks `git -C <path> <operation>`.
GIT_FORM_FILTER='
  (.permissions.deny // []) as $deny
  | $deny[]
  | select(test("^Bash\\(git (?!\\* )"))
  | . as $rule
  | ("Bash(git * " + ($rule | ltrimstr("Bash(git "))) as $wide
  | select(($deny | index($wide)) | not)
  | $rule'

# excludedCommands run outside the sandbox, so an allow, a deny, or an ask in the same file decides how they are
# handled. ASK_FILTER limits ask to one rule.
EXCLUDED_FILTER='
  ((.permissions.allow // []) + (.permissions.deny // []) + (.permissions.ask // [])) as $rules
  | (.sandbox.excludedCommands // [])[]
  | . as $pattern
  | ("Bash(" + ($pattern | sub(" \\*$"; ""))) as $prefix
  | select(any($rules[]; startswith($prefix)) | not)
  | $pattern'

# Do not put wildcards in the hosts.
DOMAIN_FILTER='(.sandbox.network.allowedDomains // [])[] | select(contains("*"))'

# The only setting that asks for approval is the one for run-approved.sh in the base settings.
APPROVED_PATTERN='~/.claude/skills/sandbox-allow/scripts/run-approved.sh *'
ASK_FILTER='(.permissions.ask // [])[] | select($file != "config/base.json" or . != "Bash(\($approved))")'
ask_leftover() {
    jq -r --arg file "$1" --arg approved "$APPROVED_PATTERN" "$ASK_FILTER"
}

for file in config/base.json config/profiles/*.json; do
    [ -f "$file" ] || continue
    if jq empty "$file" 2>/dev/null; then pass; else fail "$file is valid JSON"; continue; fi
    assert_empty "$file: deny has the git * form for every git rule" "$(jq -r "$GIT_FORM_FILTER" "$file")"
    assert_empty "$file: excludedCommands have an allow, deny, or ask" "$(jq -r "$EXCLUDED_FILTER" "$file")"
    assert_empty "$file: no wildcard in the hosts" "$(jq -r "$DOMAIN_FILTER" "$file")"
    assert_empty "$file: no permissions.ask other than the one for run-approved.sh" "$(ask_leftover "$file" < "$file")"
    assert_empty "$file: no absolute path to a personal home" "$(grep -nE '/Users/|/home/' "$file")"
done

if [ -f config/base.json ]; then
    # Block credentials both in the sandbox and in the file tools of Claude.
    CREDENTIAL_FILTER='
      (.permissions.deny // []) as $deny
      | .sandbox.credentials.files[]
      | . as $entry
      | select($entry.mode != "deny"
          or (($deny | index("Read(" + $entry.path + ")")) == null
              and ($deny | index("Read(" + $entry.path + "/**)")) == null))
      | $entry.path'
    assert_empty "base.json: credentials have mode deny and a Read deny" "$(jq -r "$CREDENTIAL_FILTER" config/base.json)"

    SAFETY_FILTER='
      select(.sandbox.enabled != true
          or .sandbox.failIfUnavailable != true
          or .sandbox.allowUnsandboxedCommands != false
          or .permissions.blockReadsOutsideWorkingDirectories != true
          or .permissions.blockWritesOutsideWorkingDirectories != true
          or .sandbox.network.strictAllowlist != true)
      | "the safety settings do not have the standard values"'
    assert_empty "base.json: the safety settings have the standard values" "$(jq -r "$SAFETY_FILTER" config/base.json)"

    # The user approves the servers in the .mcp.json of a project one by one, because a stdio server runs with the
    # rights of the user.
    assert_eq "base.json: does not approve all servers in the .mcp.json of a project at once" false \
        "$(jq -r '.enableAllProjectMcpServers' config/base.json)"
fi

# Do not put values of a single MCP server (host or tool names) in the base settings or in the profiles.
assert_empty "config/: no values specific to Redmine" "$(grep -ril redmine config)"

# The corepack folder can be read but not written. If it could be written, the package managers that the user runs in
# their own terminal could be replaced.
assert_eq "node: can read the corepack folder" true \
    "$(jq -r '.sandbox.filesystem.allowRead | index("~/.cache/node/corepack") != null' config/profiles/node.json)"
assert_eq "node: cannot write to the corepack folder" false \
    "$(jq -r '.sandbox.filesystem.allowWrite | index("~/.cache/node/corepack") != null' config/profiles/node.json)"

# A command that runs outside the sandbox must have a form whose arguments cannot change the host or the program it
# runs. With a URL or --upload-pack, git fetch can send data to any host and run any command outside the sandbox.
assert_empty "base.json: git fetch and git pull with arguments do not run outside the sandbox" \
    "$(jq -r '(.sandbox.excludedCommands + .permissions.allow)[] | select(test("^(Bash\\()?git (fetch|pull)( .*)?\\*"))' config/base.json)"
# gh auth status shows the token with --show-token.
assert_empty "base.json: gh auth does not run outside the sandbox and is not in allow" \
    "$(jq -r '(.sandbox.excludedCommands + .permissions.allow)[] | select(test("gh auth"))' config/base.json)"
# Rewriting history is left to the user. git reset --soft followed by git commit does the same as commit --amend.
assert_eq "base.json: both commit --amend and reset --soft are in deny" 4 \
    "$(jq '[.permissions.deny[] | select(. == "Bash(git commit --amend*)" or . == "Bash(git * commit --amend*)" or . == "Bash(git reset --soft*)" or . == "Bash(git * reset --soft*)")] | length' config/base.json)"
# When the MCP hook fails to start (for example, the script is missing), block the tool.
assert_eq "base.json: blocks when the mcp hook fails" true \
    "$(jq -r '[.hooks.PreToolUse[] | select(.matcher == "mcp__.*") | .hooks[0].command | endswith(" || exit 2")] | all' config/base.json)"

# The places where writing is allowed do not include places of programs that run outside the sandbox, or places in the
# PATH of the user. The ./gradlew of jvm runs outside the sandbox. If ~/.gradle and ~/.m2 could be written, the settings
# in them (init.d, gradle.properties, settings.xml) could run code outside the sandbox. The pnpm home (such as
# ~/Library/pnpm) is in the PATH.
WRITE_DENY_LIST='["~/.gradle", "~/.m2", "~/.npm", "~/Library/pnpm", "~/.local/share/pnpm", "~/.cache/node/corepack"]'
assert_empty "profiles: does not allow writing to places that can run outside the sandbox" \
    "$(jq -r --argjson bad "$WRITE_DENY_LIST" '(.sandbox.filesystem.allowWrite // [])[] | select(. as $v | $bad | index($v))' config/profiles/*.json)"

# Claude pushes and opens PRs only through publish.sh, which checks the repository first (section 10 of
# docs/architecture.md). Only its two forms run outside the sandbox and are allowed, and the direct forms stay denied.
assert_eq "base.json: excludedCommands has only the two forms of publish.sh" \
    '["~/.claude/skills/sandbox-allow/scripts/publish.sh push","~/.claude/skills/sandbox-allow/scripts/publish.sh pr *"]' \
    "$(jq -c '[.sandbox.excludedCommands[] | select(contains("publish.sh"))]' config/base.json)"
assert_eq "base.json: allow has only the two forms of publish.sh" \
    '["Bash(~/.claude/skills/sandbox-allow/scripts/publish.sh push)","Bash(~/.claude/skills/sandbox-allow/scripts/publish.sh pr *)"]' \
    "$(jq -c '[.permissions.allow[] | select(contains("publish.sh"))]' config/base.json)"
assert_eq "base.json: git push and gh pr create stay in deny" 3 \
    "$(jq '[.permissions.deny[] | select(. == "Bash(git push *)" or . == "Bash(git * push *)" or . == "Bash(gh pr create *)")] | length' config/base.json)"

# Claude runs a command with the approval of the user only through run-approved.sh (section 11 of
# docs/architecture.md). It must be in ask, so that the call shows the approval prompt, and must not be in allow.
assert_eq "base.json: excludedCommands has only one pattern of run-approved.sh" "[\"$APPROVED_PATTERN\"]" \
    "$(jq -c '[.sandbox.excludedCommands[] | select(contains("run-approved"))]' config/base.json)"
assert_eq "base.json: ask has only the rule for run-approved.sh" "[\"Bash($APPROVED_PATTERN)\"]" \
    "$(jq -c '.permissions.ask' config/base.json)"
assert_empty "base.json: run-approved.sh is not in allow or deny" \
    "$(jq -r '(.permissions.allow + .permissions.deny)[] | select(contains("run-approved"))' config/base.json)"
# The check of ask finds another rule in the base settings, and any rule in a profile.
assert_eq "config: finds another ask rule in the base settings" "Bash(rm *)" \
    "$(jq '.permissions.ask += ["Bash(rm *)"]' config/base.json | ask_leftover config/base.json)"
assert_eq "config: finds the rule for run-approved.sh in a profile" "Bash($APPROVED_PATTERN)" \
    "$(jq -n --arg rule "Bash($APPROVED_PATTERN)" '{permissions: {ask: [$rule]}}' | ask_leftover config/profiles/node.json)"
# The check compares the whole rule. A rule that differs only a little from the one for run-approved.sh is not accepted.
while IFS= read -r rule; do
    assert_eq "config: finds an ask rule close to the one for run-approved.sh [$rule]" "$rule" \
        "$(jq --arg rule "$rule" '.permissions.ask += [$rule]' config/base.json | ask_leftover config/base.json)"
done <<LIST
Bash(${APPROVED_PATTERN% \*})
Bash(sh $APPROVED_PATTERN)
LIST
