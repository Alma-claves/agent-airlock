# Check that the counts in section 3 of the Sandbox rules (English and Japanese versions) match config/, and that there
# is no content that is unfit to publish. Loaded by tests/run.sh.

# The settings in config/base.json whose values are arrays or booleans (paths of the leaves). Does not go into arrays.
STANDARD_KEYS=$(jq -r '
  def leaves:
    to_entries[]
    | .key as $key
    | if (.value | type) == "object" then .value | leaves | [$key] + .
      elif (.value | type) == "array" or (.value | type) == "boolean" then [$key]
      else empty end;
  leaves | join(".")' config/base.json)

PROFILE_FILTER='
  def count($name; $values):
    if ($values | length) > 0 then "`\($name)` \($values | length)" else empty end;
  [ count("allowedDomains"; .sandbox.network.allowedDomains),
    count("allowRead"; .sandbox.filesystem.allowRead),
    count("allowWrite"; .sandbox.filesystem.allowWrite),
    count("excludedCommands"; .sandbox.excludedCommands),
    count("allow"; .permissions.allow),
    count("deny"; .permissions.deny),
    count("allowMachLookup"; .sandbox.network.allowMachLookup),
    (if .sandbox.network.allowLocalBinding == true then "`allowLocalBinding` true" else empty end)
  ] | join($separator)'

# Compare section 3 of the document in the first argument with config/. The second argument is the separator in the
# column of added settings in the profile table.
check_rules_doc() {
    doc=$1
    separator=$2
    standard=$(sed -n '/^### 3\.1/,/^### 3\.2/p' "$doc")
    profiles=$(sed -n '/^### 3\.2/,/^### 3\.3/p' "$doc")

    while read -r key filter; do
        [ -n "$key" ] || continue
        expected=$(jq -r "$filter" config/base.json)
        actual=$(printf '%s\n' "$standard" | grep -F "| \`$key\` |" | awk -F'|' '{ gsub(/ /, "", $6); print $6 }')
        assert_eq "$doc: the count of $key in 3.1 matches config/base.json" "$expected" "$actual"
    done <<'LIST'
sandbox.filesystem.denyWrite .sandbox.filesystem.denyWrite|length
sandbox.credentials.files .sandbox.credentials.files|length
sandbox.credentials.envVars .sandbox.credentials.envVars|length
sandbox.network.allowedDomains .sandbox.network.allowedDomains|length
sandbox.excludedCommands .sandbox.excludedCommands|length
permissions.allow .permissions.allow|length
permissions.ask .permissions.ask|length
permissions.deny .permissions.deny|length
hooks.PostToolUseFailure .hooks.PostToolUseFailure|length
hooks.PermissionRequest .hooks.PermissionRequest|length
hooks.PreToolUse .hooks.PreToolUse|length
LIST

    # Every setting appears as `<setting>` in the setting column of the table in 3.1. Settings grouped in one row of the
    # table pass if each of them appears. A setting that is only mentioned in the text of a reason or a note has no row
    # in the table, so it fails.
    key_cells=$(printf '%s\n' "$standard" | awk -F'|' '/^\| [0-9]+ \|/ { print $4 }')
    while IFS= read -r key; do
        [ -n "$key" ] || continue
        assert_contains "$doc: the setting column of the table in 3.1 has the settings of config/base.json" "$key_cells" "\`$key\`"
    done <<LIST
$STANDARD_KEYS
LIST

    for profile_file in config/profiles/*.json; do
        profile=$(basename "$profile_file" .json)
        expected=$(jq -r --arg separator "$separator" "$PROFILE_FILTER" "$profile_file")
        actual=$(printf '%s\n' "$profiles" | grep -F "| \`$profile\` |" | awk -F'|' '{ s = $5; gsub(/^ +| +$/, "", s); print s }')
        assert_eq "$doc: the settings of profile $profile in 3.2 match config/" "$expected" "$actual"
    done

    assert_empty "$doc: no undecided items" "$(grep -nE '未確定|TBD|TODO' "$doc")"
}
check_rules_doc docs/sandbox-rules.md ", "
check_rules_doc docs/ja/sandbox-rules.md "、"

# For mcpserver, do not show an example with --yes that can be pasted before the reason of the check is read (read the
# reason with check first. Allowance flow 7.3).
assert_empty "README and Allowance flow: no example with add mcpserver and --yes on the same line" \
    "$(grep -n 'add mcpserver.*--yes\|--yes.*add mcpserver' README.md README.ja.md docs/allowance-flow.md docs/ja/allowance-flow.md)"

# The description of a skill can be read as an unquoted YAML value and fits in the length limit (1024 characters).
for skill in skills/*/SKILL.md; do
    description=$(sed -n 's/^description: //p' "$skill")
    if [ -n "$description" ]; then pass; else fail "$skill: description exists"; fi
    assert_empty "$skill: description contains no colon followed by a space and no space followed by #" "$(printf '%s\n' "$description" | grep -E ': | #')"
    length=$(printf '%s' "$description" | jq -Rs length)
    if [ "$length" -le 1024 ]; then pass; else fail "$skill: description is 1024 characters or less: $length"; fi
done

# The targets of the relative links in the documents exist. The Japanese versions link to each other.
for doc in README.md README.ja.md CHANGELOG.md docs/*.md docs/ja/*.md docs/ja/skills/*.md docs/ja/rules/*.md rules/*.md skills/*/SKILL.md; do
    doc_dir=$(dirname "$doc")
    links=$(grep -oE '\]\([^)#]+' "$doc" | sed 's/^](//' | grep -vE '^[a-z]+:' || true)
    while IFS= read -r link; do
        [ -n "$link" ] || continue
        if [ -e "$doc_dir/$link" ]; then pass; else fail "$doc: the link target exists: $link"; fi
    done <<LIST
$links
LIST
done

# The numbers of the tables in Architecture from 3.1 on start at 1 and follow the order in which they appear.
for doc in docs/architecture.md docs/ja/architecture.md; do
    numbers=$(sed -n '/^### 3\.1/,$p' "$doc" | sed -n 's/^| \([0-9][0-9]*\) |.*/\1/p' | tr '\n' ' ')
    expected=$(seq 1 "$(printf '%s\n' $numbers | wc -l)" | tr '\n' ' ')
    assert_eq "$doc: the table numbers follow the order in which they appear" "$expected" "$numbers"
done

# The sections of the PR template and the sections in the table of section 3 of the contributing guide are in the same
# order.
assert_eq "PR template: the sections match the table of the contributing guide" \
    "$(sed -n 's/^## //p' .github/pull_request_template.md)" \
    "$(sed -n '/^## 3\. /,/^## 4\. /p' docs/CONTRIBUTING.md | sed -n 's/^| [0-9]* | \([^|]*\) |.*/\1/p')"
