# スクリプトの出力の文に日本語が残っていないことを検査する。コメントは対象にしない。tests/run.sh から読み込まれる。

# 例外は、日本語版の CHANGELOG の見出しだけである。
LANGUAGE_ALLOWED='^tools/release.sh:[0-9]+:JAPANESE_UNRELEASED='
for script in install.sh tools/release.sh skills/*/scripts/*.sh; do
    assert_empty "$script: 出力の文に ASCII 以外の文字がない" \
        "$(LC_ALL=C grep -n '[^ -~	]' /dev/null "$script" | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' | grep -vE "$LANGUAGE_ALLOWED")"
done

# 英語の文書、スキル、ルールに日本語が残っていない。例外は、README の日本語版への案内だけである。矢印などの記号は、
# 日本語ではないため対象にしない。
for doc in README.md CHANGELOG.md docs/*.md rules/*.md skills/sandbox-allow/SKILL.md skills/airlock-profile/SKILL.md; do
    assert_empty "$doc: 日本語が残っていない" \
        "$(jq -Rr 'select(test("[\\p{Hiragana}\\p{Katakana}\\p{Han}、。「」『』（）]")) | "\(input_line_number): \(.)"' "$doc" \
            | sed -e 's/^\([0-9]*\): \[日本語\](README.ja.md)$//' \
            | jq -Rr 'select(test("[\\p{Hiragana}\\p{Katakana}\\p{Han}、。「」『』（）]"))' | cut -c1-200)"
done
