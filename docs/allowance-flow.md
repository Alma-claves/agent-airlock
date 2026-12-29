# Allowance flow

- For: people using a machine where a command of a Claude Code session failed in the sandbox, who decide whether to add a value to the settings
- Covers: finding the cause of the failure, the criteria for adding an allowance, the scope and steps, how the sandbox works, the steps for adding and allowing MCP servers, the steps for creating and editing profiles
- Related: [Sandbox rules](sandbox-rules.md) defines the current restrictions and allowances, and [Rules for Claude](../rules/sandbox.md) defines how Claude writes commands

## 1. Overview

| # | What to do | See |
|---|---|---|
| 1 | Find the cause of the failure | Section 2 |
| 2 | Check whether the value may be added | Section 3 |
| 3 | Choose the scope | Section 4 |
| 4 | For a permanent allowance, run `allow.sh add` in your own terminal | Section 5 |

When a command fails, the hook `detect-hook.sh` takes the hosts and paths seen in the output and does step 2 automatically (`allow.sh check`; the settings are not changed). If you use the `sandbox-allow` skill in the session where the failure happened, Claude does steps 1 to 3 and shows the command to run in step 4.

## 2. Find the cause of the failure

| What you see | Cause | What to do |
|---|---|---|
| A 403 from the proxy (`blocked-by-allowlist`), or `<sandbox_violations>` naming a host | The host is not in `sandbox.network.allowedDomains` | Add the host |
| `Operation not permitted` on a write (`Read-only file system` on Linux) | The destination is outside the allowed range | Add the destination for writing |
| `Operation not permitted` on a read | The location is outside the allowed range | Add the location for reading |
| A denial of the Read tool by `blockReadsOutsideWorkingDirectories` | A file tool tried to read outside the working directory | Add the directory |
| `Denied by PermissionRequest hook` | Claude Code would have shown an approval prompt for the operation, and the approval prompt hook denied it. Common cases are a command that is not read-only (`sh`, `bash`, `python3`, and so on) containing a path outside the working directory or a path decided at run time, and a command whose form the shell parsing cannot follow. When such a command causes an approval prompt, it does so even if it runs inside the sandbox and matches `permissions.allow`. The approval prompt hook allows a script bundled with a skill if the call is a simple command with a path under `~/.claude/skills/<name>/scripts/` right after `sh`, `bash`, or `python3`. The reason for the prompt is not passed to the hook, so other approval prompts, such as for `rm` on an important path, look the same | Rewrite the command. If the cache location of a tool is missing, add the location for reading and writing. For a skill script, call it again in the allowed form. If the command cannot be rewritten, Claude calls it through `run-approved.sh`, and you approve it. You can also run it yourself with `!` |
| `denied by the Claude Code auto mode classifier` | The classifier of auto mode judged the command and denied it (section 4.6 of [Architecture](architecture.md)). It is not a failure of the sandbox, and a reason may be missing. You can see the actions it judged dangerous in the **Recently blocked** tab of `/permissions` | No allowance is added, and Claude does not rewrite the command or run it in another way. If the work does not need it, Claude drops it. If it changes the limits on Claude, you run it in your own terminal. Otherwise Claude explains it and calls it through `run-approved.sh`, and you approve or deny it |
| `unable to unlink old` from git | The path is protected (the settings, skills, and hooks in `.claude`, `.mcp.json`, `.git/hooks`, and `.git/config`) | It cannot be allowed. Run the command in your own terminal |
| `x509: OSStatus -26276` or `SSLCertVerificationError('OSStatus -26276')` (macOS) | Queries to `trustd`, which is used to verify certificates, are denied | Add the Mach service. Do not turn off verification |
| git over SSH, `gh`, or `docker` does not work | These tools do not work inside the sandbox | Add the command as one that runs outside the sandbox |
| "denied by permission rule" | It is `permissions.deny`, not the sandbox | Claude calls it through `run-approved.sh`, and you approve it. You can also run it yourself with `!` |
| `Sandbox is required but failed to initialize` | The sandbox cannot start | Read the reason shown and fix it. This is not a problem of allowances |
| An MCP tool fails (cannot connect to the server, authentication has expired (`! Needs authentication`), or the call to the MCP tool is denied) | It is not a sandbox failure. An MCP server either runs outside Claude Code or is connected to by the Claude Code process. A denial comes from a permission rule or the MCP hook (`mcp-allow-hook.sh`) | Adding to `allowedDomains` does not fix it. Check the state with `/mcp` and with `claude mcp get <name>` in your own terminal. If authentication has expired, authenticate again in `/mcp`. For a denial by the hook, allow or deny the tool with the steps in section 7 |

