# skills/airlock-profile を一時的な HOME で検査する。実際の ~/.claude は変更しない。tests/run.sh から読み込まれる。

PROFILE_WORK=$(mktemp -d "${TMPDIR:-/tmp}/profile-test.XXXXXX")
PROFILE_SCRIPT=skills/airlock-profile/scripts/profile.sh
PROFILE_DRAFT="$PROFILE_WORK/rust.json"
PROFILE_RUST='{"sandbox":{"filesystem":{"allowRead":["~/.cargo/registry"],"allowWrite":["~/.cargo/registry"]},"network":{"allowedDomains":["index.crates.io","static.crates.io"]}}}'

profile_home_reset() {
    PROFILE_HOME="$PROFILE_WORK/home$1"
    PROFILE_SAVED="$PROFILE_HOME/.claude/agent-airlock/profiles/rust.json"
    mkdir -p "$PROFILE_HOME/.claude"
}

profile_run() {
    "$TEST_SHELL" "$PROFILE_SCRIPT" "$@" --home "$PROFILE_HOME"
}

profile_field() {
    printf '%s\n' "$1" | sed -n "s/^$2: //p"
}

# check: 正しいプロファイル。
profile_home_reset 1
printf '%s\n' "$PROFILE_RUST" > "$PROFILE_DRAFT"
output=$(profile_run check "$PROFILE_DRAFT")
assert_eq "check: 正しければ終了コード 0" 0 "$?"
assert_eq "check: 結果は ok" ok "$(profile_field "$output" result)"
assert_eq "check: 追加する設定の件数を示す" '`allowedDomains` 2, `allowRead` 1, `allowWrite` 1' "$(profile_field "$output" settings)"
if [ -e "$PROFILE_HOME/.claude/agent-airlock" ]; then fail "check: 何も書き込まない"; else pass; fi

# check: 確認が要る値。
while IFS='|' read -r label json; do
    [ -n "$label" ] || continue
    printf '%s\n' "$json" > "$PROFILE_DRAFT"
    output=$(profile_run check "$PROFILE_DRAFT")
    assert_eq "confirm（${label}）: 終了コード 0" 0 "$?"
    assert_eq "confirm（${label}）: 結果は confirm" confirm "$(profile_field "$output" result)"
done <<'LIST'
外で動くコマンド|{"sandbox":{"excludedCommands":["terraform plan *"]},"permissions":{"allow":["Bash(terraform plan *)"],"deny":["Bash(terraform apply*)"]}}
ワイルドカードの接続先|{"sandbox":{"network":{"allowedDomains":["*.example.com"]}}}
localhost|{"sandbox":{"network":{"allowLocalBinding":true}}}
Mach のサービス|{"sandbox":{"network":{"allowMachLookup":["com.apple.trustd.agent"]}}}
LIST

# check: 断る値と形の誤り。
while IFS='|' read -r label json expected; do
    [ -n "$label" ] || continue
    printf '%s\n' "$json" > "$PROFILE_DRAFT"
    output=$(profile_run check "$PROFILE_DRAFT" 2>&1)
    assert_eq "refuse（${label}）: 終了コード 1" 1 "$?"
    assert_eq "refuse（${label}）: 結果は refuse" refuse "$(profile_field "$output" result)"
    assert_contains "refuse（${label}）: 理由を示す" "$output" "$expected"
