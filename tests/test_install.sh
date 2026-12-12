# install.sh を一時的な HOME で検査する。実際の ~/.claude は変更しない。tests/run.sh から読み込まれる。

INSTALL_WORK=$(mktemp -d "${TMPDIR:-/tmp}/install-test.XXXXXX")

install_home_reset() {
    INSTALL_HOME="$INSTALL_WORK/home$1"
    INSTALL_SETTINGS="$INSTALL_HOME/.claude/settings.json"
    mkdir -p "$INSTALL_HOME"
}

install_run() {
    "$TEST_SHELL" install.sh --home "$INSTALL_HOME" "$@"
}

install_field() {
    printf '%s\n' "$1" | sed -n "s/^$2: //p"
}

# 新規の導入。
install_home_reset 1
output=$(install_run --os Linux)
assert_eq "新規: 成功する" 0 "$?"
assert_eq "新規: 設定を作る" true "$(jq -r .sandbox.enabled "$INSTALL_SETTINGS")"
assert_eq "新規: 標準の deny を入れる" "$(jq '.permissions.deny | length' config/base.json)" "$(jq '.permissions.deny | length' "$INSTALL_SETTINGS")"
assert_contains "新規: 項目ごとに加えた件数を示す" "$output" "  permissions.deny: $(jq '.permissions.deny | length' config/base.json) added"
assert_contains "新規: MCP のツールが許可するまで止まることを知らせる" "$output" "MCP tools stay blocked until you allow them"
assert_empty "新規: 120 文字を超える行を出さない" "$(printf '%s\n' "$output" | grep -v "$INSTALL_HOME" | grep -E '.{121}')"
assert_eq "新規: MCP のフックを登録する" 1 \
    "$(jq '[.hooks.PreToolUse[]? | select(.matcher == "mcp__.*" and (.hooks[0].command | contains("mcp-allow-hook.sh")))] | length' "$INSTALL_SETTINGS")"
if [ -f "$INSTALL_HOME/.claude/skills/sandbox-allow/scripts/mcp-allow-hook.sh" ]; then pass; else fail "新規: MCP のフックを置く"; fi
if [ -f "$INSTALL_HOME/.claude/skills/sandbox-allow/SKILL.md" ]; then pass; else fail "新規: スキルを置く"; fi
if [ -f "$INSTALL_HOME/.claude/skills/sandbox-allow/scripts/allow.sh" ]; then pass; else fail "新規: スクリプトを置く"; fi
if [ -f "$INSTALL_HOME/.claude/rules/agent-airlock/sandbox.md" ]; then pass; else fail "新規: ルールを置く"; fi
if [ -f "$INSTALL_HOME/.claude/skills/mcp-onboard/SKILL.md" ]; then pass; else fail "新規: スキル mcp-onboard を置く"; fi
if [ -f "$INSTALL_HOME/.claude/skills/mcp-onboard/scripts/apply-list.sh" ]; then pass; else fail "新規: 一覧を書き込むスクリプトを置く"; fi
if [ -f "$INSTALL_HOME/.claude/skills/mcp-onboard/.agent-airlock-managed" ]; then pass; else fail "新規: スキル mcp-onboard に目印を置く"; fi
assert_contains "新規: MCP の知らせで文書を案内する" "$output" "docs/allowance-flow.md, section 7"

# やり直しても変わらない。
before=$(cat "$INSTALL_SETTINGS")
output=$(install_run --os Linux)
assert_eq "再実行: 成功する" 0 "$?"
assert_contains "再実行: 変更なしと示す" "$output" "  No changes"
assert_eq "再実行: 設定が変わらない" "$before" "$(cat "$INSTALL_SETTINGS")"
assert_empty "再実行: 重複がない" "$(jq -r '.permissions.deny | group_by(.) | map(select(length > 1)) | .[][0]' "$INSTALL_SETTINGS")"
assert_eq "再実行: フックが増えない" 1 "$(jq '.hooks.PostToolUseFailure | length' "$INSTALL_SETTINGS")"
assert_eq "再実行: 問いのフックが増えない" 1 "$(jq '.hooks.PermissionRequest | length' "$INSTALL_SETTINGS")"

