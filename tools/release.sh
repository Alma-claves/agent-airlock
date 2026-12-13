#!/bin/sh
# Handle the version number (VERSION) and the changelog (CHANGELOG.md). The steps are defined in docs/release.md.
#
# Usage:
#   sh tools/release.sh prepare X.Y.Z     Set VERSION to X.Y.Z, and turn the unreleased changes in the English and
#                                         Japanese CHANGELOG into version X.Y.Z
#   sh tools/release.sh notes X.Y.Z       Print the entry for version X.Y.Z from CHANGELOG
#   sh tools/release.sh check-tag vX.Y.Z  Check that the tag matches VERSION and that CHANGELOG has an entry for that
#                                         version
#
# It does not commit, tag, or push.
# Exit codes: 0 success, 1 a check did not match or a write failed, 2 wrong usage
set -u

ROOT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P) || exit 2
VERSION_FILE="$ROOT_DIR/VERSION"
CHANGELOG_FILE="$ROOT_DIR/CHANGELOG.md"
UNRELEASED=Unreleased
JAPANESE_FILE="$ROOT_DIR/docs/ja/CHANGELOG.md"
JAPANESE_UNRELEASED=未リリース

die() {
    printf 'error: %s\n' "$1" >&2
    exit "${2:-1}"
}

usage_error() {
    die "$1
Usage: sh tools/release.sh prepare X.Y.Z | notes X.Y.Z | check-tag vX.Y.Z" 2
}

# Return true if the first argument is X.Y.Z (with no number of 2 or more digits that starts with 0).
is_version() {
    printf '%s\n' "$1" | grep -Eq '^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'
}

# Return true if the version in the first argument is newer than the version in the second argument.
is_newer() {
    awk -v a="$1" -v b="$2" 'BEGIN {
        split(a, x, "."); split(b, y, ".")
        for (i = 1; i <= 3; i++) if (x[i] + 0 != y[i] + 0) exit !(x[i] + 0 > y[i] + 0)
        exit 1
    }'
}

# Print the contents under the CHANGELOG heading in the first argument (the unreleased changes or a version number),
# without empty lines before and after. The second argument is the file. Without it, the English version is used.
section() {
    _body=$(awk -v title="$1" '
        /^## / { on = ($0 == "## " title || index($0, "## " title " - ") == 1); next }
        on && (started || NF) { started = 1; print }' "${2:-$CHANGELOG_FILE}") || return 1
    [ -n "$_body" ] || return 1
    printf '%s\n' "$_body"
}

# Print the CHANGELOG in the first argument with the version heading in the third argument added under the heading
# in the second argument.
with_release() {
    awk -v title="## $2" -v release="## $3" '
        { print }
        $0 == title { print ""; print release }' "$1"
}

prepare() {
    current=$(cat "$VERSION_FILE") || die "cannot read VERSION"
    is_newer "$1" "$current" || die "$1 is not newer than the current version (${current})"
    section "$UNRELEASED" >/dev/null || die "CHANGELOG has nothing under ${UNRELEASED}"
    section "$JAPANESE_UNRELEASED" "$JAPANESE_FILE" >/dev/null || die "docs/ja/CHANGELOG.md has no unreleased changes"
    day=$(date +%F) || die "cannot get the date"
    updated=$(with_release "$CHANGELOG_FILE" "$UNRELEASED" "$1 - $day") || die "cannot read CHANGELOG"
    japanese=$(with_release "$JAPANESE_FILE" "$JAPANESE_UNRELEASED" "$1 - $day") || die "cannot read docs/ja/CHANGELOG.md"
    # Replace the files only after all of them are written to temporary files, so that the new version is never
    # applied to only some of them.
    if ! printf '%s\n' "$updated" 2>/dev/null > "$CHANGELOG_FILE.new" \
        || ! printf '%s\n' "$japanese" 2>/dev/null > "$JAPANESE_FILE.new" \
        || ! printf '%s\n' "$1" 2>/dev/null > "$VERSION_FILE.new"; then
        rm -f "$CHANGELOG_FILE.new" "$JAPANESE_FILE.new" "$VERSION_FILE.new"
        die "cannot write the new files. Nothing was changed"
    fi
    for file in "$CHANGELOG_FILE" "$JAPANESE_FILE" "$VERSION_FILE"; do
        mv "$file.new" "$file" || die "cannot replace $file. Restore the files with git"
    done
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