done <<'LIST'
JSON でない|not json|not valid JSON
オブジェクトでない|[]|must be a JSON object
空|{}|no values
null|{"sandbox":null}|null is not allowed
知らない項目|{"hooks":{}}|hooks cannot be set in a profile
安全の項目|{"sandbox":{"enabled":false}}|sandbox.enabled cannot be set in a profile
追加ディレクトリ|{"permissions":{"additionalDirectories":["~/work"]}}|permissions.additionalDirectories cannot be set in a profile
承認を挟む設定|{"permissions":{"ask":["Bash(rm *)"]}}|permissions.ask cannot be set in a profile
配列でない|{"sandbox":{"network":{"allowedDomains":"example.com"}}}|must be an array of strings
オブジェクトでない項目|{"sandbox":{"network":[]}}|sandbox.network must be an object
重複|{"sandbox":{"network":{"allowedDomains":["example.com","example.com"]}}}|more than once
前後の空白|{"sandbox":{"network":{"allowedDomains":[" example.com"]}}}|surrounding spaces
false|{"sandbox":{"network":{"allowLocalBinding":false}}}|can only be true
MCP の許可|{"permissions":{"allow":["mcp__example__get_item"]}}|is not a Bash(...) rule
広い禁止|{"permissions":{"deny":["Bash(*)"]}}|is too broad
関係のない許可|{"sandbox":{"excludedCommands":["terraform plan *"]},"permissions":{"allow":["Bash(terraform plan *)","Bash(rm *)"]}}|is not an operation of a command in excludedCommands
扱いのないコマンド|{"sandbox":{"excludedCommands":["terraform plan *"]}}|has no allow or deny rule
git の禁止の形|{"permissions":{"deny":["Bash(git stash *)"]}}|needs Bash(git * stash *) next to it
IP アドレス|{"sandbox":{"network":{"allowedDomains":["192.0.2.1"]}}}|refuse: domain 192.0.2.1
認証情報|{"sandbox":{"filesystem":{"allowRead":["~/.ssh"]}}}|refuse: read ~/.ssh
インタープリタ|{"sandbox":{"excludedCommands":["python3 *"]},"permissions":{"allow":["Bash(python3 *)"]}}|refuse: exclude python3 *
Gradle の中|{"sandbox":{"filesystem":{"allowWrite":["~/.gradle/caches"]}}}|could replace a program
npm の全体|{"sandbox":{"filesystem":{"allowWrite":["~/.npm"]}}}|could replace a program
pnpm のホーム|{"sandbox":{"filesystem":{"allowWrite":["~/Library/pnpm"]}}}|could replace a program
Playwright のブラウザー（macOS）|{"sandbox":{"filesystem":{"allowWrite":["~/Library/Caches/ms-playwright"]}}}|could replace a program
Playwright のブラウザー（Linux）|{"sandbox":{"filesystem":{"allowWrite":["~/.cache/ms-playwright/chromium-1"]}}}|could replace a program
LIST

# check: PATH に入る場所への書き込みを断る。
printf '%s\n' '{"sandbox":{"filesystem":{"allowWrite":["~/.cargo"]}}}' > "$PROFILE_DRAFT"
output=$(PATH="$PATH:$PROFILE_HOME/.cargo/bin" profile_run check "$PROFILE_DRAFT")
assert_eq "PATH: 終了コード 1" 1 "$?"
assert_contains "PATH: 理由を示す" "$output" "is a PATH directory or contains one"

# check: 名前。
for name in node Rust; do
    printf '%s\n' "$PROFILE_RUST" > "$PROFILE_WORK/$name.json"
    profile_run check "$PROFILE_WORK/$name.json" >/dev/null
    assert_eq "名前（${name}）: 終了コード 1" 1 "$?"
done
assert_eq "名前: 同梱の名前の一覧が config/profiles と一致する" \
    "$(for file in config/profiles/*.json; do basename "$file" .json; done | tr '\n' ' ' | sed 's/ $//')" \
    "$(sed -n 's/^BUNDLED_NAMES="\(.*\)"$/\1/p' "$PROFILE_SCRIPT")"

