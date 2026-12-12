#!/bin/sh
# Claude Code のサンドボックスの構成を、ユーザー設定（~/.claude）に導入する。解除もできる。
#
# 使い方:
#   sh install.sh [--profile NAME[,NAME...]] [--dry-run] [--adopt]
#   sh install.sh --uninstall [--dry-run] [--adopt]
#   sh install.sh --list-profiles
#   sh install.sh --version
#
# オプション:
#   --profile NAME   追加分を選ぶ。繰り返しても、「,」で区切ってもよい。同梱のもの（config/profiles）と、
#                    自作のもの（~/.claude/agent-airlock/profiles。スキル airlock-profile で作る）を選べる
#   --uninstall      このツールが加えた値だけを設定から除き、スキルとルールを消す
#   --adopt          台帳のない以前の導入を取り込む。取り込む値は --dry-run で確かめる
#   --dry-run        変更の内容を表示し、何も書き込まない
#   --list-profiles  選べるプロファイルを表示する
#   --version        このリポジトリの版と、導入済みの版を表示する
#   --home PATH      導入先のホームディレクトリ。既定は $HOME
#   --os NAME        OS の名前（Darwin、Linux など）。既定は uname -s の結果
#
# このツールが加えた値は、台帳（~/.claude/agent-airlock.manifest.json）に記録する。
# 導入し直すと、台帳にあり今回の構成にない値を除く。利用者が加えた値と、書き換えた値には触れない。
# 値が食い違う項目があるとき、台帳を読めないときは、何も書き込まずに終了する。
# 終了コード: 0 成功、1 導入できない状態、2 使い方の誤りか、必要な道具がない
set -u

ROOT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
. "$ROOT_DIR/skills/sandbox-allow/scripts/lib.sh"

MANAGED_MARKER=.agent-airlock-managed
PROFILES_DIR="$ROOT_DIR/config/profiles"
LEGACY_FILE="$ROOT_DIR/config/legacy.json"
VERSION_FILE="$ROOT_DIR/VERSION"
OWNERSHIP_DEFS=$(cat "$ROOT_DIR/lib/ownership.jq") || { printf '%s\n' "error: cannot read lib/ownership.jq" >&2; exit 2; }

# 現在の設定に標準の設定を重ねる。既存の値と順序を保ち、配列には足りない要素だけを追加する。
MERGE_DEFS='
  def union($a; $b): $a + ($b | map(select(. as $item | any($a[]; . == $item) | not)));
  def deep($a; $b):
    if $a == null then $b
    elif ($a | type) == "object" and ($b | type) == "object" then
      reduce ($b | keys_unsorted[]) as $key ($a; .[$key] = deep($a[$key]; $b[$key]))
    elif ($a | type) == "array" and ($b | type) == "array" then union($a; $b)
    else $a
    end;
  def conflicts($a; $b; $path):
    if $a == null then empty
    elif ($a | type) == "object" and ($b | type) == "object" then
      $b | keys_unsorted[] as $key | conflicts($a[$key]; $b[$key]; $path + [$key])
    elif ($a | type) == "array" and ($b | type) == "array" then
      $b[] | select(type == "object" and (has("path") or has("name"))) as $item
      | $a[] | select(type == "object" and .path == $item.path and .name == $item.name and . != $item)
      | "\($path | join(".")): \(.path // .name) (current: \(tojson), expected: \($item | tojson))"
    elif $a == $b then empty
    else "\($path | join(".")): current \($a | tojson), expected \($b | tojson)"
    end;
'

usage_error() {
    sa_die "$1" 2
}

