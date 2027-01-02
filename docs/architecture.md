# Architecture

- Created: 2026-11-23
- For: users who install, maintain, or modify this tool
- Covers: the components and where they are placed, the layers of restriction and the role of each, the flow of installation and of adding an allowance, the limitations
- Related: [Sandbox rules](sandbox-rules.md) defines the setting values and the reasons, [Allowance flow](allowance-flow.md) defines the steps and criteria for allowances, and [Rules for Claude](../rules/sandbox.md) defines how Claude writes commands

## 1. Scope

### 1.1 What this document covers

| # | Subject | What is covered |
|---|---|---|
| 1 | Components of the repository | The role of each file, and where it goes when installed |
| 2 | Layers of restriction | How the roles are divided among the OS sandbox, the permission rules, and the hooks and skills |
| 3 | Installation | The flow in which `install.sh` assembles the settings and writes them |
| 4 | Allowances | The flow from a command being denied to the user adding an allowance |
| 5 | Limitations | What this tool cannot prevent, and what does not work |

### 1.2 What this document does not cover

| Subject | Where it is written | Reason |
|---|---|---|
| The value of each setting, and the reason for choosing it | [Sandbox rules](sandbox-rules.md) | Values can change. This document defines only the structure that holds even when the values change |
| The criteria for whether an allowance may be added | [Allowance flow](allowance-flow.md) | The criteria are needed only when adding an allowance |
| The settings of each machine where the tool is installed (added directories, individually allowed hosts, and so on) | `~/.claude/settings.json` on each machine | They differ for each user and are not part of this tool |
| Native Windows | None | The sandbox is not available there, so it is outside the scope of this tool |

## 2. Design principles

Keep these principles when changing this tool.

| Principle | Content | Reason |
|---|---|---|
| 1 | Enforce the boundary with the OS sandbox. Permission rules and hooks cover what the OS sandbox does not see | The limits of the OS hold regardless of the decision of the model or how the command is written. Permission rules, which decide by text, stop matching when the command is written differently |
| 2 | Only the user changes the settings, in their own terminal. Claude goes only as far as checking and suggesting | If a session could widen its own boundary, the boundary would have no meaning |
| 3 | Make each operation either "can run without approval" or "cannot run" | The OS sandbox limits what operations inside it can reach, so they need no confirmation. For an operation that cannot be limited, the user checks the content and decides on each one. The only exception to the two kinds is `run-approved.sh`, which asks the user for that decision in the approval prompt (section 11). In auto mode, the classifier of Claude Code judges the remaining Bash commands, which the rules and the hooks do not decide (section 4.6) |
| 4 | When the same target is denied in more than one layer, keep the settings of the layers aligned | Each layer covers different targets, and one layer alone leaves a way around. Credentials are denied in both the sandbox and the permission rules |
| 5 | Limit the base settings to what can be used with the same value for every language and project. Put the rest in profiles, or let the user add them one by one | This keeps the base settings small and leaves no unused allowances |
| 6 | Writing to the settings file does not break existing values. On a conflict, stop without writing. Updates and uninstallation remove only the values recorded in the manifest as added by this tool, and do not touch the values the user added or changed | Installing, updating, uninstalling, and adding allowances do not lose the settings the user added |

## 3. Components

### 3.1 List

The components for creating and editing profiles are listed in section 8.

| # | Category | Component | Installed to | Role |
|---|---|---|---|---|
| 1 | Settings | `config/base.json` | Merged into `~/.claude/settings.json` | The base settings. Includes `sandbox`, `permissions`, `hooks`, and `enableAllProjectMcpServers` |
| 2 | Settings | `config/profiles/<name>.json` | Merged into `~/.claude/settings.json` | Additions for each language or tool. Hosts, cache locations, commands that run outside the sandbox, and which of their operations are allowed and denied |
| 3 | Skill | `skills/sandbox-allow/SKILL.md` | `~/.claude/skills/sandbox-allow/` | The steps in which Claude finds the cause, runs the check, and suggests the scope when a command is denied |
| 4 | Skill | `skills/sandbox-allow/scripts/allow.sh` | Same as 3 | Checks a value to allow (`check`) and adds it to the settings file (`add`). Besides the sandbox values, it handles allowing and denying MCP tools (`mcpallow`, `mcpdeny`) and the remote MCP servers that may be connected to (`mcpserver`) |
| 5 | Skill | `skills/sandbox-allow/scripts/lib.sh` | Same as 3 | Code shared by 4, 6, 7, 8, and `install.sh`. Normalizing paths (in two versions: the shell, and the jq used by the approval prompt hook), resolving symlinks, converting ASCII letters to lower case, iterating over delimited lists, backups, replacement through a temporary file, and reading the results of `check` |
| 6 | Hook | `skills/sandbox-allow/scripts/detect-hook.sh` | Same as 3 | The `PostToolUseFailure` hook. From the output of a failure that looks like a denial by the sandbox, it takes the hosts and paths, checks them with the `check` of 4, and shows the results and that the skill can be used in the conversation |
| 7 | Hook | `skills/sandbox-allow/scripts/deny-prompt-hook.sh` | Same as 3 | The `PermissionRequest` hook. In auto mode, it turns a Bash approval prompt into allow for a simple call to a script bundled with a skill, and into deny for everything else. It leaves only the prompt of `run-approved.sh` (108) to the user. It checks the directories Claude Code suggested adding with the `check` of 4 and adds the results to the denial message |
| 8 | Hook | `skills/sandbox-allow/scripts/mcp-allow-hook.sh` | Same as 3 | The `PreToolUse` hook (matcher `mcp__.*`). It blocks calls to MCP tools that are not listed in `permissions.allow` of the user settings or managed settings |
| 9 | Skill | `skills/mcp-onboard/SKILL.md` | `~/.claude/skills/mcp-onboard/` | The steps of a flow for adding an MCP server: Claude does the trust review, and after the server is added and authenticated, the user allows or denies only the tools that the hook of 45 blocks when they are used. Only when the user chooses to set them all at once does it also make the list of what to allow and deny and verify the settings. The user adds the server, authenticates, and writes what to allow and deny. The user decides whether to add the server and which tools to put in allow |
| 10 | Skill | `skills/mcp-onboard/scripts/apply-list.sh` | Same as 9 | Reads the list of what to allow and deny made in the steps of 9 (`mcpallow` or `mcpdeny` and a full name on each line), and writes it line by line with the `allow.sh add` of 4. The user runs it in their own terminal, and Claude does not run it. The name of the server is required with `--server`. By default, as with `--dry-run`, it only shows: after showing every line it would write, it prints the checksum of the list (SHA-256) at the end. It verifies that every line, including comment lines and blank lines, has only printable ASCII characters and tabs. `--apply` writes only when the checksum passed with `--expect` matches the list. If there is even one line in the wrong form, line for another server, or line with `mcpserver`, another kind, or `mcp__<server>__*`, it writes no line. It skips the lines for which 4 returned `refuse` and lists them at the end. The shell that runs 4 (`SA_SHELL`) is limited to `/bin/sh` and `/bin/dash`. It calls `../../sandbox-allow/scripts/allow.sh`, which sits next to it where it is installed |
| 11 | Rules | `rules/sandbox.md` | `~/.claude/rules/agent-airlock/` | How to write commands inside the sandbox, loaded into every session |
| 12 | Installation | `install.sh` | Not installed | Assembles 1 and 2 and merges them into the settings, and places 3, 9, and 11. An update removes values that are in the manifest and no longer needed, and uninstallation removes only the values in the manifest |
| 13 | Installation | `lib/ownership.jq` | Not installed | The calculations on the manifest used by 12. Listing the entries, removing values no longer needed, making the next manifest, and adopting |
| 14 | Installation | `config/legacy.json` | Not installed | Values that earlier versions added and that have since been removed. Used only when adopting (`--adopt`) |
| 15 | Documents | `README.md`, `CHANGELOG.md`, `docs/*.md`, and their Japanese versions (`README.ja.md`, `docs/ja/*.md`), and the Japanese versions of the skills and rules (`docs/ja/skills/*.md`, `docs/ja/rules/*.md`) | Not installed | The steps for installing, the setting values and reasons, the steps for allowances, and this document. The English versions are the source of truth |
| 16 | Tests | `tests/run.sh`, `tests/fault_lib.sh`, `tests/prompt_lib.sh`, `tests/test_*.sh` | Not installed | Test the settings, the checks, installation, uninstallation, the hooks, and the documents in a temporary directory. `run.sh` runs the test files at the same time in separate subshells, and counts a file that ended partway as a failure. `fault_lib.sh` makes fake tools that cause failures in the middle of a check, and copies that wrap functions of `lib.sh` |

### 3.2 Layout after installation