# check --bundled: 同梱のプロファイルはすべて通り、同梱に置けない値は断る。
for file in config/profiles/*.json; do
    profile_run check "$file" --bundled >/dev/null
    assert_eq "同梱: $file が検査を通る" 0 "$?"
done
for json in '{"sandbox":{"network":{"allowedDomains":["*.example.com"]}}}' '{"sandbox":{"filesystem":{"allowRead":["/opt/example"]}}}'; do
    printf '%s\n' "$json" > "$PROFILE_DRAFT"
    profile_run check "$PROFILE_DRAFT" >/dev/null
    assert_eq "自作: 同梱だけの条件をかけない [$json]" 0 "$?"
    profile_run check "$PROFILE_DRAFT" --bundled >/dev/null
    assert_eq "同梱: 置けない値は終了コード 1 [$json]" 1 "$?"
done

# save: 既定では書き込まず、検査値が合うときだけ保存する。
profile_home_reset 2
printf '%s\n' "$PROFILE_RUST" > "$PROFILE_DRAFT"
output=$(profile_run save "$PROFILE_DRAFT")
assert_eq "save の確認: 終了コード 0" 0 "$?"
assert_eq "save の確認: 書き込まないと示す" "no (dry run)" "$(profile_field "$output" written)"
assert_contains "save の確認: 差分を示す" "$output" "  +$PROFILE_RUST"
if [ -e "$PROFILE_SAVED" ]; then fail "save の確認: 保存しない"; else pass; fi
expect=$(profile_field "$output" expect)
profile_run save "$PROFILE_DRAFT" --apply >/dev/null 2>&1
assert_eq "save: --expect がなければ終了コード 2" 2 "$?"
profile_run save "$PROFILE_DRAFT" --apply --expect 0000 >/dev/null 2>&1
assert_eq "save: 検査値が違えば終了コード 1" 1 "$?"
if [ -e "$PROFILE_SAVED" ]; then fail "save: 検査値が違えば保存しない"; else pass; fi
printf '%s\n' '{"v":1,"profiles":["node","macos"],"values":[],"containers":[]}' > "$PROFILE_HOME/.claude/agent-airlock.manifest.json"
output=$(profile_run save "$PROFILE_DRAFT" --apply --expect "$expect")
assert_eq "save: 終了コード 0" 0 "$?"
assert_eq "save: 同じ内容を保存する" "$(cat "$PROFILE_DRAFT")" "$(cat "$PROFILE_SAVED")"
assert_contains "save: 導入済みのプロファイルと合わせた導入のコマンドを示す" "$output" "  sh install.sh --dry-run --profile node,rust"

# save: 修正では、前の内容のバックアップを残す。
before=$(cat "$PROFILE_SAVED")
jq '.sandbox.network.allowedDomains += ["*.example.com"]' "$PROFILE_SAVED" > "$PROFILE_DRAFT"
output=$(profile_run save "$PROFILE_DRAFT")
assert_contains "save の修正: --yes が要ると示す" "$(profile_field "$output" notice)" "--yes"
expect=$(profile_field "$output" expect)
profile_run save "$PROFILE_DRAFT" --apply --expect "$expect" >/dev/null 2>&1
assert_eq "save の修正: --yes がなければ終了コード 1" 1 "$?"
assert_eq "save の修正: --yes がなければ変えない" "$before" "$(cat "$PROFILE_SAVED")"
output=$(profile_run save "$PROFILE_DRAFT" --apply --expect "$expect" --yes)
assert_eq "save の修正: 終了コード 0" 0 "$?"
assert_eq "save の修正: 新しい内容にする" "$(cat "$PROFILE_DRAFT")" "$(cat "$PROFILE_SAVED")"
assert_eq "save の修正: バックアップに前の内容を残す" "$before" "$(cat "$(profile_field "$output" backup)")"

# --home に相対パスを渡しても、作業ディレクトリを基準に同じ場所を使う。
PROFILE_ROOT=$(pwd -P)
output=$(cd "$PROFILE_HOME/.." && "$TEST_SHELL" "$PROFILE_ROOT/$PROFILE_SCRIPT" show rust --home "${PROFILE_HOME##*/}")
assert_eq "--home: 相対パスでも同じ場所を読む" "$(cat "$PROFILE_SAVED")" "$output"

# save: 断る値があれば保存しない。
printf '%s\n' '{"sandbox":{"filesystem":{"allowRead":["~/.ssh"]}}}' > "$PROFILE_DRAFT"
before=$(cat "$PROFILE_SAVED")
output=$(profile_run save "$PROFILE_DRAFT")
assert_eq "save の拒否: 終了コード 1" 1 "$?"
assert_not_contains "save の拒否: 検査値を示さない" "$output" "expect:"
assert_eq "save の拒否: 変えない" "$before" "$(cat "$PROFILE_SAVED")"

# show。
assert_eq "show: 保存した内容を示す" "$before" "$(profile_run show rust)"
profile_run show nosuch >/dev/null 2>&1
assert_eq "show: なければ終了コード 1" 1 "$?"
profile_run show ../rust >/dev/null 2>&1
assert_eq "show: パスは終了コード 2" 2 "$?"

