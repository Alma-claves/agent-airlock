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
OWNERSHIP_DEFS=$(cat "$ROOT_DIR/lib/ownership.jq") || { printf '%s\n' "error: lib/ownership.jq を読めません" >&2; exit 2; }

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
      | "\($path | join(".")): \(.path // .name)（現在の値 \(tojson) / 標準の値 \($item | tojson)）"
    elif $a == $b then empty
    else "\($path | join(".")): 現在の値 \($a | tojson) / 標準の値 \($b | tojson)"
    end;
'

usage_error() {
    sa_die "$1" 2
}

# このリポジトリの版を出す。版のタグ（v と VERSION）が今のコミットになければ、開発中のものとしてコミットを付ける。
# GIT_DIR などの環境変数が別のリポジトリを指していても読まないよう、サブシェルの中で外す。
source_version() (
    unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
    number=$(cat "$VERSION_FILE" 2>/dev/null) && [ -n "$number" ] || sa_die "VERSION を読めません" 2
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
            *"No such file"*) printf 'なし' ;;
            *) printf '不明' ;;
        esac
        return
    fi
    _installed=$(jq -r '.version // empty' "$_manifest" 2>/dev/null) || _installed=""
    printf '%s' "${_installed:-不明}"
}

list_profiles() {
    for file in "$PROFILES_DIR"/*.json; do
        name=${file##*/}
        printf '%s\n' "${name%.json}"
    done
    for file in "$USER_PROFILES_DIR"/*.json; do
        [ -f "$file" ] || continue
        name=${file##*/}
        printf '%s\n' "${name%.json}（自作）"
    done
}

# 名前からプロファイルのファイルのパスを出す。同梱と自作の両方にある名前と、どちらにもない名前では止める。
profile_path() {
    if [ -f "$PROFILES_DIR/$1.json" ]; then
        [ ! -e "$USER_PROFILES_DIR/$1.json" ] || usage_error "同じ名前のプロファイルが同梱と自作の両方にある: $1（$USER_PROFILES_DIR/$1.json の名前を変える）"
        printf '%s' "$PROFILES_DIR/$1.json"
    elif [ -f "$USER_PROFILES_DIR/$1.json" ]; then
        printf '%s' "$USER_PROFILES_DIR/$1.json"
    else
        usage_error "プロファイルが見つからない: $1（--list-profiles で確認する）"
    fi
}

# 選んだプロファイルがあることを確かめ、自作のものは、重ねる前に中身を検査する。
check_profiles() {
    for name in $PROFILES; do
        path=$(profile_path "$name") || exit 2
        [ "$path" = "$USER_PROFILES_DIR/$name.json" ] || continue
        if ! report=$("${SA_SHELL:-/bin/sh}" "$ROOT_DIR/skills/airlock-profile/scripts/profile.sh" check "$path" --home "$HOME_DIR" 2>&1); then
            printf '%s\n' "$report" >&2
            sa_die "自作のプロファイル $name に、導入できない値があります。何も変更していません"
        fi
        sa_out own_profile "$path"
        printf '%s\n' "$report" | sed -n '/^confirm: /p'
    done
}

add_profiles() {
    # 「,」で区切られた名前を検査して PROFILES に追加する。
    remaining=$1,
    while [ -n "$remaining" ]; do
        name=${remaining%%,*}
        remaining=${remaining#*,}
        case "$name" in
            "" | *[!a-z0-9-]*) usage_error "プロファイルの名前が正しくない: $name" ;;
        esac
        PROFILES="$PROFILES $name"
    done
}

parse_options() {
    while [ $# -gt 0 ]; do
        case "$1" in
            --profile | --home | --os)
                [ $# -ge 2 ] || usage_error "$1 に値がない"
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
            *) usage_error "不明な引数: $1" ;;
        esac
    done
    if [ "$UNINSTALL" -eq 1 ] && [ -n "$PROFILES" ]; then
        usage_error "--uninstall と --profile は一緒に指定できません"
    fi
}

