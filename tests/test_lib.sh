# skills/sandbox-allow/scripts/lib.sh の、シェルと jq の 2 通りで書いた処理が同じ結果を返すかを検査する。
# tests/run.sh から読み込まれる。deny-prompt-hook.sh は、シンボリックリンクを解決する前の比べに jq の側を、
# 解決した後の比べにシェルの側を使うため、ずれると 2 つの比べが食い違う。

# 第 1 引数の名前の処理を、標準入力の表（1 行に 1 つの入力。2 つの値は | で区切る）でシェルと jq の両方に通し、
# 行ごとに「入力、シェルの結果、jq の結果」をタブで区切って出す。lib.sh を読み込むのは、このサブシェルの中だけにする。
lib_compare() (
    . skills/sandbox-allow/scripts/lib.sh
    while IFS='|' read -r first second; do
        case "$1" in
            normalize)
                shell_result=$(sa_normalize "$first")
                jq_result=$(jq -nr --arg path "$first" "$SA_JQ_PATH_DEFS"' $path | normalize')
                ;;
            within)
                if sa_is_within "$first" "$second"; then shell_result=true; else shell_result=false; fi
                jq_result=$(jq -nr --arg path "$first" --arg dir "$second" "$SA_JQ_PATH_DEFS"' $dir | contains_path($path)')
                ;;
        esac
        printf '%s|%s\t%s\t%s\n' "$first" "$second" "$shell_result" "$jq_result"
    done
)

LIB_TAB=$(printf '\t')
while IFS=$LIB_TAB read -r input shell_result jq_result; do
    [ -n "$input" ] || continue
    assert_eq "lib.sh: sa_normalize と jq の normalize が一致する [$input]" "$shell_result" "$jq_result"
done <<EOF
$(lib_compare normalize <<'LIST'
|
/|
//|
///a//b///|
/a/./b|
/a/../b|
/../a|
/a/b/..|
/a/b/../..|
/a/b/../../..|
a/b|
./a|
../a|
/a/b/|
/a*b/[c]/{d}|
/~/x|
/a b/c|
LIST
)
EOF

while IFS=$LIB_TAB read -r input shell_result jq_result; do
    [ -n "$input" ] || continue
    assert_eq "lib.sh: sa_is_within と jq の contains_path が一致する [$input]" "$shell_result" "$jq_result"
done <<EOF
$(lib_compare within <<'LIST'
/a|/a
/a/b|/a
/a|/a/b
/ab|/a
/a/b|/a/
/a|/a/
/a/|/a
/a|/
/|/
/a|
/a*b/c|/a*b
/axb/c|/a*b
/a[b]/c|/a[b]
/ab/c|/a[b]
/a b/c|/a b
LIST
)
EOF

# sa_is_absent は、相対パスには偽を返す（親をたどって / に着かないため）。以前は、親が自分自身になり、
# 終わらずに呼び続けた。
assert_eq "lib.sh: sa_is_absent は相対パスに偽を返す" 1 "$( (. skills/sandbox-allow/scripts/lib.sh; sa_is_absent nonexistent/x; printf '%s' "$?") )"
assert_eq "lib.sh: sa_is_absent は / のないパスに偽を返す" 1 "$( (. skills/sandbox-allow/scripts/lib.sh; sa_is_absent nonexistent; printf '%s' "$?") )"
assert_eq "lib.sh: sa_is_absent は、ないことを確かめられる絶対パスに真を返す" 0 "$( (. skills/sandbox-allow/scripts/lib.sh; sa_is_absent /nonexistent-sa/x; printf '%s' "$?") )"

# sa_quote は外の道具を使わずに、シェルに貼り付けられる形にする。
LIB_QUOTE="'"
assert_eq "lib.sh: sa_quote は記号のない値をそのまま出す" abc "$( (. skills/sandbox-allow/scripts/lib.sh; sa_quote abc) )"
assert_eq "lib.sh: sa_quote は空白を含む値を引用符で囲む" "${LIB_QUOTE}a b${LIB_QUOTE}" "$( (. skills/sandbox-allow/scripts/lib.sh; sa_quote 'a b') )"
assert_eq "lib.sh: sa_quote は空の値を引用符だけにする" "${LIB_QUOTE}${LIB_QUOTE}" "$( (. skills/sandbox-allow/scripts/lib.sh; sa_quote '') )"
assert_eq "lib.sh: sa_quote は引用符を閉じて戻す" "${LIB_QUOTE}it${LIB_QUOTE}\\${LIB_QUOTE}${LIB_QUOTE}s${LIB_QUOTE}" \
    "$( (. skills/sandbox-allow/scripts/lib.sh; sa_quote "it${LIB_QUOTE}s") )"