# 以前の版を導入した設定と、利用者が足したフックを保つ。
install_home_reset upgrade
mkdir -p "$INSTALL_HOME/.claude"
jq -n '{hooks: {
  PostToolUseFailure: [{matcher: "Bash", hooks: [{type: "command", command: "sh old.sh"}]}],
  PermissionRequest: [{matcher: "Edit", hooks: [{type: "command", command: "sh mine.sh"}]}]
}}' > "$INSTALL_SETTINGS"
install_run --os Linux >/dev/null
assert_eq "更新: 成功する" 0 "$?"
assert_eq "更新: 以前のフックを残す" true "$(jq '[.hooks.PostToolUseFailure[].hooks[].command] | index("sh old.sh") != null' "$INSTALL_SETTINGS")"
assert_eq "更新: 利用者の問いのフックを残す" true "$(jq '[.hooks.PermissionRequest[].hooks[].command] | index("sh mine.sh") != null' "$INSTALL_SETTINGS")"
assert_eq "更新: 問いのフックを 1 件足す" 1 "$(jq '[.hooks.PermissionRequest[] | select(.matcher == "Bash")] | length' "$INSTALL_SETTINGS")"

# 導入済みのものは置き換える。
touch "$INSTALL_HOME/.claude/skills/sandbox-allow/stale"
install_run --os Linux >/dev/null
if [ -e "$INSTALL_HOME/.claude/skills/sandbox-allow/stale" ]; then fail "再実行: 古いファイルを残さない"; else pass; fi

# --dry-run は何も書かない。
install_home_reset 2
output=$(install_run --os Linux --dry-run)
assert_eq "dry-run: 成功する" 0 "$?"
assert_contains "dry-run: 書き込まないと示す" "$output" "(dry run: nothing will be written)"
assert_contains "dry-run: 加える値を項目ごとに示す" "$output" "  sandbox.enabled
    + true"
assert_contains "dry-run: 加える値をすべて示す" "$output" "    + Bash(git rebase *)"
assert_contains "dry-run: スキル mcp-onboard の配置を示す" "$output" "  skills/mcp-onboard"
assert_contains "dry-run: 次にすることを示す" "$output" "Next: run the same command without --dry-run."
if [ -e "$INSTALL_HOME/.claude" ]; then fail "dry-run: 何も作らない"; else pass; fi

# プロファイル。
install_home_reset 3
install_run --os Linux --profile node,go >/dev/null
assert_contains "プロファイル: 接続先を追加する" "$(jq -c .sandbox.network.allowedDomains "$INSTALL_SETTINGS")" "registry.npmjs.org"
assert_contains "プロファイル: 2 つ目も追加する" "$(jq -c .sandbox.network.allowedDomains "$INSTALL_SETTINGS")" "proxy.golang.org"
assert_contains "プロファイル: 標準も残す" "$(jq -c .sandbox.network.allowedDomains "$INSTALL_SETTINGS")" "github.com"
assert_not_contains "OS: Linux では ~/Library を除く" "$(jq -c .sandbox.filesystem "$INSTALL_SETTINGS")" "Library"
assert_eq "OS: Linux では macos を入れない" null "$(jq -c .sandbox.network.allowMachLookup "$INSTALL_SETTINGS")"

install_home_reset 4
install_run --os Darwin --profile node >/dev/null
assert_contains "OS: macOS では ~/Library を残す" "$(jq -c .sandbox.filesystem "$INSTALL_SETTINGS")" "Library"
assert_eq "OS: macOS では macos を自動で入れる" '["com.apple.trustd.agent"]' "$(jq -c .sandbox.network.allowMachLookup "$INSTALL_SETTINGS")"

# 同じプロファイルは、繰り返し選んでも 1 回だけ使う。
install_run --os Darwin --profile macos,node,node >/dev/null
assert_eq "プロファイル: 重複を除いて台帳に記録する" '["macos","node"]' "$(jq -c .profiles "$INSTALL_HOME/.claude/agent-airlock.manifest.json")"

# --home の相対パス。設定がすでにあるときも、同じ場所を使う。
INSTALL_ROOT=$(pwd -P)
(cd "$INSTALL_WORK" && "$TEST_SHELL" "$INSTALL_ROOT/install.sh" --home "${INSTALL_HOME##*/}" --os Linux) >/dev/null
assert_eq "--home: 相対パスでも成功する" 0 "$?"
assert_eq "--home: 相対パスでも同じ設定を変える" null "$(jq -c .sandbox.network.allowMachLookup "$INSTALL_SETTINGS")"

