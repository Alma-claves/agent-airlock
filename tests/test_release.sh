# Check the version number, the CHANGELOG, and tools/release.sh. Uses a temporary copy of the repository. Loaded by
# tests/run.sh.

RELEASE_WORK=$(mktemp -d "${TMPDIR:-/tmp}/release-test.XXXXXX")

release_copy_repo() {
    RELEASE_REPO="$RELEASE_WORK/repo$1"
    mkdir -p "$RELEASE_REPO"
    cp -R install.sh VERSION CHANGELOG.md tools config skills rules lib docs "$RELEASE_REPO/"
}

release_run() {
    "$TEST_SHELL" "$RELEASE_REPO/tools/release.sh" "$@"
}

# The version and the CHANGELOG of the current repository match.
assert_eq "VERSION: is one line of X.Y.Z" 1 "$(grep -cE '^[0-9]+\.[0-9]+\.[0-9]+$' VERSION)"
assert_eq "VERSION: has no other lines" 1 "$(wc -l < VERSION | tr -d ' ')"
assert_eq "CHANGELOG: has one heading for unreleased changes" 1 "$(grep -c '^## Unreleased$' CHANGELOG.md)"
assert_eq "CHANGELOG (Japanese version): has one heading for unreleased changes" 1 "$(grep -c '^## 未リリース$' docs/ja/CHANGELOG.md)"
sh tools/release.sh check-tag "v$(cat VERSION)" >/dev/null
assert_eq "check-tag: passes the tag of the current VERSION" 0 "$?"

# The CI definitions. Pin outside Actions to a commit, and do not put the values of expressions directly in scripts.
assert_empty "CI: pins outside Actions to a commit" \
    "$(grep -hE '^ *-? *uses:' .github/workflows/*.yml | grep -v 'uses: \./' | grep -vE 'uses: [a-z-]+/[a-z-]+@[0-9a-f]{40} # v[0-9.]+$')"
assert_empty "CI: no expressions in run lines" "$(grep -nE 'run:.*\$\{\{' .github/workflows/*.yml)"
for workflow in test base-branch release; do
    assert_contains "CI: the default permissions of ${workflow}.yml are read-only" "$(cat ".github/workflows/$workflow.yml" 2>/dev/null)" "
permissions:
  contents: read
"
done
assert_eq "CI: write permission in one place only" 1 "$(cat .github/workflows/*.yml | grep -c ': write')"

# prepare and notes.
release_copy_repo 1
cat > "$RELEASE_REPO/CHANGELOG.md" <<'TEXT'
# Changelog

## Unreleased

### Added

- A new feature

## 0.1.0 - 2026-12-06

- First version
TEXT
sed -e 's/^## Unreleased$/## 未リリース/' "$RELEASE_REPO/CHANGELOG.md" > "$RELEASE_REPO/docs/ja/CHANGELOG.md"
printf '0.1.0\n' > "$RELEASE_REPO/VERSION"
for bad in "" 1.2 v0.2.0 0.2.0-rc1 00.2.0 0.1.0 0.0.9; do
    release_run prepare "$bad" >/dev/null 2>&1
    if [ "$?" -ne 0 ]; then pass; else fail "prepare: refuses an invalid number [$bad]"; fi
done
assert_eq "prepare: does not change VERSION when it refuses" 0.1.0 "$(cat "$RELEASE_REPO/VERSION")"
output=$(release_run prepare 0.10.0)
assert_eq "prepare: succeeds" 0 "$?"
assert_contains "prepare: shows the versions before and after" "$output" "0.1.0 -> 0.10.0"
assert_eq "prepare: changes VERSION" 0.10.0 "$(cat "$RELEASE_REPO/VERSION")"
assert_contains "prepare: adds the date to the version heading" "$(cat "$RELEASE_REPO/CHANGELOG.md")" "## 0.10.0 - $(date +%F)"
assert_eq "prepare: keeps the heading for unreleased changes" 1 "$(grep -c '^## Unreleased$' "$RELEASE_REPO/CHANGELOG.md")"
assert_contains "prepare: adds the version heading to the Japanese version too" "$(cat "$RELEASE_REPO/docs/ja/CHANGELOG.md")" "## 未リリース

## 0.10.0 - $(date +%F)"
assert_eq "notes: prints only the content of that version" "### Added

