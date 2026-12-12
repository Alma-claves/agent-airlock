# スクリプトの出力の文に日本語が残っていないことを検査する。コメントは対象にしない。tests/run.sh から読み込まれる。

# 例外は、日本語の文書に合わせる 3 つだけである。ルールの見出し（rules/sandbox.md）、CHANGELOG の見出し、文書の表の列に
# 写す件数の区切り（profile.sh の settings:）である。
LANGUAGE_ALLOWED='拒否される形のコマンド|^tools/release.sh:[0-9]+:UNRELEASED=|join\("、"\)'
for script in install.sh tools/release.sh skills/*/scripts/*.sh; do
    assert_empty "$script: 出力の文に ASCII 以外の文字がない" \
        "$(LC_ALL=C grep -n '[^ -~	]' /dev/null "$script" | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' | grep -vE "$LANGUAGE_ALLOWED")"
done
