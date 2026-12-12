# 版の番号、CHANGELOG、tools/release.sh を検査する。リポジトリの一時的な写しを使う。tests/run.sh から読み込まれる。

RELEASE_WORK=$(mktemp -d "${TMPDIR:-/tmp}/release-test.XXXXXX")

release_copy_repo() {
    RELEASE_REPO="$RELEASE_WORK/repo$1"
    mkdir -p "$RELEASE_REPO"
    cp -R install.sh VERSION CHANGELOG.md tools config skills rules lib docs "$RELEASE_REPO/"
}

release_run() {
    "$TEST_SHELL" "$RELEASE_REPO/tools/release.sh" "$@"
}

# 今のリポジトリの版と CHANGELOG が合っている。
assert_eq "VERSION: X.Y.Z の 1 行である" 1 "$(grep -cE '^[0-9]+\.[0-9]+\.[0-9]+$' VERSION)"
assert_eq "VERSION: ほかの行がない" 1 "$(wc -l < VERSION | tr -d ' ')"
assert_eq "CHANGELOG: リリースしていない変更の見出しが 1 つある" 1 "$(grep -c '^## Unreleased$' CHANGELOG.md)"
assert_eq "CHANGELOG（日本語版）: リリースしていない変更の見出しが 1 つある" 1 "$(grep -c '^## 未リリース$' docs/ja/CHANGELOG.md)"
sh tools/release.sh check-tag "v$(cat VERSION)" >/dev/null
assert_eq "check-tag: 今の VERSION のタグを通す" 0 "$?"

# CI の定義。外部の Action はコミットで固定し、式の値をスクリプトに直接埋め込まない。
assert_empty "CI: 外部の Action をコミットで固定する" \
    "$(grep -hE '^ *-? *uses:' .github/workflows/*.yml | grep -v 'uses: \./' | grep -vE 'uses: [a-z-]+/[a-z-]+@[0-9a-f]{40} # v[0-9.]+$')"
assert_empty "CI: run の行に式を埋め込まない" "$(grep -nE 'run:.*\$\{\{' .github/workflows/*.yml)"
for workflow in test base-branch release; do
    assert_contains "CI: ${workflow}.yml の既定の権限は読み取りだけ" "$(cat ".github/workflows/$workflow.yml" 2>/dev/null)" "
permissions:
  contents: read
"
done
assert_eq "CI: 書き込みの権限は 1 か所だけ" 1 "$(cat .github/workflows/*.yml | grep -c ': write')"

# prepare と notes。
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
    if [ "$?" -ne 0 ]; then pass; else fail "prepare: 使えない番号を断る [$bad]"; fi
done
assert_eq "prepare: 断ったときは VERSION を変えない" 0.1.0 "$(cat "$RELEASE_REPO/VERSION")"
output=$(release_run prepare 0.10.0)
assert_eq "prepare: 成功する" 0 "$?"
assert_contains "prepare: 前と後の版を示す" "$output" "0.1.0 -> 0.10.0"
assert_eq "prepare: VERSION を変える" 0.10.0 "$(cat "$RELEASE_REPO/VERSION")"
assert_contains "prepare: 版の見出しに日付を付ける" "$(cat "$RELEASE_REPO/CHANGELOG.md")" "## 0.10.0 - $(date +%F)"
assert_eq "prepare: リリースしていない変更の見出しを残す" 1 "$(grep -c '^## Unreleased$' "$RELEASE_REPO/CHANGELOG.md")"
assert_contains "prepare: 日本語版にも版の見出しを付ける" "$(cat "$RELEASE_REPO/docs/ja/CHANGELOG.md")" "## 未リリース

## 0.10.0 - $(date +%F)"
assert_eq "notes: その版の中身だけを出す" "### Added

