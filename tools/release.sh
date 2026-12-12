#!/bin/sh
# 版の番号（VERSION）と変更の記録（CHANGELOG.md）を扱う。手順は docs/release.md に定める。
#
# 使い方:
#   sh tools/release.sh prepare X.Y.Z     VERSION を X.Y.Z にし、CHANGELOG の「未リリース」の中身を X.Y.Z の版にする
#   sh tools/release.sh notes X.Y.Z       CHANGELOG から、X.Y.Z の版の中身を出す
#   sh tools/release.sh check-tag vX.Y.Z  タグが VERSION と一致し、CHANGELOG にその版の中身があることを確かめる
#
# コミット、タグ付け、push は行わない。
# 終了コード: 0 成功、1 確かめた結果が合わない・書き込めない、2 使い方の誤り
set -u

ROOT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P) || exit 2
VERSION_FILE="$ROOT_DIR/VERSION"
CHANGELOG_FILE="$ROOT_DIR/CHANGELOG.md"
UNRELEASED=未リリース

die() {
    printf 'error: %s\n' "$1" >&2
    exit "${2:-1}"
}

usage_error() {
    die "$1
使い方: sh tools/release.sh prepare X.Y.Z | notes X.Y.Z | check-tag vX.Y.Z" 2
}

# 第 1 引数が X.Y.Z（0 で始まる 2 桁以上の数を含まない）なら真を返す。
is_version() {
    printf '%s\n' "$1" | grep -Eq '^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'
}

# 第 1 引数の版が、第 2 引数の版より新しければ真を返す。
is_newer() {
    awk -v a="$1" -v b="$2" 'BEGIN {
        split(a, x, "."); split(b, y, ".")
        for (i = 1; i <= 3; i++) if (x[i] + 0 != y[i] + 0) exit !(x[i] + 0 > y[i] + 0)
        exit 1
    }'
}

# CHANGELOG の、第 1 引数の見出し（「未リリース」か版の番号）の中身を出す。前後の空の行は除く。
section() {
    _body=$(awk -v title="$1" '
        /^## / { on = ($0 == "## " title || index($0, "## " title " - ") == 1); next }
        on && (started || NF) { started = 1; print }' "$CHANGELOG_FILE") || return 1
    [ -n "$_body" ] || return 1
    printf '%s\n' "$_body"
}

prepare() {
    current=$(cat "$VERSION_FILE") || die "VERSION を読めない"
    is_newer "$1" "$current" || die "$1 は今の版（${current}）より新しくない"
    section "$UNRELEASED" >/dev/null || die "CHANGELOG の「${UNRELEASED}」に中身がない"
    day=$(date +%F) || die "日付を取れない"
    updated=$(awk -v title="## $UNRELEASED" -v release="## $1 - $day" '
        { print }
        $0 == title { print ""; print release }' "$CHANGELOG_FILE") || die "CHANGELOG を読めない"
    printf '%s\n' "$updated" > "$CHANGELOG_FILE" || die "CHANGELOG に書き込めない"
    printf '%s\n' "$1" > "$VERSION_FILE" || die "VERSION に書き込めない"
    printf 'version: %s -> %s\n' "$current" "$1"
}

check_tag() {
    version=$(cat "$VERSION_FILE") || die "VERSION を読めない"
    [ "$1" = "v$version" ] || die "タグ $1 が VERSION（${version}）と合わない"
    section "$version" >/dev/null || die "CHANGELOG に $version の中身がない"
    printf 'tag: %s\n' "$1"
}

[ $# -eq 2 ] || usage_error "コマンドと値を 1 つずつ指定する"
case "$1" in
    prepare | notes) is_version "$2" || die "版の番号は X.Y.Z の形で書く: $2" ;;
    check-tag) ;;
    *) usage_error "不明なコマンド: $1" ;;
esac
case "$1" in
    prepare) prepare "$2" ;;
    notes) section "$2" || die "CHANGELOG に $2 の中身がない" ;;
    check-tag) check_tag "$2" ;;
esac
