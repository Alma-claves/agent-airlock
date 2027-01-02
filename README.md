# agent-airlock

[日本語](README.ja.md)

agent-airlock installs the Bash sandbox and permission settings for Claude Code with one command. It uses the OS sandbox to limit where the commands Claude runs can write and which hosts they can reach. A command you approve through `run-approved.sh` is an exception and runs without this limit. When a command fails because it used a host or path that is not allowed, agent-airlock checks whether it is safe to allow that host or path. If it is, agent-airlock shows you the command that adds it.

## Features

- **The OS sandbox limits writes and hosts**: Bash commands run inside the OS sandbox and can write and connect only where you allow it. The limit holds no matter what the model decides or how the command is written. A command you approve through `run-approved.sh` is an exception and runs without it
- **Additions are checked and suggested**: When a command fails, the bundled hook and skill find the cause, check whether to allow it, and show the command that adds the narrowest scope. Dangerous values, such as the location of credentials, are never written to the settings even if you run the command
- **Rules decide what Bash and MCP may do**: For Bash commands and MCP tool calls, permission rules and hook rules decide what runs without approval, what is denied, and what asks for your approval (only `run-approved.sh`). In auto mode, the classifier of Claude Code, which is a model, judges the remaining Bash commands that these rules do not decide. The limits of the OS sandbox hold whatever it decides
- **You approve the exceptions one by one**: When a command cannot run inside the sandbox or is denied, Claude explains it and calls it through `run-approved.sh`. It runs outside the sandbox only if you approve it in the prompt, also from Remote Control
- **MCP tools need your permission**: Only the MCP tools you allowed can be called. When you add a new server, the `mcp-onboard` skill guides you through the review and the settings

## Requirements

Claude Code v2.1.314 or later is required. The table shows the supported OSes and the commands to install first.

| OS | Supported | Commands to install first |
|---|---|---|
| macOS | Yes | `jq` |
| Linux, WSL2 | Yes | `jq`, `bubblewrap`, `socat` |
| Windows (native) | No | — |

## Install

```bash
git clone https://github.com/almetta-flannel/agent-airlock.git
cd agent-airlock

sh install.sh --list-profiles            # See the profiles you can choose
sh install.sh --dry-run --profile node   # Check what will change
sh install.sh --profile node             # Install
```

After installing, restart Claude Code and check the settings in the Config tab of `/sandbox`.

`install.sh` adds settings to `~/.claude/settings.json` and puts skills and rules under `~/.claude`. It keeps your existing settings and makes a backup before it changes the file. If a setting conflicts with an existing value, it stops without writing anything.

### Profiles

A profile is a set of extra settings for one language or tool, such as where packages are downloaded from, where caches are kept, and which commands run outside the sandbox. The profiles you choose are added on top of the base settings, which are used in every environment.

Separate profiles with a comma to choose more than one, as in `--profile node,jvm`. On macOS, `macos` is added automatically. The profiles you choose are recorded, and `sh install.sh` keeps them when you update. Add one later with `--profile go`, stop using one with `--remove-profile jvm`, and stop using all with `--remove-all-profiles`.

| Profile | For | Notes |
|---|---|---|
| `node` | npm, Yarn, pnpm | Only the package caches are writable. Run corepack updates and `npx` in your own terminal |
| `python` | pip, uv | |
| `go` | Go modules | Anyone can store data on `storage.googleapis.com`, so sending data there cannot be prevented |
| `jvm` | Gradle, Maven | `./gradlew` runs outside the sandbox, including build scripts that Claude has changed. Do not use this profile in a repository you do not trust |
| `docker` | Checking the state of Docker | Claude calls container operations through `run-approved.sh`, and you approve each one. You can also run them yourself with `!` |
| `macos` | Certificate verification on macOS | |
| `local-server` | Development servers and checks on `localhost` | Commands can also connect to other services listening on your machine |

If no profile fits your needs, you can make one. With the `airlock-profile` skill in Claude Code, Claude drafts a profile from the official documentation of the tool or from the allowances you added one by one, and checks it. You save and install it in your own terminal. Your profile is stored in `~/.claude/agent-airlock/profiles/`, and you can choose it with `--profile` just like a bundled one. For the steps, see section 8 of [Allowance flow](docs/allowance-flow.md).

## Usage

### What changes after you install

With the base settings, each operation is handled as follows.

