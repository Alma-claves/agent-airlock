#!/bin/sh
# Claude Code のユーザー設定に、サンドボックスの許可の値を追加してよいかを判定し、
# 利用者が自分のシェルで add を実行したときに追加する。
#
# 使い方:
#   sh allow.sh check KIND VALUE [--settings PATH] [--home PATH]
#   sh allow.sh add KIND VALUE --reason TEXT [--deny PATTERN]... [--allow PATTERN]...
#                  [--yes] [--dry-run] [--settings PATH] [--home PATH]
#
# KIND:
#   domain      sandbox.network.allowedDomains
#   read        sandbox.filesystem.allowRead
#   write       sandbox.filesystem.allowWrite
#   dir         permissions.additionalDirectories
#   exclude     sandbox.excludedCommands
#   machlookup  sandbox.network.allowMachLookup
#   mcpallow    permissions.allow の MCP のツール（mcp__<サーバー>__<ツール> か mcp__<サーバー>__*）
#   mcpdeny     permissions.deny の MCP のツール（mcp__<サーバー>__<ツール>）
#   mcpserver   allowedMcpServers の遠隔の MCP サーバー（https:// の URL。{"serverUrl": URL} の形で足す）
#               stdio のサーバー（serverCommand）は扱わない。コマンドと引数の完全な一致を、1 つの引数で
#               安全に受け取れないためである。利用者が設定ファイルに直接書く
#
# 環境変数:
#   SANDBOX_ALLOW_LOG              変更を記録するファイル。既定は ~/.claude/sandbox-allow.log
#   SANDBOX_ALLOW_EXTRA_PROTECTED  追加で保護するパス。ホームからの相対パスを「:」で区切る
#
# 判定:
#   refuse   書き込まない
#   confirm  --yes を指定したときだけ書き込む
#   ok       書き込む
#
# 出力は「key: value」の行である。check は、判定したときは結果によらず終了コード 0 を返す。判定できない
# ときは結果を出さずに 0 以外を返す。判定に要るホームのパスを読めない（制御文字を含むなど）ときは 1、
# 使い方の誤り（値に制御文字を含むなど）、jq がないとき、スクリプトの場所か lib.sh を読めないときは 2 である。
# add は、断ったときと書き込めないときに 1 を返し、使い方の誤りなどは check と同じく 2 を返す。
set -u
LC_ALL=C
export LC_ALL

# スクリプトの場所は、外の道具（dirname）を使わずに求める。道具が失敗すると、作業ディレクトリの lib.sh を
# 読み込んでしまうためである。lib.sh を読む前なので共有できず、allow.sh、deny-prompt-hook.sh、detect-hook.sh、
# mcp-allow-hook.sh と、スキル mcp-onboard の apply-list.sh に同じ処理がある。変えるときは 5 か所を変える。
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
. "$SCRIPT_DIR/lib.sh" || exit 2

CREDENTIAL_PATHS=".ssh:.gnupg:.aws:.azure:.config/gcloud:.config/gh:.docker:.kube:.netrc:.npmrc:.pypirc"
CREDENTIAL_PATHS="$CREDENTIAL_PATHS:.git-credentials:.config/op:Library/Keychains"
CREDENTIAL_PATHS="$CREDENTIAL_PATHS:.okta:.vault-token:.terraformrc:.terraform.d/credentials.tfrc.json"
STARTUP_PATHS=".zshrc:.zshenv:.zprofile:.zlogin:.zlogout:.bashrc:.bash_profile:.bash_login:.bash_logout:.profile:Library/LaunchAgents:.config/autostart:.config/systemd"
# 利用者のシェルやサンドボックスの外で動く道具（git など）が読み込み、そこから処理を動かしうるファイルと、
# PATH に入りやすい場所。
STARTUP_PATHS="$STARTUP_PATHS:.config/fish:.inputrc:.vimrc:.gitconfig:.config/git:.local/bin"
PROTECTED_PATHS="$CREDENTIAL_PATHS:$STARTUP_PATHS:.claude:.claude.json:${SANDBOX_ALLOW_EXTRA_PROTECTED:-}"
# write と dir で断る、ホームの外のシステムの場所（小文字）。書き込めると、利用者やシステムが動かすプログラムと
# 設定を書き換えられる。
SYSTEM_PATHS="/etc:/private/etc:/usr:/bin:/sbin:/system:/library:/applications:/opt/homebrew:/opt/local"
USAGE_MESSAGE="Usage: allow.sh check|add KIND VALUE [options]"
# 判定に使う処理が失敗したときの理由。
CANNOT_JUDGE="A step needed for the check failed, so it cannot be verified"

RESULT=""
REASON=""
# 判定した値（接続先は小文字にし、パス以外は前後の空白を除いたもの）。add はこの値を書き込む。
JUDGED_VALUE=""

verdict() {
    RESULT=$1
    REASON=$2
}

key_path() {
    case "$1" in
        domain) printf '%s' '["sandbox","network","allowedDomains"]' ;;
        read) printf '%s' '["sandbox","filesystem","allowRead"]' ;;
        write) printf '%s' '["sandbox","filesystem","allowWrite"]' ;;
        dir) printf '%s' '["permissions","additionalDirectories"]' ;;
        exclude) printf '%s' '["sandbox","excludedCommands"]' ;;
        machlookup) printf '%s' '["sandbox","network","allowMachLookup"]' ;;
        mcpallow) printf '%s' '["permissions","allow"]' ;;
        mcpdeny) printf '%s' '["permissions","deny"]' ;;
        mcpserver) printf '%s' '["allowedMcpServers"]' ;;
        *) return 1 ;;
    esac
}