- A new feature" "$(release_run notes 0.10.0)"
assert_eq "notes: 前の版の中身も出せる" "- First version" "$(release_run notes 0.1.0)"
release_run notes 0.1 >/dev/null 2>&1
assert_eq "notes: 番号の一部には一致しない" 1 "$?"
# 途中で失敗したときは、3 つのファイルのどれも変えず、一時ファイルも残さない。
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
assert_eq "prepare: 日本語版に未リリースの中身がなければ終了コード 1" 1 "$?"
assert_eq "prepare: 日本語版に中身がなければ何も変えない" "$before" "$(release_state)"
cp "$RELEASE_REPO/docs/ja/CHANGELOG.md" "$RELEASE_WORK/released.ja.md"
sed 's/^## 未リリース$/## 未リリース\
\
- 別の機能/' "$RELEASE_WORK/released.ja.md" > "$RELEASE_REPO/docs/ja/CHANGELOG.md"
before=$(release_state)
chmod 555 "$RELEASE_REPO/docs/ja"
release_run prepare 0.11.0 >/dev/null 2>&1
assert_eq "prepare: 日本語版に書き込めなければ終了コード 1" 1 "$?"
chmod 755 "$RELEASE_REPO/docs/ja"
assert_eq "prepare: 日本語版に書き込めなければ何も変えない" "$before" "$(release_state)"
cp "$RELEASE_WORK/released.md" "$RELEASE_REPO/CHANGELOG.md"
cp "$RELEASE_WORK/released.ja.md" "$RELEASE_REPO/docs/ja/CHANGELOG.md"
release_run prepare 0.11.0 >/dev/null 2>&1
assert_eq "prepare: 未リリースの中身がなければ終了コード 1" 1 "$?"
assert_eq "prepare: 中身がなければ VERSION を変えない" 0.10.0 "$(cat "$RELEASE_REPO/VERSION")"
release_run check-tag v0.10.0 >/dev/null
assert_eq "check-tag: 一致すれば終了コード 0" 0 "$?"
for bad in v0.1.0 0.10.0 v0.10.0-rc1; do
    release_run check-tag "$bad" >/dev/null 2>&1
    assert_eq "check-tag: 一致しなければ終了コード 1 [$bad]" 1 "$?"
done
release_run >/dev/null 2>&1
assert_eq "使い方: コマンドがなければ終了コード 2" 2 "$?"

# install.sh: 版の表示と記録。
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
assert_eq "--version: git のリポジトリでなければ VERSION の値" 0.3.0 "$(release_version version)"
assert_eq "--version: 導入していなければ none" none "$(release_version installed)"
if [ -e "$RELEASE_HOME/.claude" ]; then fail "--version: 何も書き込まない"; else pass; fi
output=$(release_install)
assert_contains "導入: 版を示す" "$output" "Install agent-airlock 0.3.0"
assert_eq "導入: 版を台帳に記録する" 0.3.0 "$(jq -r .version "$RELEASE_MANIFEST")"
assert_eq "--version: 導入済みの版を示す" 0.3.0 "$(release_version installed)"
before=$(cat "$RELEASE_MANIFEST")
release_install >/dev/null
assert_eq "再実行: 同じ版なら台帳を変えない" "$before" "$(cat "$RELEASE_MANIFEST")"
printf '0.4.0\n' > "$RELEASE_REPO/VERSION"
release_install >/dev/null
assert_eq "更新: 台帳の版を変える" 0.4.0 "$(jq -r .version "$RELEASE_MANIFEST")"
jq 'del(.version)' "$RELEASE_MANIFEST" > "$RELEASE_WORK/manifest.json"
cp "$RELEASE_WORK/manifest.json" "$RELEASE_MANIFEST"
assert_eq "--version: 版の記録がない台帳は unknown" unknown "$(release_version installed)"
chmod 000 "$RELEASE_HOME/.claude"
assert_eq "--version: 台帳を見られなければ none ではなく unknown" unknown "$(release_version installed)"
chmod 755 "$RELEASE_HOME/.claude"
release_install --uninstall >/dev/null
assert_eq "解除: 版の記録がない台帳でも解除できる" 0 "$?"

# 版のタグが付いたコミットだけを、リリース済みの版として示す。
git init -q "$RELEASE_REPO"
release_git add -A
release_git commit -q -m first
short=$(release_git rev-parse --short HEAD)
assert_eq "git: タグがなければコミットを付ける" "0.4.0+$short" "$(release_version version)"
release_git tag -a v0.4.0 -m v0.4.0
assert_eq "git: タグが付いていれば番号だけ" 0.4.0 "$(release_version version)"
printf '\n' >> "$RELEASE_REPO/CHANGELOG.md"
assert_eq "git: 未コミットの変更があれば示す" "0.4.0+$short.dirty" "$(release_version version)"
release_git commit -q -a -m second
assert_eq "git: タグより後のコミットは番号だけにしない" "0.4.0+$(release_git rev-parse --short HEAD)" "$(release_version version)"
rm "$RELEASE_REPO/VERSION"
release_install --dry-run >/dev/null 2>&1
assert_eq "VERSION がなければ終了コード 2" 2 "$?"

rm -rf "$RELEASE_WORK"
