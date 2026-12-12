#!/bin/sh
# MCP のツールの許可と拒否の一覧を読み、1 行ずつ allow.sh add で書き込む。利用者が自分のターミナルで実行する。
# Claude は実行しない（設定を変えるのは利用者だけ。docs/architecture.md の原則 2）。
#
# 使い方:
#   sh apply-list.sh LIST --server NAME [--dry-run] [--reason TEXT] [--settings PATH] [--home PATH]
#   sh apply-list.sh LIST --server NAME --apply --expect SHA256 [--reason TEXT] [--settings PATH] [--home PATH]
#
#   LIST        許可と拒否の一覧のファイル
#   --server    一覧が対象にするサーバーの名前（必須）。mcp__<NAME>__ で始まらない行は受け付けない
#   --dry-run   書き込まず、allow.sh add --dry-run で何を書き込むかを示し、--apply が書き込みに使う行をすべて
#               entries: に示してから、最後に一覧の検査値（SHA-256。expect:）を出す。既定である
#   --apply     書き込む。--expect が要る
#   --expect    利用者が自分のシェルで実行した --dry-run の出力の expect: の値。一覧の検査値が合わなければ、
#               何も書き込まずに止まる。検査値は shasum -a 256 か sha256sum で求め、どちらもなければ止まる
#   --reason    allow.sh add の --reason に渡す使い道。既定は「mcp-onboard の一覧で許可と拒否を設定した」
#   --settings  allow.sh に渡す設定ファイル（テストのため）
#   --home      allow.sh に渡すホームディレクトリ（テストのため）
#
# 環境変数:
#   SA_SHELL    allow.sh を実行するシェル。/bin/sh か /bin/dash だけを受け付ける。既定は /bin/sh（テストでは
#               tests/run.sh が TEST_SHELL を渡す）
#
# 一覧の形:
#   1 行に「mcpallow <完全な名前>」か「mcpdeny <完全な名前>」を 1 つ書く。区切りは空白かタブである。
#   完全な名前は mcp__<サーバー>__<ツール> であり、名前は英数字と _ . - だけでできている。サーバーの名前は、
#   mcp__ の後の最初の __ の前までであり、--server の名前と同じでなければならない。
#   空の行と、行頭が # の行は読み飛ばす（説明に使う）。字下げした # の行は受け付けない行になる。
#   説明の行と空の行も含め、すべての行は ASCII の印字できる文字とタブだけで書く。外れた行は受け付けない行になる。
#   mcpserver、ほかの種類、mcp__<サーバー>__* の行は受け付けない。サーバー単位の allow は、利用者が
#   allow.sh check で判定の理由を読んでから手で足すものとする。
#
# 振る舞い:
#   一覧は最初に 1 回だけ一時ディレクトリに写し、検査値も行も、その写しから読む。
#   1 行でも受け付けない行（形の誤り、受け付けない種類、ほかのサーバーの名前、同じ名前の重複など）があれば、
#   どの行も書き込まずに理由を示して止まる。書き込みはすべて allow.sh add を通す（判定、バックアップ、記録）。mcpallow には
#   --yes を付ける（一覧を確かめたうえで実行するものであるため）。allow.sh が refuse にした行は書き込まず、
#   ほかの行を続け、終わりに一覧で示す。
#
# 出力は「key: value」の行である。
# 終了コード: 0 すべての行を書き込んだ（--apply のないときは、書き込めると判定された）、
#            1 受け付けない行があった・refuse の行があった・allow.sh が失敗した、2 使い方の誤りか、道具がない
set -u
LC_ALL=C
export LC_ALL

DEFAULT_REASON="set from an mcp-onboard list"
USAGE="Usage: sh apply-list.sh LIST --server NAME [--dry-run | --apply --expect SHA256] [--reason TEXT] [--settings PATH] [--home PATH]"