install_home_reset 5
install_run --os Linux --profile nosuch >/dev/null 2>&1
assert_eq "プロファイル: 不明な名前は終了コード 2" 2 "$?"
install_run --os Linux --profile ../base >/dev/null 2>&1
assert_eq "プロファイル: パスは終了コード 2" 2 "$?"
if [ -e "$INSTALL_HOME/.claude" ]; then fail "プロファイル: 誤りなら何も作らない"; else pass; fi
output=$("$TEST_SHELL" install.sh --list-profiles)
assert_contains "--list-profiles で一覧を示す" "$output" "local-server"

# 既存の設定へのマージ。
install_home_reset 6
mkdir -p "$INSTALL_HOME/.claude"
cat > "$INSTALL_SETTINGS" <<'JSON'
{
  "theme": "dark",
  "sandbox": { "network": { "allowedDomains": ["internal.example.com", "github.com"] } },
  "permissions": { "allow": ["Bash(ls *)"], "ask": ["Bash(rm *)"] }
}
JSON
original=$(cat "$INSTALL_SETTINGS")
output=$(install_run --os Linux)
assert_eq "マージ: ほかのキーを保つ" dark "$(jq -r .theme "$INSTALL_SETTINGS")"
assert_eq "マージ: 既存の値を先頭に保つ" internal.example.com "$(jq -r '.sandbox.network.allowedDomains[0]' "$INSTALL_SETTINGS")"
assert_eq "マージ: 同じ値を重複させない" 1 "$(jq '[.sandbox.network.allowedDomains[] | select(. == "github.com")] | length' "$INSTALL_SETTINGS")"
assert_contains "マージ: 既存の allow を保つ" "$(jq -c .permissions.allow "$INSTALL_SETTINGS")" "Bash(ls *)"
assert_contains "マージ: ask があれば警告する" "$output" "permissions.ask"
backup=$(install_field "$output" "  Backup")
assert_eq "マージ: バックアップに元の内容が残る" "$original" "$(cat "$backup")"

# 値が食い違うときは止める。
install_home_reset 7
mkdir -p "$INSTALL_HOME/.claude"
printf '%s\n' '{"sandbox":{"enabled":false}}' > "$INSTALL_SETTINGS"
output=$(install_run --os Linux 2>&1)
assert_eq "食い違い: 終了コード 1" 1 "$?"
assert_contains "食い違い: 項目を示す" "$output" "sandbox.enabled"
assert_eq "食い違い: 設定を変更しない" '{"sandbox":{"enabled":false}}' "$(jq -c . "$INSTALL_SETTINGS")"
if [ -e "$INSTALL_HOME/.claude/skills" ]; then fail "食い違い: ファイルも置かない"; else pass; fi

install_home_reset 8
mkdir -p "$INSTALL_HOME/.claude"
printf '%s\n' '{"sandbox":{"credentials":{"files":[{"path":"~/.ssh","mode":"mask"}]}}}' > "$INSTALL_SETTINGS"
output=$(install_run --os Linux 2>&1)
assert_eq "食い違い: 認証情報の mode は終了コード 1" 1 "$?"
assert_contains "食い違い: 認証情報のパスを示す" "$output" "~/.ssh"

# 不正な設定。
install_home_reset 9
mkdir -p "$INSTALL_HOME/.claude"
printf 'not json\n' > "$INSTALL_SETTINGS"
install_run --os Linux >/dev/null 2>&1
assert_eq "不正: JSON でなければ終了コード 1" 1 "$?"
assert_eq "不正: 変更しない" "not json" "$(cat "$INSTALL_SETTINGS")"
printf '[1]\n' > "$INSTALL_SETTINGS"
install_run --os Linux >/dev/null 2>&1
assert_eq "不正: オブジェクトでなければ終了コード 1" 1 "$?"

# このツールが置いていないファイルは置き換えない。
install_home_reset 10
mkdir -p "$INSTALL_HOME/.claude/skills/sandbox-allow"
printf 'mine\n' > "$INSTALL_HOME/.claude/skills/sandbox-allow/SKILL.md"
output=$(install_run --os Linux 2>&1)
assert_eq "衝突: 終了コード 1" 1 "$?"
assert_contains "衝突: 場所を示す" "$output" "skills/sandbox-allow"
assert_eq "衝突: 既存のファイルを変更しない" mine "$(cat "$INSTALL_HOME/.claude/skills/sandbox-allow/SKILL.md")"
if [ -e "$INSTALL_SETTINGS" ]; then fail "衝突: 設定も作らない"; else pass; fi

