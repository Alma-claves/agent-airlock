# Changelog

This file records the changes that matter to users, by version. For how to write entries and make a release, see [Release process](docs/release.md).

## Unreleased

## 0.4.0 - 2027-01-02

### Added

- `run-approved.sh` of the `sandbox-allow` skill, which runs one command outside the sandbox after you approve it in the approval prompt. It also works from Remote Control, where `!` does not. A command that `permissions.deny` blocks can run this way too. When the command runs a file, it is compared with its SHA-256 first. Run `sh install.sh` to get it

### Changed

- In auto mode, the approval prompt for `run-approved.sh` is now shown to you. All other Bash approval prompts are still allowed or denied by the hook
- Claude now calls the commands it used to ask you to run with `!` through `run-approved.sh`, except those that need interactive input or belong in your own terminal, such as `allow.sh add`. You can still run them yourself with `!`
- The base settings now have one rule in `permissions.ask`, for `run-approved.sh`. `install.sh` still warns about any other rule there
- The rules and the `sandbox-allow` skill now tell Claude how to tell a denial by the auto mode classifier from a denial by the hook. After a denial by the classifier, Claude does not run the command in another way. If the work needs it, Claude asks for your approval through `run-approved.sh`. The documents now describe what the classifier judges. Run `sh install.sh` to get the new rules and skill
- The repository moved to `https://github.com/almetta-flannel/agent-airlock.git`. To update the URL of an existing clone, run `git remote set-url origin https://github.com/almetta-flannel/agent-airlock.git` in it

## 0.3.0 - 2026-12-14

### Added

- `publish.sh` of the `sandbox-allow` skill, which lets Claude push the current branch and open a PR without approval after checking the repository settings, the remote, the branch, and the body file. `git push` and `gh pr create` themselves stay denied. Run `sh install.sh` to get it

### Changed

- `sh install.sh` without `--profile` now keeps the profiles in use. `--profile` adds to them, `--remove-profile` removes some, and `--remove-all-profiles` removes all. Before, profiles you did not list were removed

## 0.2.0 - 2026-12-13

### Added

- The `airlock-profile` skill, which creates and edits profiles, and the `profile.sh` script, which checks and saves them
- Your own profiles (`~/.claude/agent-airlock/profiles/`) can be chosen with `install.sh --profile`
- `install.sh --version` shows the version you have here and the one installed. The installed version is recorded in the manifest

### Changed

- Documentation is now in English. Japanese versions are in `README.ja.md` and `docs/ja/`
- The skills and the rules for Claude are now in English. Japanese versions for reading are in `docs/ja/`
- The output of the commands and the messages of the hooks are now in English
- `install.sh` now shows the settings that change, grouped by setting. `--dry-run` shows every value, and a real run shows the counts
- The message shown when a Bash approval prompt is denied in auto mode is shorter
- The credentials of Okta, Vault, and Terraform were added to the locations the base settings deny reading and to the locations that `allow.sh` refuses to allow

### Fixed

- `install.sh --home` failed with a relative path when settings already existed
- Passing `--profile macos` on macOS recorded `macos` twice in the manifest

## 0.1.0 - 2026-12-06

- First version
