#!/bin/sh
# テストを、このスクリプトを実行したシェルで実行する。
# 使い方: リポジトリの直下で TEST_SHELL=/bin/dash /bin/dash tests/run.sh [テストのファイル...]
#   例: sh tests/run.sh tests/test_install.sh tests/test_release.sh
# ファイルを指定しなければ、すべてを実行する。
#
# 環境変数:
#   TEST_SHELL  テストの中でスクリプトを実行するシェル。既定は /bin/sh
#   TEST_JOBS   1 つの検査の中で同時に動かす処理の数（fault_lib.sh）。既定は CPU の数
#
# ファイルは、それぞれ別のサブシェルで同時に実行する。変数、関数、失敗の検査の作業ディレクトリは、ファイルの間で
# 共有しない。出力は、すべてが終わってから、ファイルの名前の順に示す。
set -u

TEST_SHELL=${TEST_SHELL:-/bin/sh}
# 問いのフックが allow.sh を実行するシェル（lib.sh の sa_check_json）も TEST_SHELL にする。
SA_SHELL=$TEST_SHELL
export SA_SHELL

TEST_JOBS=${TEST_JOBS:-$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)}
# 同時に実行すると 1 つの処理が遅くなるため、時間の上限を確かめるテスト（test_hook.sh）の上限を広げる。
SANDBOX_ALLOW_TEST_TIME_LIMIT=${SANDBOX_ALLOW_TEST_TIME_LIMIT:-30}

TEST_COUNT=0
FAIL_COUNT=0

pass() {
    TEST_COUNT=$((TEST_COUNT + 1))
}

fail() {
    TEST_COUNT=$((TEST_COUNT + 1))
    FAIL_COUNT=$((FAIL_COUNT + 1))
    printf 'FAIL: %s\n' "$1"
    if [ -n "${2:-}" ]; then
        printf '%s\n' "$2" | sed 's/^/  /'
    fi
}

# 第 2 引数（期待）と第 3 引数（実際）が等しければ成功とする。
assert_eq() {
    if [ "$2" = "$3" ]; then
        pass
    else
        fail "$1" "期待: $2 / 実際: $3"
    fi
}

# 第 2 引数の文字列の中に第 3 引数があれば成功とする。
assert_contains() {
    case "$2" in
        *"$3"*) pass ;;
        *) fail "$1" "「$3」がない: $2" ;;
    esac
}

# 第 2 引数の文字列の中に第 3 引数がなければ成功とする。
assert_not_contains() {
    case "$2" in
        *"$3"*) fail "$1" "「$3」がある: $2" ;;
        *) pass ;;
    esac
}

# 第 2 引数の出力が空なら成功とする。
assert_empty() {
    if [ -z "$2" ]; then
        pass
    else
        fail "$1" "$2"
    fi
}

command -v jq >/dev/null 2>&1 || {
    echo "jq が見つかりません" >&2
    exit 2
}
# 問いのフックは、インタープリタを探す PATH のディレクトリを確かめ、確かめられなければ許可しない。結果が
# テストを流す人の PATH（読めないディレクトリや、書き換えられる場所を含みうる）で変わらないよう、PATH を
# jq・bash・python3 の場所と OS の標準の場所だけにする。bash と python3 の場所を入れるのは、許可を確かめる
# テストが、sh・bash・python3 を PATH から探せることを前提にするためである。
TEST_PATH=""
for test_tool in jq bash python3; do
    test_tool_path=$(command -v "$test_tool") || {
        echo "$test_tool が見つかりません（許可を確かめるテストに要る）" >&2
        exit 2
    }
    case ":$TEST_PATH:" in
        *":${test_tool_path%/*}:"*) ;;
        *) TEST_PATH="$TEST_PATH${TEST_PATH:+:}${test_tool_path%/*}" ;;
    esac
done
PATH="$TEST_PATH:/usr/bin:/bin:/usr/sbin:/sbin"
export PATH

# 第 1 引数のテストのファイルを実行し、テストの数、失敗の数、秒数を第 2 引数のファイルに書く。途中で終わったときは
# 何も書かないため、呼び出し元が失敗として扱う。
run_file() (
    run_result=$2
    run_started=$(date +%s)
    . ./tests/fault_lib.sh
    # 失敗の検査の作業ディレクトリは、テストが途中で終わっても消す。権限を外したディレクトリも消せるよう、先に戻す。
    fault_cleanup() {
        chmod -R u+rwx "$FAULT_WORK" 2>/dev/null
        rm -rf "$FAULT_WORK"
    }
    trap fault_cleanup EXIT
    . "./$1"
    printf '%s %s %s\n' "$TEST_COUNT" "$FAIL_COUNT" "$(($(date +%s) - run_started))" > "$run_result"
)

[ $# -gt 0 ] || set -- tests/test_*.sh
for test_file do
    [ -f "$test_file" ] || {
        echo "テストのファイルが見つかりません: $test_file" >&2
        exit 2
    }
done

RUN_WORK=$(mktemp -d "${TMPDIR:-/tmp}/run-tests.XXXXXX") || exit 2
trap 'rm -rf "$RUN_WORK"' EXIT
for test_file do
    run_file "$test_file" "$RUN_WORK/${test_file##*/}.result" > "$RUN_WORK/${test_file##*/}.output" 2>&1 &
done
wait

for test_file do
    name=${test_file##*/}
    cat "$RUN_WORK/$name.output"
    if read -r count failures seconds 2>/dev/null < "$RUN_WORK/$name.result"; then
        printf '%s: %d tests, %d failures (%ds)\n' "$name" "$count" "$failures" "$seconds"
        TEST_COUNT=$((TEST_COUNT + count))
        FAIL_COUNT=$((FAIL_COUNT + failures))
    else
        fail "$name が途中で終わった"
    fi
done

printf '%d tests, %d failures\n' "$TEST_COUNT" "$FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