key_name() {
    key_path "$1" | jq -r 'join(".")'
}

# --- 判定 -----------------------------------------------------------------------------------

# 保護対象のパス（ホームからの相対パス）を、ホームの下のパスと、そのシンボリックリンクの実体として、小文字
# （ASCII の英字だけ）で 1 行ずつ出力する。第 1 引数はホーム、第 2 引数はそれを小文字にしたもの、第 3 引数は
# 相対パス、第 4 引数はそれを小文字にしたものである。小文字にするのは、ホームと相対パスを 1 回ずつと、実体が
# ホームの下のパスと違うときの実体だけにする（一覧の全体を 1 文字ずつ小文字にすると遅いため）。実体を解決
# できないか、小文字にできなければ偽を返す。
protected_entry_under() {
    _path="$1/$3"
    _real=$(sa_resolve "$_path") && [ -n "$_real" ] || return 1
    printf '%s\n' "$2/$4" || return 1
    [ "$_real" != "$_path" ] || return 0
    _real_lower=$(sa_lower "$_real") && [ -n "$_real_lower" ] || return 1
    printf '%s\n' "$_real_lower"
}

# 保護対象のパスの 1 つを、HOME_DIR と REAL_HOME のそれぞれの下について出力する。2 つが同じなら 1 回だけ出す。
# HOME_LOWER と REAL_HOME_LOWER を先に用意しておく（prepare_protected）。
protected_entry() {
    _rel_lower=$(sa_lower "$1") && [ -n "$_rel_lower" ] || return 1
    protected_entry_under "$HOME_DIR" "$HOME_LOWER" "$1" "$_rel_lower" || return 1
    [ "$REAL_HOME" = "$HOME_DIR" ] || protected_entry_under "$REAL_HOME" "$REAL_HOME_LOWER" "$1" "$_rel_lower"
}

# 保護対象のパスの一覧を、小文字で出力する。1 つでも作れなければ、一部が欠けた一覧で判定しないよう、偽を返す。
protected_list() {
    sa_each : protected_entry "$PROTECTED_PATHS"
}

# 保護対象の一覧（PROTECTED_LIST）と、小文字にしたホームとその実体（HOME_LOWER、REAL_HOME_LOWER）を用意する。
# 大文字と小文字の扱いは、lib.sh の sa_lower の説明を参照する。用意できなければ、verdict で refuse にして
# 偽を返す。
prepare_protected() {
    if [ -z "$REAL_HOME" ]; then
        verdict refuse "Cannot resolve the symlinks of the home directory"
        return 1
    fi
    if ! HOME_LOWER=$(sa_lower "$HOME_DIR") || [ -z "$HOME_LOWER" ] \
        || ! REAL_HOME_LOWER=$(sa_lower "$REAL_HOME") || [ -z "$REAL_HOME_LOWER" ]; then
        verdict refuse "$CANNOT_JUDGE"
        return 1
    fi
    if ! PROTECTED_LIST=$(protected_list) || [ -z "$PROTECTED_LIST" ]; then
        verdict refuse "Cannot build the list of protected paths"
        return 1
    fi
    # 保護対象のパスに ASCII 以外の文字があると、重なるかの比べを確かめられない。一覧はホームとその実体から
    # 作るため、ホームのパスに ASCII 以外の文字があるときも、ここで断る。小文字にする処理は ASCII 以外の
    # バイトを変えないため、小文字にした一覧で確かめる。
    if ! sa_each "$SA_NL" sa_is_printable_ascii "$PROTECTED_LIST"; then
        verdict refuse "A protected path (including the home directory and its real path) has a character outside printable ASCII, so overlap cannot be ruled out"
        return 1
    fi
}

# 第 1 引数（小文字のパス）が保護対象（PROTECTED_LIST）に重なれば真を返す。一覧が空なら、作れなかったと
# みなして真を返す（lib.sh の sa_each は、空の一覧に偽を返す）。
touches_protected() (
    target=$1
    is_apart() {
        ! sa_is_within "$target" "$1" && ! sa_is_within "$1" "$target"
    }
    ! sa_each "$SA_NL" is_apart "$PROTECTED_LIST"
)

# 第 1 引数のパスが SYSTEM_PATHS のどれかに重なれば（その中にあるか、それを含めば）真を返す。小文字にできない
# ときも真を返す。
touches_system() (
    target=$(sa_lower "$1") && [ -n "$target" ] || exit 0
    is_apart() {
        ! sa_is_within "$target" "$1" && ! sa_is_within "$1" "$target"
    }
    ! sa_each : is_apart "$SYSTEM_PATHS"
)

# 第 1 引数のパスを調べ、断るときは verdict で RESULT と REASON を refuse にして真を返す。調べる処理が
# 失敗したときも断る。
path_is_refused() {
    if ! lowered=$(sa_lower "$1") || [ -z "$lowered" ]; then
        verdict refuse "$CANNOT_JUDGE"
        return 0
    fi
    if touches_protected "$lowered"; then
        verdict refuse "Touches credentials, startup files, or Claude Code settings ($1)"
        return 0
    fi
    for home in "$HOME_LOWER" "$REAL_HOME_LOWER"; do
        if sa_is_within "$home" "$lowered"; then
            verdict refuse "Too broad (the whole home directory or a parent of it)"
            return 0
        fi
    done
    return 1
}