require_jq() {
    command -v jq >/dev/null 2>&1 && return 0
    sa_die "jq が見つかりません。macOS 15 以降には標準で入っています。それ以前の macOS は brew install jq、Linux は apt install jq などで導入してください" 2
}

# 標準と、選んだプロファイルを 1 つの JSON にする。
build_desired() {
    if [ "$OS_NAME" = Darwin ]; then
        PROFILES="$PROFILES macos"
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
            || sa_die "$SETTINGS が JSON のオブジェクトではありません。内容を確かめてください"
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
            || sa_die "$MANIFEST を台帳として読めません。何も変更していません。内容を確かめてください"
        jq . "$MANIFEST" > "$OLD_MANIFEST"
        MANIFEST_EXISTED=yes
        [ "$ADOPT" -eq 1 ] && sa_out warning "台帳があるため、--adopt は使いません"
        return 0
    fi
    if has_marker; then
        if [ "$ADOPT" -ne 1 ]; then
            sa_die "以前の版の導入が見つかりましたが、台帳がありません。どの値をこのツールが加えたかを判別できないため、何も変更していません。sh install.sh --adopt --dry-run で取り込む値を確かめてから、--adopt を付けて実行してください"
        fi
        # 取り込みの候補は、選んだプロファイルによらず、このツールが加えうるすべての値とする。
        jq -s . "$ROOT_DIR/config/base.json" "$PROFILES_DIR"/*.json "$LEGACY_FILE" > "$WORK_DIR/sources" \
            || sa_die "取り込みの候補を読めません"
        jq -n --slurpfile current "$CURRENT" --slurpfile sources "$WORK_DIR/sources" \
            "$OWNERSHIP_DEFS"' adopt($current[0]; $sources[0])' > "$OLD_MANIFEST"
        jq -r "$OWNERSHIP_DEFS"' .values[] | "adopt: \(entry_text(.))"' "$OLD_MANIFEST"
        return 0
    fi
    if [ "$UNINSTALL" -eq 1 ]; then
        sa_die "台帳がないため、解除する値を判別できません。何も変更していません"
    fi
    printf '%s\n' '{"v":1,"profiles":[],"values":[],"containers":[]}' > "$OLD_MANIFEST"
}

# 台帳にあり、今回の構成にない値を除く。
prune_settings() {
    jq -n --slurpfile current "$CURRENT" --slurpfile desired "$DESIRED" --slurpfile manifest "$OLD_MANIFEST" \
        "$OWNERSHIP_DEFS"' prune($current[0]; $desired[0]; $manifest[0].values; $manifest[0].containers)' > "$PRUNED"
    jq '.settings' "$PRUNED" > "$CLEAN"
    prefix=removed
    [ "$DRY_RUN" -eq 1 ] && prefix=would_remove
    jq -r --arg prefix "$prefix" "$OWNERSHIP_DEFS"' .removed[] | "\($prefix): \(entry_text(.))"' "$PRUNED"
    jq -r "$OWNERSHIP_DEFS"' .changed[] | "kept_changed: \(path_text(.path))（利用者が書き換えたため残します。台帳からは外します）"' "$PRUNED" >&2
}

stop_on_conflicts() {
    found=$(jq -r -n --slurpfile current "$CLEAN" --slurpfile desired "$DESIRED" "$MERGE_DEFS"'
      conflicts($current[0]; $desired[0]; [])')
    [ -z "$found" ] && return 0
    printf '%s\n' "次の項目で、現在の設定と標準の値が食い違っています。設定を確かめてから再実行してください。何も変更していません。" >&2
    printf '%s\n' "$found" | sed 's/^/  /' >&2
    exit 1
}

# 導入先がこのツールの置いたものでなければ止める。
check_destination() {
    [ -e "$1" ] || [ -L "$1" ] || return 0
    if [ -L "$1" ] || [ ! -f "$1/$MANAGED_MARKER" ]; then
        sa_die "$1 はこのツールが置いたものではありません。移動するか削除してから再実行してください"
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

# MCP のフック（mcp-allow-hook.sh）は、ユーザー設定か管理設定の permissions.allow にないツールを止める。
# 導入すると、今使っている MCP のツールも allow に挙げるまで止まるため、導入のたびに知らせる。
notice_mcp_hook() {
    sa_out notice "MCP のツールは、~/.claude/settings.json（か管理設定）の permissions.allow に完全な名前（mcp__<サーバー>__<ツール>）か mcp__<サーバー>__* で挙げるまで、フック mcp-allow-hook.sh が呼び出しを拒否します。今使っている MCP のツールのうち、外の状態を変えないものは sh ~/.claude/skills/sandbox-allow/scripts/allow.sh add mcpallow <ツールの名前> --reason <使い道> --yes で allow に、変えるものは add mcpdeny <ツールの名前> --reason <使い道> で deny に足してください。接続してよい遠隔のサーバーは、check mcpserver <URL> で判定の理由を読み、足すと決めたら、出力の command の行のコマンドで allowedMcpServers に足せます。MCP サーバーを新しく導入するときと、複数のツールの許可と拒否をまとめて設定するときは、Claude Code でスキル mcp-onboard を使えます（信頼のレビュー、許可と拒否の一覧の作成、一覧を読んで allow.sh add を呼ぶ ~/.claude/skills/mcp-onboard/scripts/apply-list.sh）。プロジェクトの .claude/settings.json の allow は数えません"
}

warn_ask_rules() {
    count=$(jq '.permissions.ask // [] | length' "$CURRENT")
    if [ "$count" -gt 0 ]; then
        sa_out warning "permissions.ask に $count 件の規則があります。この構成では、許可（allow）か禁止（deny）のどちらかに移すことを勧めます"
    fi
}

# 設定を書き込む。台帳の書き込みに失敗したときに戻せるよう、書き込む前の状態を SETTINGS_RESTORE に残す。
write_settings() {
    mkdir -p "$HOME_DIR/.claude" || sa_die "$HOME_DIR/.claude を作れません"
    SETTINGS_RESTORE=""
    if [ -e "$SETTINGS" ]; then
        SETTINGS_TARGET=$(sa_resolve "$SETTINGS") || sa_die "$SETTINGS のシンボリックリンクを解決できません"
        backup=$(sa_backup "$SETTINGS_TARGET") || sa_die "$SETTINGS_TARGET のバックアップを作れません"
        sa_out backup "$backup"
        cp -p "$SETTINGS_TARGET" "$WORK_DIR/restore" || sa_die "$SETTINGS_TARGET の控えを作れません"
        SETTINGS_RESTORE="$WORK_DIR/restore"
    else
        SETTINGS_TARGET=$SETTINGS
    fi
    sa_write_atomic "$SETTINGS_TARGET" "$1" || sa_die "$SETTINGS_TARGET に書き込めません。自分のターミナルで実行してください"
    if ! jq empty "$SETTINGS_TARGET" 2>/dev/null; then
        restore_settings
        sa_die "書き込みを確かめられなかったため、元に戻しました"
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
    sa_die "$MANIFEST に書き込めなかったため、設定を元に戻しました"
}

install_directory() {
    source_dir=$1
    destination=$2
    staging="$destination.new.$$"
    mkdir -p "$(dirname "$destination")" || sa_die "$(dirname "$destination") を作れません"
    rm -rf "$staging"
    cp -R "$source_dir" "$staging" || sa_die "$destination に配置できません"
    : > "$staging/$MANAGED_MARKER"
    rm -rf "$destination"
    mv "$staging" "$destination" || sa_die "$destination に配置できません"
    sa_out installed "$destination"
}

remove_directory() {
    [ -e "$1" ] || [ -L "$1" ] || return 0
    if [ -L "$1" ] || [ ! -f "$1/$MANAGED_MARKER" ]; then
        sa_out warning "$1 はこのツールが置いたものではないため、残します"
        return 0
    fi
    rm -rf "$1" || sa_die "$1 を消せません"
    sa_out deleted "$1"
}

same_json() {
    [ "$(jq -S -c . "$1")" = "$(jq -S -c . "$2")" ]
}

show_diff() {
    printf 'diff:\n'
    diff -u "$CURRENT" "$1" | sed -e '1,2d' -e 's/^/  /'
}

run_install() {
    SOURCE_VERSION=$(source_version) || exit 2
    sa_out version "$SOURCE_VERSION"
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
    warn_ask_rules
    notice_mcp_hook

    if cmp -s "$CURRENT" "$MERGED"; then CHANGED=no; else CHANGED=yes; fi
    MANIFEST_CHANGED=yes
    if [ "$MANIFEST_EXISTED" = yes ] && same_json "$OLD_MANIFEST" "$NEW_MANIFEST"; then MANIFEST_CHANGED=no; fi
    sa_out settings_changed "$CHANGED"
    sa_out manifest_changed "$MANIFEST_CHANGED"
    if [ "$DRY_RUN" -eq 1 ]; then
        show_diff "$MERGED"
        sa_out would_install "$SKILL_DESTINATION"
        sa_out would_install "$ONBOARD_DESTINATION"
        sa_out would_install "$PROFILE_DESTINATION"
        sa_out would_install "$RULE_DESTINATION"
        sa_out written "no (dry run)"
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
    printf '%s\n' "導入しました。Claude Code を開き直し、/sandbox の Config のタブで設定を確かめてください。"
}

run_uninstall() {
    printf '{}\n' > "$DESIRED"
    read_current
    read_manifest
    prune_settings

    if cmp -s "$CURRENT" "$CLEAN"; then CHANGED=no; else CHANGED=yes; fi
    sa_out settings_changed "$CHANGED"
    # 自作のプロファイルは利用者が作ったものなので、消さずに場所を知らせる。
    [ ! -d "$USER_PROFILES_DIR" ] || sa_out kept "$USER_PROFILES_DIR"
    if [ "$DRY_RUN" -eq 1 ]; then
        show_diff "$CLEAN"
        [ "$MANIFEST_EXISTED" = yes ] && sa_out would_delete "$MANIFEST"
        sa_out would_delete "$SKILL_DESTINATION"
        sa_out would_delete "$ONBOARD_DESTINATION"
        sa_out would_delete "$PROFILE_DESTINATION"
        sa_out would_delete "$RULE_DESTINATION"
        sa_out written "no (dry run)"
        return 0
    fi

    SETTINGS_WRITTEN=no
    if [ "$CHANGED" = yes ]; then
        write_settings "$CLEAN"
        SETTINGS_WRITTEN=yes
    fi
    if [ "$MANIFEST_EXISTED" = yes ]; then
        rm -f "$MANIFEST" || sa_die "$MANIFEST を消せません"
        sa_out deleted "$MANIFEST"
    fi
    remove_directory "$SKILL_DESTINATION"
    remove_directory "$ONBOARD_DESTINATION"
    remove_directory "$PROFILE_DESTINATION"
    remove_directory "$RULE_DESTINATION"
    printf '%s\n' "解除しました。Claude Code を開き直してください。"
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
    parse_options "$@"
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
    { [ -n "$HOME_DIR" ] && [ -d "$HOME_DIR" ]; } || sa_die "HOME が空か、ディレクトリではありません"

    OS_NAME=${OS_NAME:-$(uname -s)}
    SETTINGS="$HOME_DIR/.claude/settings.json"
    MANIFEST="$HOME_DIR/.claude/agent-airlock.manifest.json"
    SKILL_DESTINATION="$HOME_DIR/.claude/skills/sandbox-allow"
    ONBOARD_DESTINATION="$HOME_DIR/.claude/skills/mcp-onboard"
    PROFILE_DESTINATION="$HOME_DIR/.claude/skills/airlock-profile"
    RULE_DESTINATION="$HOME_DIR/.claude/rules/agent-airlock"
    WORK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/agent-airlock.XXXXXX") || sa_die "一時ディレクトリを作れません"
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