- A new feature" "$(release_run notes 0.10.0)"
assert_eq "notes: can print the content of an earlier version too" "- First version" "$(release_run notes 0.1.0)"
release_run notes 0.1 >/dev/null 2>&1
assert_eq "notes: does not match part of a number" 1 "$?"
# When it fails partway, it changes none of the 3 files and leaves no temporary files.
release_state() {
    cat "$RELEASE_REPO/VERSION" "$RELEASE_REPO/CHANGELOG.md" "$RELEASE_REPO/docs/ja/CHANGELOG.md"
    find "$RELEASE_REPO" -name '*.new'
}
cp "$RELEASE_REPO/CHANGELOG.md" "$RELEASE_WORK/released.md"
sed 's/^## Unreleased$/## Unreleased\
\
- Another feature/' "$RELEASE_WORK/released.md" > "$RELEASE_REPO/CHANGELOG.md"
before=$(release_state)
release_run prepare 0.11.0 >/dev/null 2>&1
assert_eq "prepare: exit code 1 when the Japanese version has no unreleased content" 1 "$?"
assert_eq "prepare: changes nothing when the Japanese version has no content" "$before" "$(release_state)"
cp "$RELEASE_REPO/docs/ja/CHANGELOG.md" "$RELEASE_WORK/released.ja.md"
sed 's/^## 未リリース$/## 未リリース\
\
- Another feature/' "$RELEASE_WORK/released.ja.md" > "$RELEASE_REPO/docs/ja/CHANGELOG.md"
before=$(release_state)
chmod 555 "$RELEASE_REPO/docs/ja"
release_run prepare 0.11.0 >/dev/null 2>&1
assert_eq "prepare: exit code 1 when the Japanese version cannot be written" 1 "$?"
chmod 755 "$RELEASE_REPO/docs/ja"
assert_eq "prepare: changes nothing when the Japanese version cannot be written" "$before" "$(release_state)"
cp "$RELEASE_WORK/released.md" "$RELEASE_REPO/CHANGELOG.md"
cp "$RELEASE_WORK/released.ja.md" "$RELEASE_REPO/docs/ja/CHANGELOG.md"
release_run prepare 0.11.0 >/dev/null 2>&1
assert_eq "prepare: exit code 1 when there is no unreleased content" 1 "$?"
assert_eq "prepare: does not change VERSION when there is no content" 0.10.0 "$(cat "$RELEASE_REPO/VERSION")"
release_run check-tag v0.10.0 >/dev/null
assert_eq "check-tag: exit code 0 when it matches" 0 "$?"
for bad in v0.1.0 0.10.0 v0.10.0-rc1; do
    release_run check-tag "$bad" >/dev/null 2>&1
    assert_eq "check-tag: exit code 1 when it does not match [$bad]" 1 "$?"
done
release_run >/dev/null 2>&1
assert_eq "usage: exit code 2 without a command" 2 "$?"

# install.sh: showing and recording the version.
release_install() {
    "$TEST_SHELL" "$RELEASE_REPO/install.sh" --home "$RELEASE_HOME" --os Linux "$@"
}
release_version() {
    release_install --version | sed -n "s/^$1: //p"
}
release_git() {
    git -C "$RELEASE_REPO" -c user.name=test -c user.email=test@example.com -c commit.gpgsign=false -c tag.gpgsign=false "$@"
}
release_copy_repo 2
RELEASE_HOME="$RELEASE_WORK/home2"
RELEASE_MANIFEST="$RELEASE_HOME/.claude/agent-airlock.manifest.json"
mkdir -p "$RELEASE_HOME"
printf '0.3.0\n' > "$RELEASE_REPO/VERSION"
assert_eq "--version: the value of VERSION when not a git repository" 0.3.0 "$(release_version version)"
assert_eq "--version: none when not installed" none "$(release_version installed)"
if [ -e "$RELEASE_HOME/.claude" ]; then fail "--version: writes nothing"; else pass; fi
output=$(release_install)
assert_contains "install: shows the version" "$output" "Install agent-airlock 0.3.0"
assert_eq "install: records the version in the manifest" 0.3.0 "$(jq -r .version "$RELEASE_MANIFEST")"
assert_eq "--version: shows the installed version" 0.3.0 "$(release_version installed)"
before=$(cat "$RELEASE_MANIFEST")
release_install >/dev/null
assert_eq "rerun: does not change the manifest for the same version" "$before" "$(cat "$RELEASE_MANIFEST")"
printf '0.4.0\n' > "$RELEASE_REPO/VERSION"
release_install >/dev/null
assert_eq "update: changes the version in the manifest" 0.4.0 "$(jq -r .version "$RELEASE_MANIFEST")"
jq 'del(.version)' "$RELEASE_MANIFEST" > "$RELEASE_WORK/manifest.json"
cp "$RELEASE_WORK/manifest.json" "$RELEASE_MANIFEST"
assert_eq "--version: unknown for a manifest without a version" unknown "$(release_version installed)"
chmod 000 "$RELEASE_HOME/.claude"
assert_eq "--version: unknown, not none, when the manifest cannot be read" unknown "$(release_version installed)"
chmod 755 "$RELEASE_HOME/.claude"
release_install --uninstall >/dev/null
assert_eq "uninstall: works with a manifest without a version" 0 "$?"

# Show only a commit with a version tag as a released version.
git init -q "$RELEASE_REPO"
release_git add -A
release_git commit -q -m first
short=$(release_git rev-parse --short HEAD)
assert_eq "git: adds the commit when there is no tag" "0.4.0+$short" "$(release_version version)"
release_git tag -a v0.4.0 -m v0.4.0
assert_eq "git: only the number when tagged" 0.4.0 "$(release_version version)"
printf '\n' >> "$RELEASE_REPO/CHANGELOG.md"
assert_eq "git: shows uncommitted changes" "0.4.0+$short.dirty" "$(release_version version)"
release_git commit -q -a -m second
assert_eq "git: not only the number for a commit after the tag" "0.4.0+$(release_git rev-parse --short HEAD)" "$(release_version version)"
rm "$RELEASE_REPO/VERSION"
release_install --dry-run >/dev/null 2>&1
assert_eq "VERSION: exit code 2 when missing" 2 "$?"

rm -rf "$RELEASE_WORK"