# このツールが置いていない mcp-onboard も置き換えない。
install_home_reset 10b
mkdir -p "$INSTALL_HOME/.claude/skills/mcp-onboard"
printf 'mine\n' > "$INSTALL_HOME/.claude/skills/mcp-onboard/SKILL.md"
output=$(install_run --os Linux 2>&1)
assert_eq "衝突（mcp-onboard）: 終了コード 1" 1 "$?"
assert_contains "衝突（mcp-onboard）: 場所を示す" "$output" "skills/mcp-onboard"
assert_eq "衝突（mcp-onboard）: 既存のファイルを変更しない" mine "$(cat "$INSTALL_HOME/.claude/skills/mcp-onboard/SKILL.md")"
if [ -e "$INSTALL_SETTINGS" ]; then fail "衝突（mcp-onboard）: 設定も作らない"; else pass; fi

# シンボリックリンクの設定ファイル。
install_home_reset 11
mkdir -p "$INSTALL_HOME/.claude" "$INSTALL_HOME/dot"
printf '{}\n' > "$INSTALL_HOME/dot/settings.json"
ln -s "$INSTALL_HOME/dot/settings.json" "$INSTALL_SETTINGS"
install_run --os Linux >/dev/null
if [ -L "$INSTALL_SETTINGS" ]; then pass; else fail "リンク: シンボリックリンクを保つ"; fi
assert_eq "リンク: 実体に書き込む" true "$(jq -r .sandbox.enabled "$INSTALL_HOME/dot/settings.json")"

# jq がないときは案内する。
install_home_reset 12
mkdir -p "$INSTALL_WORK/bin"
ln -s "$(command -v dirname)" "$INSTALL_WORK/bin/dirname"
output=$(PATH="$INSTALL_WORK/bin" "$TEST_SHELL" install.sh --home "$INSTALL_HOME" 2>&1)
assert_eq "jq なし: 終了コード 2" 2 "$?"
assert_contains "jq なし: 案内する" "$output" "jq"

# 解除で mcp-onboard を除く。
install_home_reset 13
install_run --os Linux >/dev/null
output=$(install_run --uninstall --dry-run)
assert_contains "解除の dry-run: mcp-onboard を除くと示す" "$output" "  - skills/mcp-onboard"
assert_contains "解除の dry-run: 除く値をすべて示す" "$output" "    - Bash(git rebase *)"
if [ -d "$INSTALL_HOME/.claude/skills/mcp-onboard" ]; then pass; else fail "解除の dry-run: mcp-onboard を残す"; fi
output=$(install_run --uninstall)
assert_eq "解除: 成功する" 0 "$?"
assert_contains "解除: mcp-onboard を除いたと示す" "$output" "  - skills/mcp-onboard"
assert_contains "解除: 除いた件数を示す" "$output" "  permissions.deny: $(jq '.permissions.deny | length' config/base.json) removed"
if [ -e "$INSTALL_HOME/.claude/skills/mcp-onboard" ]; then fail "解除: mcp-onboard を除く"; else pass; fi
if [ -e "$INSTALL_HOME/.claude/skills/sandbox-allow" ]; then fail "解除: sandbox-allow も除く"; else pass; fi

# 目印のない mcp-onboard は、解除でも残す。
install_home_reset 14
install_run --os Linux >/dev/null
rm -f "$INSTALL_HOME/.claude/skills/mcp-onboard/.agent-airlock-managed"
output=$(install_run --uninstall --dry-run 2>&1)
assert_contains "解除の dry-run: 目印のない mcp-onboard は残すと示す" "$output" "skills/mcp-onboard was not installed by this tool, so it is kept"
assert_not_contains "解除の dry-run: 目印のない mcp-onboard を除くと示さない" "$output" "  - skills/mcp-onboard"
output=$(install_run --uninstall 2>&1)
assert_contains "解除: 目印のない mcp-onboard は残すと示す" "$output" "skills/mcp-onboard was not installed by this tool, so it is kept"
if [ -f "$INSTALL_HOME/.claude/skills/mcp-onboard/SKILL.md" ]; then pass; else fail "解除: 目印のない mcp-onboard を残す"; fi

rm -rf "$INSTALL_WORK"
