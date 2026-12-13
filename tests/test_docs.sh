# サンドボックスのルール（英語版と日本語版）の 3 章の件数が config/ と一致し、公開に向かない内容がないことを検査する。
# tests/run.sh から読み込まれる。

# config/base.json の、値が配列か真偽値の設定項目（葉のパス）。配列の中には入らない。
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

# 第 1 引数の文書の 3 章を config/ と照らす。第 2 引数は、プロファイルの表の「追加する設定」の列の区切りである。
check_rules_doc() {
    doc=$1
    separator=$2
    standard=$(sed -n '/^### 3\.1/,/^### 3\.2/p' "$doc")
    profiles=$(sed -n '/^### 3\.2/,/^### 3\.3/p' "$doc")

    while read -r key filter; do
        [ -n "$key" ] || continue
        expected=$(jq -r "$filter" config/base.json)
        actual=$(printf '%s\n' "$standard" | grep -F "| \`$key\` |" | awk -F'|' '{ gsub(/ /, "", $6); print $6 }')
        assert_eq "$doc: 3.1 の $key の件数が config/base.json と一致する" "$expected" "$actual"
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

    # どの設定項目も、3.1 の表の設定項目の列に `<設定項目>` の形で現れる。表の 1 行にまとめた項目も、それぞれが現れれば
    # 満たす。理由や注意点の文で触れているだけの項目は、表に行がないものとして落とす。
    key_cells=$(printf '%s\n' "$standard" | awk -F'|' '/^\| [0-9]+ \|/ { print $4 }')
    while IFS= read -r key; do
        [ -n "$key" ] || continue
        assert_contains "$doc: 3.1 の表の設定項目の列に config/base.json の設定項目がある" "$key_cells" "\`$key\`"
    done <<LIST
$STANDARD_KEYS
LIST

    for profile_file in config/profiles/*.json; do
        profile=$(basename "$profile_file" .json)
        expected=$(jq -r --arg separator "$separator" "$PROFILE_FILTER" "$profile_file")
        actual=$(printf '%s\n' "$profiles" | grep -F "| \`$profile\` |" | awk -F'|' '{ s = $5; gsub(/^ +| +$/, "", s); print s }')
        assert_eq "$doc: 3.2 のプロファイル $profile の設定が config/ と一致する" "$expected" "$actual"
    done

    assert_empty "$doc: 未確定の事項がない" "$(grep -nE '未確定|TBD|TODO' "$doc")"
}
check_rules_doc docs/sandbox-rules.md ", "
check_rules_doc docs/ja/sandbox-rules.md "、"

# mcpserver は、判定の理由を読む前に貼れる --yes 付きの例を置かない（先に check で理由を読む。許可フローの 7.3）。
assert_empty "README と許可フローに、add mcpserver と --yes が同じ行にある例がない" \
    "$(grep -n 'add mcpserver.*--yes\|--yes.*add mcpserver' README.md README.ja.md docs/allowance-flow.md docs/ja/allowance-flow.md)"

# スキルの description は、YAML の引用符のない値として読め、長さの上限（1024 文字）に収まる。
for skill in skills/*/SKILL.md; do
    description=$(sed -n 's/^description: //p' "$skill")
    if [ -n "$description" ]; then pass; else fail "$skill: description がある"; fi
    assert_empty "$skill: description が「: 」と「 #」を含まない" "$(printf '%s\n' "$description" | grep -E ': | #')"
    length=$(printf '%s' "$description" | jq -Rs length)
    if [ "$length" -le 1024 ]; then pass; else fail "$skill: description が 1024 文字以内である: $length"; fi
done

# 文書の中の相対リンクの先が存在する。日本語版は、日本語版どうしでリンクする。
for doc in README.md README.ja.md CHANGELOG.md docs/*.md docs/ja/*.md docs/ja/skills/*.md docs/ja/rules/*.md rules/*.md skills/*/SKILL.md; do
    doc_dir=$(dirname "$doc")
    links=$(grep -oE '\]\([^)#]+' "$doc" | sed 's/^](//' | grep -vE '^[a-z]+:' || true)
    while IFS= read -r link; do
        [ -n "$link" ] || continue
        if [ -e "$doc_dir/$link" ]; then pass; else fail "$doc のリンク先がある: $link"; fi
    done <<LIST
$links
LIST
done

# アーキテクチャの 3.1 以降の表の番号は、1 から出てくる順に並ぶ。
for doc in docs/architecture.md docs/ja/architecture.md; do
    numbers=$(sed -n '/^### 3\.1/,$p' "$doc" | sed -n 's/^| \([0-9][0-9]*\) |.*/\1/p' | tr '\n' ' ')
    expected=$(seq 1 "$(printf '%s\n' $numbers | wc -l)" | tr '\n' ' ')
    assert_eq "$doc: 表の番号が出てくる順に並ぶ" "$expected" "$numbers"
done

# PR のひな形の節と、変更の送り方の 3 章の表の節が、同じ順に並ぶ。
assert_eq "PR のひな形の節が、変更の送り方の表と一致する" \
    "$(sed -n 's/^## //p' .github/pull_request_template.md)" \
    "$(sed -n '/^## 3\. /,/^## 4\. /p' docs/ja/CONTRIBUTING.md | sed -n 's/^| [0-9]* | \([^|]*\) |.*/\1/p')"
