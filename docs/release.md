# Release process

- For: people who change this repository and people who make releases
- Covers: the roles of the branches, recording changes, version numbers, the steps to make a release, GitHub settings

## 1. Branches and tags

| Place | Role | What goes in |
|---|---|---|
| `main` | Released content. This is what users get with `git clone` and `git pull`. It is the default branch on GitHub | Only release PRs from `develop` and hotfix PRs (`fix/`) |
| `develop` | Collects the changes for the next version | Everyday PRs |
| `vX.Y.Z` tags | Fix a version | Put on a commit of `main` |

Because the default branch is `main`, the base of a new PR starts as `main`. For everyday PRs, change it to `develop`. CI (`base-branch`) stops any PR to `main` that does not come from `develop` or `fix/`.

## 2. Everyday changes

1. Create a `<type>/<slug>` branch from `develop`
2. If a change matters to users, add one line for it under "Unreleased" in `CHANGELOG.md` in the same PR. Use the headings `### Added`, `### Changed`, and `### Fixed`. If users have to do something when they update, write it in that line
3. Open a PR to `develop`, following [Contributing](CONTRIBUTING.md). CI (`test`) runs all the tests on macOS and Linux
4. When you change a document, a skill, or the rules, make the same change in its Japanese version (`README.ja.md` or `docs/ja/`) in the same PR. `tests/test_translations.sh` fails when the headings, tables, commands, or code words differ

## 3. Version numbers

| Change | Number to raise (before `1.0.0`) |
|---|---|
| A new feature, or a change to existing behavior or setting values | `0.X.0` |
| Fixes only | `0.x.Y` |

## 4. Make a release

Changes are released together. The example uses `0.2.0`.

1. Create the branch `chore/release-0.2.0` from `develop` and run the following. `VERSION` changes, and the content under "Unreleased" in the CHANGELOG becomes version `0.2.0`

   ```bash
   sh tools/release.sh prepare 0.2.0
   ```

2. Read the CHANGELOG again, commit with `chore: release v0.2.0`, and open and merge a PR to `develop`
3. Open a PR from `develop` to `main` and merge it with **Create a merge commit**. Do not use squash or rebase. They split the histories of `main` and `develop`, and the same changes would conflict in the next version
4. Tag the tip of `main` and push the tag

   ```bash
   git fetch origin
   git tag -a v0.2.0 -m v0.2.0 origin/main
   git push origin v0.2.0
   ```

5. CI (`release`) checks that the tag, `VERSION`, and the CHANGELOG match, that the tag is on `main`, and that all the tests pass. It then creates a GitHub release with the content of the CHANGELOG

If CI fails, no release is created. If the failure was temporary, run it again from the Actions page. If the content was wrong, do not move the tag. Release the fix as the next version number.

## 5. Hotfixes

Use this when a fix cannot wait for the next version, such as a security fix.

1. Create a `fix/<slug>` branch from `main`, and write the fix and its line under "Unreleased" in both changelogs
2. On the same branch, run `sh tools/release.sh prepare 0.2.1`, open a PR to `main`, and merge it with a merge commit
3. Tag and push as in step 4 of section 4
4. Open a PR from `main` to `develop` and merge it with a merge commit. If either of the two changelogs conflicts, keep the "Unreleased" content of `develop` at the top and put the hotfix version below it

## 6. GitHub settings

Set these once in the Settings of the repository.

| Target | Setting |
|---|---|
| Protection of `main` and `develop` (Rules → Rulesets) | Require a PR, and allow only merge commits. Block force pushes and deletion |
| Required checks | For both `main` and `develop`: `base-branch`, `test (ubuntu-latest, /bin/sh)`, `test (ubuntu-latest, /bin/dash)`, `test (macos-latest, /bin/sh)`, and `test (macos-latest, /bin/dash)`. You can select a check after CI has run once |
| Protection of `v*` tags | Block updates and deletion |
| Pull Requests | Turn on Allow merge commits |