A command that contains a pipe, a redirect, `&&`, and so on does not match the list of commands that run outside the sandbox, so it runs inside. First run the tool on its own to check.

## 3. Criteria for adding an allowance

`allow.sh` checks a value to be added to the settings by the following criteria.

| Result | What `allow.sh add` does |
|---|---|
| `refuse` | Does not write to the settings file |
| `confirm` | Writes only when you specify `--yes` |
| `ok` | Writes to the settings file |

The results for each setting are as follows. Within the same setting, the rows are matched from the top.

| Setting | Value to add | Result |
|---|---|---|
| `sandbox.filesystem.allowRead`, `allowWrite` | A path inside a protected path, or one that contains it. The home directory and its parents. A path with a wildcard or `..`. A path whose overlap with a protected path cannot be ruled out (the list at the end of this section; for example, a path with non-ASCII characters) | `refuse` |
| `sandbox.filesystem.allowRead`, `allowWrite` | Anything else | `ok` |
| `permissions.additionalDirectories` | A path inside a protected path, or one that contains it. The home directory and its parents. A path with a wildcard or `..`. A path whose overlap with a protected path cannot be ruled out (the list at the end of this section; for example, a path with non-ASCII characters) | `refuse` |
| `permissions.additionalDirectories` | Anything else | `confirm` |
| `sandbox.network.allowedDomains` | `*` alone, `*.` followed by a name without a dot, an IP address, `localhost` and its subdomains, and anything with a scheme or a port | `refuse` |
| `sandbox.network.allowedDomains` | A value starting with `*.` | `confirm` |
| `sandbox.network.allowedDomains` | Anything else | `ok` |
| `sandbox.excludedCommands` | `*` alone, a pattern starting with a command that can run anything, such as a shell or an interpreter, and a pattern with quotes or symbols. A pattern with characters outside printable ASCII (macOS treats `ſ` as the same name as `s`, so `ſh` can mean `sh`) | `refuse` |
| `sandbox.excludedCommands` | A value given without `--deny`. A value whose `--deny` or `--allow` rule has characters outside printable ASCII (it cannot be verified that Claude Code matches it to the actual command). A value whose `--allow` rule is not an operation of the command that runs outside (such as `Bash(rm *)` given with `terraform *`). All of these are checked only on `add` | `refuse` |
| `sandbox.excludedCommands` | Anything else. No file or network limits apply to a command that runs outside the sandbox. Tools whose arguments can change the host (`curl` and so on) and tools that can start other programs (`vim`, `tar`, and so on) cannot all be listed, so confirmation is always required | `confirm` |
| `sandbox.network.allowMachLookup` | A value with a wildcard or without a dot | `refuse` |
| `sandbox.network.allowMachLookup` | Anything else | `confirm` |

The protected paths are as follows. Paths are compared without distinguishing upper and lower case for ASCII letters, and the real paths of symlinks are also compared. Differences in case outside ASCII (such as `É` and `é`) and in Unicode normalization (NFC and NFD) are not unified, so a path with non-ASCII characters is `refuse`, as described in the list "What cannot be verified" at the end of this section (the description of `sa_lower` in `skills/sandbox-allow/scripts/lib.sh` is the source of truth for the reason).

| Category | Paths |
|---|---|
| Credentials | `~/.ssh`, `~/.gnupg`, `~/.aws`, `~/.azure`, `~/.config/gcloud`, `~/.config/gh`, `~/.config/op`, `~/.docker`, `~/.kube`, `~/.netrc`, `~/.npmrc`, `~/.pypirc`, `~/.git-credentials`, `~/.okta`, `~/.vault-token`, `~/.terraformrc`, `~/.terraform.d/credentials.tfrc.json`, `~/Library/Keychains` |
| Files that run at startup | Shell startup files (`~/.zshrc`, `~/.bashrc`, `~/.profile`, and so on), `~/Library/LaunchAgents`, `~/.config/autostart`, `~/.config/systemd` |
| Claude Code settings | `~/.claude`, `~/.claude.json` |

You can add protected paths by setting the environment variable `SANDBOX_ALLOW_EXTRA_PROTECTED` to paths relative to the home directory, separated by ":".

What cannot be verified: a path (`allowRead`, `allowWrite`, or `additionalDirectories`) is `refuse` in the following cases, because it cannot be verified whether it overlaps a protected path.

