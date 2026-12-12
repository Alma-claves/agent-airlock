# install.sh が、このツールの加えた値だけを足し引きすることを検査する。
# 一時的な HOME と、リポジトリの一時的な複製を使う。実際の ~/.claude は変更しない。tests/run.sh から読み込まれる。

OWN_WORK=$(mktemp -d "${TMPDIR:-/tmp}/ownership-test.XXXXXX")

own_reset() {
    OWN_HOME="$OWN_WORK/home$1"
    OWN_SETTINGS="$OWN_HOME/.claude/settings.json"
    OWN_MANIFEST="$OWN_HOME/.claude/agent-airlock.manifest.json"
    mkdir -p "$OWN_HOME"
}

own_run() {
    "$TEST_SHELL" install.sh --home "$OWN_HOME" --os Linux "$@"
}

# リポジトリを複製し、複製の install.sh を実行する。標準の値を変えたときの動作を確かめるために使う。
own_copy_repo() {
    OWN_REPO="$OWN_WORK/repo$1"
    mkdir -p "$OWN_REPO"
    cp -R install.sh VERSION config skills rules lib "$OWN_REPO/"
}

own_run_copy() {
    "$TEST_SHELL" "$OWN_REPO/install.sh" --home "$OWN_HOME" --os Linux "$@"
}

own_json() {
    jq -S -c . "$1"
}

# 1. 標準から値を外して導入し直すと、その値が除かれる。
own_reset 1
own_copy_repo 1
own_run_copy >/dev/null
assert_contains "標準の変更: 導入の前に値がある" "$(jq -c .sandbox.excludedCommands "$OWN_SETTINGS")" "git fetch --all --prune"
jq '.sandbox.excludedCommands -= ["git fetch --all --prune"]' "$OWN_REPO/config/base.json" > "$OWN_WORK/base1.json"
cp "$OWN_WORK/base1.json" "$OWN_REPO/config/base.json"
own_run_copy >/dev/null
assert_eq "標準の変更: 成功する" 0 "$?"
assert_not_contains "標準の変更: 外した値を除く" "$(jq -c .sandbox.excludedCommands "$OWN_SETTINGS")" "git fetch --all --prune"
assert_contains "標準の変更: ほかの値は残す" "$(jq -c .sandbox.excludedCommands "$OWN_SETTINGS")" "git fetch origin"
assert_eq "標準の変更: 台帳からも外す" 0 "$(jq '[.values[] | select(.path == ["sandbox", "excludedCommands"] and .element == "git fetch --all --prune")] | length' "$OWN_MANIFEST")"

# 2. プロファイルを外して導入し直すと、そのプロファイルの値だけが除かれる。
own_reset 2
own_run --profile node >/dev/null
assert_contains "プロファイルの除去: 導入の前に値がある" "$(jq -c .sandbox.network.allowedDomains "$OWN_SETTINGS")" "registry.npmjs.org"
own_run >/dev/null
assert_not_contains "プロファイルの除去: プロファイルの値を除く" "$(jq -c .sandbox.network.allowedDomains "$OWN_SETTINGS")" "registry.npmjs.org"
assert_contains "プロファイルの除去: 標準の値は残す" "$(jq -c .sandbox.network.allowedDomains "$OWN_SETTINGS")" "github.com"
# 標準の値（~/.claude/skills への書き込みの拒否）だけが残る。
assert_eq "プロファイルの除去: キャッシュの場所も除く" '{"denyWrite":["~/.claude/skills"]}' "$(jq -c .sandbox.filesystem "$OWN_SETTINGS")"

# 3. 導入の前から利用者が持っていた値は、解除しても残る。
own_reset 3
mkdir -p "$OWN_HOME/.claude"
printf '%s\n' '{"sandbox":{"network":{"allowedDomains":["github.com","mine.example.com"]}}}' > "$OWN_SETTINGS"
own_run >/dev/null
assert_not_contains "既存の値: 台帳に載せない" "$(jq -c '.values[] | select(.element == "github.com")' "$OWN_MANIFEST")" "github.com"
own_run --uninstall >/dev/null
assert_eq "既存の値: 解除に成功する" 0 "$?"
assert_eq "既存の値: 解除しても残す" '["github.com","mine.example.com"]' "$(jq -c .sandbox.network.allowedDomains "$OWN_SETTINGS")"