# このリポジトリの版を出す。版のタグ（v と VERSION）が今のコミットになければ、開発中のものとしてコミットを付ける。
# GIT_DIR などの環境変数が別のリポジトリを指していても読まないよう、サブシェルの中で外す。
source_version() (
    unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
    number=$(cat "$VERSION_FILE" 2>/dev/null) && [ -n "$number" ] || sa_die "cannot read VERSION" 2
    if [ ! -e "$ROOT_DIR/.git" ]; then
        printf '%s' "$number"
        return
    fi
    if ! commit=$(git -C "$ROOT_DIR" rev-parse HEAD 2>/dev/null) \
        || ! short=$(git -C "$ROOT_DIR" rev-parse --short HEAD 2>/dev/null); then
        printf '%s+unknown' "$number"
        return
    fi
    tagged=$(git -C "$ROOT_DIR" rev-parse -q --verify "refs/tags/v$number^{commit}" 2>/dev/null) || tagged=""
    dirty=""
    git -C "$ROOT_DIR" diff --quiet HEAD -- 2>/dev/null || dirty=.dirty
    if [ "$tagged" = "$commit" ] && [ -z "$dirty" ]; then
        printf '%s' "$number"
    else
        printf '%s+%s%s' "$number" "$short" "$dirty"
    fi
)

# 台帳に記録された、導入済みの版を出す。サンドボックスの中などで台帳を見られないときは、[ -e ] がないときと同じ
# 結果になるため、ls のエラーの文で見分け、ないと確かめられたときだけ「なし」にする。
installed_version() {
    _manifest="$HOME_DIR/.claude/agent-airlock.manifest.json"
    if [ ! -e "$_manifest" ]; then
        case $(LC_ALL=C ls -d "$_manifest" 2>&1) in
            *"No such file"*) printf 'none' ;;
            *) printf 'unknown' ;;
        esac
        return
    fi
    _installed=$(jq -r '.version // empty' "$_manifest" 2>/dev/null) || _installed=""
    printf '%s' "${_installed:-unknown}"
}

list_profiles() {
    for file in "$PROFILES_DIR"/*.json; do
        name=${file##*/}
        printf '%s\n' "${name%.json}"
    done
    for file in "$USER_PROFILES_DIR"/*.json; do
        [ -f "$file" ] || continue
        name=${file##*/}
        printf '%s\n' "${name%.json} (own)"
    done
}

# 名前からプロファイルのファイルのパスを出す。同梱と自作の両方にある名前と、どちらにもない名前では止める。
profile_path() {
    if [ -f "$PROFILES_DIR/$1.json" ]; then
        [ ! -e "$USER_PROFILES_DIR/$1.json" ] || usage_error "both a bundled profile and your own are named $1 (rename $USER_PROFILES_DIR/$1.json)"
        printf '%s' "$PROFILES_DIR/$1.json"
    elif [ -f "$USER_PROFILES_DIR/$1.json" ]; then
        printf '%s' "$USER_PROFILES_DIR/$1.json"
    else
        usage_error "no such profile: $1 (see --list-profiles)"
    fi
}

# 選んだプロファイルがあることを確かめ、自作のものは、重ねる前に中身を検査する。
check_profiles() {
    for name in $PROFILES; do
        path=$(profile_path "$name") || exit 2
        [ "$path" = "$USER_PROFILES_DIR/$name.json" ] || continue
        if ! report=$("${SA_SHELL:-/bin/sh}" "$ROOT_DIR/skills/airlock-profile/scripts/profile.sh" check "$path" --home "$HOME_DIR" 2>&1); then
            printf '%s\n' "$report" >&2
            sa_die "your profile $name has values that cannot be installed. Nothing was changed"
        fi
        printf '%s\n' "$report" | sed -n "s/^confirm: /  $name: /p" >> "$WORK_DIR/confirm"
    done
}

add_profiles() {
    # 「,」で区切られた名前を検査して PROFILES に追加する。
    remaining=$1,
    while [ -n "$remaining" ]; do
        name=${remaining%%,*}
        remaining=${remaining#*,}
        case "$name" in
            "" | *[!a-z0-9-]*) usage_error "invalid profile name: $name" ;;
        esac
        add_profile "$name"
    done
}

# 同じ名前は 1 回だけ使う。
add_profile() {
    case " $PROFILES " in
        *" $1 "*) ;;
        *) PROFILES="$PROFILES $1" ;;
    esac
}

