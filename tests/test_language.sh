# Check that no Japanese remains in the code, the comments, the test names, the workflows, and the English documents,
# skills, and rules. Loaded by tests/run.sh.

# Japanese characters: hiragana, katakana, kanji, and Japanese punctuation. Arrows and other symbols are not Japanese.
LANGUAGE_JAPANESE='[\p{Hiragana}\p{Katakana}\p{Han}、。「」『』（）・]'

# Test data that must stay Japanese, by file: data that checks characters outside ASCII, and words that the tests look
# for in the Japanese documents. This file itself is not checked, because it holds the characters and this list.
LANGUAGE_ALLOWED_WORDS='{
  "tools/release.sh": ["未リリース"],
  "tests/test_release.sh": ["未リリース"],
  "tests/test_docs.sh": ["未確定", "、"],
  "tests/test_translations.sh": ["絶対パス"],
  "tests/test_faults.sh": ["ドキュメント"],
  "tests/test_hook.sh": ["日本語の出力", "あ", "い"],
  "tests/test_onboard.sh": ["説明", "取得"],
  "README.md": ["[日本語](README.ja.md)"]
}'

# Print the lines of the first argument that still have Japanese after the allowed words are removed.
language_leftover() {
    jq -Rr --arg file "$1" --argjson allowed "$LANGUAGE_ALLOWED_WORDS" --arg japanese "$LANGUAGE_JAPANESE" '
        (reduce ($allowed[$file] // [])[] as $word (.; split($word) | join(""))) as $rest
        | select($rest | test($japanese))
        | "\(input_line_number): \(.)"' "$1" | cut -c1-200
}

for file in install.sh tools/*.sh lib/* skills/*/scripts/* tests/*.sh .github/workflows/*.yml .github/pull_request_template.md \
    README.md CHANGELOG.md docs/*.md rules/*.md skills/*/SKILL.md; do
    [ "$file" = tests/test_language.sh ] && continue
    assert_empty "$file: no Japanese remains" "$(language_leftover "$file")"
done

# The text that the scripts print is ASCII only. Comments are checked above.
for script in install.sh tools/release.sh skills/*/scripts/*.sh; do
    assert_empty "$script: the printed text is ASCII only" \
        "$(LC_ALL=C grep -n '[^ -~	]' /dev/null "$script" | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' \
            | grep -vE '^tools/release.sh:[0-9]+:JAPANESE_UNRELEASED=')"
done