# 判定するパスの書き方を確かめ、~ を展開したものを EXPANDED に入れる。書き方が正しくなければ、verdict で
# refuse にして偽を返す。
expand_path() {
    case "$1" in
        *\** | *\?* | *\[* | *\]* | *\{* | *\}*)
            verdict refuse "Wildcards are not allowed in a path"
            return 1
            ;;
    esac
    case "/$1/" in
        */../*)
            verdict refuse ".. is not allowed in a path"
            return 1
            ;;
    esac
    # 展開されうる文字か前後の空白を含む値は、Claude Code がどう読むかを確かめていないため、
    # 保護対象に重なるかを確かめられない（問いのフックと同じ集合。lib.sh の sa_is_unreproducible）。
    if sa_is_unreproducible "$1"; then
        verdict refuse "The path has a character that could be expanded (\$ % \` \\) or surrounding spaces, so overlap with protected paths cannot be ruled out"
        return 1
    fi
    case "$1" in
        "~") EXPANDED=$HOME_DIR ;;
        "~/"*) EXPANDED="$HOME_DIR/${1#"~/"}" ;;
        /*) EXPANDED=$1 ;;
        *)
            verdict refuse "Write an absolute path starting with / or a home path starting with ~/"
            return 1
            ;;
    esac
}

judge_path() {
    expand_path "$2" || return
    if ! normalized=$(sa_normalize "$EXPANDED") || [ -z "$normalized" ]; then
        verdict refuse "$CANNOT_JUDGE"
        return
    fi
    if ! resolved=$(sa_resolve "$EXPANDED") || [ -z "$resolved" ]; then
        verdict refuse "Cannot resolve the symlinks"
        return
    fi
    # 判定するパスに ASCII 以外の文字があると、保護対象に重なるかの比べを確かめられない（lib.sh の sa_lower の説明）。
    if ! sa_is_printable_ascii "$normalized" || ! sa_is_printable_ascii "$resolved"; then
        verdict refuse "The path has a character outside printable ASCII, so overlap with protected paths cannot be ruled out"
        return
    fi
    # /System/Volumes/Data の下は、/ の下と同じ場所を違う書き方で指す（lib.sh の sa_is_data_volume_alias）。
    if sa_is_data_volume_alias "$normalized" || sa_is_data_volume_alias "$resolved"; then
        verdict refuse "Paths under /System/Volumes/Data are aliases of paths under /, so overlap with protected paths cannot be ruled out. Write the path under /"
        return
    fi
    prepare_protected || return
    for candidate in "$normalized" "$resolved"; do
        path_is_refused "$candidate" && return
        if [ "$1" != read ] && touches_system "$candidate"; then
            verdict refuse "Touches a system location (${candidate}). Write access would allow replacing programs and settings that you or the system run"
            return
        fi
    done
    if [ "$1" = dir ]; then
        verdict confirm "Sandboxed commands can also write to an added directory. If reading is enough, add it with read"
    else
        verdict ok "Matches nothing that is refused"
    fi
}

is_valid_host() {
    case "$1" in
        "" | *[!a-z0-9.-]* | .* | *. | *..* | -* | *- | *.-* | *-.*) return 1 ;;
    esac
    return 0
}

judge_domain() {
    if ! host=$(sa_trim "$1") || ! host=$(sa_lower "$host"); then
        verdict refuse "$CANNOT_JUDGE"
        return
    fi
    JUDGED_VALUE=$host
    case "$host" in
        *://* | */* | *:*)
            verdict refuse "Write only the host name (no scheme, path, or port)"
            return
            ;;
        "" | "*")
            verdict refuse "Would allow every host"
            return
            ;;
        localhost)
            verdict refuse "localhost is controlled by allowLocalBinding"
            return
            ;;
        *[!0-9.]*) ;;
        *)
            verdict refuse "Write a host name, not an IP address"
            return
            ;;
    esac
    name=${host#"*."}
    if ! is_valid_host "$name"; then
        verdict refuse "Not a valid host name (a wildcard is allowed only as a leading *.)"
        return
    fi
    if [ "${name%.*}" = "$name" ] && [ "$name" = "$host" ]; then
        verdict refuse "A name without a dot can resolve to an internal host through the search domain"
        return
    fi
    last_label=${name##*.}
    case "$last_label" in
        localhost)
            verdict refuse "localhost is controlled by allowLocalBinding"
            return
            ;;
        internal | local | localdomain | lan | home | intranet | corp | arpa)
            verdict refuse "An internal name (.${last_label}) can point to cloud metadata or a private host"
            return
            ;;
        0x*)
            verdict refuse "Write a host name, not an IP address"
            return
            ;;
        *[!0-9]*) ;;
        *)
            verdict refuse "Write a host name, not an IP address"
            return
            ;;
    esac
    if [ "$name" = "$host" ]; then
        verdict ok "Matches nothing that is refused"
    elif [ "${name%.*}" = "$name" ]; then
        verdict refuse "*.$name would allow a whole top-level domain"
    elif is_shared_hosting "$name"; then
        verdict confirm "Allows every subdomain of $name. Anyone can get a subdomain on this shared hosting, so it can be used to leak data"
    else
        verdict confirm "Allows every subdomain of $name"
    fi
}