assert_eq "lib.sh: sa_quote の結果をシェルで読むと元の値になる" "it${LIB_QUOTE}s a ${LIB_QUOTE}x${LIB_QUOTE}" \
    "$(eval "printf '%s' $( (. skills/sandbox-allow/scripts/lib.sh; sa_quote "it${LIB_QUOTE}s a ${LIB_QUOTE}x${LIB_QUOTE}") )")"

# スクリプトの場所を求める処理は、lib.sh を読む前なので共有できず、3 つのスクリプトに同じ形で書く。
# 違うのは止めるときの終了コードだけである。allow.sh は使い方の誤りと同じ 2 を返し、2 つのフックは、
# Claude Code の通常の動作を妨げないよう 0 を返す（docs/architecture.md の 4.5）。比べる前に、フックの 0 を 2 にそろえる。
lib_script_dir() {
    sed -n '/^# Find the location of the script without outside tools/,/^SCRIPT_DIR=\$(CDPATH/p' "$1"
}
LIB_SCRIPT_DIR=$(lib_script_dir skills/sandbox-allow/scripts/allow.sh)
assert_contains "lib.sh: スクリプトの場所を求める処理が allow.sh にある" "$LIB_SCRIPT_DIR" 'SCRIPT_DIR=${0%/*}'
for script in deny-prompt-hook.sh detect-hook.sh; do
    assert_eq "lib.sh: スクリプトの場所を求める処理が allow.sh と $script で同じ形である" "$LIB_SCRIPT_DIR" \
        "$(lib_script_dir "skills/sandbox-allow/scripts/$script" | sed 's/ || exit 0$/ || exit 2/')"
done

# sa_is_unreproducible と jq の unreproducible が、同じ値を「一致を確かめられない値」とする。
LIB_TAB=$(printf '\t')
for value in '~/.ssh' '~/.ssh ' ' ~/.ssh' "$(printf '~/.ssh\t')" '/a/$HOME' '/a/${HOME}' '/a/%HOME%' '/a/`id`' '/a/\b' '/a b/c' 'plain'; do
    shell_result=$( (. skills/sandbox-allow/scripts/lib.sh; if sa_is_unreproducible "$value"; then echo true; else echo false; fi) )
    jq_result=$(jq -nr --arg value "$value" "$(. skills/sandbox-allow/scripts/lib.sh; printf '%s' "$SA_JQ_PATH_DEFS")"' $value | unreproducible')
    assert_eq "lib.sh: sa_is_unreproducible と jq の unreproducible が一致する [$value]" "$shell_result" "$jq_result"
done

# sa_lower は、ASCII の英字の大文字だけを小文字にする。小文字、数字、記号、ASCII 以外のバイトは変えない。
LIB_UPPER=ABCDEFGHIJKLMNOPQRSTUVWXYZ
LIB_LOWER=abcdefghijklmnopqrstuvwxyz
assert_eq "lib.sh: sa_lower は A から Z をすべて小文字にする" "$LIB_LOWER" "$( (. skills/sandbox-allow/scripts/lib.sh; sa_lower "$LIB_UPPER") )"
assert_eq "lib.sh: sa_lower は小文字と記号と数字を変えない" "$LIB_LOWER/0-9_.~ " "$( (. skills/sandbox-allow/scripts/lib.sh; sa_lower "$LIB_LOWER/0-9_.~ ") )"
assert_eq "lib.sh: sa_lower は ASCII 以外のバイトを変えない" "/users/é/ſsh/x" "$( (. skills/sandbox-allow/scripts/lib.sh; sa_lower "/Users/é/ſsh/X") )"
assert_eq "lib.sh: sa_lower は空の値に空を返す" "" "$( (. skills/sandbox-allow/scripts/lib.sh; sa_lower "") )"
assert_eq "lib.sh: sa_lower は改行を含む値もそのまま小文字にする" "$(printf 'a\nb')" "$( (. skills/sandbox-allow/scripts/lib.sh; sa_lower "$(printf 'A\nB')") )"

