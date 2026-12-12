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
Usage: sh tools/release.sh prepare X.Y.Z | notes X.Y.Z | check-tag vX.Y.Z" 2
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
    current=$(cat "$VERSION_FILE") || die "cannot read VERSION"
    is_newer "$1" "$current" || die "$1 is not newer than the current version (${current})"
    section "$UNRELEASED" >/dev/null || die "CHANGELOG has nothing under ${UNRELEASED}"
    day=$(date +%F) || die "cannot get the date"
    updated=$(awk -v title="## $UNRELEASED" -v release="## $1 - $day" '
        { print }
        $0 == title { print ""; print release }' "$CHANGELOG_FILE") || die "cannot read CHANGELOG"
    printf '%s\n' "$updated" > "$CHANGELOG_FILE" || die "cannot write to CHANGELOG"
    printf '%s\n' "$1" > "$VERSION_FILE" || die "cannot write to VERSION"
    printf 'version: %s -> %s\n' "$current" "$1"
}

check_tag() {
    version=$(cat "$VERSION_FILE") || die "cannot read VERSION"
    [ "$1" = "v$version" ] || die "tag $1 does not match VERSION (${version})"
    section "$version" >/dev/null || die "CHANGELOG has no entry for $version"
    printf 'tag: %s\n' "$1"
}

[ $# -eq 2 ] || usage_error "give one command and one value"
case "$1" in
    prepare | notes) is_version "$2" || die "write the version as X.Y.Z: $2" ;;
    check-tag) ;;
    *) usage_error "unknown command: $1" ;;
esac
case "$1" in
    prepare) prepare "$2" ;;
    notes) section "$2" || die "CHANGELOG has no entry for $2" ;;
    check-tag) check_tag "$2" ;;
esac
