# allow.sh、install.sh と 2 つのフックが共有する処理。POSIX シェルで動く。

# フックが 1 回に allow.sh check で判定する値の数の上限。
SA_MAX_CHECKS=3

sa_out() {
    printf '%s: %s\n' "$1" "$2"
}

sa_die() {
    printf 'error: %s\n' "$1" >&2
    exit "${2:-1}"
}

sa_trim() {
    _value=$1
    _value=${_value#"${_value%%[![:space:]]*}"}
    _value=${_value%"${_value##*[![:space:]]}"}
    printf '%s' "$_value"
}

# 改行 1 文字。行の一覧を sa_each で分けるときに区切りに使う。
SA_NL='
'

# 第 3 引数の文字列を第 1 引数の文字で区切り、空でない部分ごとに、第 2 引数の名前の関数をその部分を引数にして呼ぶ。
# 関数が 1 回でも偽を返せば、そこで止めて偽を返す。空でない部分が 1 つもなければ偽を返す。判定に使う一覧が
# 空になるのは、一覧を作れなかったときだけであるため、空の一覧で「どれにも当たらない」と判定させない。
# 一覧（改行や「:」で区切ったもの）の要素を、関数で 1 つずつ確かめる処理は、すべてこの関数を使う。
# 区切りながら値を組み立てる処理（sa_normalize）は、結果を変数に積むため、この関数を使わない。
# この関数の作り方は次のとおりである:
# - here-document は一時ファイルを作れないと黙って空になり、判定が許可する側に倒れるため使わない。
# - 区切る間だけ IFS を変え、ワイルドカードを展開しない（set -f）。呼ぶ関数には、呼び出しの前の IFS と
#   noglob を戻して渡す。サブシェルで動くため、呼び出し元の IFS と noglob も変えない。
# 呼ぶ関数はサブシェルの中で動くため、変数を変えても呼び出し元に残らない。結果は出力で返す。
sa_each() (
    _sa_each_func=$2
    _sa_each_found=no
    case $- in
        *f*) _sa_each_noglob=yes ;;
        *) _sa_each_noglob=no ;;
    esac
    _sa_each_ifs_set=${IFS+yes}
    _sa_each_ifs=${IFS-}
    set -f
    IFS=$1
    set -- $3
    if [ "$_sa_each_ifs_set" = yes ]; then
        IFS=$_sa_each_ifs
    else
        unset IFS
    fi
    [ "$_sa_each_noglob" = yes ] || set +f
    for _sa_each_part do
        [ -n "$_sa_each_part" ] || continue
        _sa_each_found=yes
        "$_sa_each_func" "$_sa_each_part" || exit 1
    done
    [ "$_sa_each_found" = yes ]
)

# ASCII の英字だけを小文字にする。保護対象やスクリプトのパスを、解決の後に大文字と小文字を区別せずに
# 比べるときに使う。外の道具を使わないため、道具の失敗で一部だけが変換されることはない。出力できなければ
# 偽を返す。
# 大文字と小文字の扱い（このリポジトリで正とする説明。ほかの場所はここを参照する）:
# - macOS の既定のファイルシステムは、大文字と小文字だけが違うパスを同じ場所として扱う。Claude Code と
#   サンドボックスがどう扱うかは確かめていないため、ASCII の大文字と小文字は区別せずに比べる。
# - ASCII 以外の大文字と小文字（É と é など）と Unicode の正規化の違い（NFC と NFD）は、ここではそろえない。
#   macOS はそれらも同じ場所として扱うため、そろえずに比べると、同じ場所を違う場所と判定しうる。
# - シンボリックリンクの解決（sa_resolve）は、書き方をファイルシステムが持つものにそろえるとは限らない。
#   シェルによって違い、/bin/sh（bash 3.2）は入力の書き方のまま返し、dash はそろえる。macOS は ſ（U+017F）を s と同じ名前として扱うため、ASCII 以外の文字を含む書き方は、
#   ASCII だけの別の書き方と同じ場所を指しうる。
# - 同じ場所を違う場所と判定すると、どの比べも許可する側に倒れる。問いのフックでは「スクリプトは書き換え
#   られる場所の外にある」として許可し、allow.sh では「保護対象に重ならない」として ok か confirm にする。
#   そのため、比べる両方の側のどちらかに、ASCII の印字できる文字（空白から ~ まで）以外のバイトがあれば、
#   比べを確かめられないものとして扱う。問いのフックは、スクリプトとその実体のパスと、解決した書き換え
#   られるディレクトリのどれかにあれば許可しない。allow.sh は、保護対象のパス（ホームとその実体を含む）と、
#   判定するパス（解決の前と後）のどれかにあれば refuse にする。名前として解決される値でも同じで、
#   allow.sh は、excludedCommands のパターンと、--deny・--allow の規則にあるときも refuse にする。
sa_lower() (
    LC_ALL=C
    _rest=$1
    _out=
    while :; do
        _before=${_rest%%[A-Z]*}
        _out=$_out$_before
        [ "$_before" != "$_rest" ] || break
        _rest=${_rest#"$_before"}
        _tail=${_rest#?}
        case ${_rest%"$_tail"} in
            A) _out=${_out}a ;; B) _out=${_out}b ;; C) _out=${_out}c ;; D) _out=${_out}d ;;
            E) _out=${_out}e ;; F) _out=${_out}f ;; G) _out=${_out}g ;; H) _out=${_out}h ;;
            I) _out=${_out}i ;; J) _out=${_out}j ;; K) _out=${_out}k ;; L) _out=${_out}l ;;
            M) _out=${_out}m ;; N) _out=${_out}n ;; O) _out=${_out}o ;; P) _out=${_out}p ;;
            Q) _out=${_out}q ;; R) _out=${_out}r ;; S) _out=${_out}s ;; T) _out=${_out}t ;;
            U) _out=${_out}u ;; V) _out=${_out}v ;; W) _out=${_out}w ;; X) _out=${_out}x ;;
            Y) _out=${_out}y ;; Z) _out=${_out}z ;;
            *) exit 1 ;;
        esac
        _rest=$_tail
    done
    printf '%s' "$_out"
)

