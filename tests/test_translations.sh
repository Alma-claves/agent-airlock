# 英語の文書、スキル、ルールと日本語版（README.ja.md、docs/ja/）の構成がずれていないことを検査する。文の意味は確かめない。
# tests/run.sh から読み込まれる。

TRANSLATION_WORK=$(mktemp -d "${TMPDIR:-/tmp}/translations.XXXXXX")

# 文書の形を、出てくる順に 1 行ずつ出す。見出し（深さと番号）、表の行（列の数と、番号の列）、箇条書き、番号つきの手順、
# コードのブロックである。
translation_shape() {
    awk '
        /^ *```/ { fence = !fence; if (fence) print "code"; next }
        fence { next }
        /^#+ / { print $1, ($2 ~ /^[0-9]/ ? $2 : ""); next }
        /^\|/ {
            line = $0
            gsub(/\\\|/, "", line)
            columns = split(line, cells, "|")
            number = cells[2]
            gsub(/ /, "", number)
            print "row", columns, (number ~ /^[0-9]+$/ ? number : "")
            next
        }
        /^ *- / { print "item"; next }
        /^ *[0-9]+\. / { print "step", $1 }' "$1"
}

# コードのブロックの中身を出す。言語ごとに違ってよいもの（コメント、説明、<> の中、--reason と --expect の例）は除く。
translation_code() {
    awk '/^ *```/ { fence = !fence; next } fence' "$1" \
        | sed -e 's/ *#.*//' -e 's/ *←.*//' -e 's/<[^>]*>/<>/g' -e 's/--reason "[^"]*"/--reason ""/g' \
            -e 's/--expect [^ ]*/--expect X/g' -e 's#/絶対パス/#/absolute/path/#g' -e 's/ *$//' \
        | grep -v '^$'
}

# 文の中のコードの語を、重複を除いて出す。<> の中は比べず、ASCII 以外の文字を含む語と、英語にした見出しは除く。
# ~name は、日本語版の「~名前」に、VALUE_FROM_THE_FIRST_COMMAND は「1行目の出力のexpectの値」に当たる。
TRANSLATION_OWN_WORDS='^`(Unreleased|### (Added|Changed|Fixed)|~name|VALUE_FROM_THE_FIRST_COMMAND)`$'
translation_words() {
    awk '/^ *```/ { fence = !fence; next } !fence' "$1" \
        | sed -e 's/``[^`]*`[^`]*``//g' -e 's/<[^>]*>/<>/g' -e 's/--reason "[^"]*"/--reason ""/g' \
        | grep -oE '`[^`]+`' | LC_ALL=C grep -v '[^ -~]' | grep -vE "$TRANSLATION_OWN_WORDS" | LC_ALL=C sort -u
}

translation_check() {
    for part in shape code words; do
        "translation_$part" "$1" > "$TRANSLATION_WORK/english"
        "translation_$part" "$2" > "$TRANSLATION_WORK/japanese"
        assert_empty "$1 と $2 の $part が一致する（- が英語版、+ が日本語版）" \
            "$(diff -U 1 "$TRANSLATION_WORK/english" "$TRANSLATION_WORK/japanese" | sed -e '1,2d' | head -n 40)"
    done
}

translation_check README.md README.ja.md
translation_check CHANGELOG.md docs/ja/CHANGELOG.md
for doc in docs/*.md; do
    if [ -f "docs/ja/${doc##*/}" ]; then
        translation_check "$doc" "docs/ja/${doc##*/}"
    else
        fail "$doc の日本語版がある: docs/ja/${doc##*/}"
    fi
done
for doc in docs/ja/*.md; do
    [ "$doc" = docs/ja/CHANGELOG.md ] && continue
    if [ -f "docs/${doc##*/}" ]; then pass; else fail "$doc の英語版がある: docs/${doc##*/}"; fi
done

# スキルとルールの日本語版は、読むためのもので、導入しない。
for skill in skills/*/SKILL.md; do
    name=$(basename "$(dirname "$skill")")
    if [ -f "docs/ja/skills/$name.md" ]; then
        translation_check "$skill" "docs/ja/skills/$name.md"
    else
        fail "$skill の日本語版がある: docs/ja/skills/$name.md"
    fi
done
for rule in rules/*.md; do
    if [ -f "docs/ja/$rule" ]; then
        translation_check "$rule" "docs/ja/$rule"
    else
        fail "$rule の日本語版がある: docs/ja/$rule"
    fi
done
for doc in docs/ja/skills/*.md; do
    name=$(basename "$doc" .md)
    if [ -f "skills/$name/SKILL.md" ]; then pass; else fail "$doc の英語版がある: skills/$name/SKILL.md"; fi
done
for doc in docs/ja/rules/*.md; do
    if [ -f "rules/${doc##*/}" ]; then pass; else fail "$doc の英語版がある: rules/${doc##*/}"; fi
done

rm -rf "$TRANSLATION_WORK"