# candidates: 台帳にない値だけを、プロファイルの形で示す。
profile_home_reset 3
"$TEST_SHELL" install.sh --home "$PROFILE_HOME" --os Linux --profile node >/dev/null
output=$(profile_run candidates)
assert_eq "candidates: 追加がなければ空" '{}' "$(printf '%s\n' "$output" | sed '$d' | jq -c .)"
jq '.sandbox.network.allowedDomains += ["static.crates.io"]
    | .sandbox.excludedCommands += ["terraform plan *"]
    | .permissions.allow += ["Bash(terraform plan *)", "mcp__example__get_item"]
    | .permissions.additionalDirectories = ["~/work"]' "$PROFILE_HOME/.claude/settings.json" > "$PROFILE_WORK/settings.json"
cp "$PROFILE_WORK/settings.json" "$PROFILE_HOME/.claude/settings.json"
output=$(profile_run candidates)
assert_eq "candidates: 個別に追加した許可だけを示す" \
    '{"permissions":{"allow":["Bash(terraform plan *)"]},"sandbox":{"excludedCommands":["terraform plan *"],"network":{"allowedDomains":["static.crates.io"]}}}' \
    "$(printf '%s\n' "$output" | sed '$d' | jq -S -c .)"
assert_contains "candidates: 置けない種類の件数を示す" "$(profile_field "$output" skipped)" "2 ("
assert_eq "candidates: 設定を変えない" "$(cat "$PROFILE_WORK/settings.json")" "$(cat "$PROFILE_HOME/.claude/settings.json")"
profile_home_reset 4
profile_run candidates >/dev/null 2>&1
assert_eq "candidates: 設定を読めなければ終了コード 1" 1 "$?"

# 使い方の誤り。
for arguments in "" "nosuch" "check" "check $PROFILE_WORK/nosuch.json" "check $PROFILE_DRAFT --apply" "save $PROFILE_DRAFT --bundled" "candidates extra"; do
    # shellcheck disable=SC2086
    "$TEST_SHELL" "$PROFILE_SCRIPT" $arguments >/dev/null 2>&1
    assert_eq "使い方: 終了コード 2 [${arguments#* }]" 2 "$?"
done

# bash 3.2 は、変数の名前の直後の ASCII 以外のバイトを名前の一部として読む（test_allow.sh と同じ検査）。
assert_empty "profile.sh: 変数の直後に ASCII 以外の文字を置かない" \
    "$(LC_ALL=C grep -nE '\$[A-Za-z_][A-Za-z0-9_]*[^ -~]' "$PROFILE_SCRIPT" | LC_ALL=C grep -vE '^[0-9]+:[[:space:]]*#')"

# install.sh: 自作のプロファイルを重ね、外すと除く。
profile_install() {
    "$TEST_SHELL" install.sh --home "$PROFILE_HOME" --os Linux "$@"
}
profile_home_reset 5
mkdir -p "$PROFILE_HOME/.claude/agent-airlock/profiles"
printf '%s\n' "$PROFILE_RUST" > "$PROFILE_SAVED"
assert_contains "install: 一覧に自作のプロファイルを示す" "$("$TEST_SHELL" install.sh --list-profiles --home "$PROFILE_HOME")" "rust (own)"
output=$(profile_install --profile node,rust)
assert_eq "install: 自作のプロファイルで成功する" 0 "$?"
assert_contains "install: 自作のプロファイルを見分けて示す" "$output" "Profiles: node, rust (own)"
domains=$(jq -c .sandbox.network.allowedDomains "$PROFILE_HOME/.claude/settings.json")
assert_contains "install: 自作の値を加える" "$domains" "static.crates.io"
assert_contains "install: 同梱の値も加える" "$domains" "registry.npmjs.org"
assert_eq "install: 台帳に名前を記録する" '["node","rust"]' "$(jq -c .profiles "$PROFILE_HOME/.claude/agent-airlock.manifest.json")"
if [ -f "$PROFILE_HOME/.claude/skills/airlock-profile/SKILL.md" ] && [ -f "$PROFILE_HOME/.claude/skills/airlock-profile/.agent-airlock-managed" ]; then
    pass
else
    fail "install: スキル airlock-profile と目印を置く"