# 第 1 引数が ASCII の印字できる文字（空白から ~ まで）だけでできていれば真を返す。tr などの外の道具を
# 使わないため、道具が失敗して偽の「ASCII だけ」になることはない。
sa_is_printable_ascii() (
    LC_ALL=C
    case $1 in
        *[!\ -~]*) exit 1 ;;
    esac
    exit 0
)

# 第 1 引数のパスが、macOS の /System/Volumes/Data そのものかその下にあれば真を返す（ASCII の大文字と小文字は
# 区別しない）。小文字にできないときも真を返す。/System/Volumes/Data の下は、firmlink で / の下と同じ場所を
# 指す（/System/Volumes/Data/Users は /Users）。シンボリックリンクではないため sa_resolve は書き方をそろえず、
# 文字列の比べでは同じ場所を違う場所と判定する。問いのフックはこの書き方の値で許可せず、allow.sh は refuse にする。
sa_is_data_volume_alias() {
    _alias=$(sa_lower "$1") && [ -n "$_alias" ] || return 0
    case $_alias in
        /system/volumes/data | /system/volumes/data/*) return 0 ;;
    esac
    return 1
}

# 制御文字を含めば真を返す。
sa_has_control() {
    case "$1" in
        *[[:cntrl:]]*) return 0 ;;
    esac
    return 1
}

# シェルのコマンドとして貼り付けられる形にする。
# 外の道具を使わないため、道具の失敗で値が崩れることはない。
sa_quote() {
    case "$1" in
        "" | *[!A-Za-z0-9_./:=@%+-]*) ;;
        *)
            printf '%s' "$1"
            return
            ;;
    esac
    _quote_rest=$1
    _quote_out=
    while :; do
        case $_quote_rest in
            *\'*)
                _quote_out="$_quote_out${_quote_rest%%\'*}'\\''"
                _quote_rest=${_quote_rest#*\'}
                ;;
            *)
                _quote_out=$_quote_out$_quote_rest
                break
                ;;
        esac
    done
    printf "'%s'" "$_quote_out"
}

# 第 1 引数のパスが、第 2 引数のパスそのものか、その下にあれば真を返す。
# SA_JQ_PATH_DEFS の contains_path に同じ処理がある。片方を変えるときは両方を変える（tests/test_lib.sh が
# 同じ入力で結果を比べる）。
sa_is_within() {
    case "$1" in
        "$2" | "${2%/}"/*) return 0 ;;
    esac
    return 1
}

# . と .. を解決する。シンボリックリンクは解決しない。部分ごとに結果を積むため、sa_each を使わずに
# このサブシェルの中で区切る。
# SA_JQ_PATH_DEFS の normalize に同じ処理がある。片方を変えるときは両方を変える。
sa_normalize() {
    (
        result=""
        IFS=/
        set -f
        for part in $1; do
            case "$part" in
                "" | .) ;;
                ..) result=${result%/*} ;;
                *) result="$result/$part" ;;
            esac
        done
        printf '%s\n' "${result:-/}"
    )
}

# 展開されうる文字（$ % ` \）を含むか、前後に空白がある値なら真を返す。Claude Code がこれらの値をどう読むかを
# 確かめていないため、問いのフックと allow.sh は、一致を確かめられない値として扱う。
# SA_JQ_PATH_DEFS の unreproducible に同じ処理がある。片方を変えるときは両方を変える（tests/test_lib.sh が
# 同じ入力で結果を比べる）。
sa_is_unreproducible() {
    case $1 in
        *[\$%\`\\]* | [[:space:]]* | *[[:space:]]) return 0 ;;
    esac
    return 1
}

# sa_normalize と sa_is_within を jq で書いたもの。deny-prompt-hook.sh が、シンボリックリンクを解決する前の
# 比べに使う。jq のフィルタの前に付ける。
SA_JQ_PATH_DEFS='
  # . と .. を解決する（sa_normalize と同じ）。
  def normalize:
    reduce (split("/")[] | select(. != "" and . != ".")) as $part ([];
      if $part == ".." then .[:-1] else . + [$part] end)
    | "/" + join("/");
  # 入力のディレクトリが $path そのものか、その上にあれば真を返す（sa_is_within と同じ。引数の順は逆）。
  def contains_path($path): . as $dir | $path == $dir or ($path | startswith(($dir | rtrimstr("/")) + "/"));
  # 展開されうる文字（$ % ` \）を含むか、前後に空白がある値なら真を返す（sa_is_unreproducible と同じ）。
  def unreproducible: test("[$%`\\\\]") or test("^\\s|\\s$");
'

# シンボリックリンクを解決する。存在しない末尾の部分は、そのまま残す。
# 解決できないときは偽を返す。親のディレクトリを検索できない（x の権限がない）ため、その下の名前が
# シンボリックリンクかを確かめられないときも、解決できないものとして偽を返す。
sa_resolve() (
    path=$(sa_normalize "$1") && [ -n "$path" ] || exit 1
    count=0
    while [ -L "$path" ]; do
        count=$((count + 1))
        [ "$count" -le 40 ] || exit 1
        target=$(readlink "$path") && [ -n "$target" ] || exit 1
        case "$target" in
            /*) path=$(sa_normalize "$target") ;;
            *) path=$(sa_normalize "${path%/*}/$target") ;;
        esac || exit 1
        [ -n "$path" ] || exit 1
    done
    if [ "$path" = / ]; then
        printf '/\n'
    elif [ -d "$path" ] && (CDPATH='' cd -P -- "$path" 2>/dev/null); then
        CDPATH='' cd -P -- "$path" && pwd -P
    else
        parent=${path%/*}
        parent_real=$(sa_resolve "${parent:-/}") && [ -n "$parent_real" ] || exit 1
        if [ -d "$parent_real" ] && [ ! -x "$parent_real" ]; then
            exit 1
        fi
        printf '%s/%s\n' "${parent_real%/}" "${path##*/}"
    fi
)