# sa_each は、空でない部分ごとに関数を呼び、空の一覧と、関数の偽に偽を返す。
lib_each_status() (
    . skills/sandbox-allow/scripts/lib.sh
    lib_echo() { printf '[%s]' "$1"; }
    lib_false_at_b() { printf '[%s]' "$1"; [ "$1" != b ]; }
    case $1 in
        empty) sa_each : lib_echo "" ;;
        separators) sa_each : lib_echo ":::" ;;
        stop) sa_each : lib_false_at_b "a:b:c" ;;
        parts) sa_each : lib_echo "a::b:" ;;
        glob) sa_each "$SA_NL" lib_echo "*" ;;
    esac
    printf ' %s' "$?"
)
assert_eq "lib.sh: sa_each は空の一覧に偽を返す" " 1" "$(lib_each_status empty)"
assert_eq "lib.sh: sa_each は区切りだけの一覧に偽を返す" " 1" "$(lib_each_status separators)"
assert_eq "lib.sh: sa_each は関数が偽を返したところで止める" "[a][b] 1" "$(lib_each_status stop)"
assert_eq "lib.sh: sa_each は空の部分を飛ばす" "[a][b] 0" "$(lib_each_status parts)"
assert_eq "lib.sh: sa_each はワイルドカードを展開しない" "[*] 0" "$(lib_each_status glob)"
# 呼ぶ関数には呼び出しの前の IFS と noglob を渡し、呼び出しの後も変えない。
lib_each_env() (
    . skills/sandbox-allow/scripts/lib.sh
    IFS=,
    case $1 in noglob) set -f ;; esac
    lib_show() {
        case $- in *f*) printf 'f' ;; *) printf '-' ;; esac
        printf '%s' "$IFS"
    }
    sa_each : lib_show "a"
    printf '|'
    lib_show
)
assert_eq "lib.sh: sa_each は呼ぶ関数と呼び出しの後に IFS と noglob を戻す [noglob なし]" "-,|-," "$(lib_each_env plain)"
assert_eq "lib.sh: sa_each は呼ぶ関数と呼び出しの後に IFS と noglob を戻す [noglob あり]" "f,|f," "$(lib_each_env noglob)"

# sa_is_printable_ascii は、空白から ~ まで（0x20 から 0x7e）だけを真にする。sa_has_control は制御文字を真にする。
lib_byte_result() (
    . skills/sandbox-allow/scripts/lib.sh
    value=$(printf "a$1b")
    if "$2" "$value"; then printf true; else printf false; fi
)
while IFS='|' read -r label byte ascii control; do
    [ -n "$label" ] || continue
    assert_eq "lib.sh: sa_is_printable_ascii [$label]" "$ascii" "$(lib_byte_result "$byte" sa_is_printable_ascii)"
    assert_eq "lib.sh: sa_has_control [$label]" "$control" "$(lib_byte_result "$byte" sa_has_control)"
done <<'LIST'
タブ|\011|false|true
0x1f|\037|false|true
空白|\040|true|false
~|\176|true|false
0x7f|\177|false|true
0x80 以上|\303\251|false|false
LIST

# 2 つのフックが lib.sh のないときに使う skipped_note の代わりの定義は、lib.sh の定義と同じ引数の形にする。
LIB_SKIPPED=$(sed -n 's/^  def skipped_note(\([^)]*\)).*/\1/p' skills/sandbox-allow/scripts/lib.sh)
assert_eq "lib.sh: skipped_note の引数の形" '$total; $done; $max; $noun' "$LIB_SKIPPED"
for script in deny-prompt-hook.sh detect-hook.sh; do
    assert_eq "lib.sh: $script の skipped_note の代わりの定義が lib.sh と同じ引数の形である" "$LIB_SKIPPED" \
        "$(sed -n "s/.*SA_JQ_MESSAGE_DEFS='def skipped_note(\([^)]*\)).*/\1/p" "skills/sandbox-allow/scripts/$script")"
done