fi
"$TEST_SHELL" "$PROFILE_HOME/.claude/skills/airlock-profile/scripts/profile.sh" check "$PROFILE_SAVED" --home "$PROFILE_HOME" >/dev/null
assert_eq "install: 導入先のスクリプトが動く" 0 "$?"
profile_install --profile node >/dev/null
assert_not_contains "install: 外した自作の値を除く" "$(jq -c .sandbox.network.allowedDomains "$PROFILE_HOME/.claude/settings.json")" "static.crates.io"

# install.sh: 断る値がある自作のプロファイルと、同梱と同じ名前では、何も変えない。
before=$(cat "$PROFILE_HOME/.claude/settings.json")
printf '%s\n' '{"sandbox":{"filesystem":{"allowRead":["~/.ssh"]}}}' > "$PROFILE_SAVED"
output=$(profile_install --profile rust 2>&1)
assert_eq "install: 断る値があれば終了コード 1" 1 "$?"
assert_contains "install: 断った値を示す" "$output" "refuse: read ~/.ssh"
assert_eq "install: 断る値があれば設定を変えない" "$before" "$(cat "$PROFILE_HOME/.claude/settings.json")"
printf '%s\n' "$PROFILE_RUST" > "$PROFILE_HOME/.claude/agent-airlock/profiles/node.json"
output=$(profile_install --profile node 2>&1)
assert_eq "install: 同梱と同じ名前は終了コード 2" 2 "$?"
assert_contains "install: 同じ名前を示す" "$output" "both a bundled profile and your own are named node"
rm "$PROFILE_HOME/.claude/agent-airlock/profiles/node.json"

# 解除: スキルを除き、自作のプロファイルは残す。
output=$(profile_install --uninstall)
assert_eq "解除: 自作のプロファイルの場所を示す" "$PROFILE_HOME/.claude/agent-airlock/profiles" "$(profile_field "$output" "Kept your own profiles")"
if [ -f "$PROFILE_SAVED" ]; then pass; else fail "解除: 自作のプロファイルを残す"; fi
if [ -e "$PROFILE_HOME/.claude/skills/airlock-profile" ]; then fail "解除: スキル airlock-profile を除く"; else pass; fi

# このツールが置いていない airlock-profile は置き換えない。
profile_home_reset 6
mkdir -p "$PROFILE_HOME/.claude/skills/airlock-profile"
printf 'mine\n' > "$PROFILE_HOME/.claude/skills/airlock-profile/SKILL.md"
profile_install >/dev/null 2>&1
assert_eq "衝突（airlock-profile）: 終了コード 1" 1 "$?"
assert_eq "衝突（airlock-profile）: 既存のファイルを変更しない" mine "$(cat "$PROFILE_HOME/.claude/skills/airlock-profile/SKILL.md")"

# スキルの文書。
PROFILE_SKILL=$(cat skills/airlock-profile/SKILL.md 2>/dev/null)
assert_eq "SKILL.md（airlock-profile）: name" "name: airlock-profile" "$(sed -n '2p' skills/airlock-profile/SKILL.md 2>/dev/null)"
for stage in "Stage 1: Decide the target" "Stage 2: Gather material" "Stage 3: Write a draft" "Stage 4: Check the draft" "Stage 5: Save and install (the user)" "Stage 6: Verify"; do
    assert_contains "SKILL.md（airlock-profile）: $stage がある" "$PROFILE_SKILL" "## $stage"
done
for command in "check /" "save /" "show " "candidates"; do
    assert_contains "SKILL.md（airlock-profile）: $command の呼び方を示す" "$PROFILE_SKILL" "sh ~/.claude/skills/airlock-profile/scripts/profile.sh $command"
done
assert_contains "SKILL.md（airlock-profile）: Claude は expect の値を示さない" "$PROFILE_SKILL" "Claude does not show the value of \`expect:\`"
for file in config/profiles/*.json; do
    name=$(basename "$file" .json)
    assert_contains "SKILL.md（airlock-profile）: 使えない名前に $name を挙げる" "$(printf '%s\n' "$PROFILE_SKILL" | grep 'cannot use a bundled name')" "\`$name\`"
done

rm -rf "$PROFILE_WORK"