# 第 1 引数（小文字のホスト名）が、誰でもサブドメインを持てる共有のホスティングの名前か、その下なら真を返す。
is_shared_hosting() {
    case "$1" in
        github.io | *.github.io | githubusercontent.com | *.githubusercontent.com | vercel.app | *.vercel.app \
            | netlify.app | *.netlify.app | pages.dev | *.pages.dev | workers.dev | *.workers.dev \
            | herokuapp.com | *.herokuapp.com | web.app | *.web.app | firebaseapp.com | *.firebaseapp.com \
            | azurewebsites.net | *.azurewebsites.net | cloudfront.net | *.cloudfront.net \
            | amazonaws.com | *.amazonaws.com | blob.core.windows.net | *.blob.core.windows.net \
            | glitch.me | *.glitch.me | onrender.com | *.onrender.com | fly.dev | *.fly.dev \
            | ngrok.io | *.ngrok.io | ngrok-free.app | *.ngrok-free.app | trycloudflare.com | *.trycloudflare.com)
            return 0
            ;;
    esac
    return 1
}

is_interpreter() {
    case "$1" in
        bash | sh | zsh | dash | ksh | csh | tcsh | fish | pwsh | busybox)
            return 0
            ;;
        python | python3 | node | nodejs | npx | bun | deno | ruby | perl | php | lua | osascript)
            return 0
            ;;
        env | sudo | su | doas | exec | eval | command | nohup | time | nice | timeout | watch)
            return 0
            ;;
        xargs | find | awk | gawk | sed | ssh | open)
            return 0
            ;;
        python[0-9]* | ruby[0-9]* | perl[0-9]* | node[0-9]* | php[0-9]*)
            case "$1" in
                *[0-9.]) return 0 ;;
            esac
            ;;
    esac
    return 1
}

# 第 1 引数のコマンドの名前が、作業ディレクトリの設定ファイルやビルドの定義から処理を動かせる道具なら真を返す。
runs_project_code() {
    case "$1" in
        make | gmake | cmake | npm | yarn | pnpm | git | java | mvn | gradle | cargo | go | rake | bundle | pip | pip3 | uv | poetry | tox)
            return 0
            ;;
    esac
    return 1
}