```
~/.claude/
├── settings.json                  ← 1 and 2 merged
├── settings.json.bak-YYYYMMDD     ← Copy from before writing (made only the first time each day)
├── agent-airlock.manifest.json    ← Manifest of the values this tool added to settings.json
├── sandbox-allow.log              ← Log of allow.sh add
├── agent-airlock/profiles/        ← 87 (user-made profiles. The user creates them, and they remain after uninstalling)
├── skills/sandbox-allow/          ← 3 to 8
│   └── .agent-airlock-managed     ← Marker showing that this tool placed it
├── skills/mcp-onboard/            ← 9, 10
│   └── .agent-airlock-managed
├── skills/airlock-profile/        ← 85, 86
│   └── .agent-airlock-managed
└── rules/agent-airlock/           ← 11
    └── .agent-airlock-managed
```

The hooks in the settings call the scripts under `~/.claude/skills/sandbox-allow/scripts/`. If only the settings are installed without the skills, the hooks do not work.

### 3.3 What the tests cover

| # | Test | What it checks |
|---|---|---|
| 17 | `test_config.sh` | The form and values of the JSON in `config/`. That the safety items (`sandbox.enabled`, `failIfUnavailable`, `allowUnsandboxedCommands`, `strictAllowlist`, and the two `block*OutsideWorkingDirectories`) have their base values. That `permissions.ask` has only the rule for `run-approved.sh` in the base settings, and none in the profiles. That `enableAllProjectMcpServers` is `false`. That `config/` has no values of a particular MCP server (Redmine). That `git fetch` and `git pull` do not run outside in forms with arguments, that `gh auth` does not run outside, that the registration of the MCP hook blocks the call when the hook fails to start, and that no profile allows writing to locations that could be executed outside the sandbox (`~/.gradle`, `~/.m2`, `~/.npm`, the home of pnpm, and the location of corepack) |
| 18 | `test_allow.sh`, `test_faults.sh` | The checks of `allow.sh` and adding to the settings file. That the result is `refuse` when a step of the check fails partway (`test_faults.sh`) |
| 19 | `test_install.sh` | How `install.sh` assembles the settings, detects conflicts, places files, and uninstalls. That it adds, puts back, and removes its own `permissions.ask` rule, and warns only about other ones. That it places the two skills (`sandbox-allow`, `mcp-onboard`) and the rules, does not replace anything without the marker, and removes them on uninstallation |
| 20 | `test_ownership.sh` | Updating and uninstalling based on the manifest. That the values of the user are kept, that installing and then uninstalling returns the settings to the original, and that nothing is written when the manifest is broken or when there is an earlier install without a manifest |
| 21 | `test_hook.sh` | The output of `detect-hook.sh`. The checks of values taken from the output, that paths inside the working directory and paths with spaces are not checked, and the limit on the number of checks. The content of `SKILL.md`, and that the `check` commands in its text are in a form that 43 allows |
| 22 | `test_prompt_hook.sh`, `test_prompt_approved.sh` | The output of `deny-prompt-hook.sh`, the checks of suggested directories, and the registration of the hook in the settings. That it returns nothing for a simple call of `run-approved.sh` by its path, and denies every other form of it. The conditions for allowing skill scripts, and that every form outside the conditions is denied (compound commands, expansions, options, symlinks, hard links, `..`, a disabled sandbox, `excludedCommands`, writable locations, and allowances such as `allowWrite` and `Edit(...)`). That nothing is allowed when a tool or step used in the decision fails partway (`test_faults.sh`) |
| 23 | `test_mcp_hook.sh` | The output of `mcp-allow-hook.sh` and the registration of the hook in the settings. That it lets through full names and `mcp__<server>__*` in the allow of the user settings, and does not let through names not in the list, rules in other forms (`mcp__*`, a wildcard in the middle, with parentheses), or the allow of project settings and of `SANDBOX_ALLOW_EXTRA_MANAGED_DIR`. That it lets through the allow of managed settings (`managed-settings.json` and the files in `managed-settings.d`), and blocks when managed settings are unreadable or broken (verified with a copy in which the location of the managed settings is replaced with a temporary directory). That it lets through `mcpallow` values for which `allow.sh` returned `confirm`. That it blocks when `CLAUDE_CONFIG_DIR` is not `~/.claude`. That it blocks when the settings cannot be read or are not JSON, the input is invalid, or `lib.sh` or `jq` is missing |
| 24 | `test_docs.sh`, `test_translations.sh`, `test_language.sh` | That the counts in [Sandbox rules](sandbox-rules.md) match `config/`, that the targets of relative links in the documents exist, and that the table numbers of this document are in order of appearance. That the headings, tables, commands, and code words of the English and Japanese versions match (`test_translations.sh`), and that no Japanese remains in the scripts, tests, and workflows (except the listed test data) or in the English documents, skills, and rules (`test_language.sh`) |
| 25 | `test_onboard.sh` | The behavior of `apply-list.sh`. That it does not write by default (or with `--dry-run`), that with `--apply` it writes `mcpallow` to allow and `mcpdeny` to deny with `allow.sh add` (including the log and the backup), that it writes no line if there is even one line in the wrong form or line with `mcpserver`, another kind, or `mcp__<server>__*`, that it skips the lines for which `allow.sh` returned `refuse` and lists them, and that once `allow.sh` fails it does not call `allow.sh` for the remaining lines. That it writes nothing without `--expect` or when the list changed after it was checked, that `--server` is required and lines for other servers are not accepted, that `SA_SHELL` is limited to `/bin/sh` and `/bin/dash` (and that `--apply` works with both), that it reads a last line without a newline at the end, that it does not accept indented `#` lines or comment lines and blank lines with non-ASCII characters or control characters, that the checksum is SHA-256 and nothing is written when neither `shasum` nor `sha256sum` exists, and that the default run shows every line it would write before showing the checksum. That `SKILL.md` has the five stages and the table of aspects of the trust review, and calls the script in a form that 43 allows. The section on the basic flow of `SKILL.md` (allow or deny when used) and its key points (the one line at the end of stage 2, that Claude does not decide which one, and that unclear tools are `mcpdeny`), that the steps for setting them all at once go ahead only when chosen, the order of the sections, and that the guess is written only in comment lines and does not change the entries. That the note on the six copies of the code that finds the script location is in six places. The placement and uninstallation of 9 and 10 are checked in `test_install.sh` (19) |

The tests run with both `/bin/sh` and `/bin/dash`, because the scripts are written in POSIX shell and must also work with the standard shell of Linux.

## 4. Layers of restriction

### 4.1 Role of each layer

| # | Layer | When it decides | What decides | What it covers | Settings |
|---|---|---|---|---|---|
| 26 | OS sandbox | While the command runs | The OS kernel (Seatbelt on macOS, bubblewrap on Linux and WSL2) | File operations and communication of Bash commands and the child processes they start | `sandbox.*` |
| 27 | Permission rules | Before the tool runs | Claude Code, by matching the text of the command and the paths | Calls to tools such as Bash, Read, Edit, Write, and WebFetch | `permissions.*` |
| 28 | Hooks and skills | Just before an approval prompt appears, just after Bash fails, and before an MCP tool is called | The hook scripts, and Claude following the skills | Bash approval prompts, and the output of failures. The names of MCP tools | `hooks.*`, 3 to 8 of 3.1 |

### 4.2 Which layer can restrict what

| # | Subject | 26 OS sandbox | 27 Permission rules | Notes |
|---|---|---|---|---|
| 29 | Bash commands | Can restrict | Can restrict | How commands are handled by default |
| 30 | Bash commands that match `sandbox.excludedCommands` | Not covered (they run outside the sandbox) | Can restrict | For a command that runs outside the sandbox, write each operation in either `permissions.allow` or `permissions.deny`. `run-approved.sh` alone is in `permissions.ask` |
| 31 | File tools such as Read, Edit, and Write | Not covered | Can restrict | `permissions.blockReadsOutsideWorkingDirectories`, `permissions.blockWritesOutsideWorkingDirectories`, and the `Read(...)` denials deny reads and writes outside the working directory and reading credentials |
| 32 | stdio MCP servers | Not covered | Can restrict only calls to MCP tools | They run on the user's machine as processes outside Claude Code, with the permissions of the user and without file or network limits. They are handled the same way as commands in `sandbox.excludedCommands` |
| 33 | Remote MCP servers, such as HTTP | Not covered | Can restrict only calls to MCP tools | They run nothing on the user's machine. The Claude Code process makes the connection, and the documentation does not say that it goes through the proxy of the sandbox (`sandbox.network.allowedDomains`). A tool call can change the state of the remote service. Set what to allow and deny with the permission rules and the hook of 45, and narrow it with the settings on the server side (a read-only setting, OAuth scopes) |
| 34 | Hooks | Not covered | Not covered | They run as processes outside Claude Code |
| 35 | Commands the user runs with `!` | Not covered | Not covered | This is the path for running something by the decision of the user |

