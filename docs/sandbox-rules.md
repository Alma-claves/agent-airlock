# Sandbox rules

- Created: 2026-11-08
- Applies to: every Claude Code session on a machine where this tool is installed
- Defines: the items of `sandbox`, `permissions`, `hooks`, and `enableAllProjectMcpServers` in the user settings `~/.claude/settings.json` that are listed in the table of section 1 below
- Position: the standard for what this tool restricts and allows in the sandbox and the permissions. When the settings file and this document differ, check the difference and correct one of them so that they match
- To see the settings in effect: open `/sandbox` in a session and look at the Config tab
- Updates: when a restriction or an allowance changes, update the settings file and this document together. The user changes the settings file outside Claude Code

## 1. Scope

### 1.1 What this document defines

| # | Category | What it defines | Settings |
|---|---|---|---|
| 1 | The sandbox as a whole | Whether it is enabled, and what happens when it is unavailable or a command fails in it | `sandbox.enabled`, `sandbox.failIfUnavailable`, `sandbox.allowUnsandboxedCommands` |
| 2 | Files in the sandbox | Where commands can read and write, and which credentials they cannot read | `sandbox.filesystem.allowRead`, `sandbox.filesystem.allowWrite`, `sandbox.filesystem.denyWrite`, `sandbox.credentials.files`, `sandbox.credentials.envVars` |
| 3 | Network in the sandbox | Which hosts commands can reach | `sandbox.network.allowedDomains`, `sandbox.network.strictAllowlist`, `sandbox.network.allowLocalBinding`, `sandbox.network.allowMachLookup` |
| 4 | Commands that run outside the sandbox | Which commands run outside the sandbox | `sandbox.excludedCommands` |
| 5 | The file tools of Claude | What Read, Edit, and Write can handle | `permissions.blockReadsOutsideWorkingDirectories`, `permissions.blockWritesOutsideWorkingDirectories`, `permissions.additionalDirectories` |
| 6 | Allowed and denied operations | What Claude can run without approval, and what it cannot run | `permissions.allow`, `permissions.deny` |
| 7 | What is shown on failure | The hook that runs when Bash fails in the sandbox | `hooks.PostToolUseFailure` |
| 8 | Approval prompts | The hook that turns Bash approval prompts into allow or deny in auto mode | `hooks.PermissionRequest` |
| 9 | MCP tools | The hook that blocks calls to MCP tools the user has not allowed | `hooks.PreToolUse` |
| 10 | MCP servers of a project | Whether to approve all the servers in the `.mcp.json` of a project at once | `enableAllProjectMcpServers` |

### 1.2 What this document does not define

| Subject | Where it is written | Reason |
|---|---|---|
| The steps for adding a value to the settings, and the criteria for whether it may be added | [Allowance flow](allowance-flow.md) | This document defines the resulting restrictions and allowances. The steps are needed only when adding a value to the settings |
| How the sandbox works | [Allowance flow](allowance-flow.md) | The rules in this document can be applied without knowing how it works |
| How Claude writes commands | [Rules for Claude](../rules/sandbox.md) | These rules are loaded into every session and define how the session behaves |
| Settings unrelated to the sandbox and the permissions (`worktree.baseRef`, terminal settings, and so on) | The documentation of each tool | They do not affect the restrictions and allowances, which are the purpose of this document |

## 2. Principles

### 2.1 What to protect

| # | What to protect | What to prevent |
|---|---|---|
| 1 | Files outside the working directory, and credentials | Changes to files unrelated to the work, and reading credentials |
| 2 | Communication with outside hosts that are not allowed | Exfiltration of data to unintended destinations, and downloads from unintended sources |
| 3 | Operations that cannot be undone and operations that publish | Deletion, rewriting of history, and publication that the user has not checked |
| 4 | Other sessions running at the same time | Operations of one session interfering with the work or settings of another |

### 2.2 Principles for decisions

Follow these principles when deciding a setting or whether to add a value to the settings.