# 4. 導入の後に利用者が加えた値は、解除しても残る。
own_reset 4
own_run >/dev/null
jq '.sandbox.network.allowedDomains += ["added.example.com"] | .theme = "dark"' "$OWN_SETTINGS" > "$OWN_WORK/s4.json"
cp "$OWN_WORK/s4.json" "$OWN_SETTINGS"
own_run --uninstall >/dev/null
assert_eq "後から加えた値: 接続先を残す" '["added.example.com"]' "$(jq -c .sandbox.network.allowedDomains "$OWN_SETTINGS")"
assert_eq "後から加えた値: ほかのキーを残す" dark "$(jq -r .theme "$OWN_SETTINGS")"
assert_eq "後から加えた値: このツールの値は除く" null "$(jq -c .sandbox.enabled "$OWN_SETTINGS")"

# 5. 利用者が書き換えたこのツールの値は、解除しても残る。
own_reset 5
own_run >/dev/null
jq '.sandbox.failIfUnavailable = false' "$OWN_SETTINGS" > "$OWN_WORK/s5.json"
cp "$OWN_WORK/s5.json" "$OWN_SETTINGS"
output=$(own_run --uninstall 2>&1)
assert_eq "書き換えた値: 解除に成功する" 0 "$?"
assert_eq "書き換えた値: 残す" false "$(jq -c .sandbox.failIfUnavailable "$OWN_SETTINGS")"
assert_contains "書き換えた値: 知らせる" "$output" "sandbox.failIfUnavailable"

# 6. 何も変えずに導入して解除すると、導入の前と同じ内容に戻る。
own_reset 6
mkdir -p "$OWN_HOME/.claude"
cat > "$OWN_SETTINGS" <<'JSON'
{
  "theme": "dark",
  "permissions": { "allow": ["Bash(ls *)"], "deny": ["Bash(git push *)"] },
  "hooks": { "PermissionRequest": [{ "matcher": "Edit", "hooks": [{ "type": "command", "command": "sh mine.sh" }] }] }
}
JSON
before=$(own_json "$OWN_SETTINGS")
own_run --profile node,docker >/dev/null
own_run --uninstall >/dev/null
assert_eq "往復: 元の内容に戻る" "$before" "$(own_json "$OWN_SETTINGS")"

# 7. 設定がない状態で導入して解除すると、何も残らない。
own_reset 7
own_run --profile jvm >/dev/null
own_run --uninstall >/dev/null
assert_eq "往復（新規）: 空のオブジェクトに戻る" '{}' "$(own_json "$OWN_SETTINGS")"

# 8. 台帳が壊れているときは、何も書き込まない。
own_reset 8
own_run >/dev/null
printf 'not json\n' > "$OWN_MANIFEST"
before=$(cat "$OWN_SETTINGS")
own_run >/dev/null 2>&1
assert_eq "壊れた台帳: 終了コード 1" 1 "$?"
assert_eq "壊れた台帳: 設定を変えない" "$before" "$(cat "$OWN_SETTINGS")"
own_run --uninstall >/dev/null 2>&1
assert_eq "壊れた台帳: 解除も終了コード 1" 1 "$?"
assert_eq "壊れた台帳: 解除でも設定を変えない" "$before" "$(cat "$OWN_SETTINGS")"
printf '%s\n' '{"v":1,"values":"x","containers":[]}' > "$OWN_MANIFEST"
own_run >/dev/null 2>&1
assert_eq "形の違う台帳: 終了コード 1" 1 "$?"

# 9. 台帳のない以前の導入は、--adopt なしでは変更しない。
own_reset 9
own_run >/dev/null
rm "$OWN_MANIFEST"
before=$(cat "$OWN_SETTINGS")
output=$(own_run 2>&1)
assert_eq "台帳なし: 終了コード 1" 1 "$?"
assert_contains "台帳なし: --adopt を案内する" "$output" "--adopt"
assert_eq "台帳なし: 設定を変えない" "$before" "$(cat "$OWN_SETTINGS")"
own_run --uninstall >/dev/null 2>&1
assert_eq "台帳なし: 解除も終了コード 1" 1 "$?"

# 10. --adopt で取り込むと、以前の版の値を除き、利用者の値は残す。
own_reset 10
own_run >/dev/null
rm "$OWN_MANIFEST"
jq '.sandbox.excludedCommands += ["gh *", "mine *"]' "$OWN_SETTINGS" > "$OWN_WORK/s10.json"
cp "$OWN_WORK/s10.json" "$OWN_SETTINGS"
output=$(own_run --adopt --dry-run)
assert_contains "取り込み（確認）: 取り込む値を示す" "$output" "gh *"
assert_contains "取り込み（確認）: 書き込まない" "$(jq -c .sandbox.excludedCommands "$OWN_SETTINGS")" "gh *"
if [ -e "$OWN_MANIFEST" ]; then fail "取り込み（確認）: 台帳を作らない"; else pass; fi
own_run --adopt >/dev/null
assert_eq "取り込み: 成功する" 0 "$?"
assert_not_contains "取り込み: 以前の版の値を除く" "$(jq -c .sandbox.excludedCommands "$OWN_SETTINGS")" '"gh *"'
assert_contains "取り込み: 利用者の値を残す" "$(jq -c .sandbox.excludedCommands "$OWN_SETTINGS")" "mine *"
if [ -f "$OWN_MANIFEST" ]; then pass; else fail "取り込み: 台帳を作る"; fi
own_run --uninstall >/dev/null
assert_eq "取り込み後の解除: 利用者の値だけ残す" '["mine *"]' "$(jq -c .sandbox.excludedCommands "$OWN_SETTINGS")"