### 4.3 OS sandbox

Each time a command runs, Claude Code assembles the limits and starts the command.
There are three limits.

| # | Limit | Content | Main settings |
|---|---|---|---|
| 36 | Files | Writing is possible only to the working directory, `$TMPDIR`, added directories, and the locations listed in `allowWrite`. Credential files cannot be read | `sandbox.filesystem.*`, `sandbox.credentials.files` |
| 37 | Environment variables | The environment variables of the listed tokens are not passed to commands | `sandbox.credentials.envVars` |
| 38 | Network | The OS sandbox forbids connections to anything but the proxy, and the proxy compares the host name with the list of allowed hosts. A host not in the list is denied without asking, and in auto mode Claude cannot attach hosts to each command either | `sandbox.network.*` (including `strictAllowlist`) |

Because `sandbox.failIfUnavailable` is `true`, Claude Code does not start where the sandbox cannot start.
Because `sandbox.allowUnsandboxedCommands` is `false`, a command that failed in the sandbox is not run again without limits, unless the user approves it through `run-approved.sh` (section 11).

The settings of Claude Code, such as `~/.claude/settings.json`, skills, and hooks, cannot be written from inside the sandbox.
This is a protection provided by Claude Code.
Writes from the file tools are denied by 42 in 4.4.
Principle 2 rests on these two.

### 4.4 Permission rules

| # | Rule | Role |
|---|---|---|
| 39 | `permissions.allow` | Lets operations that do not change external state run without approval, such as fetching with `git` and the read operations of `gh` |
| 40 | `permissions.deny` | Denies operations that cannot be undone, operations that publish, and reading credentials |
| 41 | `mcp__<server>__<tool>` in `permissions.allow` and `permissions.deny` | Sets MCP tools one by one by their full names: tools that change external state in deny, and read-only tools in allow. The whole-server form `mcp__<server>__*` is not put in allow, because it also lets through write tools that the server adds later. It is not put in deny either, because deny is evaluated before allow, and the read tools listed in allow would also be denied. The rules differ for each server, so they are not in the base settings, and the user adds them one by one with `allow.sh add mcpallow` and `mcpdeny` (section 7 of [Allowance flow](allowance-flow.md)). A tool in neither is blocked by 45 |
| 42 | `permissions.blockReadsOutsideWorkingDirectories`, `permissions.blockWritesOutsideWorkingDirectories` | Denies the file tools reading or writing outside the working directory. The write side denies writes to the settings files of Claude Code in every permission mode |

`permissions.ask` has one rule, for `run-approved.sh` (section 11), and no other rule is put there.
A rule that asks for approval goes against principle 3, and this one is its only exception.
`install.sh` shows a warning when the existing settings have any other rule in `permissions.ask`.

Rules that deny `git` list two forms, `git push *` and `git * push *`.
A form with arguments in front, such as `git -C <path> push`, does not match the former.

### 4.5 Hooks and skills

| # | Part | Trigger | What it does |
|---|---|---|---|
| 43 | `deny-prompt-hook.sh` | `PermissionRequest` (Bash, in auto mode) | Returns nothing for a simple call of `run-approved.sh` (the conditions are below), so the approval prompt appears. Returns allow for a simple call to a script bundled with a skill (the conditions are in the table below). For everything else, it turns the approval prompt into a denial, with a short denial message that says to rewrite the command according to "Commands that are denied" in `rules/sandbox.md`, or to ask the user to approve it through `run-approved.sh`. The denial message is shown as is on the Claude Code screen, so it does not explain how to rewrite and leaves that to the rules of 47. If `permission_suggestions` in the input includes adding directories, it checks up to three with `allow.sh check dir` and adds the results. For those over the limit, it shows how many were not checked. In other modes it returns nothing |
| 44 | `detect-hook.sh` | `PostToolUseFailure` (Bash) | If the error text has any of `blocked-by-allowlist`, `Operation not permitted`, `Read-only file system`, or `unable to unlink old`, it takes the hosts (the `deny network-outbound` lines of `<sandbox_violations>`) and paths (the `deny file-*` lines, and forms such as `<path>: Operation not permitted`) seen in the output, excluding those inside the working directory, checks up to three with `allow.sh check` (and shows how many over the limit were not checked), and shows the results and that the `sandbox-allow` skill can be used in the conversation. It reads violation lines only inside the `<sandbox_violations>` block at the end of the output (one with only whitespace after the closing tag). Because command output can be forged (even the block at the end can be forged when there is no violation; limitation 81), it attaches no command for the user to run to any value. From the paths a tool prints, it takes only those that start at the beginning of a line or right after whitespace or a quote. The regular expressions are applied only to the last 16384 characters of the output (for the block) and the last 8192 characters before the block (for paths). The limits are in characters, not bytes, and for output in Japanese 16384 characters are about 48 KB. When no value can be taken, it shows only that the skill can be used. If the command has a pipe, a redirect, or similar, it also shows that the command may have run inside the sandbox because of that |
| 45 | `mcp-allow-hook.sh` | `PreToolUse` (matcher `mcp__.*`, in every mode) | If the name of the tool matches a rule with the full name or a rule `mcp__<server>__*` in `permissions.allow` of the user settings or managed settings, it returns nothing, and the decision is made by the permission rules of Claude Code (the deny rules still apply). Otherwise it returns `deny` as `permissionDecision`, and includes in the reason the `allow.sh add mcpallow` and `mcpdeny` commands for the user to run in their own terminal, with the name of the tool in a form that is safe to paste into a shell. The user decides which one to use. The allow of project settings (`.claude/settings.json`, `.claude/settings.local.json`) and of `SANDBOX_ALLOW_EXTRA_MANAGED_DIR`, which is for tests, does not count, so that a cloned repository cannot widen its own permissions (principle 2). `mcp__*`, a wildcard in the middle of a tool name, a rule with parentheses, and a rule `mcp__<server>__*` whose server name contains `__` do not count either (the server name is read as the part after `mcp__` up to the first `__`, the same as in `allow.sh`). When `CLAUDE_CONFIG_DIR` is set and its normalized value is not `~/.claude`, it returns `deny`, because the settings to read cannot be verified (the same condition as 43). When the settings cannot be read or are not JSON, when it cannot be verified whether they exist, when `permissions.allow` is not an array of strings, when the input is invalid, or when `jq` or `lib.sh` is missing, it returns `deny` with a fixed message |
| 46 | The `sandbox-allow` skill | The output of 44, a denial by 43, a denial by the classifier (4.6), or a request from the user | Finds the cause, uses the result from the hook or, if the value was narrowed, checks again with `allow.sh check`, and suggests the narrowest scope. It does not run `allow.sh add` |
| 47 | `rules/sandbox.md` | The start of every session | Makes Claude follow a way of writing commands that does not fail inside the sandbox, and what to do after a command is denied |

When 45 cannot decide, it falls on the side of blocking, because in auto mode an MCP tool can run by the decision of the classifier if the hook returns nothing. So that the call is also blocked when the script is missing or ends abnormally, the hook is registered in the form `sh …/mcp-allow-hook.sh || exit 2`. A `PreToolUse` hook blocks the call only with exit code 2.
43 and 44 print nothing and return exit code 0 when `jq` is missing or the input is not as expected.
This keeps a failure of the hook from interfering with the normal operation of Claude Code. When nothing is printed, the normal approval prompt of Claude Code appears and no allow is returned, so it falls on the side of not allowing. Denying without being able to tell the mode would also deny the normal approval prompts of other modes, which is why it is designed this way. However, once 43 knows that it is a Bash approval prompt in auto mode, it returns a denial with a fixed message if it cannot build the denial message.
The three hooks, `allow.sh`, and `publish.sh` (98) find their own location without using an external tool (`dirname`). If the tool failed, they would load the `lib.sh` of the working directory. `apply-list.sh` of 10 also has a copy of the same code for the same reason (so that it does not look for `allow.sh` relative to the working directory). The code is in six places, and a change must be made in all six.

43 returns nothing, and so leaves the approval prompt to the user, only for a command that meets all of the following conditions. If the check of them fails partway, it denies the command. It never returns allow for `run-approved.sh`.

- The first word, up to the first space, is exactly `~/.claude/skills/sandbox-allow/scripts/run-approved.sh`, the text in `sandbox.excludedCommands` and `permissions.ask` of the base settings. An absolute path, a quoted path, `sh` in front, and leading spaces are not accepted, because such a call would not match those patterns
- The command has none of the characters in the first row of the table below, even inside quotes, and no control characters, including tabs. It also has no characters that are invisible or change the direction of the text (`Cf`, `Zl`, and `Zp` of Unicode), such as U+202E and U+200B. No other command or expansion can be mixed in, and the user sees in the prompt the text that runs
- `tool_input.dangerouslyDisableSandbox` in the input is missing or `false`