# 第 1 引数のパスにファイルがないことを確かめられれば真を返す。親のディレクトリを検索できない（x の権限が
# ない）ために、あるかないかを確かめられないときは偽を返す。[ -e ] は、確かめられないときも偽を返すため、
# 「ないファイルは飛ばす」処理は、[ -e ] が偽のときにこの関数で確かめる。
# 絶対パスだけを受け取る。相対パスには偽を返す（親をたどって / に着かないため）。
sa_is_absent() {
    case $1 in
        /*) ;;
        *) return 1 ;;
    esac
    [ ! -e "$1" ] && [ ! -L "$1" ] || return 1
    _sa_parent=${1%/*}
    _sa_parent=${_sa_parent:-/}
    if [ -d "$_sa_parent" ]; then
        [ -x "$_sa_parent" ]
        return
    fi
    # 親がディレクトリでないもの（ファイルか、壊れたシンボリックリンク）なら、その下には何もない。
    if [ -e "$_sa_parent" ] || [ -L "$_sa_parent" ]; then
        return 0
    fi
    sa_is_absent "$_sa_parent"
}

# その日のバックアップを 1 回だけ作り、パスを出力する。
sa_backup() {
    _day=$(date +%Y%m%d) && [ -n "$_day" ] || return 1
    _backup="$1.bak-$_day"
    [ -e "$_backup" ] || cp -p "$1" "$_backup" || return 1
    printf '%s\n' "$_backup"
}

# 一時ファイルに書いてから置き換える。途中で失敗しても元のファイルは壊れない。
sa_write_atomic() {
    # 置き換えるファイルと同じディレクトリに作る。外の道具（dirname）は使わない。
    case $1 in
        */*) _dir=${1%/*} ;;
        *) _dir=. ;;
    esac
    _tmp=$(mktemp "${_dir:-/}/.settings-XXXXXX" 2>/dev/null) && [ -n "$_tmp" ] || return 1
    if { [ ! -e "$1" ] || cp -p "$1" "$_tmp"; } 2>/dev/null \
        && cat "$2" > "$_tmp" 2>/dev/null \
        && mv -f "$_tmp" "$1" 2>/dev/null; then
        return 0
    fi
    rm -f "$_tmp"
    return 1
}

# allow.sh check を実行し、「key: value」の出力を JSON のオブジェクトにして出力する。
# 第 1 引数は allow.sh のパス、第 2 引数は種類、第 3 引数は値である。実行できないときは {} を出力する。
# allow.sh を実行するシェルは SA_SHELL で変えられる（テストが TEST_SHELL を渡す）。
# allow.sh の標準エラーは捨てる。読めない場所のパスを解決するときの cd の警告など、判定に関係しない出力が
# 多いためである。判定に失敗したときは結果が {} になり、フックの案内は「判定できない」と示す。
sa_check_json() {
    _result=$("${SA_SHELL:-sh}" "$1" check "$2" "$3" 2>/dev/null) || _result=""
    printf '%s' "$_result" | jq -R -s -c '
      split("\n") | map(capture("^(?<key>[a-z_]+): (?<value>.*)$")?) | map({key, value}) | from_entries' 2>/dev/null \
        || printf '{}'
}

# 2 つのフックの案内の文に使う jq の定義。MESSAGE_FILTER の前に付ける。
SA_JQ_MESSAGE_DEFS='
  # 判定は先頭の SA_MAX_CHECKS 件までである。$total 件のうち $done 件だけを判定したとき、ほかの件を判定して
  # いないことを示す文を出す（すべて判定したときは空の文）。$noun は「提案」や「値」である。
  def skipped_note($total; $done; $max; $noun):
    if $total > $done then "\n\($total - $done) more \($noun)(s) not judged (limit: \($max))." else "" end;
'

# 判定する値の JSON の配列（第 2 引数）の先頭から SA_MAX_CHECKS 件を allow.sh check で判定し、各要素に
# 判定の結果を加えた配列を出力する。第 1 引数は allow.sh のパスである。各要素は check（判定に使う種類）と
# value を持つ。check は出力から除き、ほかのキーはそのまま残す。要素のキーは、判定の結果の同じ名前のキーより優先する。
# 配列を読めないときや、1 件でも結果を組み立てられないときは、一部が欠けた配列を出さずに偽を返す。
sa_check_targets() (
    allow_script=$1
    items=$(printf '%s' "$2" | jq -c --argjson max "$SA_MAX_CHECKS" \
        '.[:$max][] | select(type == "object" and (.check | type) == "string" and (.value | type) == "string")' \
        2>/dev/null) || exit 1
    if [ -z "$items" ]; then
        printf '[]\n'
        exit 0
    fi
    # jq -c は 1 つの要素を 1 行に出す。
    check_item() {
        # 種類と値を 1 回の jq で、1 行目に種類、2 行目に値として取り出す。NUL などの制御文字は、コマンド置換で
        # 落ちることがあり、判定する値を正確に渡せないため、含めば jq を失敗させて偽を返す。制御文字（改行を
        # 含む）がないため、改行で 2 つに分けられる。コマンド置換は末尾の改行を落とすため、値の後ろに「.」を
        # 付けて取り出し、それを除く。
        _pair=$(printf '%s' "$1" | jq -r 'if (.check + .value) | test("[[:cntrl:]]") then error("control")
            else .check, .value + "." end' 2>/dev/null) || return 1
        case $_pair in
            *"$SA_NL"*) ;;
            *) return 1 ;;
        esac
        _kind=${_pair%%"$SA_NL"*}
        _check_value=${_pair#*"$SA_NL"}
        _check_value=${_check_value%.}
        _parsed=$(sa_check_json "$allow_script" "$_kind" "$_check_value") && [ -n "$_parsed" ] || return 1
        printf '%s' "$_parsed" | jq -c --argjson item "$1" '. + ($item | del(.check))' 2>/dev/null
    }
    checks=$(sa_each "$SA_NL" check_item "$items") || exit 1
    printf '%s\n' "$checks" | jq -s -c . 2>/dev/null
)