# 11. 解除すると、スキル、ルール、台帳が消える。
own_reset 11
own_run >/dev/null
own_run --uninstall >/dev/null
if [ -e "$OWN_HOME/.claude/skills/sandbox-allow" ]; then fail "解除: スキルを消す"; else pass; fi
if [ -e "$OWN_HOME/.claude/rules/agent-airlock" ]; then fail "解除: ルールを消す"; else pass; fi
if [ -e "$OWN_MANIFEST" ]; then fail "解除: 台帳を消す"; else pass; fi

# 12. --uninstall --dry-run は何も書き込まない。
own_reset 12
own_run >/dev/null
before=$(cat "$OWN_SETTINGS")
own_run --uninstall --dry-run >/dev/null
assert_eq "解除（確認）: 成功する" 0 "$?"
assert_eq "解除（確認）: 設定を変えない" "$before" "$(cat "$OWN_SETTINGS")"
if [ -f "$OWN_MANIFEST" ]; then pass; else fail "解除（確認）: 台帳を残す"; fi
if [ -d "$OWN_HOME/.claude/skills/sandbox-allow" ]; then pass; else fail "解除（確認）: スキルを残す"; fi

# 13. 導入し直しても、台帳は変わらない。
own_reset 13
own_run --profile node >/dev/null
before=$(own_json "$OWN_MANIFEST")
own_run --profile node >/dev/null
assert_eq "再実行: 台帳が変わらない" "$before" "$(own_json "$OWN_MANIFEST")"

# 14. 解除してから導入し直しても、同じ設定になる。
own_reset 14
own_run --profile node >/dev/null
first=$(own_json "$OWN_SETTINGS")
own_run --uninstall >/dev/null
own_run --profile node >/dev/null
assert_eq "解除のあとの導入: 同じ設定になる" "$first" "$(own_json "$OWN_SETTINGS")"

# 15. 台帳のない以前の導入を、--adopt を付けて解除すると、標準とプロファイルの値も除く。
own_reset 15
own_run --profile node >/dev/null
rm "$OWN_MANIFEST"
jq '.theme = "dark"' "$OWN_SETTINGS" > "$OWN_WORK/s15.json"
cp "$OWN_WORK/s15.json" "$OWN_SETTINGS"
output=$(own_run --uninstall --adopt --dry-run)
assert_contains "取り込みの解除（確認）: 標準の値を取り込む" "$output" "  sandbox.enabled = true"
assert_not_contains "取り込みの解除（確認）: ない台帳を消すと示さない" "$output" "manifest.json"
own_run --uninstall --adopt >/dev/null
assert_eq "取り込みの解除: 成功する" 0 "$?"
assert_eq "取り込みの解除: 標準の値を除く" null "$(jq -c .sandbox.enabled "$OWN_SETTINGS")"
assert_not_contains "取り込みの解除: プロファイルの値を除く" "$(jq -c . "$OWN_SETTINGS")" "registry.npmjs.org"
assert_not_contains "取り込みの解除: フックを除く" "$(jq -c . "$OWN_SETTINGS")" "deny-prompt-hook.sh"
assert_eq "取り込みの解除: 利用者の値を残す" dark "$(jq -r .theme "$OWN_SETTINGS")"
if [ -e "$OWN_HOME/.claude/skills/sandbox-allow" ]; then fail "取り込みの解除: スキルを消す"; else pass; fi

# 16. --adopt で取り込むとき、今回選ばなかったプロファイルの値も取り込み、除く。
own_reset 16
own_run --profile node >/dev/null
rm "$OWN_MANIFEST"
own_run --adopt >/dev/null
assert_eq "取り込み（プロファイルの変更）: 成功する" 0 "$?"
assert_not_contains "取り込み（プロファイルの変更）: 選ばなかったプロファイルの値を除く" "$(jq -c .sandbox.network.allowedDomains "$OWN_SETTINGS")" "registry.npmjs.org"
assert_contains "取り込み（プロファイルの変更）: 標準の値は残す" "$(jq -c .sandbox.network.allowedDomains "$OWN_SETTINGS")" "github.com"

rm -rf "$OWN_WORK"