# スクリプトの場所は、外の道具（dirname）を使わずに求める。道具が失敗すると、作業ディレクトリを基準に
# allow.sh を探してしまうためである。スキル sandbox-allow の allow.sh、deny-prompt-hook.sh、detect-hook.sh、
# mcp-allow-hook.sh と、この apply-list.sh に同じ処理がある。変えるときは 5 か所を変える。
# 失敗したときの終わり方だけは、スクリプトの役割ごとに違う（allow.sh と apply-list.sh は exit 2、detect-hook.sh と
# deny-prompt-hook.sh は exit 0、mcp-allow-hook.sh は deny_fallback）。
# $0 に / がないのは、作業ディレクトリのスクリプトを名前だけで実行したときである。シェルが PATH から探した
# ときも / がなくなるため、作業ディレクトリにそのスクリプトがなければ止める。
case $0 in
    */*) SCRIPT_DIR=${0%/*} ;;
    *)
        [ -f "./$0" ] || exit 2
        SCRIPT_DIR=.
        ;;
esac
SCRIPT_DIR=$(CDPATH='' cd -- "${SCRIPT_DIR:-/}" && pwd -P) && [ -n "$SCRIPT_DIR" ] || exit 2
# 導入先では ~/.claude/skills/mcp-onboard/scripts と ~/.claude/skills/sandbox-allow/scripts が並ぶ。
# リポジトリでも skills/ の下に同じ形で並ぶ。
ALLOW_SH="$SCRIPT_DIR/../../sandbox-allow/scripts/allow.sh"

out() {
    printf '%s: %s\n' "$1" "$2"
}

die() {
    printf 'error: %s\n' "$1" >&2
    exit "${2:-1}"
}

usage_error() {
    die "$1
$USAGE" 2
}

# 第 1 引数が ASCII の印字できる文字（空白を含む）とタブだけでできていれば真を返す。
is_printable() {
    _rest=$(printf '%s' "$1" | tr -d ' -~	') || return 1
    [ -z "$_rest" ]
}

# 第 1 引数のファイルの SHA-256 を 16 進の 64 文字で出す。shasum -a 256 か sha256sum のある方を使う。どちらも
# ないか、結果が 64 文字の 16 進でないときは、偽を返す（cksum などの弱い値には落とさない。検査値を合わせるよう
# 意図して一覧を書き換えることにも耐えるため）。
sha256_of() {
    if command -v shasum >/dev/null 2>&1; then
        _sum=$(shasum -a 256 < "$1") || return 1
    elif command -v sha256sum >/dev/null 2>&1; then
        _sum=$(sha256sum < "$1") || return 1
    else
        printf 'error: %s\n' "neither shasum nor sha256sum was found" >&2
        return 1
    fi
    _sum=${_sum%%[ 	]*}
    case "$_sum" in
        *[!0-9a-f]* | "") return 1 ;;
    esac
    [ "${#_sum}" -eq 64 ] || return 1
    printf '%s' "$_sum"
}

# 第 1 引数が完全な名前（mcp__<サーバー>__<ツール>）なら真を返す。サーバーの名前は、mcp__ の後の最初の __ の
# 前までとする（allow.sh の mcp_rule_form と同じ読み方）。
is_full_name() {
    case "$1" in
        mcp__*__*) ;;
        *) return 1 ;;
    esac
    _rest=${1#mcp__}
    _server=${_rest%%__*}
    _tool=${_rest#*__}
    [ -n "$_server" ] && [ -n "$_tool" ] || return 1
    case "$_server$_tool" in
        *[!A-Za-z0-9_.-]*) return 1 ;;
    esac
    return 0
}

# 1 行を検査し、受け付けないときは理由を出して偽を返す。受け付けるときは「種類 名前」を出す。
check_line() {
    is_printable "$1" || { printf 'has a control character or a non-ASCII character'; return 1; }
    # 空白で分ける。set -- は位置引数を変えるため、関数の中で使う。ワイルドカードを展開させない。
    set -f
    # shellcheck disable=SC2086
    set -- $1
    set +f
    if [ $# -ne 2 ]; then
        printf 'not two fields "<kind> <full name>" (fields: %s)' "$#"
        return 1
    fi
    case "$1" in
        mcpallow | mcpdeny) ;;
        mcpserver)
            printf 'mcpserver is not accepted. Read the reason from allow.sh check mcpserver <URL>, then add the server by hand'
            return 1
            ;;
        *)
            printf 'kind %s is not accepted. Only mcpallow and mcpdeny are' "$1"
            return 1
            ;;
    esac
    case "$2" in
        mcp__*__\*)
            printf 'whole-server entry %s is not accepted. Read the reason from allow.sh check mcpallow, then add it by hand' "$2"
            return 1
            ;;
    esac
    if ! is_full_name "$2"; then
        printf '%s is not a full name (mcp__<server>__<tool>; names use only letters, digits, _ . and -)' "$2"
        return 1
    fi
    # サーバーの名前は、is_full_name と同じく mcp__ の後の最初の __ の前までと読む。
    _line_server=${2#mcp__}
    _line_server=${_line_server%%__*}
    if [ "$_line_server" != "$SERVER" ]; then
        printf '%s is a tool of server %s, but this list is for --server %s' "$2" "$_line_server" "$SERVER"
        return 1
    fi
    printf '%s %s' "$1" "$2"
}

# 一覧を読んで検査し、受け付ける行を ENTRIES に「行番号 種類 名前」で書く。受け付けない行があれば、すべて
# 示してから止める。
read_list() {
    errors=0
    number=0
    : > "$ENTRIES"
    while IFS= read -r line || [ -n "$line" ]; do
        number=$((number + 1))
        # 説明の行と空の行も含め、すべての行に同じ文字の検査をかける。説明の行は既定の実行の出力に出ないため、
        # 印字できない文字を置けると、利用者に見えない内容を一覧に含められる。
        if ! is_printable "$line"; then
            out invalid "line ${number}: has a control character or a non-ASCII character (comment lines and blank lines also use only printable ASCII and tabs)"
            errors=$((errors + 1))
            continue
        fi
        case "$line" in
            "#"*) continue ;;
        esac
        trimmed=$(printf '%s' "$line" | tr -d ' 	')
        [ -n "$trimmed" ] || continue
        if ! entry=$(check_line "$line"); then
            out invalid "line ${number}: ${entry}"
            errors=$((errors + 1))
            continue
        fi
        name=${entry#* }
        if awk -v name="$name" '$3 == name { found = 1 } END { exit !found }' "$ENTRIES"; then
            out invalid "line ${number}: ${name} appears on another line. Write each name once"
            errors=$((errors + 1))
            continue
        fi
        printf '%s %s\n' "$number" "$entry" >> "$ENTRIES"
    done < "$SNAPSHOT"
    if [ "$errors" -gt 0 ]; then
        out written no
        die "the list has ${errors} invalid line(s). Nothing was written. Fix the list and run this again"
    fi
    [ -s "$ENTRIES" ] || die "the list has no mcpallow or mcpdeny line. Nothing was written"
}

# allow.sh add の出力から、第 1 引数のキーの値を出す。
field() {
    sed -n "s/^$1: //p" "$OUTPUT" | head -n 1
}

# 1 行を allow.sh add に渡す。書き込めたか、書き込めると判定されたら真、refuse なら REFUSED に足して真、
# ほかの失敗は偽を返す。
apply_entry() {
    number=$1
    kind=$2
    name=$3
    set -- add "$kind" "$name" --reason "$REASON"
    [ "$kind" = mcpallow ] && set -- "$@" --yes
    [ "$APPLY" -eq 1 ] || set -- "$@" --dry-run
    [ -n "$SETTINGS" ] && set -- "$@" --settings "$SETTINGS"
    [ -n "$HOME_DIR" ] && set -- "$@" --home "$HOME_DIR"
    "$SA_SHELL" "$ALLOW_SH" "$@" > "$OUTPUT" 2>&1
    status=$?
    result=$(field result)
    if [ "$result" = refuse ]; then
        printf '%s\t%s\t%s\t%s\n' "$number" "$kind" "$name" "$(field reason)" >> "$REFUSED"
        out line "${number} ${kind} ${name}: refuse (not written)"
        return 0
    fi
    if [ "$status" -ne 0 ]; then
        out line "${number} ${kind} ${name}: failed (exit code ${status})"
        sed 's/^/  /' "$OUTPUT" >&2
        return 1
    fi
    if [ "$(field already_present)" = yes ]; then
        out line "${number} ${kind} ${name}: already present"
    elif [ "$APPLY" -eq 1 ]; then
        [ "$(field written)" = yes ] || { out line "${number} ${kind} ${name}: the write could not be verified"; return 1; }
        out line "${number} ${kind} ${name}: written"
    else
        out line "${number} ${kind} ${name}: will be written (with --apply)"
    fi
    return 0
}

apply_entries() {
    failed=0
    while read -r number kind name; do
        if ! apply_entry "$number" "$kind" "$name"; then
            failed=1
            break
        fi
    done < "$ENTRIES"
    if [ -s "$REFUSED" ]; then
        printf 'refused:\n'
        while IFS='	' read -r number kind name reason; do
            printf '  line %s %s %s: %s\n' "$number" "$kind" "$name" "$reason"
        done < "$REFUSED"
    fi
    if [ "$failed" -eq 1 ]; then
        die "allow.sh failed, so the remaining lines were not written"
    fi
    if [ "$APPLY" -ne 1 ]; then
        out written "no (dry run)"
        # --apply が allow.sh add に渡す行を、一覧の順にすべて示す。利用者は、この一覧で書き込む内容を確かめてから、
        # 下の expect: の値を --apply に渡す。
        printf 'entries:\n'
        while read -r number kind name; do
            printf '  line %s %s %s\n' "$number" "$kind" "$name"
        done < "$ENTRIES"
        # 利用者がこの出力を確かめたあとに一覧が変わっていないことを、--apply で確かめるための値である。
        out expect "$CHECKSUM"
    elif [ -s "$REFUSED" ]; then
        out written "partial (everything except the refused lines)"
    else
        out written yes
    fi
    [ -s "$REFUSED" ] && return 1
    return 0
}

parse_options() {
    while [ $# -gt 0 ]; do
        case "$1" in
            --reason | --settings | --home | --server | --expect)
                [ $# -ge 2 ] || usage_error "$1 needs a value"
                case "$1" in
                    --reason) REASON=$2 ;;
                    --settings) SETTINGS=$2 ;;
                    --home) HOME_DIR=$2 ;;
                    --server) SERVER=$2 ;;
                    --expect) EXPECT=$2 ;;
                esac
                shift 2
                ;;
            --apply) APPLY=1; shift ;;
            --dry-run) APPLY=0; shift ;;
            -*) usage_error "unknown argument: $1" ;;
            *)
                [ -z "$LIST" ] || usage_error "give only one list file: $1"
                LIST=$1
                shift
                ;;
        esac
    done
}

main() {
    LIST=""
    APPLY=0
    REASON=$DEFAULT_REASON
    SETTINGS=""
    HOME_DIR=""
    SERVER=""
    EXPECT=""
    parse_options "$@"
    [ -n "$LIST" ] || usage_error "no list file was given"
    [ -n "$SERVER" ] || usage_error "name the server with --server"
    # サーバーの名前は、完全な名前の中で mcp__ の後の最初の __ の前までと読むため、__ を含む名前は指定できない。
    case "$SERVER" in
        *[!A-Za-z0-9_.-]* | *__*) usage_error "the --server name uses only letters, digits, _ . and -, without __: $SERVER" ;;
    esac
    if [ "$APPLY" -eq 1 ] && [ -z "$EXPECT" ]; then
        usage_error "--apply needs --expect. Run without --apply first, check the output, and pass its expect: value"
    fi
    [ -f "$LIST" ] && [ -r "$LIST" ] || die "cannot read the list file: $LIST" 2
    [ -f "$ALLOW_SH" ] || die "allow.sh was not found: ${ALLOW_SH} (install the sandbox-allow skill)" 2
    command -v jq >/dev/null 2>&1 || die "jq was not found" 2
    # allow.sh を実行するシェルは SA_SHELL で変えられる（tests/run.sh が TEST_SHELL を渡す）が、/bin/sh と /bin/dash
    # だけを受け付ける。利用者のシェルで設定を書き込むスクリプトであり、PATH の先にある別の sh や、環境変数で
    # 渡された任意のプログラムに allow.sh を実行させないためである。
    SA_SHELL=${SA_SHELL:-/bin/sh}
    case "$SA_SHELL" in
        /bin/sh | /bin/dash) ;;
        *) die "SA_SHELL must be /bin/sh or /bin/dash: $SA_SHELL" 2 ;;
    esac

    WORK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/mcp-onboard.XXXXXX") || die "cannot create a temporary directory" 2
    trap 'rm -rf "$WORK_DIR"' EXIT
    SNAPSHOT="$WORK_DIR/list"
    ENTRIES="$WORK_DIR/entries"
    REFUSED="$WORK_DIR/refused"
    OUTPUT="$WORK_DIR/output"
    : > "$REFUSED"

    # 一覧は 1 回だけ読み、検査値も行も同じ写しから取る。--apply では、利用者が --dry-run の出力で確かめた
    # 一覧と同じかを、検査値で確かめてから書き込む。
    cp "$LIST" "$SNAPSHOT" || die "cannot copy the list file: $LIST" 2
    CHECKSUM=$(sha256_of "$SNAPSHOT") || die "cannot compute the checksum of the list. Nothing was written" 2
    if [ "$APPLY" -eq 1 ] && [ "$EXPECT" != "$CHECKSUM" ]; then
        out written no
        die "the checksum of the list (${CHECKSUM}) does not match --expect (${EXPECT}). The list has changed, so nothing was written. Run without --apply again and check it"
    fi

    read_list
    apply_entries
}

main "$@"