| Operation | How it is handled |
|---|---|
| Bash commands | Run inside the OS sandbox. They can write only to the working directory and the temporary directory |
| Network | Only GitHub hosts can be reached. Other hosts are denied without asking. This does not apply to a command you approve through `run-approved.sh` |
| Reading credentials | `~/.ssh`, `~/.aws`, `~/.config/gh`, `~/.claude.json`, and others cannot be read by commands or by the file tools. A command you approve through `run-approved.sh` can read them |
| `git fetch` and read operations of `gh` | Run outside the sandbox without approval, because they need credentials. `git fetch` is limited to forms with fixed arguments, such as `git fetch origin` |
| `git push`, rewriting history, creating or merging PRs | Claude cannot run them directly. It pushes the current branch and opens a PR only through `publish.sh` of the `sandbox-allow` skill, which refuses protected branches (`main`, `master`, `develop`, and the default branch), pre-push hooks, Git LFS, and settings it cannot check. Rewriting history and merging stay with you: Claude calls them through `run-approved.sh`, and they run only if you approve. You can also run them yourself at the prompt with `!` |
| Commands that cannot run inside the sandbox, or that are denied | Claude explains the command and calls it through `run-approved.sh` of the `sandbox-allow` skill. The approval prompt appears, also in Remote Control, and the command runs once, outside the sandbox, only if you approve. An approved command has no file or network limits, so read what it does first |
| Bash approval prompts in auto mode | Only the prompt for `run-approved.sh` is shown to you. Simple calls to scripts bundled with a skill are allowed. Everything else is denied, with a short message that tells Claude to rewrite the command according to its rules |
| MCP tools | Only the tools you allowed can be called |

When this is not enough, you add an allowance in one of two situations. In both, Claude checks the value and suggests a command, and you run the command in your own terminal to add it to the settings.

1. When a command fails in the sandbox
2. When an MCP tool is blocked

### 1. When a command fails in the sandbox

A command fails when the cache location of a tool or the download source of a package is not allowed.

1. A hook takes the hosts and paths from the error output, checks whether they can be allowed, and shows the result in the conversation
2. Claude follows the `sandbox-allow` skill to find the cause, and suggests the narrowest scope: that one command, that session, or permanent
3. If you need a permanent allowance, run the suggested command in your own terminal

```bash
sh ~/.claude/skills/sandbox-allow/scripts/allow.sh add domain downloads.example.com --reason "what it is for"
```

Values that are dangerous to allow, such as folders with credentials or hosts given as IP addresses, are not written to the settings even if you run the command.

### 2. When an MCP tool is blocked

When Claude calls an MCP tool that you have not allowed yet, a hook blocks the call. Tools you used before installing agent-airlock are also blocked until you allow them.

1. The reason for the block shows one command that allows the tool and one that denies it
2. Run one of them in your own terminal: `mcpallow` if the tool does not change external state (read-only), or `mcpdeny` if it does. If you are not sure, use `mcpdeny`

```bash
A=~/.claude/skills/sandbox-allow/scripts/allow.sh
sh "$A" add mcpallow mcp__example__get_item --reason "what it is for" --yes
sh "$A" add mcpdeny mcp__example__create_item --reason "what it is for"
```

You do not need to allow or deny tools you do not use. To add a new MCP server, or to allow and deny several tools at once, use the `mcp-onboard` skill. For the steps, see section 7 of [Allowance flow](docs/allowance-flow.md).

## Update and uninstall

`main` contains only released content. The [CHANGELOG](CHANGELOG.md) lists the changes in each version.

```bash
git pull
sh install.sh --version                  # See the version you have here and the one installed
sh install.sh --dry-run                  # Check what will change
sh install.sh                            # Update (the profiles in use are kept)

sh install.sh --uninstall --dry-run      # Check what will be removed
sh install.sh --uninstall                # Uninstall
```

The values this tool added are recorded in a manifest (`~/.claude/agent-airlock.manifest.json`). An update removes only the values that are no longer in the base settings or your profiles. Uninstalling removes the values in the manifest and the installed skills and rules. In both cases, the values you added or changed yourself and the files of your own profiles are kept.

## Documentation

| Document | Content |
|---|---|
| [Sandbox rules](docs/sandbox-rules.md) | The setting values and the reasons for them |
| [Allowance flow](docs/allowance-flow.md) | Steps and criteria for adding an allowance, adding MCP servers, creating and editing profiles |
| [Architecture](docs/architecture.md) | Components, layers of restriction, order of processing, what cannot be prevented |
| [Rules for Claude](rules/sandbox.md) | How Claude writes commands inside the sandbox |
| [Contributing](docs/CONTRIBUTING.md) | What to check before opening a PR, how to write the title and the body |
| [Release process](docs/release.md) | Roles of the branches, recording changes, steps to make a release |

## Tests

```bash
for s in /bin/sh /bin/dash; do TEST_SHELL="$s" "$s" tests/run.sh; done
```

To run only some of the tests, name the files, as in `sh tests/run.sh tests/test_install.sh`. The test files run at the same time. They work in a temporary directory and do not change your real `~/.claude`.

## License

[MIT License](LICENSE)