| # | Principle | Reason |
|---|---|---|
| 5 | Run commands inside the sandbox. Run outside the sandbox only the tools that do not work inside it | The OS sandbox enforces the boundary, so the limit holds regardless of the decision of the model or the name of the command |
| 6 | Do not start Claude Code when the sandbox is unavailable | This prevents a state where the user does not notice that there is no sandbox |
| 7 | Make each operation either "can run without approval" or "cannot run". Do not use settings that ask for approval | The OS sandbox limits what operations inside it can reach, so they need no confirmation. For an operation that cannot be limited, the user checks the content and runs it |
| 8 | Do not let Claude run operations that cannot be undone or that publish. The user runs them with `!`. MCP tool operations that change external state cannot be run with `!` instead, so the user does them in the interface of the service. The exception is pushing the current branch and opening a PR through `publish.sh` of the `sandbox-allow` skill, which runs `git push` and `gh pr create` only after checking the repository, the remote, the branch, and the body file (section 10 of [Architecture](architecture.md)) | The decision to run stays with the user. Permission rules do not apply to commands run with `!`. `!` runs Bash commands and cannot call MCP tools. A pushed branch can be deleted and a PR can be closed, and the script refuses what it cannot check |
| 9 | For a command that runs outside the sandbox, define how each operation is handled with `permissions.allow` or `permissions.deny` | No file or network limits apply to a command that runs outside the sandbox |
| 10 | For each `git` rule in `permissions.deny`, also list the form `git * <operation>` | A form with arguments in front, such as `git -C <path> <operation>`, does not match `Bash(git <operation> *)` |
| 11 | Deny credentials in both the sandbox and the file tools of Claude | The sandbox does not cover file tools such as Read |
| 12 | List hosts by their full names. As an exception, the user can add a host that starts with `*.`, and `--yes` is then required | A wildcard includes unintended destinations. For a service whose subdomain changes, the user can specify one after understanding the range |
| 13 | Choose the narrowest scope for an allowance. Widen it in this order: that one command, that session, permanent | This prevents allowances that are no longer used from remaining |
| 14 | Do not let Claude change its own permissions. The user changes the settings file outside Claude Code | This prevents a session from widening its own permissions |
| 15 | Put a value in the base settings when the same value works for every language and project and it is needed for protection or operation. Put other values in a profile, or let the user add them one by one | This keeps the base settings small and lets the user add only what is needed |
| 16 | List each MCP tool by its full name (`mcp__<server>__<tool>`): tools that change external state in `permissions.deny`, and read-only tools in `permissions.allow`. Do not put the whole-server form `mcp__<server>__*` in allow. Do not put it in deny either | MCP tools run outside the OS sandbox, and in auto mode a tool listed in neither runs without an approval prompt when the classifier accepts it. A whole-server rule in allow also lets through write tools that the server adds later. Because deny is evaluated before allow, a whole-server deny also denies the read tools listed in allow |

## 3. List

The files in `config/` are the source of truth for the values.

### 3.1 Base settings (`config/base.json`)

