# Check that the structure of the English documents, skills, and rules matches their Japanese versions (README.ja.md,
# docs/ja/). Does not check the meaning of the text. Loaded by tests/run.sh.

TRANSLATION_WORK=$(mktemp -d "${TMPDIR:-/tmp}/translations.XXXXXX")

# Print the shape of the document, one line per item, in the order of appearance: headings (depth and number), table
# rows (the number of columns and the number column), list items, numbered steps, and code blocks.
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

# Print the content of the code blocks. Leave out what may differ by language (comments, explanations, the inside of <>,
# and the examples of --reason and --expect).
translation_code() {
    awk '/^ *```/ { fence = !fence; next } fence' "$1" \
        | sed -e 's/ *#.*//' -e 's/ *←.*//' -e 's/<[^>]*>/<>/g' -e 's/--reason "[^"]*"/--reason ""/g' \
            -e 's/--expect [^ ]*/--expect X/g' -e 's#/絶対パス/#/absolute/path/#g' -e 's/ *$//' \
        | grep -v '^$'
}

# Print the code words in the text without duplicates. Do not compare the inside of <>. Leave out words with characters
# outside ASCII, and headings that were made English. ~name and VALUE_FROM_THE_FIRST_COMMAND match the Japanese words
# used in their place in the Japanese version.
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
        assert_empty "$1 and $2: the $part matches (- is the English version, + is the Japanese version)" \
            "$(diff -U 1 "$TRANSLATION_WORK/english" "$TRANSLATION_WORK/japanese" | sed -e '1,2d' | head -n 40)"
    done
}

translation_check README.md README.ja.md
translation_check CHANGELOG.md docs/ja/CHANGELOG.md
for doc in docs/*.md; do
    if [ -f "docs/ja/${doc##*/}" ]; then
        translation_check "$doc" "docs/ja/${doc##*/}"
    else
        fail "$doc: the Japanese version exists: docs/ja/${doc##*/}"
    fi
done
for doc in docs/ja/*.md; do
    [ "$doc" = docs/ja/CHANGELOG.md ] && continue
    if [ -f "docs/${doc##*/}" ]; then pass; else fail "$doc: the English version exists: docs/${doc##*/}"; fi
done

# The Japanese versions of the skills and rules are for reading. They are not installed.
for skill in skills/*/SKILL.md; do
    name=$(basename "$(dirname "$skill")")
    if [ -f "docs/ja/skills/$name.md" ]; then
        translation_check "$skill" "docs/ja/skills/$name.md"
    else
        fail "$skill: the Japanese version exists: docs/ja/skills/$name.md"
    fi
done
for rule in rules/*.md; do
    if [ -f "docs/ja/$rule" ]; then
        translation_check "$rule" "docs/ja/$rule"
    else
        fail "$rule: the Japanese version exists: docs/ja/$rule"
    fi
done
for doc in docs/ja/skills/*.md; do
    name=$(basename "$doc" .md)
    if [ -f "skills/$name/SKILL.md" ]; then pass; else fail "$doc: the English version exists: skills/$name/SKILL.md"; fi
done
for doc in docs/ja/rules/*.md; do
    if [ -f "rules/${doc##*/}" ]; then pass; else fail "$doc: the English version exists: rules/${doc##*/}"; fi
done

rm -rf "$TRANSLATION_WORK"