judge_exclude() {
    if ! pattern=$(sa_trim "$1"); then
        verdict refuse "$CANNOT_JUDGE"
        return
    fi
    JUDGED_VALUE=$pattern
    # macOS は ſ（U+017F）を s と同じ名前として扱うため、ASCII 以外の文字を含むコマンドの名前は、
    # インタープリタかを確かめられない（lib.sh の sa_lower の説明）。
    if ! sa_is_printable_ascii "$pattern"; then
        verdict refuse "The pattern has a character outside printable ASCII, so the command cannot be identified"
        return
    fi
    case "$pattern" in
        "" | "*")
            verdict refuse "Would run every command outside the sandbox"
            return
            ;;
        *\'* | *\"* | *\`* | *\$* | *\;* | *\|* | *\&* | *\<* | *\>* | *\(* | *\)* | *\\*)
            verdict refuse "Not readable as a command pattern (do not use quotes or shell symbols)"
            return
            ;;
    esac
    first=${pattern%% *}
    if ! command_name=$(sa_lower "${first##*/}"); then
        verdict refuse "$CANNOT_JUDGE"
        return
    fi
    case "$first" in
        *\** | *\?* | *\[* | *\]* | *\{* | *\}*)
            verdict refuse "Wildcards are not allowed in the command name"
            return
            ;;
        *=*)
            verdict refuse "Do not start with an environment variable"
            return
            ;;
    esac
    if [ -z "$command_name" ]; then
        verdict refuse "Not readable as a command pattern"
        return
    fi
    if is_interpreter "$command_name"; then
        verdict refuse "$command_name can run anything, so it must stay inside the sandbox"
        return
    fi
    case "$first" in
        */*)
            verdict confirm "$first is a file given by path. If it is in a writable place such as the working directory, a sandboxed command could rewrite it and then run it outside the sandbox. Check that it cannot be rewritten"
            return
            ;;
    esac
    if runs_project_code "$command_name"; then
        verdict confirm "$command_name runs steps written in config or build files of the working directory, so those steps would also run outside the sandbox"
        return
    fi
    # 外で動くコマンドには、ファイルと通信の制限がかからない。接続先を引数で変えられる道具（curl など）や、
    # ほかのプログラムを起動できる道具（vim、tar など）は数えきれないため、一覧に当たらなくても ok にしない。
    verdict confirm "$command_name would run outside the sandbox with no file or network limits. Check that its arguments cannot change the destination or start other programs. Put write and publish operations in --deny and the rest in --allow"
}

judge_machlookup() {
    if ! name=$(sa_trim "$1"); then
        verdict refuse "$CANNOT_JUDGE"
        return
    fi
    JUDGED_VALUE=$name
    case "$name" in
        *.*) ;;
        *)
            verdict refuse "Write one service name such as com.apple.trustd.agent"
            return
            ;;
    esac
    case "$name" in
        *[!A-Za-z0-9.-]* | .* | *. | *..* | -* | *.-*)
            verdict refuse "Write one service name such as com.apple.trustd.agent (no wildcards)"
            return
            ;;
    esac
    verdict confirm "The sandbox cannot limit what $name does"
}

# --- MCP ------------------------------------------------------------------------------------

MCP_FORM_REFUSAL="Write one MCP tool as mcp__<server>__<tool> or mcp__<server>__* (names use only letters, digits, _ . and -; no mcp__*, mcp__<server>, wildcards inside a name, parentheses, or spaces)"

# 第 1 引数が MCP のツールの規則として受け付ける形なら、完全な名前は full、サーバーのすべてのツールは server を
# 出して真を返す。ほかの形は偽を返す。mcp-allow-hook.sh の MATCH_FILTER が数える形のうち、名前が英数字と _ . - だけの
# ものに限る（フックが数えない形を足させない）。サーバーの名前は、mcp__ の後の最初の __ の前までとする。
mcp_rule_form() {
    case "$1" in
        mcp__*) ;;
        *) return 1 ;;
    esac
    _mcp_rest=${1#mcp__}
    case "$_mcp_rest" in
        *__*) ;;
        *) return 1 ;;
    esac
    _mcp_server=${_mcp_rest%%__*}
    _mcp_tool=${_mcp_rest#*__}
    [ -n "$_mcp_server" ] && [ -n "$_mcp_tool" ] || return 1
    case "$_mcp_server" in
        *[!A-Za-z0-9_.-]*) return 1 ;;
    esac
    if [ "$_mcp_tool" = "*" ]; then
        printf server
        return 0
    fi
    case "$_mcp_tool" in
        *[!A-Za-z0-9_.-]*) return 1 ;;
    esac
    printf full
}

# 設定ファイルの第 1 引数の項目（JSON のパスの配列）を、第 2 引数の jq の式で調べた結果を出す。式は、項目の
# 値（ないときは null）を受け取り、第 3 引数を $value として使える。設定ファイルがないときは null を渡した結果を出す。読めない（サンドボックスの
# 中から実行したときなど）か、あるかないかを確かめられないときは unknown を出す。読めるのに JSON でないときと、
# 式が失敗したときは偽を返す（判定できない）。
setting_query() {
    if [ ! -e "$SETTINGS" ]; then
        if sa_is_absent "$SETTINGS"; then
            jq -rn --arg value "${3:-}" "null | $2" 2>/dev/null
            return
        fi
        printf unknown
        return 0
    fi
    if ! cat "$SETTINGS" >/dev/null 2>&1; then
        printf unknown
        return 0
    fi
    jq -r --argjson key "$1" --arg value "${3:-}" "getpath(\$key) | $2" "$SETTINGS" 2>/dev/null
}

judge_mcpallow() {
    JUDGED_VALUE=$1
    if ! form=$(mcp_rule_form "$1"); then
        verdict refuse "$MCP_FORM_REFUSAL"
        return
    fi
    if ! in_deny=$(setting_query '["permissions","deny"]' \
        'if . == null then "no" elif type == "array" then (if any(.[]; . == $value) then "yes" else "no" end) else error("not an array") end' "$1"); then
        verdict refuse "$CANNOT_JUDGE"
        return
    fi
    case "$in_deny" in
        yes)
            verdict refuse "The same name is already in permissions.deny. deny is evaluated before allow, so adding it to allow has no effect. The user decides in the settings file whether to remove it from deny"
            return
            ;;
        no) deny_note="" ;;
        unknown) deny_note=". Could not read the settings to see whether the same name is in permissions.deny (add will check)" ;;
        *)
            verdict refuse "$CANNOT_JUDGE"
            return
            ;;
    esac
    if [ "$form" = server ]; then
        # mcp_rule_form はコマンドの置換（サブシェル）で動くため、サーバーの名前はここで取り出す。
        server=${1#mcp__}
        server=${server%%__*}
        verdict confirm "Lets every tool of server ${server} run without approval, including write tools the server adds later. Use it only after checking on the server side that there are no write tools (docs/allowance-flow.md, 7.4)${deny_note}"
        return
    fi
    verdict confirm "Before adding $1, check its description in /mcp to be sure it only reads. Add a tool that changes anything with mcpdeny instead${deny_note}"
}

judge_mcpdeny() {
    JUDGED_VALUE=$1
    if ! form=$(mcp_rule_form "$1"); then
        verdict refuse "$MCP_FORM_REFUSAL"
        return
    fi
    if [ "$form" = server ]; then
        verdict refuse "Denying a whole server would also block the read tools you allowed (docs/sandbox-rules.md, principle 16). Add each tool that changes anything by its full name"
        return
    fi
    verdict ok "This narrows access. Calls to $1 will be denied, and the user does that work in the service itself"
}

judge_mcpserver() {
    url=$1
    JUDGED_VALUE=$url
    if ! sa_is_printable_ascii "$url"; then
        verdict refuse "The URL has a character outside printable ASCII"
        return
    fi
    case "$url" in
        *" "* | *\'* | *\"* | *\`* | *\\* | *\$* | *\<* | *\>* | *\{* | *\}* | *\|*)
            verdict refuse "Do not use spaces, quotes, or the symbols \` \\ \$ < > { } | in the URL"
            return
            ;;
        https://*) ;;
        *)
            verdict refuse "Only remote server URLs starting with https:// are accepted. http:// is not encrypted, and another program on the machine could listen on a localhost port. For a stdio server (serverCommand), the user edits the settings file directly"
            return
            ;;
    esac
    host=${url#https://}
    host=${host%%/*}
    case "$host" in
        "" | "*" | *@*)
            verdict refuse "The host in the URL must not be only a wildcard and must not include user information (@)"
            return
            ;;
    esac
    # 先頭の *. をすべて除き、ポートを除いた名前にドットがなければ、トップレベルドメイン全体に当たる
    # （domain の *.TLD と同じ扱い）。*.* のようにワイルドカードだけの名前も、ドットのないものとして断る。
    name=$host
    while :; do
        case "$name" in
            \*.*) name=${name#\*.} ;;
            *) break ;;
        esac
    done
    name=${name%%:*}
    case "$name" in
        *.*) ;;
        *)
            verdict refuse "$host matches a whole top-level domain or every host"
            return
            ;;
    esac
    if ! count=$(setting_query '["allowedMcpServers"]' \
        'if . == null then 0 elif type == "array" then length else error("not an array") end'); then
        verdict refuse "$CANNOT_JUDGE"
        return
    fi
    case "$count" in
        0) list_note="allowedMcpServers is missing or empty, so once this is added every other MCP server stops connecting. Add the other servers you use as well" ;;
        unknown) list_note="Could not read the settings to see whether allowedMcpServers exists. If it does not, or is empty, every other MCP server stops connecting once this is added. Add the other servers you use as well" ;;
        *[!0-9]* | "")
            verdict refuse "$CANNOT_JUDGE"
            return
            ;;
        *) list_note="Adds this server to the ${count} already in allowedMcpServers" ;;
    esac
    case "$url" in
        *\**) range_note="* matches any text, so every URL that matches $url can be used. " ;;
        *) range_note="" ;;
    esac
    verdict confirm "Allows connecting to the MCP server at $url. ${range_note}${list_note}"
}

# 判定して RESULT、REASON、JUDGED_VALUE に入れる。判定の関数が結果を入れずに戻ったときは refuse にする。
# 書き込む値は判定した値そのものにするため、判定の後に値を作り直さない。
judge() {
    RESULT=""
    REASON=""
    JUDGED_VALUE=$2
    case "$1" in
        read | write | dir) judge_path "$1" "$2" ;;
        domain) judge_domain "$2" ;;
        exclude) judge_exclude "$2" ;;
        machlookup) judge_machlookup "$2" ;;
        mcpallow) judge_mcpallow "$2" ;;
        mcpdeny) judge_mcpdeny "$2" ;;
        mcpserver) judge_mcpserver "$2" ;;
    esac
    case "$RESULT" in
        ok | confirm | refuse) ;;
        *) verdict refuse "$CANNOT_JUDGE" ;;
    esac
}

# --- check ----------------------------------------------------------------------------------

# 書き込む要素の JSON を出す。mcpserver は {"serverUrl": 値}、ほかは値の文字列である。
setting_item() {
    if [ "$KIND" = mcpserver ]; then
        jq -cn --arg value "$JUDGED_VALUE" '{serverUrl: $value}'
    else
        jq -cn --arg value "$JUDGED_VALUE" '$value'
    fi
}

present_in_settings() {
    # mcpserver は、同じ serverUrl の要素があるかで判定する。
    answer=$(jq -r --arg value "$JUDGED_VALUE" --arg kind "$KIND" --argjson key "$(key_path "$KIND")" '
        getpath($key) | if type == "array" then
                          (if $kind == "mcpserver" then any(.[]; type == "object" and .serverUrl == $value)
                           else any(.[]; . == $value) end)
                        elif . == null then false
                        else error("not an array") end' "$SETTINGS" 2>/dev/null) || answer=""
    case "$answer" in
        true) printf 'yes' ;;
        false) printf 'no' ;;
        *) printf 'unknown' ;;
    esac
}

script_display_path() {
    script="$SCRIPT_DIR/allow.sh"
    for home in "$REAL_HOME" "$HOME_DIR"; do
        [ -n "$home" ] || continue
        case "$script" in
            "$home"/*)
                printf '~/%s' "$(sa_quote "${script#"$home"/}")"
                return
                ;;
        esac
    done
    sa_quote "$script"
}

add_command() {
    printf 'sh %s add %s %s --reason %s' "$(script_display_path)" "$KIND" "$(sa_quote "$VALUE")" "$(sa_quote '<reason>')"
    if [ "$KIND" = exclude ]; then
        printf ' --deny %s --allow %s' "$(sa_quote '<pattern to deny>')" "$(sa_quote '<pattern to allow>')"
    fi
    if [ "$RESULT" = confirm ]; then
        printf ' --yes'
    fi
}

run_check() {
    judge "$KIND" "$VALUE"
    sa_out kind "$KIND"
    sa_out value "$VALUE"
    sa_out result "$RESULT"
    sa_out reason "$REASON"
    sa_out present "$(present_in_settings)"
    if [ "$RESULT" != refuse ]; then
        sa_out command "$(add_command)"
    fi
    return 0
}

# --- add ------------------------------------------------------------------------------------

permission_rule() {
    rule=$(sa_trim "$1") || return 1
    case "$rule" in
        [A-Za-z]*\(*\)) printf '%s' "$rule" ;;
        *) printf 'Bash(%s)' "$rule" ;;
    esac
}

# --deny と --allow の規則を検査し、問題があれば RULE_ERROR に理由を入れる。
check_rule() {
    case "$2" in
        Bash\(*\)) ;;
        *)
            RULE_ERROR="$1 takes a Bash(...) rule or a command pattern: $2"
            return
            ;;
    esac
    body=${2#Bash(}
    if ! body=$(sa_trim "${body%)}"); then
        RULE_ERROR="cannot read the $1 rule (${CANNOT_JUDGE}): $2"
        return
    fi
    # ASCII 以外の文字を含む規則は、Claude Code が実際のコマンドに一致させるかを確かめられない。--deny では、
    # 効かない規則と一緒に excludedCommands を書き込むことになるため断る。
    if ! sa_is_printable_ascii "$body"; then
        RULE_ERROR="the $1 rule has a character outside printable ASCII, so it cannot be verified to match: $2"
        return
    fi
    case "$body" in
        "" | "*")
            RULE_ERROR="the $1 rule is too broad: $2"
            return
            ;;
    esac
    if [ "$1" = --allow ]; then
        judge_exclude "$body"
        if [ "$RESULT" = refuse ]; then
            RULE_ERROR="this rule cannot be used with $1 (${REASON}): $2"
            return
        fi
        # --allow は、一緒に外に出すコマンドの操作だけに限る。関係のない広い規則（Bash(rm *) など）を、
        # exclude の追加にまぎれて permissions.allow に入れさせない。
        if [ "$KIND" = exclude ]; then
            if ! excluded=$(sa_trim "$VALUE"); then
                RULE_ERROR="cannot compare the $1 rule with the command that runs outside the sandbox (${CANNOT_JUDGE}): $2"
                return
            fi
            prefix=${excluded%" *"}
            case "$body" in
                "$prefix" | "$prefix "*) ;;
                *)
                    RULE_ERROR="$1 takes only operations of the command that runs outside the sandbox (${excluded}): $2"
                    return
                    ;;
            esac
        fi
    fi
}

json_append() {
    printf '%s' "$1" | jq -c --arg item "$2" '. + [$item]'
}

# 書き込まない理由があれば、それを出して偽を返す。なければ何も出さずに真を返す。理由を出す途中で失敗しても、
# 偽を返すため書き込まない。
refusal_reason() {
    if [ "$RESULT" = refuse ]; then
        printf '%s' "$REASON"
    elif [ "$RESULT" = confirm ] && [ "$YES" -eq 0 ]; then
        printf 'Needs confirmation (%s). Add --yes to write it' "$REASON"
    elif [ -n "$RULE_ERROR" ]; then
        printf '%s' "$RULE_ERROR"
    elif [ "$KIND" != exclude ] && { [ "$DENY_RULES" != '[]' ] || [ "$ALLOW_RULES" != '[]' ]; }; then
        printf -- '--deny and --allow can be used only with exclude'
    elif [ "$HAS_ASK" -eq 1 ]; then
        printf 'Rules that ask for approval are not used. Put operations to block in --deny and operations to run without approval in --allow'
    elif [ "$KIND" = exclude ] && [ "$DENY_RULES" = '[]' ]; then
        printf 'For a command that runs outside the sandbox, name the operations to block with --deny'
    elif [ -z "$(sa_trim "$REASON_TEXT")" ]; then
        printf -- 'Say what it is for with --reason'
    else
        return 0
    fi
    return 1
}

UPDATE_FILTER='
  def add_value($path; $value):
    getpath($path) as $current
    | if $current == null then setpath($path; [$value])
      elif ($current | type) != "array" then error(($path | join(".")) + " is not an array")
      elif any($current[]; . == $value) then .
      else setpath($path; $current + [$value])
      end;
  add_value($key; $item)
  | reduce $deny[] as $rule (.; add_value(["permissions", "deny"]; $rule))
  | reduce $allow[] as $rule (.; add_value(["permissions", "allow"]; $rule))'

prepare_change() {
    CANNOT_READ="cannot read $SETTINGS. Check that it exists and run this in your own terminal (outside the sandbox)"
    cat "$SETTINGS" > "$BEFORE_RAW" 2>/dev/null || sa_die "$CANNOT_READ"
    jq -e 'type == "object"' "$BEFORE_RAW" >/dev/null 2>&1 \
        || sa_die "$SETTINGS is not a JSON object"
    jq . "$BEFORE_RAW" > "$BEFORE" 2>/dev/null || sa_die "cannot format $SETTINGS"
    item=$(setting_item) && [ -n "$item" ] || sa_die "cannot build the value to write to $SETTINGS"
    jq --argjson item "$item" --argjson key "$(key_path "$KIND")" \
        --argjson deny "$DENY_RULES" --argjson allow "$ALLOW_RULES" \
        "$UPDATE_FILTER" "$BEFORE_RAW" > "$AFTER" 2>"$WORK_DIR/error" \
        || sa_die "cannot update $SETTINGS ($(cat "$WORK_DIR/error"))"
}

write_change() {
    # 設定ファイルがシンボリックリンクなら、リンクを保つために実体に書き込む。
    target=$(sa_resolve "$SETTINGS") && [ -n "$target" ] || sa_die "cannot resolve the symlinks of $SETTINGS"
    if ! backup=$(sa_backup "$target") || [ -z "$backup" ]; then
        sa_die "cannot back up $target. Run this in your own terminal (outside the sandbox)"
    fi
    sa_out backup "$backup"
    sa_write_atomic "$target" "$AFTER" \
        || sa_die "cannot write to $target. Run this in your own terminal (outside the sandbox)"
    if ! jq empty "$target" 2>/dev/null; then
        if sa_write_atomic "$target" "$BEFORE_RAW"; then
            sa_die "the write could not be verified, so the file was restored"
        fi
        sa_die "the write could not be verified and the file could not be restored. Restore it from the backup (${backup}). The backup holds the content before the first write of the day, without values added later that day"
    fi
    sa_out written yes
}

# 記録の行を作る。日付か設定項目の名前を作れなければ偽を返す。--reason の値は制御文字を含まない（parse_options）。
change_record() {
    _day=$(date +%Y-%m-%d) && [ -n "$_day" ] || return 1
    _key=$(key_name "$KIND") && [ -n "$_key" ] || return 1
    _reason=$(sa_trim "$REASON_TEXT") || return 1
    printf '%s\t%s\t%s\t%s\tdeny=%s\tallow=%s' "$_day" "$_key" "$JUDGED_VALUE" "$_reason" "$DENY_RULES" "$ALLOW_RULES"
}

record_change() {
    log=${SANDBOX_ALLOW_LOG:-$HOME_DIR/.claude/sandbox-allow.log}
    if ! text=$(change_record); then
        sa_out log_written no
        sa_out warning "could not build the log line. Added $JUDGED_VALUE to $(key_path "$KIND") (--reason: ${REASON_TEXT})"
        return
    fi
    if (printf '%s\n' "$text" >> "$log") 2>/dev/null; then
        sa_out log_written yes
    else
        sa_out log_written no
        sa_out warning "could not write to $log. The line was: $text"
    fi
}

run_add() {
    judge "$KIND" "$VALUE"
    sa_out kind "$KIND"
    sa_out value "$VALUE"
    sa_out result "$RESULT"
    if ! reason=$(refusal_reason); then
        sa_out written no
        sa_out reason "$reason"
        return 1
    fi

    WORK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/sandbox-allow.XXXXXX") || sa_die "cannot create a temporary directory"
    trap 'rm -rf "$WORK_DIR"' EXIT
    BEFORE_RAW="$WORK_DIR/raw"
    BEFORE="$WORK_DIR/before"
    AFTER="$WORK_DIR/after"
    prepare_change

    # cmp は、同じなら 0、違えば 1、比べられなければ 2 を返す。
    cmp -s "$BEFORE" "$AFTER"
    case $? in
        0)
            sa_out already_present yes
            sa_out written no
            return 0
            ;;
        1) ;;
        *) sa_die "cannot compare $SETTINGS before and after the change" ;;
    esac
    sa_out already_present no
    # diff は、違えば 1 を返す。2 以上は失敗である。
    diff -u "$BEFORE" "$AFTER" > "$WORK_DIR/diff"
    [ "$?" -le 1 ] || sa_die "cannot build the diff of $SETTINGS"
    printf 'diff:\n'
    sed -e '1,2d' -e 's/^/  /' "$WORK_DIR/diff" || sa_die "cannot show the diff of $SETTINGS"
    if [ "$DRY_RUN" -eq 1 ]; then
        sa_out written "no (dry run)"
        return 0
    fi
    write_change
    record_change
}

# --- 引数 -----------------------------------------------------------------------------------

usage_error() {
    sa_die "$1
$USAGE_MESSAGE" 2
}

parse_options() {
    while [ $# -gt 0 ]; do
        case "$1" in
            --settings | --home | --reason | --deny | --allow | --ask)
                [ $# -ge 2 ] || usage_error "$1 needs a value"
                ! sa_has_control "$2" || usage_error "the value of $1 has a control character"
                case "$1" in
                    --settings) SETTINGS=$2 ;;
                    --home) HOME_DIR=$2 ;;
                    --reason) REASON_TEXT=$2 ;;
                    --deny | --allow)
                        rule=$(permission_rule "$2") || sa_die "cannot read the $1 rule (${CANNOT_JUDGE})"
                        check_rule "$1" "$rule"
                        if [ "$1" = --deny ]; then
                            DENY_RULES=$(json_append "$DENY_RULES" "$rule") || sa_die "cannot add the $1 rule"
                        else
                            ALLOW_RULES=$(json_append "$ALLOW_RULES" "$rule") || sa_die "cannot add the $1 rule"
                        fi
                        ;;
                    --ask) HAS_ASK=1 ;;
                esac
                shift 2
                ;;
            --yes) YES=1; shift ;;
            --dry-run) DRY_RUN=1; shift ;;
            *) usage_error "unknown argument: $1" ;;
        esac
    done
}

main() {
    [ $# -ge 3 ] || usage_error "missing arguments"
    COMMAND=$1
    KIND=$2
    VALUE=$3
    shift 3
    case "$COMMAND" in
        check | add) ;;
        *) usage_error "unknown command: $COMMAND" ;;
    esac
    key_path "$KIND" >/dev/null || usage_error "unknown kind: $KIND"
    ! sa_has_control "$VALUE" || usage_error "the value has a control character"
    command -v jq >/dev/null 2>&1 || sa_die "jq was not found" 2

    HOME_DIR=${HOME:-}
    SETTINGS=""
    REASON_TEXT=""
    DENY_RULES='[]'
    ALLOW_RULES='[]'
    HAS_ASK=0
    RULE_ERROR=""
    YES=0
    DRY_RUN=0
    parse_options "$@"

    ! sa_has_control "$HOME_DIR" || sa_die "the home directory path has a control character"
    HOME_DIR=$(sa_normalize "$HOME_DIR") && [ -n "$HOME_DIR" ] || sa_die "cannot read the home directory path"
    # 解決できないときは空にする。パスの判定は refuse にする（judge_path）。
    REAL_HOME=$(sa_resolve "$HOME_DIR") || REAL_HOME=""
    SETTINGS=${SETTINGS:-$HOME_DIR/.claude/settings.json}
    if [ "$COMMAND" = check ]; then
        run_check
    else
        run_add
    fi
}

main "$@"