| # | Category | Setting | Value | Count | Reason | Notes |
|---|---|---|---|---|---|---|
| 1 | The sandbox as a whole | `sandbox.enabled` | `true` | 1 | Commands run inside a boundary enforced by the OS sandbox | None |
| 2 | The sandbox as a whole | `sandbox.failIfUnavailable` | `true` | 1 | This prevents a state where the user does not notice that there is no sandbox | Where the sandbox cannot start, Claude Code does not start either |
| 3 | The sandbox as a whole | `sandbox.allowUnsandboxedCommands` | `false` | 1 | A command that failed in the sandbox is not run again without limits | None |
| 4 | Files in the sandbox | `sandbox.filesystem.denyWrite` | `~/.claude/skills` | 1 | Commands inside the sandbox cannot rewrite the skill scripts that 14 allows without an approval prompt. Writes to this path are denied even when it is inside a writable location | This is one of the conditions for 14 to allow a script. Unless both this rule and `Edit(~/.claude/skills/**)` of 12 are in the user settings or managed settings, skill scripts are denied in auto mode (section 4.5 and limitation 82 of Architecture) |
| 5 | Credentials | `sandbox.credentials.files` | Credential files and folders of the main CLIs, the credentials of git, the credentials of Claude Code, and the definitions of MCP servers (`~/.claude.json`, which holds tokens passed with `--header` in plain text) (`mode` is `deny`) | 19 | By default, Claude Code hides only the credentials of SSH, AWS, Google Cloud, Azure, Okta, Vault, Terraform, and GnuPG, and the sign-in information of Claude Code (`sandbox.credentials.preset`, v2.1.341 and later). It does not hide the credentials of npm, `gh`, git over HTTPS, Docker, Kubernetes, and others. The ones hidden by default are also listed, for earlier versions and for settings that turn the default off | Downloading packages that need authentication fails inside the sandbox. Claude Code also adds the `Read(...)` rules of 12 to the read denials of the sandbox (`sandbox.filesystem.denyRead`), so in the sandbox these are denied by two settings. Both are kept so that the denial remains if one is removed. The paths for which `allow.sh` refuses to add read or write access (the protected paths) include the 19 entries of this list (`~/.claude.json` and `~/.claude/.credentials.json` are covered as `~/.claude.json` and `~/.claude`). `~/Library/Keychains`, a protected path, is not in this list because the effect of denying reads of it (on certificate verification on macOS, for example) has not been verified |
| 6 | Credentials | `sandbox.credentials.envVars` | Environment variables with the tokens of GitHub, npm, and AWS (`mode` is `deny`) | 6 | Commands inherit the environment variables of Claude Code, so this keeps tokens from being passed to them | None |
| 7 | Network | `sandbox.network.allowedDomains` | GitHub hosts | 5 | The default is an empty list, and the base settings include only the hosts needed to fetch repositories. Hosts not in the list are denied by 8 without asking | Sending data to an allowed host cannot be prevented |
| 8 | Network | `sandbox.network.strictAllowlist` | `true` | 1 | Hosts not in the list of 7 are denied without asking. Without this, in auto mode Claude can attach hosts outside the list (including IP addresses) to each command, and the connection is made without human approval if the classifier accepts it | Available in Claude Code v2.1.219 and later. It has no effect in the settings file of a repository |
| 9 | Commands that run outside the sandbox | `sandbox.excludedCommands` | Six forms of `git fetch` with fixed arguments (combinations of `git fetch`, `git fetch origin`, `--prune`, and `--all`), `git push`, the read subcommands of `gh` (the same 10 as for `gh` in `permissions.allow`), and the two forms of `publish.sh` of the `sandbox-allow` skill (`push`, and `pr` with arguments) | 19 | SSH connections and reading the credentials of `git` and `gh` are not possible inside the sandbox. `git fetch` has no wildcard, because with a URL it could send data to a host outside the list, and with `--upload-pack` it could run any command outside the sandbox. `git pull` does not run outside. Fetch with `git fetch`, and integrate with `git merge` inside the sandbox. For `gh`, only the read subcommands run outside. `gh auth status` does not, because `--show-token` displays the token. `gh` subcommands that are not listed (`gh issue delete` and so on) run inside the sandbox and fail because they cannot read the credentials. `publish.sh` runs outside the sandbox because `git push` and `gh pr create` read credentials. It checks what it runs (section 10 of Architecture), and `git push` and `gh pr create` themselves stay denied | A command runs outside the sandbox only when the whole command matches a pattern. Commands joined with a pipe, a redirect, or `&&` run inside the sandbox. Forms that are not listed, such as `git fetch origin main`, also run inside the sandbox and fail for repositories that need authentication |
| 10 | File tools | `permissions.blockReadsOutsideWorkingDirectories`, `permissions.blockWritesOutsideWorkingDirectories` | Both `true` | 2 | The sandbox does not cover file tools such as Read, so reads and writes outside the working directory are denied separately. The write side denies writes to the settings files of Claude Code by Write, Edit, and NotebookEdit in every permission mode. Without it, in auto mode the classifier judges writes to the settings files, and they go through if it approves | The read side is available in Claude Code v2.1.257 and later, and the write side in v2.1.314 and later. The write side does not apply to shell commands, MCP tools, or programs started by hooks. Commands inside the sandbox also become unable to read under the home directory. When a Bash command that runs inside the sandbox and is not read-only (`sh`, `bash`, `python3`, and so on) contains an outside path or a path decided at run time, an approval prompt appears even if the command matches `permissions.allow` (14 turns it into a denial). Scripts bundled with skills are also outside the working directory, so 14 allows only calls in a fixed form |
| 11 | Operations | `permissions.allow` | Six forms of `git fetch`, the read operations of `gh`, and the two forms of `publish.sh` | 18 | They neither change external state nor publish. `publish.sh` publishes only after its checks | An operation that matches neither 11 nor 12 follows the permission mode |
| 12 | Operations | `permissions.deny` | Reading credentials, destructive and publishing operations of `git` and `gh`, and rewriting `~/.claude/skills` (`Edit(~/.claude/skills/**)`) | 66 | Running operations that cannot be undone or that publish is left to the user. Rewriting history (`git commit --amend`, `git rebase`, `git reset --soft`) is also left to the user, because `git reset --soft` followed by `git commit` can do the same rewrite as `--amend`. The file tools cannot rewrite skill scripts, because 14 allows those scripts without an approval prompt | The user can run these with `!`. `gh api` can also read, but it is denied because reads cannot be told apart from writes |
| 13 | What is shown on failure | `hooks.PostToolUseFailure` | `detect-hook.sh` of the `sandbox-allow` skill | 1 | When a command fails in the sandbox, the hook checks the hosts and paths seen in the output with `allow.sh check`, and shows the results and the skill that can help in the conversation | The hook runs outside the sandbox. The check only reads the settings files and does not write |
| 14 | Approval prompts | `hooks.PermissionRequest` | `deny-prompt-hook.sh` of the `sandbox-allow` skill | 1 | The hook turns the Bash approval prompts that remain in auto mode into allow or deny, and so keeps principle 7. It allows only simple commands that run a script bundled with a skill inside the sandbox. If Claude Code suggested adding directories, the results of `allow.sh check dir` are added to the denial message. The main text of the denial message says only to rewrite the command according to "Commands that are denied" in `rules/sandbox.md`, or to give the user one line to run with `!` | The reason for an approval prompt is not passed to the hook, so every other Bash operation that causes one, such as `rm` on an important path, is denied. The user runs a denied operation with `!`. Section 4.5 of Architecture is the source of truth for the conditions for allowing. One condition is that the two rules that deny writes to `~/.claude/skills` (`~/.claude/skills` in `sandbox.filesystem.denyWrite` of 4, and `Edit(~/.claude/skills/**)` of 12) are in the user settings or managed settings. The base settings include both. The hook does nothing in other modes |
| 15 | MCP servers of a project | `enableAllProjectMcpServers` | `false` | 1 | The servers in the `.mcp.json` of a project are not approved all at once. A stdio server runs with the permissions of the user and without file or network limits, so it is approved server by server, with the same weight as adding a command to `sandbox.excludedCommands` | At the approval prompt, check what the server starts (`command` and `args`) before approving |
| 16 | MCP tools | `hooks.PreToolUse` | `mcp-allow-hook.sh` of the `sandbox-allow` skill (matcher `mcp__.*`) | 1 | The hook blocks calls to MCP tools that are not listed in `permissions.allow` of the user settings or managed settings, by full name or as `mcp__<server>__*`, and so keeps principles 7 and 16. The allow rules of project settings do not count, so that a cloned repository cannot widen its own permissions. The `\|\| exit 2` at the end of the command blocks the call also when the script is missing or ends abnormally (Claude Code does not block a call on a failure with an exit code other than 2) | After installation, the MCP tools already in use cannot be called until they are listed in allow (`install.sh` says so when it installs). The reason for the block shows the `allow.sh add mcpallow` and `mcpdeny` commands that the user runs in their own terminal. The call is blocked when the settings cannot be read or `jq` is missing. When the hook lets a call through, it returns nothing, and the deny rules still apply. Section 4.5 of Architecture is the source of truth for the conditions |

