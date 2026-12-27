# Contributing

- For: people who open a PR to this repository, and Claude when it prepares one
- Covers: what to check before opening a PR, how to write the title and the body, what to do after opening it
- Related: [Release process](release.md) defines the roles of the branches, recording changes, and releases

Sections 1 to 4 are about everyday PRs to `develop`. For a release or a hotfix, also read section 5.

## 1. One PR, one purpose

- Create a branch from `develop` and name it `<type>/<slug>`. The types are `feat`, `fix`, `refactor`, `docs`, `test`, `chore`, `perf`, and `ci`
- Put one purpose in one PR. If a change could be reverted on its own, put it in a separate PR or at least a separate commit
- When a PR builds on another PR that is not merged yet, open it after the first one is merged. Otherwise the changes of both appear in it

## 2. Check before opening a PR

Check these in order. If any of them fails, fix it before opening the PR.

| # | What to check | How |
|---|---|---|
| 1 | The branch has only the commits you intend | `git log --oneline origin/develop..HEAD` |
| 2 | The diff has only the files you intend. No temporary files, screenshots, or plans (`.claude/`) | `git diff --stat origin/develop...HEAD` |
| 3 | Nothing that must not be public is in the diff or the commit messages: credentials, tokens, names of people or organizations, paths under your own home directory, URLs of sessions | Read `git log -p origin/develop..HEAD` |
| 4 | All the tests pass with both shells | `sh tests/run.sh` and `TEST_SHELL=/bin/dash /bin/dash tests/run.sh` |
| 5 | A change that matters to users is in both changelogs, under the unreleased changes | `CHANGELOG.md` and `docs/ja/CHANGELOG.md` |
| 6 | A change to a document, a skill, or the rules is in both the English and the Japanese version | `sh tests/run.sh tests/test_translations.sh` |
| 7 | A change to an allowance, a deny rule, a hook, or `allow.sh` follows the principles, and someone other than the author has reviewed it | Section 2 of [Sandbox rules](sandbox-rules.md) and section 2 of [Architecture](architecture.md) |

For 7, a separate agent that has not seen how the change was made can be the reviewer. Look especially at whether the change allows something that was denied before, and whether a failure partway falls on the side of allowing.

## 3. Write the title and the body

- Write the title as `<type>: <what changes>`, in the same form as a commit message. The title should be enough to tell what changes
- Write the title, the body, and the commit messages in English
- Write code, comments, test names, and workflows in English. `tests/test_language.sh` finds Japanese that remains
- Use the template `.github/pull_request_template.md`. Do not remove a section that does not apply. Write `None` in it
- Do not use `--fill` of `gh pr create`. It copies the commit messages instead of using the template

The sections of the template are as follows, in order.

| # | Section | What to write |
|---|---|---|
| 1 | Summary | What changes and why, in one to three sentences |
| 2 | Changes | A list of what changes and how, not only the names of the files |
| 3 | What does not change | Things that a reviewer might wonder about |
| 4 | Effect on users | What changes when users install again, and what they have to do. For a change that widens what is allowed, always write what becomes possible and why |
| 5 | Tests | Only the commands you actually ran, with the results as printed. For what you did not run, the reason |
| 6 | Review | The reviews done before the PR and how the findings were handled. For a finding you did not fix, the reason |
| 7 | Checklist | Check only what you have verified |

Write the body to a file, and open the PR with it.

```bash
git push -u origin HEAD
gh pr create --base develop --title "<type>: <what changes>" --body-file <path>
```

The base settings of this tool deny `git push` and `gh pr create` for Claude. Claude pushes the branch with `publish.sh push` and opens the PR with `publish.sh pr` of the `sandbox-allow` skill, which check the repository first ([Rules for Claude](../rules/sandbox.md)). When the script refuses, Claude goes on by the reason as those rules say: it fixes the body file, or calls the command through `run-approved.sh` and the user approves it. The user can also run the commands above.

## 4. After opening a PR

1. Wait for the five checks of CI (`base-branch` and the four of `test`). If one fails, read the log, fix the cause, and push to the same branch
2. Merge with a merge commit (`gh pr merge <number> --merge`). The other methods are turned off
3. Delete the branch after merging

## 5. PRs for releases and hotfixes

The steps are in [Release process](release.md). Only the following differs from sections 1 to 4.

| PR | Branch and base | What differs |
|---|---|---|
| Release | From `develop` to `main` | In the checks of section 2, use `origin/main` in place of `origin/develop`. The changes are already under the heading of the version in both changelogs. Open the PR with `--base main --head develop`. Do not delete `develop` after merging |
| Hotfix | From `fix/<slug>`, created from `main`, to `main` | In the checks of section 2, use `origin/main` in place of `origin/develop`. The fix is already under the heading of the version in both changelogs. Open the PR with `--base main` |
| Bringing a hotfix back | From `main` to `develop` | There is no new branch. The content has already been reviewed, so write in the body which version it brings back. Open the PR with `--base develop --head main`. Do not delete `main` after merging |
