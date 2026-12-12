# 判定の途中の失敗を起こすための道具。tests/run.sh から、テストより前に読み込まれる。
#
# 偽の道具（fault_tool）と、lib.sh の関数を包んだ写し（fault_scripts）は、呼び出しを $FAULT_STATE/count で
# 数え、FAULT_FROM 回目から FAULT_TO 回目までを失敗させる。それ以外の呼び出しは本物に渡す。
# 包んだ関数は、FAULT_MODE が empty なら、失敗させる呼び出しで何も出さずに成功を返す（出力の空を見ているかを
# 確かめるため）。それ以外では、何も出さずに偽を返す。

FAULT_NEVER=1000000
FAULT_WORK=$(mktemp -d "${TMPDIR:-/tmp}/fault.XXXXXX")
FAULT_WORK=$(CDPATH='' cd -P -- "$FAULT_WORK" && pwd -P)
FAULT_STATE="$FAULT_WORK/state"
mkdir -p "$FAULT_STATE"
FAULT_MODE=fail

# 第 1 引数のディレクトリに、第 2 引数の名前の偽の道具を置く。失敗させる呼び出しの終了コードは、FAULT_STATUS が
# あればそれにし、なければ 1 にする。
fault_tool() {
    fault_real=$(command -v "$2") || return 1
    printf '%s\n' '#!/bin/sh' \
        'n=0' \
        'read -r n < "$FAULT_STATE/count" || n=0' \
        'n=$((n + 1))' \
        'printf "%s\n" "$n" > "$FAULT_STATE/count"' \
        '[ "$n" -lt "$FAULT_FROM" ] || [ "$n" -gt "$FAULT_TO" ] || exit "${FAULT_STATUS:-1}"' \
        "exec '$fault_real' \"\$@\"" > "$1/$2"
    chmod +x "$1/$2"
}