43 allows only commands that meet all of the following conditions. If even one cannot be verified, it denies the command.
It also treats the following as not verified and denies: when a tool or step used in the decision (`jq`, `readlink`, `find` for counting links, the path resolution and lower-case conversion of `lib.sh`, and so on) fails even once, when part of a list to compare is missing, and when something is under a directory without search permission so that it cannot be verified whether it is a symlink.
This table is the source of truth for the form and conditions for allowing. The beginning of `deny-prompt-hook.sh` gives only the form that is allowed, the fact that this table is the source of truth, and the settings that are read, and does not copy the conditions. `rules/sandbox.md` and the `sandbox-allow` skill describe the allowed form briefly, and say that a command in the right form is still denied if the settings do not meet the conditions. The denial message does not give the allowed form and points to "Commands that are denied" in `rules/sandbox.md`.

| Condition | Reason |
|---|---|
| The command has no `;` `&` `\|` `<` `>` `` ` `` `$` `(` `)` `\` `*` `?` `[` `]` `{` `}` and no newline. It also has no control characters other than tabs (NUL and so on) | An allow applies to the whole text of the command, so no other command or expansion may be mixed in |
| Right after `sh`, `bash`, or `python3` comes an existing regular file under `~/.claude/skills/<name>/scripts/`. The path has no `.` or `..` parts and no symlinks. The link count of the file is 1 (there is no hard link. Deny rules compare by path, so the same content could be rewritten under another name. On macOS, it was verified that a command inside the sandbox cannot create a hard link to a file inside `denyWrite` (2026-12-06, `ln` gave `Operation not permitted`). This has not been verified on Linux or WSL2, so this check makes up for it) | Only fixed scripts in a location that the session cannot rewrite are run. Options such as `-c` cannot be used to pass arbitrary code |
| The interpreter (`sh`, `bash`, or `python3`) is found by searching `PATH` in the hook's environment in order from the beginning. `PATH` has no empty parts or control characters. Every directory up to the one where it is found (before and after resolving symlinks) and the real path of the interpreter are absolute paths, have only printable ASCII characters, are not under `/System/Volumes/Data`, and, like the script, are not inside a directory that can be rewritten (those compared in the three rows below). Among the directories before the one where it is found, there is no relative path and none whose absence cannot be verified (for example, because it cannot be searched). Directories after the one where it is found are not examined | The interpreter is also searched for in `PATH`, so if a program with the same name is put in a location that can be rewritten, it would run without an approval prompt. The directories before the one where it is found are also compared, because a file with the same name put there later would be found first |
| The path of the script and its real path after resolving symlinks have only printable ASCII characters (no non-ASCII bytes (0x80 and above) and no control characters). The directories that can be rewritten, which they are compared with (the working directory, the project root, `additionalDirectories`, `allowWrite`, and rules such as `Edit(...)`; those compared in the row "The script is not inside the working directory…" and in the `allowWrite` and `permissions.allow` rows after it), also meet the same condition before and after resolving symlinks | The comparison after resolving unifies only upper and lower case in ASCII, and resolving symlinks does not unify the way a path is written. macOS treats `ſ` (U+017F) as the same name as `s`, so with a path that contains non-ASCII characters, the same location could be judged as a different one and allowed (the description of `sa_lower` in `skills/sandbox-allow/scripts/lib.sh` is the source of truth for the details). Nothing is allowed without an approval prompt either when the working directory or a setting value has a folder name in Japanese, for example |
| The script is not `run-approved.sh` (compared by its real path, without distinguishing upper and lower case) | With an interpreter in front, `run-approved.sh` would run any command without the approval prompt. The command would run inside the sandbox, but `permissions.deny` would not match it |
| `tool_input.dangerouslyDisableSandbox` in the input is missing or `false` | A call that runs outside the sandbox is not allowed |
| `sandbox.enabled` is `true` in the user settings and is not `false` in any other settings | This verifies that the script runs inside the sandbox and that the OS sandbox limits what it can reach (principle 3) |
| `sandbox.failIfUnavailable` is `true` in the user settings and is missing or `true` in all other settings | The script is not run without limits where the sandbox cannot start |
| `sandbox.allowUnsandboxedCommands` is `false` in the user settings and is missing or `false` in all other settings | The default is `true`, and nothing is allowed in a state where a command that failed in the sandbox can be run again outside it |
| The command cannot match `sandbox.excludedCommands` in any settings. `:*` at the end, an old form, is treated as having the same meaning as ` *`. A pattern whose first word (with leading whitespace removed, separated by any whitespace including newlines) could match the name of the interpreter is also treated as one that could match. The first word is compared without distinguishing upper and lower case, with `*` and `?` as wildcards, and a word containing `/` (such as `/bin/sh`) is also compared by its last part. An empty word and a word containing `[` `]` `{` `}` `\` or a quote are treated as ones that could match | If it matches, the command runs outside the sandbox. The official documentation (sandboxing) says that a pattern without a wildcard is an exact match, but it cannot be verified that Claude Code compares it that way, so a pattern with only a word such as `python3` is also treated as one that could match `python3 ~/.claude/skills/…`, and the command is not allowed |
| The script is not inside the working directory (`cwd` in the input), the project root (`CLAUDE_PROJECT_DIR`), or `permissions.additionalDirectories` in the settings. A relative path in `additionalDirectories` is compared relative to both the working directory and the project root. Values starting with `~` or `~/` are compared relative to the same two in addition to the home directory, in case they are not expanded. They are compared both before and after resolving symlinks. If a comparison before resolving contains the script or becomes `/`, the command is denied without resolving. In this row and the next two, the comparison after resolving does not distinguish upper and lower case in ASCII (the reason is in the description of `sa_lower` in `lib.sh`. Paths with non-ASCII characters are not allowed, by the condition in the row above) | The file tools must not be able to rewrite the script before it runs |
| The script is not inside `sandbox.filesystem.allowWrite` in any settings. Values are read as written in the official documentation (`/` and `//` are absolute paths, `~/` is the home directory, and others are relative to the location of the settings). The documents disagree on what `/` is relative to, so all the candidates are compared. The settings a value comes from are not distinguished, so a relative path is compared relative to all of `~/.claude`, the project root, and the working directory. A value starting with `/` is also compared relative to the same three, in addition to being an absolute path. A value with a wildcard (`*`, `?`, `[`, `{`) is compared by the directory before the first wildcard. In the official documentation `{` is an ordinary character, but it is treated this way so that a misreading falls on the side of not allowing. Values are compared both before and after resolving symlinks | Commands inside the sandbox must not be able to rewrite the script before it runs |
| No `permissions.allow` in any settings has a rule `Edit(...)`, `Write(...)`, `MultiEdit(...)`, or `NotebookEdit(...)` whose pattern could match the script. Patterns are read as written in the official documentation (`//` is an absolute path, `~/` is the home directory, `/` is the location of the settings, and others are relative to the current directory). The documents disagree on what `/` is relative to, so all the candidates are compared. Rules are found allowing leading whitespace and without distinguishing upper and lower case in the tool name (because it has not been verified how Claude Code reads them). `/` may have been written to mean an absolute path, so it is compared relative to all of an absolute path, `~/.claude`, the project root, and the working directory, and wildcards are treated in the same way as in allowWrite. For malformed rules, such as a rule without a pattern, an empty pattern, a pattern of only `*`, a negation (`!`), or a rule with leading whitespace, a match cannot be verified, so nothing is allowed if there is one | The file tools must not be able to rewrite the script before it runs. As the official documentation says (the row "`Edit` allow rules" in sandboxing, and "`Edit` allow and deny rules to `allowWrite` and `denyWrite`" in settings-reference), Claude Code also adds the paths of `Edit(...)` allow rules to what the sandbox allows writing |
| Values such as `additionalDirectories`, `allowWrite`, and `Edit(...)` contain no characters that could be used for expansion (`$`, `%`, `` ` ``, `\`), have no spaces at the beginning or the end, and are not in the form `~name` | It has not been verified whether Claude Code expands these or removes the spaces. A misreading would judge a location that contains the script as one that does not, so nothing is allowed if there is one |
| `sandbox`, `sandbox.filesystem`, and `permissions` are missing or objects, and `excludedCommands`, `allowWrite`, `additionalDirectories`, and `allow` are missing or arrays of strings | Nothing is allowed while a value may have been misread |
| `cwd` and `CLAUDE_PROJECT_DIR` are absolute paths. `CLAUDE_CONFIG_DIR` is missing or is `~/.claude` | Nothing is allowed when the settings to read cannot be verified |
| Neither the environment of the hook (exported variables) nor `env` in any settings has a variable that changes the files the interpreter loads or where it searches (`BASH_ENV`, `ENV`, `SHELLOPTS`, `BASHOPTS`, `PYTHONPATH`, `PYTHONHOME`, `PYTHONSTARTUP`, `PYTHONUSERBASE`, `PYTHONPLATLIBDIR`, the four `DYLD_*` variables, `LD_PRELOAD`, and `LD_LIBRARY_PATH`). `env` in the settings also has no `PATH`, and `env` is missing or an object | The interpreter that runs the allowed script could load a file that can be rewritten. Nothing is allowed if there is one, whatever its value. `PATH` in the settings could change where the Bash tool searches for the interpreter. SIP on macOS removes `DYLD_*` from the environment when it starts the protected `/bin/sh` and `/bin/zsh`, so the hook cannot see them, but in that case they are not passed to the children of the shell either |
| The user settings or managed settings have both a denial of writes to `~/.claude/skills` by the sandbox (`~/.claude/skills`, `~/.claude`, or `~` in `sandbox.filesystem.denyWrite`; a `/` at the end is permitted) and a denial for the file tools (`Edit(~/.claude/skills/**)`, `Edit(~/.claude/**)`, or `Edit(~/**)` in `permissions.deny`). For both, only the exact text counts (absolute paths, wildcards, forms without `/**`, other tool names, and lower-case `edit` do not count). Rules in project settings and in the managed settings under `SANDBOX_ALLOW_EXTRA_MANAGED_DIR`, which is for tests, do not count. `denyWrite` and `permissions.deny` in all settings are missing or arrays of strings | The rows above enumerate the paths by which the script could be rewritten and verify that none applies, but there are paths that the hook cannot see (limitation 82). According to the official documentation, permission rules evaluate deny first ("Rules are evaluated in order: deny, then ask, then allow" and "If a tool is denied at any level, no other level can allow it" in permissions), `denyWrite` also denies writes to paths inside a writable location ("including paths inside a directory that is otherwise writable" in settings-reference), and `Edit` deny rules are also added to `denyWrite`. So even if a path the hook cannot see adds an allowance, the script cannot be rewritten. The other paths are still verified by the conditions enumerated in the rows above. The base settings (`config/base.json`) include these two rules. Where the rules are missing, 43 denies the approval prompt for a skill script in auto mode |

The settings that are read are the user settings (`~/.claude/settings.json`), `.claude/settings.json` and `.claude/settings.local.json` in the project root and the working directory, and the managed settings (`managed-settings.json` and `managed-settings.d/*.json` in `/Library/Application Support/ClaudeCode/` and `/etc/claude-code/`). Only the user settings and managed settings count for the condition on deny rules. It has not been verified whether Claude Code reads files whose names start with a dot, so `.json` files in `managed-settings.d` that start with a dot are also read. Nothing is allowed if the working directory or the value of a directory that can be rewritten has a control character.
Nothing is allowed if there are settings that exist but cannot be read, settings that are not JSON, or settings whose existence cannot be verified because the parent directory cannot be searched. The same applies when `managed-settings.d` exists but is not a folder or cannot be listed.
When the environment variable `SANDBOX_ALLOW_EXTRA_MANAGED_DIR` is set, the managed settings under it are also read. This is for tests. It only adds settings to read and does not loosen the conditions for allowing. Deny rules under it do not count for the condition on deny rules, so that the condition cannot be met by rules in a location that an environment variable can point to.

The only other decisions of the two hooks are made with `allow.sh check`, which only reads the settings files and does not write.
As before, only the user runs `allow.sh add`, so principle 2 holds even though the checks run automatically.
The hooks run outside the sandbox, so `present` in `check` (whether the value is already in the settings) is the result of reading the settings file.

### 4.6 The auto mode classifier

In auto mode, either the approval prompt and 43, or the classifier of Claude Code (a model), handles a Bash command that the permission rules do not decide. 43 is a `PermissionRequest` hook, so it runs only when an approval prompt would appear, and it does not see a command that the classifier judges. This section is the only place that describes the versions and the connections. The source is the official documentation of Claude Code ([permission-modes](https://code.claude.com/docs/en/permission-modes), [auto-mode-config](https://code.claude.com/docs/en/auto-mode-config), [permissions](https://code.claude.com/docs/en/permissions), and [changelog](https://code.claude.com/docs/en/changelog)).

- **Order**: The deny, ask, and allow rules come first, so the prompt for `run-approved.sh`, which has an ask rule, appears without the classifier. Read-only operations are then approved automatically. The classifier judges the rest, except the approval prompts described below. A narrow rule in `permissions.allow` stays in effect, but a call that carries its own list of allowed domains goes to the classifier
- **Commands inside the sandbox**: From v2.1.345, the classifier checks them like any other command, and `sandbox.autoAllowBashIfSandboxed` no longer approves them. From the same version, an allow from a hook of a skill, a command, or an agent is ignored. 43 is registered in the user settings, so this does not apply to it
- **Reads outside the working directory and commands that the shell parser cannot follow**: `permissions.blockReadsOutsideWorkingDirectories` is on in the base settings. Before v2.1.349, an approval prompt appeared for ordinary shell commands too, and 43 denied it. From v2.1.349, the classifier can judge them instead, and which ones depends on the connection. With a direct connection to the Anthropic API and server-side review, it judges both kinds, apart from retries outside the sandbox. With a cloud provider, an LLM gateway or proxy, the Claude apps gateway, or no server-side review, an approval prompt appears and 43 handles it. In that case, if `sandbox.autoAllowBashIfSandboxed` is on, the classifier judges the file-reading commands that run in a sandbox that enforces the block, except a command that names a symlink leading outside. The base settings do not set it
- **Deletion of an important path**: An approval prompt appears by default, and 43 denies it. In some sessions (for example, from v2.1.340 on macOS, Linux, or WSL when Claude Code fetches feature flags), the classifier judges some `rm` commands whose target cannot be checked in advance, such as `rm -rf "$DIR"/*`
- **Telling the denials apart**: The text of the denial shows which one denied the command (`Denied by PermissionRequest hook` or `denied by the Claude Code auto mode classifier`). What Claude does next is in "Commands that are denied" in `rules/sandbox.md`. An action that the classifier blocked is listed in the **Recently blocked** tab of `/permissions`. When no verdict was obtained, the action is blocked but not listed there

The decision of the classifier does not loosen the OS sandbox. A command that it approves still runs with the file and network limits of 4.3, unless it matches `sandbox.excludedCommands`.

## 5. Installation flow

The user runs `sh install.sh` in their own terminal, with `--profile`, `--remove-profile`, or `--remove-all-profiles` to change the profiles in use.
`install.sh` works in the following order.

| # | Step | Content |
|---|---|---|
| 48 | Assemble | Decides the profiles to use: the profiles recorded in the manifest of 51, without the ones in `--remove-profile` (all with `--remove-all-profiles`), with the ones in `--profile` added. If a name to remove is not in use or a profile in use no longer exists, it stops without writing anything. Checks the chosen user-made profiles (87) with the `check` of 86, and merges the chosen profiles into `config/base.json` in order. On macOS, the `macos` profile is added automatically. On other systems, values starting with `~/Library/` are removed |
| 49 | Read the current settings | Reads `~/.claude/settings.json`. If it does not exist, the settings are treated as empty. If it is not a JSON object, it stops |
| 50 | Check the destinations | If any of `~/.claude/skills/sandbox-allow`, `~/.claude/skills/mcp-onboard`, `~/.claude/skills/airlock-profile`, or `~/.claude/rules/agent-airlock` exists without the marker file, it stops, so that it does not overwrite something this tool did not place |
| 51 | Read the manifest | Reads `~/.claude/agent-airlock.manifest.json`. If its form is wrong, it stops without writing anything. If there is no manifest but there is a skill or rule with the marker, it treats this as an install of an earlier version, and without `--adopt` it stops without writing anything. With `--adopt`, the values in the current settings that match any value of the base settings, all the bundled profiles, or `config/legacy.json` become the manifest. They are candidates regardless of the chosen profiles, so the values of profiles that were not chosen are removed in 52 |
| 52 | Remove values no longer needed | Removes from the settings the values that are in the manifest and not in 48. If the user has changed a value, it is not removed, but shown and taken out of the manifest. Objects and arrays this tool created are removed only when they become empty |
| 53 | Check for conflicts | Compares the settings after 52 with 48. If the same item has different values, it shows the item and stops without writing anything. For credential items, entries with the same path or name and a different `mode` are conflicts |
| 54 | Merge | Keeps the existing values and their order, and adds only the missing elements to arrays. The newly added values and the newly created objects and arrays are recorded in the next manifest. If the same value was there before installation, it is treated as a value of the user and not recorded in the manifest |
| 55 | Write the settings and the manifest | Only when there are changes, it makes a backup of the settings, writes to a temporary file, and replaces the original. If what was written cannot be read as JSON, it restores the original. It then writes the manifest in the same way, and if that fails, it returns the settings to the state before writing |
| 56 | Place the files | Copies the three skills (`sandbox-allow`, `mcp-onboard`, `airlock-profile`) and the rules to temporary directories, puts the marker in them, and replaces the existing ones. This is done before the writing of 55. The hooks in the settings call the skill scripts, so this order keeps hooks without scripts from remaining in the settings when placing the files fails |

Steps 49 to 51 run before 48, because 48 uses the manifest.

With `--dry-run`, it shows the results up to just before 55 (the values to remove, the differences, and the destinations) and ends without writing anything.

To update, bring the repository up to date and run the same command.
Step 52 removes the values taken out of the base settings or a profile, and the values of the profiles that were removed.

### 5.1 Uninstallation flow

The user runs `sh install.sh --uninstall` in their own terminal.

| # | Step | Content |
|---|---|---|
| 57 | Read | Reads the settings and the manifest. If there is no manifest, it stops without writing anything (an install of an earlier version can be adopted with `--adopt`, as in 51) |
| 58 | Remove the values | Removes all the values in the manifest by the same rules as 52 |
| 59 | Write | Writes the settings in the same way as 55, and deletes the manifest |
| 60 | Remove the files | Deletes the skill and rule folders that have the marker. Those without the marker are kept and shown. User-made profiles (87) are also kept, and their location is shown |

If you install and then uninstall without changing anything, the settings return to what they were before installation. With `--dry-run`, it shows the values to remove and the differences and ends without writing anything.

## 6. Allowance flow

### 6.1 Order of steps

| # | Who | Step |
|---|---|---|
| 61 | Claude Code | A Bash command fails in the sandbox, or is denied by the hook that denies approval prompts |
| 62 | Hook | 44 shows the results of `allow.sh check` for the values seen in the output, and that the `sandbox-allow` skill can be used, in the conversation. 43 includes in the denial message to follow "Commands that are denied" in `rules/sandbox.md`, and the results for the suggested directories |
| 63 | Claude | Follows the skill and checks the form of the command. If it has a pipe or similar, runs the tool again on its own |
| 64 | Claude | If it fails even on its own, finds the cause and the kind of value to add from the output |
| 65 | Claude | If the value and kind of the result in 62 are the same as in 64, uses it. Otherwise checks again with `allow.sh check <kind> <value>`. The result is `ok`, `confirm`, or `refuse` |
| 66 | Claude | Chooses the narrowest scope in 6.2 and suggests it to the user. For a permanent addition, shows the `allow.sh add` command for the user to run in one line |
| 67 | User | To accept the suggestion, runs `allow.sh add` in their own terminal |
| 68 | `allow.sh` | Runs the check again, makes a backup, writes to a temporary file and replaces the original, verifies the content, and records it in `~/.claude/sandbox-allow.log` |
| 69 | Claude | Runs the failed command again |

`allow.sh add` does not write when the result is `refuse`.
For `confirm`, it writes only when the user adds `--yes`.
Both `check` and `add` run the check, so the criteria hold even if the user edits the command that Claude showed.
A `read` or `write` value that starts with `/` is checked only as an absolute path, and is not read as a path relative to the location of the settings. In the official documentation ("Sandbox path prefixes" in settings-reference), `/` in a sandbox path is an absolute path, and that is the reading that can be verified. The same document has a note suggesting that `/` used to be read relative to the project, but that reading is not provided for.

### 6.2 Scope of an allowance

| # | Scope | How | What remains |
|---|---|---|---|
| 70 | That one command | Claude calls the command through `run-approved.sh`, and the user approves it (section 11). The user can also run it with `!` | Nothing |
| 71 | That session | The user runs `/add-dir <path>`. This is for folders only | Nothing after the session ends. If `/add-dir` saved it to the local settings, it remains in `.claude/settings.local.json` |
| 72 | Permanent | 67 and 68 | It remains in `~/.claude/settings.json` |

Widen the scope in the order 70, 71, 72.
This prevents allowances that are no longer used from remaining in the settings.

## 7. Limitations

| # | Limitation | Effect | What to do |
|---|---|---|---|
| 73 | `sandbox.excludedCommands` applies only when the whole command matches a pattern | `gh` and others with a pipe, `&&`, or a redirect run inside the sandbox and fail, which looks like a missing allowance | Run the tool on its own. 44 shows this possibility, and 47 defines how to write commands |
| 74 | The reason for an approval prompt is not passed to the hook | When an approval prompt appears in auto mode (4.6 describes when the classifier judges instead), commands that are not read-only (`sh`, `bash`, `python3`, and so on) with a path outside the working directory and the deletion of an important path are denied without distinction. The approval prompt for an outside path appears for a command that runs inside the sandbox and is not read-only even if it matches `permissions.allow` | Rewrite the command. If it cannot be rewritten, Claude calls it through `run-approved.sh`, and the user approves it. The user can also run it with `!` |
| 75 | Sending data to an allowed host cannot be prevented | If a host where anyone can store data is allowed, it can become a path for exfiltration | List hosts by their full names, and keep the allowance of general-purpose hosts to a minimum |
| 76 | MCP servers and hooks run outside the sandbox | The limits of the OS do not apply. A stdio MCP server runs with the permissions of the user, and the tools of a remote MCP server can change the state of its service | The user chooses which MCP servers and hooks to add. Narrow a remote server with the permission rules (41), the hook of 45, and the settings on the server side (a read-only setting, OAuth scopes). Choose a stdio server by the same criteria as adding a command to `sandbox.excludedCommands`, after checking what it could run. The steps are defined in section 7 of [Allowance flow](allowance-flow.md) |
| 77 | The limits of the sandbox are assembled when the session starts | A `.git` created in the middle of a session, for example, cannot be written until the session is reopened. An added allowance may also not take effect until the session is reopened | Reopen the session and check the settings in the Config tab of `/sandbox` |
| 78 | When an earlier install without a manifest is adopted with `--adopt`, a value is treated as one of this tool even if the user added the same value themselves | That value is removed when an update no longer needs it or on uninstallation. Adopting cannot tell which objects and arrays this tool created, so they remain after uninstallation even when empty | Before adopting, check the values to be adopted with `--adopt --dry-run` |
| 79 | It does not work on native Windows | The sandbox is not available | Use it on WSL2 |
| 80 | Scripts bundled with skills are outside the working directory | When an approval prompt appears in auto mode (4.6), 43 denies the call unless it is in a form that 43 allows (a call of `run-approved.sh` by its path shows the approval prompt). Calls such as `node`, `uv run`, and `./scripts/x` are not covered. 43 cannot see directories added to the session with `/add-dir` | The steps of the skills call scripts in a form that 43 allows. Adding `~/.claude/skills` to `additionalDirectories` is not an option, because the file tools could then rewrite the skills. `permissions.allow` and the `allowed-tools` of a skill do not remove the approval prompt for an outside path of a command that runs inside the sandbox and is not read-only (`sh`, `bash`, `python3`, and so on) |
| 81 | Claude Code and the tools do not guarantee the form of error messages | 44 may be unable to take a value and add no result. A path with spaces is not taken, because it cannot be told apart from the words of the message. A block before the last 16384 characters of the output, and a path before the last 8192 characters before the block, are not read. When there is no violation and Claude Code attaches no block, a command that prints a fake block at the end of its output makes 44 check the values in it. For this reason, 44 does not attach an `add` command to any value | When there is no result from 44, the skill finds the value and runs `check`. The values in Step 1 are also taken from the block, so a match with the values of 44 is not independent confirmation. Before giving an `add` command, the skill verifies that the value matches the arguments of the failed command, the actual host, or the path, and gives a value it cannot verify with a note that it was taken from the end of the output (Step 4 of the skill). The user runs `add` themselves, and checks the value before running it |
| 82 | 43 cannot necessarily see all the settings that Claude Code actually reads or the whole environment of the shell that runs the command | It does not read settings passed with `--settings`, settings distributed by OS management mechanisms such as MDM profiles, or managed settings distributed from a server. If these set `sandbox.enabled` to `false` or add `excludedCommands`, 43 could allow a script that runs outside the sandbox. `CLAUDE_PROJECT_DIR` is a value that Claude Code passes when it starts the hook, and 43 trusts it. The hook also cannot see directories added with `--add-dir` or `/add-dir`, or `Edit` allowances and `allowWrite` added with `--settings`. However, 43 allows a script only when the user settings or managed settings have the two rules that deny writes to `~/.claude/skills` (the table in 4.5). According to the official documentation, deny rules take precedence over other allowances, so the skill scripts cannot be rewritten by these paths. Commands that run outside the sandbox (`excludedCommands`) and MCP tools are paths to which the rules that deny writes to `~/.claude/skills` do not apply, and 43 does not look at them. For example, `./gradlew *` in the jvm profile runs code written in the `build.gradle` of the working directory outside the sandbox. However, if such a path is open, Claude can do anything outside the sandbox without going through a skill script, so denying in 43 would have little effect. 43 also finds tools such as `jq` from `PATH` in the hook's environment. The hook runs outside the sandbox, so if that `PATH` has a location that can be rewritten and a fake tool is put there, the tool can do anything outside the sandbox the moment it is called, regardless of the decision. The list of locations that can be rewritten is also read with `jq`, so this cannot be verified inside 43. It is therefore assumed that this `PATH` has no location that can be rewritten. The `PATH` in which 43 searches for the interpreter is also the hook's environment variable. The shell of the Bash tool is made from the shell settings of the user, so its `PATH` may differ from that of the hook, and there may be aliases or shell functions with names such as `sh`. 43 does not look at them | When distributing settings through a management mechanism, also put the same values in `managed-settings.json` or `managed-settings.d/`. Do not change the sandbox settings with `--settings`. Do not remove the two rules that deny writes to `~/.claude/skills` from the user settings (the base settings add them). Choose the tools to add to `excludedCommands` and the MCP servers to add after checking what they could run outside the sandbox. In the environment that starts Claude Code and in the shell settings, do not put locations that can be rewritten (the working directory, the locations in `allowWrite`, and so on) in `PATH`, and do not create aliases or functions for `sh`, `bash`, or `python3` |
| 83 | A local MCP server that writes files does not go through the protection of `permissions.blockWritesOutsideWorkingDirectories` | This setting denies only writes by Write, Edit, and NotebookEdit, and does not deny writes by MCP tools. If a stdio MCP server that handles the file system is added, it could also write outside the working directory and to the settings files of Claude Code. One of the protections that principle 2 rests on (the end of 4.3) does not apply | Do not add MCP servers that write files. If you add one, list its write tools in `permissions.deny` (41) |
| 84 | Package caches that can be written from inside the sandbox are also used by the tools the user runs in their own terminal | If a command inside the sandbox puts a tampered package in a cache that a profile allows writing to (npm, Yarn, pnpm, pip, uv, Go), it could be loaded outside the sandbox when the user later runs the tool in their own terminal. Whether the content is verified when it is taken from the cache depends on the tool | Record checksums of dependencies in a lock file, and get them by a method that verifies the checksums (`npm ci`, `pip install --require-hashes`, `go.sum`, and so on). Profiles do not allow writing to locations that hold programs to be run (the home of pnpm, `_npx` of npm, the location of corepack, `~/.gradle`, and `~/.m2`) |

## 8. Creating and editing profiles

The steps and what the check requires are defined in section 8 of [Allowance flow](allowance-flow.md).

### 8.1 Components

| # | Category | Component | Installed to | Role |
|---|---|---|---|---|
| 85 | Skill | `skills/airlock-profile/SKILL.md` | `~/.claude/skills/airlock-profile/` | The steps in which Claude makes a draft from the official documentation of a tool or from the allowances added one by one, checks it, and gives the user the commands to run |
| 86 | Skill | `skills/airlock-profile/scripts/profile.sh` | Same as 85 | Checks (`check`), saves (`save`), shows (`show`), and extracts the allowances added one by one (`candidates`). It checks values with the `check` of 4. Inside the sandbox, Claude runs only `check`. It calls `show` and `candidates` through `run-approved.sh`, and the user approves them |
| 87 | Settings | `~/.claude/agent-airlock/profiles/<name>.json` | Placed by the user with the `save` of 86 | User-made profiles. `install.sh` merges them into the base settings in the same way as 2 |
| 88 | Tests | `tests/test_profile.sh` | Not installed | The values and forms that the check refuses, that nothing is saved without the checksum and `--yes`, that only values not in the manifest are extracted, that all the bundled profiles pass the check, installing and removing user-made profiles and name conflicts, the placement and uninstallation of 85 and 86, and the stages and the form of the commands in `SKILL.md` |

### 8.2 Order of steps

| # | Who | Step |
|---|---|---|
| 89 | Claude | Decides the kind (user-made or bundled), collects the material, and makes a draft. For the content of the settings and of user-made profiles, it calls `candidates` or `show` through `run-approved.sh`, and the user approves. The user can also run them with `!` |
| 90 | Claude | Checks the draft with the `check` of 86, and fixes or removes the refused values |
| 91 | User | Checks the diff and the checksum with the `save` of 86, and saves with `--apply --expect`. If there are `confirm` values, also adds `--yes` |
| 92 | User | Installs with `install.sh --profile` (a new profile) or `install.sh` (a profile in use). `install.sh` runs the check again in 48, so the same criteria also apply to values edited by hand after saving |

User-made profiles are kept under `~/.claude`. `allow.sh` refuses to allow writing to `~/.claude`, so commands inside the sandbox cannot rewrite user-made profiles, and principle 2 holds.

## 9. Versions and releases

The roles of the branches and the steps are defined in [Release process](release.md).

| # | Category | Component | Role |
|---|---|---|---|
| 93 | Version | `VERSION`, `CHANGELOG.md` | The version number, and the changes in each version |
| 94 | Version | `install.sh --version` | Shows the version of this repository and the installed version. If the tag of the version is not on the current commit, it is shown as under development, as in `0.1.0+<commit>`. The installed version is recorded in `version` of the manifest. It is not used in the calculations on the manifest |
| 95 | Tool | `tools/release.sh` | Updates the version number and the CHANGELOG (`prepare`), extracts the content of a version (`notes`), and checks a tag (`check-tag`). It does not commit, tag, or push |
| 96 | CI | `.github/workflows/test.yml`, `base-branch.yml`, `release.yml` | Runs all the tests on PRs, checks the base of PRs to `main`, and creates GitHub releases from tags. External Actions are pinned by commit, and write permission is given only to the job that creates the release |
| 97 | Tests | `tests/test_release.sh` | Checks 93 to 96. The form of the version number, updating and extracting from the CHANGELOG, checking tags, showing the version and recording it in the manifest, and the pinning of Actions and the permissions in the CI definitions |

## 10. Pushing a branch and opening a PR

`git push` and `gh pr create` read credentials, so they must run outside the sandbox. Allowing them directly would open two paths. The sandbox can write `.git/config` and the hooks of a repository it creates under `$TMPDIR`, or of a bare repository inside the working directory, and Git run outside the sandbox in that repository would run any command its configuration names. `--body-file` of `gh pr create` would publish a file that the sandbox cannot read. So only `publish.sh` runs outside the sandbox, and it checks the repository before it runs them. The rules that deny `git push *` and `gh pr create *` stay.

### 10.1 Components

| # | Category | Component | Installed to | Role |
|---|---|---|---|---|
| 98 | Skill | `skills/sandbox-allow/scripts/publish.sh` | Same as 3 | `push` pushes the current branch to `origin` under the same name. `pr` opens a PR from the current branch with `gh pr create`. Both run the checks in 10.2 first. When a check fails, it prints `result: refused`, the reason, and in `user_command:` the line to call through `run-approved.sh` with the approval of the user. When the reason is about the body file, Claude fixes the file instead. Because 98 stops at the first reason, Claude checks the body file and the hooks before the call whatever the reason is, and explains the hooks (`rules/sandbox.md`). The base settings run it by its path (`~/.claude/skills/sandbox-allow/scripts/publish.sh push`), not with `sh` in front, because 43 would read a pattern of `sandbox.excludedCommands` that starts with `sh` as one that could match every skill script, and deny them all |
| 99 | Tests | `tests/test_publish.sh` | Not installed | With fake `git` and `gh` that record their arguments, checks the form of the commands that 98 runs, and that it runs nothing when a check in 10.2 fails |

### 10.2 Checks

| # | Check | Subcommand | Reason |
|---|---|---|---|
| 100 | The current directory is inside the work tree of a repository that is not bare. Git looks for it with `safe.bareRepository=explicit` | `push`, `pr` | A bare repository inside the working directory has a `config` that the sandbox can write |
| 101 | The configuration files of the repository (`config`, and `config.worktree` where it exists) have only these keys: `core.repositoryformatversion`, `core.filemode`, `core.bare`, `core.logallrefupdates`, `core.ignorecase`, `core.precomposeunicode`, `core.symlinks`, `extensions.worktreeconfig`, `user.name`, `user.email`, `remote.<name>.url`, `remote.<name>.fetch`, `remote.<name>.gh-resolved`, `remote.<name>.prune`, `remote.<name>.tagopt`, `branch.<name>.remote`, `branch.<name>.merge`, `branch.<name>.rebase`, `branch.<name>.description`, `branch.<name>.vscode-merge-base`, `branch.<name>.github-pr-owner-number`, `submodule.<name>.url`, `submodule.<name>.active`, `pull.rebase`, `pull.ff`, and `fetch.prune`. `core.bare` is `false` | `push`, `pr` | Keys such as `core.sshCommand`, `core.fsmonitor`, `credential.helper`, `include.path`, `url.<base>.insteadOf`, and `remote.<name>.pushurl` run a command or change the destination. A key not in the list is refused, so keys that Git adds later are refused too |
| 102 | The URL and the push URL of `origin` are `https://github.com/<owner>/<repo>`, `git@github.com:<owner>/<repo>`, or `ssh://git@github.com/<owner>/<repo>`, with or without `.git` | `push`, `pr` | A local path or an `ext::` URL writes or runs a command outside the sandbox. The base settings allow connections only to github.com |
| 103 | HEAD is a branch whose name matches `^[A-Za-z0-9][A-Za-z0-9._/-]*$`. For `push`, it is not `main`, `master`, `develop`, or the branch that `refs/remotes/origin/HEAD` points to | `push`, `pr` | A name that starts with `+` or `-` could be read as a forced refspec or an option. Pushing to the protected branches is left to the user. `pr` does not refuse these names, so that a PR from `develop` to `main` can be opened |
| 104 | `core.hooksPath` is not set, `hooks/pre-push` does not exist, and no tracked `.gitattributes` has `filter=lfs` | `push` | Hooks do not run outside the sandbox, because a hook in the work tree can be rewritten from inside the sandbox. A repository that needs its pre-push hook or Git LFS is pushed through `run-approved.sh` with the approval of the user, or by the user |
| 105 | It runs `git push --no-verify --set-upstream origin refs/heads/<branch>:refs/heads/<branch>` with `core.hooksPath=/dev/null`, `core.fsmonitor=false`, `protocol.file.allow=never`, `protocol.ext.allow=never`, and `safe.bareRepository=explicit`, after unsetting the `GIT_*` variables that change the repository, the configuration, or the transport | `push` | No hook or transport runs a command, and the refspec has no `+`, so it never forces. When the remote rejects a push that is not a fast-forward, rebasing or force-pushing is left to the user |
| 106 | `--base`, `--title`, and `--body-file` are given once each, and nothing else but `--draft`. The base matches the form in 103, has 255 characters or fewer, and is not the current branch. The title has 1 to 256 characters and no control characters. The body file is a regular file under the top of the work tree, with no symlink in its path, a link count of 1, and 65536 bytes or fewer. A relative path is taken from the current directory with symlinks resolved | `pr` | `gh` runs outside the sandbox, so a body file outside the work tree, a symlink, or a hard link could publish a file that the sandbox cannot read |
| 107 | It runs `gh pr create --repo <owner>/<repo> --base <base> --head <branch> --title <title> --body-file <path>` (with `--draft` if given), with `<owner>/<repo>` taken from the URL in 102, after unsetting `GH_REPO` and `GH_HOST` | `pr` | The PR goes to the repository of `origin` |

The values in `user_command:` are quoted for the shell with `sa_quote` of `lib.sh`. When it refuses before the checks up to the branch have passed (outside a repository, in a bare repository, a key not in the list, a remote URL not accepted, HEAD not a branch, or a branch name not in the form of 103), `user_command:` is `none`.
As with limitation 82, it is assumed that the `PATH` in which 98 finds `git` and `gh` has no location that can be rewritten.
Only repositories on github.com are handled. A repository made from inside the sandbox can still push to, and open PRs on, any GitHub repository that the credentials of the user can write to, but only with data that the sandbox can read.
It has not been verified that Claude Code runs the forms of 98 in `sandbox.excludedCommands` and `permissions.allow` without an approval prompt. Check it after installing: in auto mode, a denial with `Denied by PermissionRequest hook` means that it did not.

## 11. Running a command with the approval of the user

Some commands cannot run inside the sandbox, and `permissions.deny` blocks some on purpose. The classifier of auto mode can also deny a command that the work needs (4.6). Before, Claude asked the user to run them with `!`. From Remote Control, `!` is not run and reaches Claude as a message, so the user had to go back to the terminal. The approval prompt does reach Remote Control. So `run-approved.sh` takes one command, and Claude Code asks the user before it runs.

This is the only exception to principle 3. A prompt that appears often is approved without being read, so the exception is limited to one script that Claude calls only for commands it cannot run in another way and for Bash commands that the work needs and the classifier denied, with an explanation in the conversation. Everything else keeps the two kinds of principle 3.

### 11.1 Components

| # | Category | Component | Installed to | Role |
|---|---|---|---|---|
| 108 | Skill | `skills/sandbox-allow/scripts/run-approved.sh` | Same as 3 | Runs the one command after `--` in the current directory, without passing it through a shell again. It accepts any command, including shells, interpreters, and the ones `permissions.deny` blocks. The output and the exit code are those of the command. It loads no other file, so it has no copy of the code that finds the script location (4.5) |
| 109 | Settings | `sandbox.excludedCommands` and `permissions.ask` of `config/base.json` | Merged into `~/.claude/settings.json` | One pattern each, `~/.claude/skills/sandbox-allow/scripts/run-approved.sh *`. The first runs it outside the sandbox, and the second makes every call show the approval prompt, also in auto mode. Claude Code evaluates ask before allow, so an allow rule does not remove the prompt |
| 110 | Tests | `tests/test_run_approved.sh` | Not installed | With harmless commands in a temporary directory, checks that 108 runs the command as it is, and that it runs nothing on wrong usage or when the file cannot be confirmed |

It was verified on macOS on 2026-12-27, with a throwaway script in the same two settings, in auto mode and with the hook turned off, that the approval prompt reaches Remote Control, that an approved call runs outside the sandbox, and that a denied call does not run.

### 11.2 What it checks before running

| # | Check | When it fails | Reason |
|---|---|---|---|
| 111 | `--what` and `--impact` are given once each and are not blank, no argument is unknown or repeated, and `--` and a command follow. The command does not start with `-` | Shows the usage and ends with exit code 2 | The user reads the summary and the impact in the prompt |
| 112 | When the command has a file to compare, `--sha256` is given and equals the SHA-256 of the file just before it runs | Shows the reason and ends with exit code 1. The same when the file cannot be read or the value cannot be calculated | The file that runs is the one Claude explained, even if it was rewritten while the prompt was open |
| 113 | When the command has no file to compare, `--sha256` is not given | Shows the reason and ends with exit code 1 | The value would look as if something had been compared |

The file to compare is at most one existing regular file. When the first word of the command contains `/` and its file name is not the name of an interpreter, it is that file (`./gradlew`). When the file name of the first word is the name of an interpreter, it is the first of the arguments after it that is an existing regular file (`x.sh` of `sh x.sh`). `sh -c '...'` without such an argument has none.
The names of interpreters are `sh`, `bash`, `zsh`, `dash`, `ksh`, `fish`, `python`, `python3` (also with a version, such as `python3.12`), `node`, `bun`, `deno`, `ruby`, `perl`, and `osascript`.

### 11.3 Limits

| # | Limit | Effect |
|---|---|---|
| 114 | An approved command has no file or network limits | It can do anything the user can do. The approval of the user is the only check |
| 115 | A rewrite in the short time between the comparison and the run is not prevented, and neither is a rewrite of another file that the compared file calls | Another process, or a command running in the background, could change what runs |
| 116 | The content of commands that read what to do from a configuration file (`make`, `npm run`) or that wrap another command (`env`, `sudo`) is not compared | A script given to `env sh x.sh` runs without `--sha256` |
| 117 | Names of interpreters outside the list, and versions of names other than `python3` (such as `perl5.34`), are not treated as interpreters | A script given to them runs without `--sha256` |
| 118 | The file to compare is chosen only from the arguments. A file given to an option before the script (`bash -o pipefail x.sh` where a file `pipefail` exists, `node -r a.js b.js`) is chosen instead of the script, and a script that the interpreter finds in `PATH` (`sh x.sh` where only `PATH` has it) is not chosen | The script can run without being compared. The rules tell Claude to write the path of the script right after the interpreter |
| 119 | Claude writes the summary and the impact, and the script does not check whether they are true | The user decides from the command itself and the explanation in the conversation |
| 120 | `shasum`, `sha256sum`, and the command itself are found in the `PATH` of the session | As with limitation 82, it is assumed that this `PATH` has no location that can be rewritten |
| 121 | The script cannot tell whether the approval prompt appeared | If the rule in `permissions.ask` is removed while the one in `sandbox.excludedCommands` stays, the permission mode decides, and in auto mode a call could run without the prompt. `sh install.sh` puts the rule back |
| 122 | Operations that change the limits on Claude are not refused: rewriting the settings, the skills and rules, the profiles, or the registration of MCP servers, including `allow.sh add`, `install.sh`, `apply-list.sh`, and `profile.sh save` | The rules forbid Claude to call them this way, even in a form that writes nothing (principle 2). The user denies such a call |