parse_options() {
    while [ $# -gt 0 ]; do
        case "$1" in
            --profile | --home | --os)
                [ $# -ge 2 ] || usage_error "$1 needs a value"
                case "$1" in
                    --profile) add_profiles "$2" ;;
                    --home) HOME_DIR=$2 ;;
                    --os) OS_NAME=$2 ;;
                esac
                shift 2
                ;;
            --dry-run) DRY_RUN=1; shift ;;
            --uninstall) UNINSTALL=1; shift ;;
            --adopt) ADOPT=1; shift ;;
            --list-profiles) LIST_PROFILES=1; shift ;;
            --version) SHOW_VERSION=1; shift ;;
            *) usage_error "unknown argument: $1" ;;
        esac
    done
    if [ "$UNINSTALL" -eq 1 ] && [ -n "$PROFILES" ]; then
        usage_error "--uninstall and --profile cannot be used together"
    fi
}

require_jq() {
    command -v jq >/dev/null 2>&1 && return 0
    sa_die "jq was not found. It comes with macOS 15 and later. On older macOS run brew install jq; on Linux run apt install jq or similar" 2
}

# 標準と、選んだプロファイルを 1 つの JSON にする。
build_desired() {
    if [ "$OS_NAME" = Darwin ]; then
        add_profile macos
    fi
    set -- "$ROOT_DIR/config/base.json"
    for name in $PROFILES; do
        path=$(profile_path "$name") || exit 2
        set -- "$@" "$path"
    done
    jq -s --arg os "$OS_NAME" "$MERGE_DEFS"'
      reduce .[] as $item ({}; deep(.; $item))
      | if $os == "Darwin" then . else
          walk(if type == "array" then map(select((type == "string" and startswith("~/Library/")) | not)) else . end)
        end' "$@" > "$DESIRED"
}

read_current() {
    if [ -e "$SETTINGS" ]; then
        jq -e 'type == "object"' "$SETTINGS" >/dev/null 2>&1 \
            || sa_die "$SETTINGS is not a JSON object. Check its content"
        jq . "$SETTINGS" > "$CURRENT"
    else
        printf '{}\n' > "$CURRENT"
    fi
}

has_marker() {
    [ -f "$SKILL_DESTINATION/$MANAGED_MARKER" ] || [ -f "$ONBOARD_DESTINATION/$MANAGED_MARKER" ] \
        || [ -f "$PROFILE_DESTINATION/$MANAGED_MARKER" ] || [ -f "$RULE_DESTINATION/$MANAGED_MARKER" ]
}