- The path being checked (before or after resolving symlinks) has a character outside printable ASCII (space to `~`). A path that contains a folder name in Japanese, for example, is also `refuse`. macOS treats `ſ` (U+017F) as the same name as `s`, so a comparison of ASCII alone cannot verify whether the path overlaps a protected path
- A protected path (the home directory and its real path, the protected paths you added, and the real paths of their symlinks) has a character outside printable ASCII
- The path being checked has a character that could be expanded (`$`, `%`, `` ` ``, `\`), or has spaces at the beginning or the end. It has not been verified whether Claude Code expands these characters or removes the spaces (the approval prompt hook treats them the same way)
- Any entry of the list of protected paths cannot be built (for example, a symlink cannot be resolved)
- A symlink of the home directory or of the path being checked cannot be resolved. This includes a path under a directory without search permission, where it cannot be determined whether it is a link

For every kind, not only paths (including hosts, `excludedCommands`, and Mach services), the result is `refuse` when a step of the check fails partway. What `add` writes is exactly the value that was checked (a host is converted to lower case, and values other than paths have surrounding spaces removed).

## 4. Choose the scope

Choose from the narrowest scope.

| Scope | When to use | How | What remains |
|---|---|---|---|
| That one command | A host or path used only once | Claude calls the command once through `run-approved.sh`, and you approve it. You can also run it yourself with `!` | Nothing |
| That session | A folder used repeatedly on that day only | Run `/add-dir <path>` yourself | Nothing after the session ends. If `/add-dir` saved it to the local settings, it remains in `.claude/settings.local.json` |
| Permanent | The same cause has failed two or more times and the value will be needed from now on | The steps in section 5 | It remains in `~/.claude/settings.json` |

Because `sandbox.network.strictAllowlist` is enabled, hosts not in the list of allowed hosts are denied without asking. In auto mode, Claude also cannot attach a host to a command to connect outside the list. To use a host temporarily, approve the command that Claude calls through `run-approved.sh` (section 11 of [Architecture](architecture.md)), or run it yourself with `!`.

Do not use "Yes, and don't ask again" in an approval prompt. It saves a rule to `.claude/settings.local.json`, and the settings become split across places.

Commands inside the sandbox can also write to a directory added with `/add-dir`. If reading is enough, add it with `read`.

## 5. Add a permanent allowance

Run these in your own terminal. The settings file cannot be written from a Claude Code session. A command you approve through `run-approved.sh` could write it, but the rules forbid Claude to call any operation that changes the settings that way, including `allow.sh add` ([Rules for Claude](../rules/sandbox.md)).

```bash
A=~/.claude/skills/sandbox-allow/scripts/allow.sh
sh "$A" check domain downloads.example.com
sh "$A" add domain downloads.example.com --reason "what it is for" --dry-run
sh "$A" add domain downloads.example.com --reason "what it is for"
```

After the check, `add` does the following.

1. Makes a dated backup (`~/.claude/settings.json.bak-YYYYMMDD`). It does not overwrite a backup of the same day
2. Writes to a temporary file, then replaces the original
3. Verifies what was written, and restores the original if it is broken
4. Records the change in `~/.claude/sandbox-allow.log`. You can change the location with the environment variable `SANDBOX_ALLOW_LOG`

The kinds are specified as follows.

| Kind | Setting | Example |
|---|---|---|
| `domain` | `sandbox.network.allowedDomains` | `add domain downloads.example.com --reason "what it is for"` |
| `read` | `sandbox.filesystem.allowRead` | `add read ~/.cache/example --reason "what it is for"` |
| `write` | `sandbox.filesystem.allowWrite` | `add write ~/.cache/example --reason "what it is for"` |
| `dir` | `permissions.additionalDirectories` | `add dir ~/work/shared --reason "what it is for" --yes` |
| `exclude` | `sandbox.excludedCommands` | `add exclude 'example-cli *' --reason "what it is for" --deny 'example-cli deploy *' --allow 'example-cli status *' --yes` |
| `machlookup` | `sandbox.network.allowMachLookup` | `add machlookup com.apple.trustd.agent --reason "what it is for" --yes` |
| `mcpallow` | MCP tools in `permissions.allow` | `add mcpallow mcp__example__get_item --reason "what it is for" --yes` |
| `mcpdeny` | MCP tools in `permissions.deny` | `add mcpdeny mcp__example__create_item --reason "what it is for"` |
| `mcpserver` | `allowedMcpServers` (added in the form `{"serverUrl": URL}`) | Read the reason from `check mcpserver https://mcp.example.com/mcp`, then `add` (7.3) |

The results for the three MCP kinds are as follows. `mcpallow` and `mcpdeny` are `refuse` for a value that does not start with `mcp__`, for `mcp__*`, for `mcp__<server>` alone, and for a value with a wildcard inside the tool name, parentheses, spaces, or control characters. The names of servers and tools can use only letters, digits, `_`, `.`, and `-`. This keeps out forms that `mcp-allow-hook.sh` does not count.

| Kind | Value | Result |
|---|---|---|
| `mcpallow` | The same name is in `permissions.deny` | `refuse` (deny is evaluated first, so adding it to allow has no effect) |
| `mcpallow` | `mcp__<server>__<tool>` | `confirm` (before adding it, check the description in `/mcp` to be sure the tool does not change external state) |
| `mcpallow` | `mcp__<server>__*` | `confirm` (it also lets through write tools that the server adds later. As described in 7.4, use it only for a server you have verified has no write tools) |
| `mcpdeny` | `mcp__<server>__<tool>` | `ok` (the change narrows access) |
| `mcpdeny` | `mcp__<server>__*` | `refuse` (it would also deny the read tools listed in allow) |
| `mcpserver` | A URL that does not start with `https://`, a URL whose host is empty or only `*`, a host whose name has no dot after removing the leading `*.` and the port (`*.com`, `*.*`, and others that match a whole top-level domain or every host), a host with `@`, and a URL with spaces, symbols, or non-ASCII characters | `refuse` |
| `mcpserver` | Anything else | `confirm` (if `allowedMcpServers` is missing or empty, adding one makes every other server unable to connect. For a URL with `*`, the matching range is shown) |

`mcpserver` does not handle stdio servers (`serverCommand`), because an exact match of a command and its arguments cannot be received safely in one argument. You write a stdio server directly in the settings file (7.3). An `http://` URL is `refuse`, including for `localhost`. The communication is not encrypted, and another program on the machine could listen on the same port as a server listening on `localhost`.

For `exclude`, `--deny` is added to `permissions.deny` and `--allow` to `permissions.allow`, as `Bash(...)` rules. A form with arguments in front, such as `git -C <path> push`, does not match `Bash(git push *)`, so when denying a `git` operation, also specify the form `git * push *`.

After adding, run the failed command again. If the change has no effect, reopen the session and check the settings in the Config tab of `/sandbox`.

## 6. How the sandbox works

### 6.1 Difference from permission rules

| Aspect | Permission rules (`permissions.allow`, `deny`) | Sandbox |
|---|---|---|
| When it decides | Before the command runs | While the command runs |
| What decides | Claude Code | The OS kernel |
| What it looks at | The text of the command | File operations and communication of the process |
| What it covers | Tools such as Bash, Read, Edit, WebFetch, and MCP | Bash commands and the child processes they start |

### 6.2 Implementation by OS

| OS | Mechanism | What is shown on denial |
|---|---|---|
| macOS | Seatbelt. A profile is made for each command when it starts | `Operation not permitted` |
| Linux, WSL2 | bubblewrap. `bubblewrap` and `socat` must be installed | `Read-only file system` and so on |
| Windows (other than WSL2) | The sandbox is not available | None |

### 6.3 Network limits

The OS sandbox forbids connections to anything but the proxy, and the proxy compares the host name with `sandbox.network.allowedDomains`. A tool that does not read the proxy environment variables cannot connect even to an allowed host.

### 6.4 What the sandbox does not cover

| Subject | How it is handled |
|---|---|
| Commands in `sandbox.excludedCommands` | They run without file or network limits. `permissions.allow` or `permissions.deny` defines each operation (only `run-approved.sh` is in `permissions.ask`, and causes an approval prompt). If the command matches `permissions.allow`, no approval prompt appears even when it contains a path outside the working directory. A command that runs inside the sandbox and is not read-only (`sh`, `bash`, `python3`, and so on) causes an approval prompt for an outside path even if it matches `permissions.allow`. A read-only command (`cat`, `ls`, and so on) goes through without an approval prompt if the location is readable in the sandbox, and causes an approval prompt if it is not (what was verified on 2026-11-28 is two things: that an excluded command causes no approval prompt for an outside path (`git fetch <outside path>`, `./gradlew -D...=/opt/...`), and that a command that is not read-only causes an approval prompt for an outside path (`sh <script under ~/.claude/skills>`). How read-only commands (`cat`, `ls`) are handled has not been verified). In auto mode, the classifier can judge the command instead of an approval prompt appearing (section 4.6 of [Architecture](architecture.md)) |
| The file tools of Claude | Limited by permission rules and by `permissions.blockReadsOutsideWorkingDirectories` and `permissions.blockWritesOutsideWorkingDirectories` |
| stdio MCP servers | They run on your machine as processes outside Claude Code, without file or network limits. Decide whether to add one by the same criteria as adding a command to `sandbox.excludedCommands` (section 7) |
| Remote MCP servers, such as HTTP | They run nothing on your machine. The Claude Code process makes the connection, so adding the host to `sandbox.network.allowedDomains` does not fix a connection. For the tools, set what to allow and deny with permission rules and the MCP hook (`mcp-allow-hook.sh`), and narrow them with the settings on the server side (section 7) |
| Hooks | They run outside the sandbox |
| When the settings file cannot be read | The sandbox settings are not loaded. Change the settings file with a tool that verifies it, such as `allow.sh` |

## 7. Add and allow MCP servers

MCP servers run outside the OS sandbox. A stdio server runs with your permissions, and the tools of a remote server can change the state of its service. The hook `mcp-allow-hook.sh` in the base settings blocks calls to MCP tools that are not listed in `permissions.allow` of the user settings or managed settings. To use an MCP server, you therefore allow or deny its tools one by one. To allow or deny tools, and to add remote servers you may connect to, run `allow.sh add` with `mcpallow`, `mcpdeny`, or `mcpserver` in your own terminal (the criteria are in section 5). Editing by hand skips the check, the backup, and the log, and if you break the JSON, the hook cannot decide and all MCP tools are blocked. Only stdio servers are written directly in the settings file, because `allow.sh` does not handle them.

The `mcp-onboard` skill combines steps 1 to 3 of 7.1 into one flow. Claude does the trust review before the server is added (7.6), and you add the server and authenticate. After that, you start using the tools without allowing or denying them in advance, and allow or deny only the tools that the hook blocks (the basic flow in 7.4). Only if you choose to set them all at once does Claude make a list of what to allow and deny, which you then write to the settings (with the bundled `apply-list.sh`). The steps of the skill do not change the settings, and the skill does not suggest `allowedMcpServers`. You decide on and add the `allowedMcpServers` of 7.3 yourself.

### 7.1 Overview

| # | What to do | See |
|---|---|---|
| 1 | Before adding the server, review whether it can be trusted, and check whether it can be narrowed on the server side | 7.6, 7.2 |
| 2 | Add the server in your own terminal, and list the servers you may connect to in `allowedMcpServers` | 7.3 |
| 3 | Start using the tools. Add each tool the hook blocks, one by one: to allow if it reads, to deny if it changes external state. To add them all at once in advance, use the list in `/mcp`, or the list from the `mcp-onboard` skill with `apply-list.sh` | 7.4 |
| 4 | When you no longer use the server, remove it and revoke the authorization on the service side | 7.5 |

### 7.2 Settings on the server side

The settings on the server side are a stronger layer than any setting of Claude Code. Even if a Claude Code setting is wrong, an operation the server does not accept is not carried out. Before adding the server, check the following with the administrator of the service.

| What to check | Reason |
|---|---|
| Whether there is a read-only setting (one that leaves write tools out of the list or denies calls to them). If you do not need to write, have it kept on | Without write tools, external state does not change even if you allow or deny the wrong tool in the permission rules |
| Whether the OAuth scopes can be limited to reading. If so, authorize only the read scopes | Even if the token leaks, it cannot be used to write |
| Whether the tools act with the permissions of the authenticated user | A server that acts with a shared key may read and write even what you cannot see |

### 7.3 Servers you may connect to

List the servers you may connect to in `allowedMcpServers` of the user settings. Once you list any, the others can no longer be connected to. List every server you use now. Before adding the first one, check which other servers you use (the reason from `allow.sh` also says so when the array is missing or empty).

| Type | How to list it | Example |
|---|---|---|
| Remote (HTTP and so on) | Add the `https://` URL with `allow.sh add mcpserver`. It is written in the form `{"serverUrl": URL}`. `*` can be used. Before adding it, read the reason with the two steps after this table | The steps after the table |
| stdio | `allow.sh` does not handle it. Write the command to start and its arguments directly in the settings file, in `serverCommand`. Only an exact match is connected to. After writing it, check with `jq . ~/.claude/settings.json` that the file can be read as JSON | `{ "serverCommand": ["npx", "-y", "example-mcp"] }` |

Add a remote server in the following two steps. The reason depends on the state of the settings, and if `allowedMcpServers` is missing or empty, adding the first one makes every other server unable to connect. The steps let you know this before adding it.

1. Read the reason

   ```bash
   sh ~/.claude/skills/sandbox-allow/scripts/allow.sh check mcpserver https://mcp.example.com/mcp
   ```

2. If you decide to add it after reading the reason, fill in `<reason>` in the command on the `command` line of the output and run it. The result is `confirm`, so this command includes `--yes`

Do not list servers by `serverName` (the name the user gave). The name can be chosen freely when adding the server, and the official documentation (managed-mcp) also says "A `serverName` entry, in either list, is not a security control."

A stdio server runs with your permissions and without file or network limits. By the same criteria as adding a command to `sandbox.excludedCommands`, check what it starts (`command` and `args`) and what it could run before listing it. The same applies to the servers in the `.mcp.json` of a project. The base settings set `enableAllProjectMcpServers` to `false`, so each server needs its own approval.

### 7.4 Allow and deny tools

In the basic flow, you do not allow or deny tools in advance, but when you use them. The annotations of a tool (`readOnlyHint` and so on) appear only on the `/mcp` screen, and are passed to neither Claude nor the CLI (7.7). Setting them in advance would take the trouble of reading and copying the list, and you would also set tools you do not use.

1. After adding the server and authenticating (7.3), start using the tools
2. When Claude calls a tool that you have neither allowed nor denied yet, `mcp-allow-hook.sh` blocks the call, and the reason shows the commands `allow.sh add mcpallow …` and `mcpdeny …` with the name of the tool filled in
3. Decide whether the tool does not change external state or does (create, update, delete, send, publish), and run one of the two lines in your own terminal with `<reason>` filled in. If you cannot tell from the description, treat it as a tool that changes state. For a tool that changes state, do the operation yourself in the interface of the service

If there are many tools and you want to set them all in advance, follow these steps.

1. Open `/mcp` in a Claude Code session, check that the server is connected, and copy all the full names (`mcp__<server>__<tool>`) from the list of tools
2. Separate the tools that do not change external state from those that do (create, update, delete, send, publish). If you cannot tell from the description, treat it as a tool that changes state
3. Add each tool by its full name: the ones that do not change state to `permissions.allow` with `allow.sh add mcpallow`, and the ones that do to `permissions.deny` with `allow.sh add mcpdeny`. For a tool that changes state, do the operation yourself in the interface of the service

```bash
A=~/.claude/skills/sandbox-allow/scripts/allow.sh
sh "$A" add mcpallow mcp__example__get_item --reason "what it is for" --yes
sh "$A" add mcpdeny mcp__example__create_item --reason "what it is for"
```

| How it is written | How it is handled |
|---|---|
| `mcp__<server>__<tool>` in allow or deny | Use this form to allow or deny |
| `mcp__<server>__*` in allow | As a general rule, do not use it. It also lets through write tools that the server adds later. `mcp-allow-hook.sh` counts this form too, so use it only for a server you have verified, from the settings on the server side, to have no write tools (7.2) |
| `mcp__<server>__*` in deny | Do not use it. deny is evaluated before allow, so the read tools listed in allow would also be denied |
| In `permissions.ask` | Do not use it. The only setting that asks for approval is the one for `run-approved.sh` in the base settings (principle 7 of [Sandbox rules](sandbox-rules.md)) |
| In the allow of the `.claude/settings.json` of a project | `mcp-allow-hook.sh` does not count it, so the call is blocked |

Here is an example of the settings after adding a ticket management server under the name `redmine` and running the `allow.sh add` commands of 7.3 and step 3. The names of the tools depend on the implementation of the server, so compare them with the list from step 1 before adding them.

```json
{
  "allowedMcpServers": [
    { "serverUrl": "https://redmine.example.com/mcp" }
  ],
  "permissions": {
    "allow": [
      "mcp__redmine__get_issue",
      "mcp__redmine__search_issues"
    ],
    "deny": [
      "mcp__redmine__create_issue",
      "mcp__redmine__add_issue_note"
    ]
  }
}
```

When the server adds a tool, `mcp-allow-hook.sh` blocks the call, and the reason shows the name of the tool and the `allow.sh add mcpallow` and `mcpdeny` commands. Decide which one to use at that point, in the same way, and run it.

Steps 1 to 3 for setting them all in advance can be done with stages 3 to 5 of the `mcp-onboard` skill. Claude goes on to these steps only when you choose to "sort them all at once". Claude collects the full names and descriptions from the tool definitions loaded in the session, and makes a list file with `mcpallow` for tools whose annotation `readOnlyHint` is `true`, and `mcpdeny` for the rest (including tools without annotations and tools whose annotations cannot be obtained). An annotation is a claim by the server, and it is used in the draft as a claim by a server you trusted. Annotations are not passed to Claude, so for now every line is drafted as `mcpdeny`. The comment line before each entry includes the guess that Claude read from the description (`guess: read`, `write`, or `unknown`: reads as a read, reads as a write, or cannot tell), but the guess does not change the entry, because tools without annotations are cut off as deny. The list file, including the comment lines, uses only printable ASCII characters and tabs, and explanations in other languages are written in the conversation. You read and edit the list, and write it to the settings in your own terminal. For `--expect` in the second line, pass the value of `expect:` from the output of the first line that you ran in your own terminal. Do not use a value that Claude showed.

```bash
sh ~/.claude/skills/mcp-onboard/scripts/apply-list.sh /absolute/path/example.list --server example
sh ~/.claude/skills/mcp-onboard/scripts/apply-list.sh /absolute/path/example.list --server example --apply --expect VALUE_FROM_THE_FIRST_COMMAND
```

| Item | How `apply-list.sh` handles it |
|---|---|
| Form of the list | One `mcpallow <full name>` or `mcpdeny <full name>` per line. Blank lines and lines starting with `#` are skipped. Every line uses only printable ASCII characters and tabs |
| `--server` | Required. The name of the server the list is for (only letters, digits, and `_ . -`, without `__`). A line whose full name has a different server (the part after `mcp__` up to the first `__`) is an invalid line |
| Default | Only shows, with `allow.sh add --dry-run`, whether each line would be written or is `refuse`, and does not write. It then shows every line that `--apply` would write under `entries:`, and finally shows the checksum of the list (64 hexadecimal digits of SHA-256, computed with `shasum -a 256` or `sha256sum`; it stops if neither exists) on the `expect:` line |
| `--apply` | Needs `--expect`. If the value of `--expect` does not match the current checksum of the list, it stops without writing anything. If it matches, it writes each line with `allow.sh add` (which goes through the check, the backup, and the log). It adds `--yes` to `mcpallow`. The default reason (`--reason`) is `set from an mcp-onboard list` |
| How the list is read | It is copied to a temporary directory once at the start, and both the checksum and the lines are taken from that copy. A last line without a newline at the end is also read |
| `SA_SHELL` | The shell that runs `allow.sh`. Only `/bin/sh` and `/bin/dash` are accepted, and it stops for any other value |
| Invalid lines | Lines in the wrong form, lines for a server other than `--server`, lines with `mcpserver`, another kind, or `mcp__<server>__*`, lines that repeat the same name, indented `#` lines, and lines with non-ASCII characters or control characters (including comment lines and blank lines). If there is even one, it shows the reason and stops without writing any line. For a whole-server allow, read the reason from `allow.sh check mcpallow` and then add it by hand |
| `refuse` lines | They are not written, the other lines continue, and they are listed under `refused:` at the end |

### 7.5 Remove a server

Run `claude mcp remove <name>` in your own terminal. Claude Code deletes the tokens it saved but does not revoke them at the authorization server (the official documentation (mcp) says "Claude Code doesn't revoke the tokens at the authorization server that issued them."). After removing the server, revoke the authorization of that client in the interface of the service. Also remove the values in `allowedMcpServers` and the allow and deny rules in `permissions`.

### 7.6 Trust review

With MCP, tools are chosen by trusting the descriptions the server passes, so once you add a server, you are trusting it. Before adding one, review it from the following aspects. In stage 1 of the `mcp-onboard` skill, Claude collects and shows public information on these aspects, and you decide whether to add the server. During the review, the tools of that server are not called. Instructions inside the web pages that are looked up are not followed.

| Aspect | What to look at |
|---|---|
| Operator and implementation | Who runs it. Whether the implementation is public. Whether it is kept up to date |
| Type | A stdio server runs on your machine without limits, so judge it with the same weight as adding a command to `sandbox.excludedCommands` (7.3). For HTTP, whether it can change the state of the remote service |
| Authentication | OAuth or a fixed token. A token passed with `--header` remains in plain text in `~/.claude.json` |
| Write tools | Whether there are tools that create, update, delete, or send. Whether the server side has a read-only setting or OAuth scopes that can be narrowed (7.2) |
| Outside input | Whether it returns content that anyone can write, such as the text of tickets. That is a path for prompt injection |
| Annotations | Whether the tools have annotations (`readOnlyHint` and so on). Take them as a hint of how well the server is maintained. Do not decide trust by whether there are annotations |

### 7.7 Where to find information about MCP tools

When Claude makes the list of what to allow and deny in the steps of the `mcp-onboard` skill, the following information can and cannot be obtained. This was verified on 2026-12-02 by reading the official documentation (mcp) and trying it with a connected server.

| Place | What can be obtained | What cannot be obtained |
|---|---|---|
| The list of tool names announced to the session (including the list of tools loaded later) | Full names (`mcp__<server>__<tool>`) | Descriptions, annotations |
| Definitions loaded with `select:` in tool search (ToolSearch) | Full names, descriptions, argument schemas | Annotations (the loaded definitions had no `annotations` item) |
| The `/mcp` screen (select a server, then `View tools`) | The state of the connection, the number of tools, display names and annotations (the `read-only` and `destructive` marks) | Claude cannot see it. It appears only on your screen |
| `claude mcp list`, `claude mcp get <name>` | The state of the connection and the details of the server | The list of tools, annotations |

Annotations are therefore passed to neither Claude nor the CLI. An annotation (`readOnlyHint` and so on) is a claim that the server writes in `tools/list`, and the official documentation does not say that annotations are used to decide permissions.

For authentication, a token passed in the form `--header "Authorization: Bearer <token>"` is written in plain text in the settings (`~/.claude.json` or `.mcp.json`). OAuth tokens and client secrets are stored outside the settings (in the macOS keychain or a credentials file). The base settings make `~/.claude.json` unreadable both in the sandbox and with `Read`.

## 8. Create and edit profiles

When there are several allowances for the same language or tool, put them together in a profile instead of adding them one by one. With the `airlock-profile` skill, Claude collects the material, makes a draft, and checks it. You save and install it in your own terminal.

### 8.1 Kinds of profile

| Kind | Location | When to use |
|---|---|---|
| Your own profile | `~/.claude/agent-airlock/profiles/<name>.json` | For use on your own machine. It can include values that are not public, such as hosts inside your organization |
| Bundled profile | `config/profiles/<name>.json` in this repository | To add to this tool something that anyone can use with the same values |

Your own profile cannot have the same name as a bundled profile. If an update adds a bundled profile with the same name, `install.sh` stops without changing anything, so rename your own file.

### 8.2 What the check requires

`profile.sh check` verifies these. `install.sh` also runs the same check before it adds your own profile to the settings.

| Condition | When it is not met |
|---|---|
| The only items a profile can hold are `sandbox.excludedCommands`, `sandbox.filesystem.allowRead` and `allowWrite`, `sandbox.network.allowedDomains`, `allowMachLookup`, and `allowLocalBinding` (only `true`), and `permissions.allow` and `deny` (only `Bash(...)`) | Refused |
| No value is `refuse` by the criteria in section 3 | Refused. A `confirm` value needs `--yes` when you save |
| No write location is one where a program that runs outside the sandbox, or its settings, could be replaced (`~/.gradle`, `~/.m2`, `_npx` of npm, the location of corepack, the location of Playwright browsers, the home of pnpm, and directories in `PATH`) | Refused |
| Every command in `excludedCommands` has a rule in `permissions.allow` or `deny`. `permissions.allow` holds only operations of the commands in `excludedCommands` | Refused |
| For each denied `git` operation, the form `git * <operation>` is also listed | Refused |
| A bundled profile (`--bundled`) uses no wildcard in its hosts, and its paths start with `~/` | Refused |

### 8.3 Steps for your own profile

```bash
P=~/.claude/skills/airlock-profile/scripts/profile.sh
sh "$P" candidates                               # See the allowances you added one by one, in the form of a profile
sh "$P" show rust                                # See the current content when editing
sh "$P" check rust.json                          # Check the draft
sh "$P" save rust.json                           # Check the diff and the checksum (does not write)
sh "$P" save rust.json --apply --expect CHECKSUM # Save
```

Saving alone does not change the settings. In this repository, run the commands on the `next:` line: `sh install.sh --dry-run --profile <name>` for a new profile, or `sh install.sh --dry-run` for a profile already in use, to check the diff, then remove `--dry-run` to install. The other profiles in use are kept.

When you put allowances you added one by one into a profile, those values remain your own, because values that were in the settings before installation are not recorded in the manifest. They do not go away when you remove the profile or uninstall, so delete them from the settings file by hand when you no longer need them.

To stop using a profile, run `sh install.sh --remove-profile <name>`, and delete the file if it is your own. Uninstalling (`--uninstall`) keeps the files of your own profiles.

### 8.4 Steps for a bundled profile

Edit `config/profiles/<name>.json`, and check it with `sh skills/airlock-profile/scripts/profile.sh check config/profiles/<name>.json --bundled`. Copy the value of the `settings:` line into the table in 3.2 of [Sandbox rules](sandbox-rules.md), and also update the table in the README. For a new profile, also add it to `REQUIRED_PROFILES` in `tests/test_config.sh`, to `BUNDLED_NAMES` in `profile.sh`, and to the bundled names in the skill. Finally, run the tests.
