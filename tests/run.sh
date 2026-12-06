#!/bin/sh
# すべてのテストを、このスクリプトを実行したシェルで実行する。
# 使い方: リポジトリの直下で TEST_SHELL=/bin/dash /bin/dash tests/run.sh
# TEST_SHELL は、テストの中でスクリプトを実行するシェルである。
set -u

TEST_SHELL=${TEST_SHELL:-/bin/sh}
# 問いのフックが allow.sh を実行するシェル（lib.sh の sa_check_json）も TEST_SHELL にする。
SA_SHELL=$TEST_SHELL
export SA_SHELL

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

. ./tests/fault_lib.sh
# 失敗の検査の作業ディレクトリは、テストが途中で終わっても消す。権限を外したディレクトリも消せるよう、先に戻す。
fault_cleanup() {
    chmod -R u+rwx "$FAULT_WORK" 2>/dev/null
    rm -rf "$FAULT_WORK"
}
trap fault_cleanup EXIT
for test_file in tests/test_*.sh; do
    . "./$test_file"
done

printf '%d tests, %d failures\n' "$TEST_COUNT" "$FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