# 台帳を読む。台帳がなく、以前の版の導入が見つかったときは、--adopt があるときだけ取り込む。
read_manifest() {
    MANIFEST_EXISTED=no
    if [ -e "$MANIFEST" ] || [ -L "$MANIFEST" ]; then
        jq -e "$OWNERSHIP_DEFS"' valid_manifest' "$MANIFEST" >/dev/null 2>&1 \
            || sa_die "cannot read $MANIFEST as a manifest. Nothing was changed. Check its content"
        jq . "$MANIFEST" > "$OLD_MANIFEST"
        MANIFEST_EXISTED=yes
        [ "$ADOPT" -eq 1 ] && printf 'Warning: --adopt is ignored because a manifest already exists.\n'
        return 0
    fi
    if has_marker; then
        if [ "$ADOPT" -ne 1 ]; then
            sa_die "an earlier install was found without a manifest, so this tool cannot tell which values it added. Nothing was changed. Check the values with sh install.sh --adopt --dry-run, then run with --adopt"
        fi
        # 取り込みの候補は、選んだプロファイルによらず、このツールが加えうるすべての値とする。
        jq -s . "$ROOT_DIR/config/base.json" "$PROFILES_DIR"/*.json "$LEGACY_FILE" > "$WORK_DIR/sources" \
            || sa_die "cannot read the values to adopt"
        jq -n --slurpfile current "$CURRENT" --slurpfile sources "$WORK_DIR/sources" \
            "$OWNERSHIP_DEFS"' adopt($current[0]; $sources[0])' > "$OLD_MANIFEST"
        jq -r "$OWNERSHIP_DEFS"' .values[] | "  \(entry_text(.))"' "$OLD_MANIFEST" > "$WORK_DIR/adopted"
        return 0
    fi
    if [ "$UNINSTALL" -eq 1 ]; then
        sa_die "there is no manifest, so this tool cannot tell which values to remove. Nothing was changed"
    fi
    printf '%s\n' '{"v":1,"profiles":[],"values":[],"containers":[]}' > "$OLD_MANIFEST"
}

# 台帳にあり、今回の構成にない値を除く。
prune_settings() {
    jq -n --slurpfile current "$CURRENT" --slurpfile desired "$DESIRED" --slurpfile manifest "$OLD_MANIFEST" \
        "$OWNERSHIP_DEFS"' prune($current[0]; $desired[0]; $manifest[0].values; $manifest[0].containers)' > "$PRUNED"
    jq '.settings' "$PRUNED" > "$CLEAN"
    jq -r "$OWNERSHIP_DEFS"' .changed[] | "Kept: \(path_text(.path)) (you changed it, so this tool no longer manages it)"' "$PRUNED" >&2
}

stop_on_conflicts() {
    found=$(jq -r -n --slurpfile current "$CLEAN" --slurpfile desired "$DESIRED" "$MERGE_DEFS"'
      conflicts($current[0]; $desired[0]; [])')
    [ -z "$found" ] && return 0
    printf '%s\n' "error: these settings differ from the values this tool needs. Nothing was changed. Check them and run this again." >&2
    printf '%s\n' "$found" | sed 's/^/  /' >&2
    exit 1
}

# 導入先がこのツールの置いたものでなければ止める。
check_destination() {
    [ -e "$1" ] || [ -L "$1" ] || return 0
    if [ -L "$1" ] || [ ! -f "$1/$MANAGED_MARKER" ]; then
        sa_die "$1 was not installed by this tool. Move or delete it, then run this again"
    fi
}

merge_settings() {
    jq -n --slurpfile current "$CLEAN" --slurpfile desired "$DESIRED" "$MERGE_DEFS"'
      deep($current[0]; $desired[0])' > "$MERGED"
}

build_manifest() {
    profiles_json=$(printf '%s\n' $PROFILES | jq -R . | jq -s 'map(select(length > 0))')
    jq -n --slurpfile clean "$CLEAN" --slurpfile merged "$MERGED" --slurpfile desired "$DESIRED" \
        --slurpfile pruned "$PRUNED" --slurpfile manifest "$OLD_MANIFEST" --argjson profiles "$profiles_json" \
        --arg version "$SOURCE_VERSION" \
        "$OWNERSHIP_DEFS"' next_manifest($clean[0]; $merged[0]; $desired[0]; $pruned[0].kept; $manifest[0].containers; $profiles)
          | .version = $version' \
        > "$NEW_MANIFEST"
}

# --- 表示 -------------------------------------------------------------------------------------

# 第 1 引数の見出しを出す。--dry-run のときは、書き込まないことを添える。
print_title() {
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '%s (dry run: nothing will be written)\n' "$1"
    else
        printf '%s\n' "$1"
    fi
}

# 第 1 引数の見出しと、第 2 引数の場所を出す。
print_section() {
    printf '\n%s  %s\n' "$1" "$2"
}

print_profiles() {
    labels=""
    for name in $PROFILES; do
        label=$name
        [ -f "$PROFILES_DIR/$name.json" ] || label="$name (own)"
        labels="$labels${labels:+, }$label"
    done
    printf 'Profiles: %s\n' "${labels:-none}"
    if [ -s "$WORK_DIR/confirm" ]; then
        printf '\nCheck these values of your own profiles:\n'
        cat "$WORK_DIR/confirm"
    fi
}

# 取り込む値（--adopt）を示す。--dry-run ではすべてを、実行したときは件数だけを出す。
print_adopted() {
    [ -s "$WORK_DIR/adopted" ] || return 0
    print_section "Adopted" "existing values this tool will manage from now on"
    if [ "$DRY_RUN" -eq 1 ]; then
        cat "$WORK_DIR/adopted"
    else
        printf '  %s values\n' "$(wc -l < "$WORK_DIR/adopted" | tr -d ' ')"
    fi
}

# 変更の前の設定（CURRENT）と、第 1 引数の変更の後の設定を項目ごとに比べて示す。--dry-run では変わる値をすべて、
# 実行したときは件数だけを出す。
print_changes() {
    print_section "Settings" "$SETTINGS"
    jq -r -n --slurpfile before "$CURRENT" --slurpfile after "$1" --argjson full "$DRY_RUN" "$OWNERSHIP_DEFS"'
      def value_text($entry):
        (if is_element($entry) then $entry.element else $entry.value end)
        | if type == "string" and (test("[[:cntrl:]]") | not) then . else tojson end;
      entries_of($before[0]) as $old
      | entries_of($after[0]) as $new
      | ([$old[] | select(. as $entry | contains_entry($new; $entry) | not) | {sign: "-", entry: .}]
         + [$new[] | select(. as $entry | contains_entry($old; $entry) | not) | {sign: "+", entry: .}]) as $changes
      | def count($group; $sign; $word):
          ([$group[] | select(.sign == $sign)] | length) as $n | if $n > 0 then "\($n) \($word)" else empty end;
        if ($changes | length) == 0 then "  No changes"
        else
          (reduce ($changes[] | .entry.path) as $path ([]; if any(.[]; . == $path) then . else . + [$path] end))[] as $path
          | [$changes[] | select(.entry.path == $path)] as $group
          | if $full == 1 then "  \(path_text($path))", ($group[] | "    \(.sign) \(value_text(.entry))")
            else "  \(path_text($path)): " + ([count($group; "+"; "added"), count($group; "-"; "removed")] | join(", "))
            end
        end'
}

# MCP のフック（mcp-allow-hook.sh）は、ユーザー設定か管理設定の permissions.allow にないツールを止める。
# 導入すると、今使っている MCP のツールも allow に挙げるまで止まるため、導入のたびに知らせる。
notice_mcp_hook() {
    printf 'Note: MCP tools stay blocked until you allow them. See docs/allowance-flow.md, section 7.\n'
}

warn_ask_rules() {
    count=$(jq '.permissions.ask // [] | length' "$CURRENT")
    if [ "$count" -gt 0 ]; then
        printf 'Warning: permissions.ask has %s rule(s). Move each one to allow or deny.\n' "$count"
    fi
}

# 設定を書き込む。台帳の書き込みに失敗したときに戻せるよう、書き込む前の状態を SETTINGS_RESTORE に残す。
write_settings() {
    mkdir -p "$HOME_DIR/.claude" || sa_die "cannot create $HOME_DIR/.claude"
    SETTINGS_RESTORE=""
    if [ -e "$SETTINGS" ]; then
        SETTINGS_TARGET=$(sa_resolve "$SETTINGS") || sa_die "cannot resolve the symlinks of $SETTINGS"
        backup=$(sa_backup "$SETTINGS_TARGET") || sa_die "cannot back up $SETTINGS_TARGET"
        BACKUP=$backup
        cp -p "$SETTINGS_TARGET" "$WORK_DIR/restore" || sa_die "cannot copy $SETTINGS_TARGET"
        SETTINGS_RESTORE="$WORK_DIR/restore"
    else
        SETTINGS_TARGET=$SETTINGS
    fi
    sa_write_atomic "$SETTINGS_TARGET" "$1" || sa_die "cannot write to $SETTINGS_TARGET. Run this in your own terminal"
    if ! jq empty "$SETTINGS_TARGET" 2>/dev/null; then
        restore_settings
        sa_die "the write could not be verified, so the settings were restored"
    fi
}

restore_settings() {
    if [ -n "$SETTINGS_RESTORE" ]; then
        sa_write_atomic "$SETTINGS_TARGET" "$SETTINGS_RESTORE"
    else
        rm -f "$SETTINGS_TARGET"
    fi
}

# 台帳を書き込む。失敗したら、設定を書き込む前の状態に戻す。
write_manifest() {
    if sa_write_atomic "$MANIFEST" "$1" && jq -e "$OWNERSHIP_DEFS"' valid_manifest' "$MANIFEST" >/dev/null 2>&1; then
        return 0
    fi
    [ "$SETTINGS_WRITTEN" = yes ] && restore_settings
    sa_die "cannot write to $MANIFEST, so the settings were restored"
}

install_directory() {
    source_dir=$1
    destination=$2
    staging="$destination.new.$$"
    mkdir -p "$(dirname "$destination")" || sa_die "cannot create $(dirname "$destination")"
    rm -rf "$staging"
    cp -R "$source_dir" "$staging" || sa_die "cannot install $destination"
    : > "$staging/$MANAGED_MARKER"
    rm -rf "$destination"
    mv "$staging" "$destination" || sa_die "cannot install $destination"
}

# このツールが置いたフォルダを消して控える。--dry-run では、消さずに控えるだけにする。
remove_directory() {
    [ -e "$1" ] || [ -L "$1" ] || return 0
    if [ -L "$1" ] || [ ! -f "$1/$MANAGED_MARKER" ]; then
        printf 'Warning: %s was not installed by this tool, so it is kept.\n' "$1"
        return 0
    fi
    [ "$DRY_RUN" -eq 1 ] || rm -rf "$1" || sa_die "cannot delete $1"
    delete_note "$1"
}

same_json() {
    [ "$(jq -S -c . "$1")" = "$(jq -S -c . "$2")" ]
}

run_install() {
    SOURCE_VERSION=$(source_version) || exit 2
    check_profiles
    build_desired
    read_current
    check_destination "$SKILL_DESTINATION"
    check_destination "$ONBOARD_DESTINATION"
    check_destination "$PROFILE_DESTINATION"
    check_destination "$RULE_DESTINATION"
    read_manifest
    prune_settings
    stop_on_conflicts
    merge_settings
    build_manifest

    if cmp -s "$CURRENT" "$MERGED"; then CHANGED=no; else CHANGED=yes; fi
    MANIFEST_CHANGED=yes
    if [ "$MANIFEST_EXISTED" = yes ] && same_json "$OLD_MANIFEST" "$NEW_MANIFEST"; then MANIFEST_CHANGED=no; fi
    print_title "Install agent-airlock $SOURCE_VERSION"
    print_profiles
    if [ "$DRY_RUN" -eq 1 ]; then
        show_install
        printf '\nNext: run the same command without --dry-run.\n'
        return 0
    fi

    # スキルを置いてから設定を書く。設定のフックはスキルのスクリプトを呼ぶため、逆の順で配置が失敗すると、
    # スクリプトのないフックが設定に残る。
    install_directory "$ROOT_DIR/skills/sandbox-allow" "$SKILL_DESTINATION"
    install_directory "$ROOT_DIR/skills/mcp-onboard" "$ONBOARD_DESTINATION"
    install_directory "$ROOT_DIR/skills/airlock-profile" "$PROFILE_DESTINATION"
    install_directory "$ROOT_DIR/rules" "$RULE_DESTINATION"
    SETTINGS_WRITTEN=no
    if [ "$CHANGED" = yes ]; then
        write_settings "$MERGED"
        SETTINGS_WRITTEN=yes
    fi
    if [ "$MANIFEST_CHANGED" = yes ]; then
        write_manifest "$NEW_MANIFEST"
    fi
    show_install
    printf '\nDone. Restart Claude Code and check the Config tab of /sandbox.\n'
}

# 導入の結果（--dry-run では予定）を示す。書き込みが途中で失敗したときに済んだように見せないため、実行したときは
# 書き込みの後に呼ぶ。
show_install() {
    print_adopted
    print_changes "$MERGED"
    [ -z "$BACKUP" ] || printf '  Backup: %s\n' "$BACKUP"
    print_section "Files" "$HOME_DIR/.claude"
    printf '  %s\n' skills/sandbox-allow skills/mcp-onboard skills/airlock-profile rules/agent-airlock
    printf '\n'
    warn_ask_rules
    notice_mcp_hook
}

run_uninstall() {
    printf '{}\n' > "$DESIRED"
    read_current
    read_manifest
    prune_settings

    if cmp -s "$CURRENT" "$CLEAN"; then CHANGED=no; else CHANGED=yes; fi
    print_title "Uninstall agent-airlock"
    : > "$WORK_DIR/deleted"
    if [ "$DRY_RUN" -eq 1 ]; then
        [ "$MANIFEST_EXISTED" = yes ] && delete_note "$MANIFEST"
        for directory in "$SKILL_DESTINATION" "$ONBOARD_DESTINATION" "$PROFILE_DESTINATION" "$RULE_DESTINATION"; do
            remove_directory "$directory"
        done
        show_uninstall
        printf '\nNext: run the same command without --dry-run.\n'
        return 0
    fi

    SETTINGS_WRITTEN=no
    if [ "$CHANGED" = yes ]; then
        write_settings "$CLEAN"
        SETTINGS_WRITTEN=yes
    fi
    if [ "$MANIFEST_EXISTED" = yes ]; then
        rm -f "$MANIFEST" || sa_die "cannot delete $MANIFEST"
        delete_note "$MANIFEST"
    fi
    remove_directory "$SKILL_DESTINATION"
    remove_directory "$ONBOARD_DESTINATION"
    remove_directory "$PROFILE_DESTINATION"
    remove_directory "$RULE_DESTINATION"
    show_uninstall
    printf '\nDone. Restart Claude Code.\n'
}

# 消した（--dry-run では消す）場所を、~/.claude からのパスで控える。
delete_note() {
    printf '  - %s\n' "${1#"$HOME_DIR/.claude/"}" >> "$WORK_DIR/deleted"
}

# 解除の結果（--dry-run では予定）を示す。実行したときは、書き込みの後に呼ぶ。
show_uninstall() {
    print_adopted
    print_changes "$CLEAN"
    [ -z "$BACKUP" ] || printf '  Backup: %s\n' "$BACKUP"
    print_section "Files" "$HOME_DIR/.claude"
    if [ -s "$WORK_DIR/deleted" ]; then cat "$WORK_DIR/deleted"; else printf '  No changes\n'; fi
    # 自作のプロファイルは利用者が作ったものなので、消さずに場所を知らせる。
    [ ! -d "$USER_PROFILES_DIR" ] || printf '\nKept your own profiles: %s\n' "$USER_PROFILES_DIR"
}

main() {
    HOME_DIR=${HOME:-}
    OS_NAME=""
    PROFILES=""
    DRY_RUN=0
    UNINSTALL=0
    ADOPT=0
    LIST_PROFILES=0
    SHOW_VERSION=0
    BACKUP=""
    parse_options "$@"
    # パスを解決する処理は、相対パスを / からのパスとして読む。
    case $HOME_DIR in
        "" | /*) ;;
        *) HOME_DIR="$(pwd)/$HOME_DIR" ;;
    esac
    if [ "$SHOW_VERSION" -eq 1 ]; then
        SOURCE_VERSION=$(source_version) || exit 2
        sa_out version "$SOURCE_VERSION"
        sa_out installed "$(installed_version)"
        exit 0
    fi
    USER_PROFILES_DIR="$HOME_DIR/.claude/agent-airlock/profiles"
    if [ "$LIST_PROFILES" -eq 1 ]; then
        list_profiles
        exit 0
    fi
    require_jq
    # HOME が空だと、導入先が /.claude になる。
    { [ -n "$HOME_DIR" ] && [ -d "$HOME_DIR" ]; } || sa_die "HOME is empty or not a directory"

    OS_NAME=${OS_NAME:-$(uname -s)}
    SETTINGS="$HOME_DIR/.claude/settings.json"
    MANIFEST="$HOME_DIR/.claude/agent-airlock.manifest.json"
    SKILL_DESTINATION="$HOME_DIR/.claude/skills/sandbox-allow"
    ONBOARD_DESTINATION="$HOME_DIR/.claude/skills/mcp-onboard"
    PROFILE_DESTINATION="$HOME_DIR/.claude/skills/airlock-profile"
    RULE_DESTINATION="$HOME_DIR/.claude/rules/agent-airlock"
    WORK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/agent-airlock.XXXXXX") || sa_die "cannot create a temporary directory"
    trap 'rm -rf "$WORK_DIR"' EXIT
    DESIRED="$WORK_DIR/desired"
    CURRENT="$WORK_DIR/current"
    CLEAN="$WORK_DIR/clean"
    PRUNED="$WORK_DIR/pruned"
    MERGED="$WORK_DIR/merged"
    OLD_MANIFEST="$WORK_DIR/old-manifest"
    NEW_MANIFEST="$WORK_DIR/new-manifest"

    if [ "$UNINSTALL" -eq 1 ]; then
        run_uninstall
    else
        run_install
    fi
}

main "$@"