# 第 1 引数のディレクトリに判定のスクリプトを写し、写した lib.sh の、第 2 引数の名前の関数を包む。
# 関数がなければ偽を返す（使われなくなった関数を包んで、確かめたつもりにならないため）。
fault_scripts() {
    mkdir -p "$1" && cp skills/sandbox-allow/scripts/*.sh "$1/" || return 1
    [ -n "${2:-}" ] || return 0
    sed "s/^$2() /${2}__fault_real() /" "$1/lib.sh" > "$1/lib.sh.new" && mv "$1/lib.sh.new" "$1/lib.sh" || return 1
    grep -q "^${2}__fault_real() " "$1/lib.sh" || return 1
    printf '%s\n' "$2() {" \
        '    _fault_n=0' \
        '    read -r _fault_n < "$FAULT_STATE/count" || _fault_n=0' \
        '    _fault_n=$((_fault_n + 1))' \
        '    printf "%s\n" "$_fault_n" > "$FAULT_STATE/count"' \
        '    if [ "$_fault_n" -ge "$FAULT_FROM" ] && [ "$_fault_n" -le "$FAULT_TO" ]; then' \
        '        [ "$FAULT_MODE" = empty ]' \
        '        return' \
        '    fi' \
        "    ${2}__fault_real \"\$@\"" \
        '}' >> "$1/lib.sh"
}

# FAULT_FROM（第 1 引数）回目から FAULT_TO（第 2 引数）回目までを失敗させて、第 3 引数より後のコマンドを実行する。
fault_once() {
    printf '0\n' > "$FAULT_STATE/count"
    (
        FAULT_FROM=$1
        FAULT_TO=$2
        export FAULT_STATE FAULT_FROM FAULT_TO FAULT_MODE
        shift 2
        "$@"
    )
}

# 失敗させずに、引数のコマンドを実行する。
fault_none() {
    fault_once "$FAULT_NEVER" "$FAULT_NEVER" "$@"
}

# 第 1 引数の名前の lib.sh の関数を失敗させる方法を出す。出力を返す関数は、何も出さずに偽を返す場合（fail）と、
# 何も出さずに真を返す場合（empty）の両方を試す。真偽だけを返す関数は fail だけを試す。
fault_modes_for() {
    case $1 in
        sa_lower | sa_normalize | sa_resolve | sa_trim | sa_backup) printf '%s' "fail empty" ;;
        *) printf '%s' fail ;;
    esac
}

# 失敗させずに第 1 引数より後のコマンドを実行し、呼び出しの回数を出す。
fault_calls() {
    fault_none "$@" >/dev/null
    read -r fault_count < "$FAULT_STATE/count"
    printf '%s' "$fault_count"
}

# fault_sweep で、すべての n を試す呼び出しの数の上限（FAULT_ALL_MAX）。これより多いときは、初めと終わりの
# FAULT_EDGE 回ずつと、その間の FAULT_MIDDLE 回を試す。多くなるのは保護対象の一覧のような繰り返しで、
# 間の呼び出しは、初めの回と同じ箇所からの呼び出しである。上限より少ない呼び出しは、箇所ごとに違う処理で
# あることが多いため、すべてを試す（以前は 16 回を超えると一部だけを試し、問いのフックの最後の箇所を見逃した）。
FAULT_ALL_MAX=40
FAULT_EDGE=6
FAULT_MIDDLE=4

# 第 1 引数の回数の呼び出しのうち、fault_sweep が試す n を 1 行に 1 つ出す。
fault_points() {
    if [ "$1" -le "$FAULT_ALL_MAX" ]; then
        fault_p=1
        while [ "$fault_p" -le "$1" ]; do
            printf '%s\n' "$fault_p"
            fault_p=$((fault_p + 1))
        done
        return
    fi
    fault_p=1
    while [ "$fault_p" -le "$FAULT_EDGE" ]; do
        printf '%s\n%s\n' "$fault_p" $(($1 - fault_p + 1))
        fault_p=$((fault_p + 1))
    done
    fault_p=1
    while [ "$fault_p" -le "$FAULT_MIDDLE" ]; do
        printf '%s\n' $((FAULT_EDGE + fault_p * ($1 - FAULT_EDGE * 2) / (FAULT_MIDDLE + 1)))
        fault_p=$((fault_p + 1))
    done
}

# 第 1 引数が、第 2 引数の「|」で区切った case のパターンのどれかに一致すれば真を返す。変数の中の「|」は、
# case の区切りにならないため、1 つずつ比べる。
fault_matches() {
    fault_rest=$2
    while :; do
        fault_alt=${fault_rest%%|*}
        case $1 in
            $fault_alt) return 0 ;;
        esac
        [ "$fault_alt" != "$fault_rest" ] || return 1
        fault_rest=${fault_rest#*|}
    done
}

# 第 1 引数は検査の名前、第 2 引数は出力が満たすべき case のパターン（「|」で区切って複数を書ける）、第 3 引数より後はコマンドである。
# 失敗させずにコマンドを実行して呼び出しの回数 C を数え、C が 1 以上であることを確かめる。そのうえで
# fault_points の n のそれぞれについて、n 回目だけを失敗させた場合と、n 回目から後をすべて失敗させた場合に
# コマンドを実行し、出力がパターンに一致することを確かめる。n = 1 で後をすべて失敗させる場合が、
# すべての呼び出しが失敗する場合である。
# FAULT_FIRST_EXPECTED があれば、1 回目の呼び出しを失敗させる場合だけ、出力がそのパターンに一致することを確かめる。
# 1 回目の呼び出しだけが、ほかと違う結果になる処理（入力を読む前の失敗で何も返さないなど）のためである。
# コマンドは TEST_JOBS 個まで同時に実行する。呼び出しの数は、1 回の実行ごとに別のディレクトリ（FAULT_STATE）で
# 数える。ファイルを書き換えるコマンドは、FAULT_STATE の下のファイルだけを使う。
fault_sweep() {
    fault_label=$1
    fault_expected=$2
    shift 2
    fault_total=$(fault_calls "$@")
    if [ "${fault_total:-0}" -lt 1 ]; then
        fail "$fault_label" "失敗させる呼び出しが 1 回もない"
        return
    fi
    fault_dir=$(mktemp -d "$FAULT_WORK/sweep.XXXXXX") || { fail "$fault_label" "作業ディレクトリを作れない"; return; }
    fault_list=$(fault_points "$fault_total")
    fault_running=0
    for fault_i in $fault_list; do
        for fault_to in "$fault_i" "$FAULT_NEVER"; do
            (
                FAULT_STATE="$fault_dir/$fault_i-$fault_to"
                mkdir "$FAULT_STATE" || exit 1
                fault_once "$fault_i" "$fault_to" "$@" > "$FAULT_STATE/output"
                : > "$FAULT_STATE/done"
            ) &
            fault_running=$((fault_running + 1))
            if [ "$fault_running" -ge "$TEST_JOBS" ]; then
                wait
                fault_running=0
            fi
        done
    done
    wait
    fault_bad=""
    fault_tried=0
    for fault_i in $fault_list; do
        fault_tried=$((fault_tried + 1))
        fault_want=$fault_expected
        if [ "$fault_i" -eq 1 ] && [ -n "${FAULT_FIRST_EXPECTED:-}" ]; then
            fault_want=$FAULT_FIRST_EXPECTED
        fi
        for fault_to in "$fault_i" "$FAULT_NEVER"; do
            if [ -f "$fault_dir/$fault_i-$fault_to/done" ]; then
                fault_out=$(cat "$fault_dir/$fault_i-$fault_to/output")
            else
                fault_out="(実行が途中で終わった)"
            fi
            fault_matches "$fault_out" "$fault_want" || fault_bad="$fault_bad [$fault_i..$fault_to: $fault_out]"
        done
    done
    # 呼び出しが多いときは一部の n だけを試すため、試した n の数も名前に示す。
    assert_empty "${fault_label}（呼び出し $fault_total 回のうち ${fault_tried} 点）" "$fault_bad"
}
