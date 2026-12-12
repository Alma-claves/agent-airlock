# 版の番号、CHANGELOG、tools/release.sh を検査する。リポジトリの一時的な写しを使う。tests/run.sh から読み込まれる。

RELEASE_WORK=$(mktemp -d "${TMPDIR:-/tmp}/release-test.XXXXXX")

release_copy_repo() {
    RELEASE_REPO="$RELEASE_WORK/repo$1"
    mkdir -p "$RELEASE_REPO"
    cp -R install.sh VERSION CHANGELOG.md tools config skills rules lib "$RELEASE_REPO/"
}

release_run() {
    "$TEST_SHELL" "$RELEASE_REPO/tools/release.sh" "$@"
}

# 今のリポジトリの版と CHANGELOG が合っている。
assert_eq "VERSION: X.Y.Z の 1 行である" 1 "$(grep -cE '^[0-9]+\.[0-9]+\.[0-9]+$' VERSION)"
assert_eq "VERSION: ほかの行がない" 1 "$(wc -l < VERSION | tr -d ' ')"
assert_eq "CHANGELOG: 未リリースの見出しが 1 つある" 1 "$(grep -c '^## 未リリース$' CHANGELOG.md)"
sh tools/release.sh check-tag "v$(cat VERSION)" >/dev/null
assert_eq "check-tag: 今の VERSION のタグを通す" 0 "$?"

# prepare と notes。
release_copy_repo 1
cat > "$RELEASE_REPO/CHANGELOG.md" <<'TEXT'
# 変更の記録

## 未リリース

### 追加

- 新しい機能

## 0.1.0 - 2026-12-06

- 最初の版
TEXT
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
assert_eq "prepare: 未リリースの見出しを残す" 1 "$(grep -c '^## 未リリース$' "$RELEASE_REPO/CHANGELOG.md")"
assert_eq "notes: その版の中身だけを出す" "### 追加

- 新しい機能" "$(release_run notes 0.10.0)"
assert_eq "notes: 前の版の中身も出せる" "- 最初の版" "$(release_run notes 0.1.0)"
release_run notes 0.1 >/dev/null 2>&1
assert_eq "notes: 番号の一部には一致しない" 1 "$?"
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

rm -rf "$RELEASE_WORK"
