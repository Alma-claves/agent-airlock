# docs/sandbox-rules.md の 3 章の件数が config/ と一致し、公開に向かない内容がないことを検査する。
# tests/run.sh から読み込まれる。

DOC_STANDARD=$(sed -n '/^### 3\.1/,/^### 3\.2/p' docs/sandbox-rules.md)
DOC_PROFILES=$(sed -n '/^### 3\.2/,/^### 3\.3/p' docs/sandbox-rules.md)

check_standard_count() {
    key=$1
    filter=$2
    expected=$(jq -r "$filter" config/base.json)
    actual=$(printf '%s\n' "$DOC_STANDARD" | grep -F "| \`$key\` |" | awk -F'|' '{ gsub(/ /, "", $6); print $6 }')
    if [ "$expected" = "$actual" ]; then
        pass
    else
        fail "3 章の $key の件数が config/base.json と一致する" "期待: $expected / 文書: $actual"
    fi
}

while read -r key filter; do
    [ -n "$key" ] && check_standard_count "$key" "$filter"
done <<'LIST'
sandbox.filesystem.denyWrite .sandbox.filesystem.denyWrite|length
sandbox.credentials.files .sandbox.credentials.files|length
sandbox.credentials.envVars .sandbox.credentials.envVars|length
sandbox.network.allowedDomains .sandbox.network.allowedDomains|length
sandbox.excludedCommands .sandbox.excludedCommands|length
permissions.allow .permissions.allow|length
permissions.deny .permissions.deny|length
hooks.PostToolUseFailure .hooks.PostToolUseFailure|length
hooks.PermissionRequest .hooks.PermissionRequest|length
hooks.PreToolUse .hooks.PreToolUse|length
LIST

# config/base.json の、値が配列か真偽値の設定項目（葉のパス）が、どれも 3.1 の表の設定項目の列に現れる。
# 配列の中には入らない。表の 1 行にまとめた項目も、それぞれが `<設定項目>` の形で現れれば満たす。
# 理由や注意点の文で触れているだけの項目は、表に行がないものとして落とす。
DOC_STANDARD_KEY_CELLS=$(printf '%s\n' "$DOC_STANDARD" | awk -F'|' '/^\| [0-9]+ \|/ { print $4 }')
STANDARD_KEYS=$(jq -r '
  def leaves:
    to_entries[]
    | .key as $key
    | if (.value | type) == "object" then .value | leaves | [$key] + .
      elif (.value | type) == "array" or (.value | type) == "boolean" then [$key]
      else empty end;
  leaves | join(".")' config/base.json)
while IFS= read -r key; do
    [ -n "$key" ] || continue
    if printf '%s\n' "$DOC_STANDARD_KEY_CELLS" | grep -qF "\`$key\`"; then
        pass
    else
        fail "3.1 の表の設定項目の列に config/base.json の設定項目がある: $key"
    fi
done <<LIST
$STANDARD_KEYS
LIST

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
  ] | join("、")'

for profile_file in config/profiles/*.json; do
    profile=$(basename "$profile_file" .json)
    expected=$(jq -r "$PROFILE_FILTER" "config/profiles/$profile.json")
    actual=$(printf '%s\n' "$DOC_PROFILES" | grep -F "| \`$profile\` |" | awk -F'|' '{ s = $5; gsub(/^ +| +$/, "", s); print s }')
    if [ "$expected" = "$actual" ]; then
        pass
    else
        fail "3 章のプロファイル $profile の設定が config/ と一致する" "期待: $expected / 文書: $actual"
    fi
done

assert_empty "公開する文書に未確定事項がない" "$(grep -n '未確定' docs/sandbox-rules.md)"

# mcpserver は、判定の理由を読む前に貼れる --yes 付きの例を置かない（先に check で理由を読む。許可フローの 7.3）。
assert_empty "README と許可フローに、add mcpserver と --yes が同じ行にある例がない" \
    "$(grep -n 'add mcpserver.*--yes\|--yes.*add mcpserver' README.md docs/allowance-flow.md)"

# 文書の中の相対リンクの先が存在する。
for doc in README.md docs/*.md rules/*.md; do
    doc_dir=$(dirname "$doc")
    links=$(grep -oE '\]\([^)#]+' "$doc" | sed 's/^](//' | grep -vE '^[a-z]+:' || true)
    while IFS= read -r link; do
        [ -n "$link" ] || continue
        if [ -e "$doc_dir/$link" ]; then pass; else fail "$doc のリンク先がある: $link"; fi
    done <<LIST
$links
LIST
done

# architecture.md の 3.1 以降の表の番号は、1 から出てくる順に並ぶ。
numbers=$(sed -n '/^### 3\.1/,$p' docs/architecture.md | sed -n 's/^| \([0-9][0-9]*\) |.*/\1/p' | tr '\n' ' ')
expected=$(seq 1 "$(printf '%s\n' $numbers | wc -l)" | tr '\n' ' ')
assert_eq "architecture.md: 表の番号が出てくる順に並ぶ" "$expected" "$numbers"
