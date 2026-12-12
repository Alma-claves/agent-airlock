# スクリプトの出力の文に日本語が残っていないことを検査する。コメントは対象にしない。tests/run.sh から読み込まれる。

# 例外は、日本語の文書に合わせる 3 つだけである。ルールの見出し（rules/sandbox.md）、日本語版の CHANGELOG の見出し、
# 文書の表の列に写す件数の区切り（profile.sh の settings:）である。
LANGUAGE_ALLOWED='拒否される形のコマンド|^tools/release.sh:[0-9]+:JAPANESE_UNRELEASED=|join\("、"\)'
for script in install.sh tools/release.sh skills/*/scripts/*.sh; do
    assert_empty "$script: 出力の文に ASCII 以外の文字がない" \
        "$(LC_ALL=C grep -n '[^ -~	]' /dev/null "$script" | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' | grep -vE "$LANGUAGE_ALLOWED")"
done

# 英語の文書に日本語が残っていない。例外は、ルールの見出しと、README の日本語版への案内である。矢印などの記号は、
# 日本語ではないため対象にしない。
LANGUAGE_DOCS='README.md CHANGELOG.md docs/release.md'
for doc in $LANGUAGE_DOCS; do
    assert_empty "$doc: 日本語が残っていない" \
        "$(jq -Rr 'select(test("[\\p{Hiragana}\\p{Katakana}\\p{Han}、。「」『』（）]")) | "\(input_line_number): \(.)"' "$doc" \
            | sed -e 's/拒否される形のコマンド//g' -e 's/^\([0-9]*\): \[日本語\](README.ja.md)$//' \
            | jq -Rr 'select(test("[\\p{Hiragana}\\p{Katakana}\\p{Han}、。「」『』（）]"))' | cut -c1-200)"
done