### 3.2 Profiles (`config/profiles/`)

Choose only the ones you need and add them to the base settings. The numbers under "Settings added" are the counts added to each setting.

The table below lists the bundled profiles. The user can put user-made profiles of the same form in `~/.claude/agent-airlock/profiles/<name>.json` and choose them together with the bundled ones. Section 8 of [Allowance flow](allowance-flow.md) defines what a profile can hold, what the check requires, and the steps for creating and editing one.

| # | Profile | For | Settings added | Reason | Notes |
|---|---|---|---|---|---|
| 17 | `node` | Downloading packages with npm, Yarn, and pnpm | `allowedDomains` 2, `allowRead` 8, `allowWrite` 7 | The download sources and cache locations are fixed for each tool | Paths under `~/Library` are used only on macOS. `~/.nvm/versions/node` is used to run Node.js itself, so only reading is allowed. Writing is limited to package caches (`~/.npm/_cacache`, the `store` of pnpm, and so on). Writing is not allowed to `_npx` of npm, the home of pnpm (which holds global commands and is in `PATH`), or the location of corepack (the package managers themselves), because it would allow replacing programs that the user runs in their own terminal. The user runs `npx`, and corepack when it fetches a new version, in their own terminal |
| 18 | `python` | Downloading packages with pip and uv | `allowedDomains` 2, `allowRead` 3, `allowWrite` 3 | The download sources and cache locations are fixed for each tool | Paths under `~/Library` are used only on macOS |
| 19 | `go` | Downloading Go modules | `allowedDomains` 3, `allowRead` 3, `allowWrite` 3 | The download sources and cache locations are fixed | `storage.googleapis.com` is a general-purpose host where anyone can store data, and sending data to it cannot be prevented |
| 20 | `jvm` | Downloading dependencies and building with Gradle and Maven | `allowedDomains` 6, `excludedCommands` 1, `allow` 1, `deny` 2 | Gradle, and the JDK and tools it starts, can fail inside the sandbox | `./gradlew` runs without file or network limits, including the build scripts. Claude can rewrite the build scripts in the working directory, so choosing this profile lets Claude run anything outside the sandbox. Do not use it in a repository you do not trust. The two `deny` rules prevent mistakes and are not a boundary (an abbreviated or capitalized task name does not match). Commands inside the sandbox cannot write to `~/.gradle` or `~/.m2`, because the settings there (`init.d`, `gradle.properties`, `settings.xml`) could then run code in the builds of other projects as well |
| 21 | `docker` | Checking the state of Docker | `excludedCommands` 6, `allow` 6, `deny` 22 | Docker does not work inside the sandbox. The sandbox cannot limit container operations, so only checking the state is permitted. Only the same checking subcommands as in `permissions.allow` run outside the sandbox, and other subcommands fail inside it | The user can operate containers with `!` |
| 22 | `macos` | Certificate verification on macOS | `allowMachLookup` 1 | Certificate verification on macOS queries `trustd`, so denying it makes verification fail in Go and pip | The sandbox does not limit what the listed services do |
| 23 | `local-server` | Listening by development servers and checks on `localhost` | `allowLocalBinding` true | Development servers need it to listen, and checks on `localhost` need it | Commands can also connect to other services listening on the machine. This setting has an effect only on macOS |

### 3.3 What neither the base settings nor the profiles include

The user adds these one by one when needed, following Allowance flow.

| # | Subject | Setting | Reason it is not included |
|---|---|---|---|
| 24 | Folders used besides the working directory | `permissions.additionalDirectories` | The location differs for each user, and adding one also lets commands inside the sandbox write to it |
| 25 | Package sources inside an organization, and other hosts | `sandbox.network.allowedDomains` | The hosts differ for each user |
| 26 | Caches of particular tools | `sandbox.filesystem.allowRead`, `sandbox.filesystem.allowWrite` | The tools differ for each user |
| 27 | Allowing and denying the tools of each MCP server | `mcp__<server>__<tool>` in `permissions.allow` and `permissions.deny` | The names of the tools depend on the implementation of the server, and the MCP servers differ for each user. The user looks at the list of tools in `/mcp` for the server they added, and adds each one with `allow.sh add mcpallow` or `mcpdeny` according to principle 16 (section 7 of [Allowance flow](allowance-flow.md)) |
| 28 | MCP servers that may be connected to | `allowedMcpServers` | The servers differ for each user. The user adds each remote server with `allow.sh add mcpserver`, and writes each stdio server directly in the settings file (section 7 of [Allowance flow](allowance-flow.md)) |
