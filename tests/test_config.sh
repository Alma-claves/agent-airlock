# config/ の設定の見本を検査する。tests/run.sh から読み込まれる。

REQUIRED_PROFILES="node python go jvm docker macos local-server"

if [ -f config/base.json ]; then pass; else fail "config/base.json がある"; fi

for profile in $REQUIRED_PROFILES; do
    if [ -f "config/profiles/$profile.json" ]; then
        pass
    else
        fail "プロファイル $profile がある"
    fi
done

# `git <操作>` の deny には、`git -C <パス> <操作>` を止める `git * <操作>` の形が要る。
GIT_FORM_FILTER='
  (.permissions.deny // []) as $deny
  | $deny[]
  | select(test("^Bash\\(git (?!\\* )"))
  | . as $rule
  | ("Bash(git * " + ($rule | ltrimstr("Bash(git "))) as $wide
  | select(($deny | index($wide)) | not)
  | $rule'

# excludedCommands は外で動くので、同じファイルの allow か deny で扱いを決める。
EXCLUDED_FILTER='
  ((.permissions.allow // []) + (.permissions.deny // [])) as $rules
  | (.sandbox.excludedCommands // [])[]
  | . as $pattern
  | ("Bash(" + ($pattern | sub(" \\*$"; ""))) as $prefix
  | select(any($rules[]; startswith($prefix)) | not)
  | $pattern'

# 通信先に、ワイルドカードは置かない。
DOMAIN_FILTER='(.sandbox.network.allowedDomains // [])[] | select(contains("*"))'

# 承認を挟む設定は置かない。
ASK_FILTER='(.permissions.ask // [])[]'

for file in config/base.json config/profiles/*.json; do
    [ -f "$file" ] || continue
    if jq empty "$file" 2>/dev/null; then pass; else fail "$file は JSON として正しい"; continue; fi
    assert_empty "$file: deny に git * の形が揃っている" "$(jq -r "$GIT_FORM_FILTER" "$file")"
    assert_empty "$file: excludedCommands に allow か deny がある" "$(jq -r "$EXCLUDED_FILTER" "$file")"
    assert_empty "$file: 通信先にワイルドカードがない" "$(jq -r "$DOMAIN_FILTER" "$file")"
    assert_empty "$file: permissions.ask がない" "$(jq -r "$ASK_FILTER" "$file")"
    assert_empty "$file: 個人のホームの絶対パスがない" "$(grep -nE '/Users/|/home/' "$file")"
done

if [ -f config/base.json ]; then
    # 認証情報は、サンドボックスと Claude のファイル操作ツールの両方で止める。
    CREDENTIAL_FILTER='
      (.permissions.deny // []) as $deny
      | .sandbox.credentials.files[]
      | . as $entry
      | select($entry.mode != "deny"
          or (($deny | index("Read(" + $entry.path + ")")) == null
              and ($deny | index("Read(" + $entry.path + "/**)")) == null))
      | $entry.path'
    assert_empty "base.json: 認証情報が mode deny で Read の deny もある" "$(jq -r "$CREDENTIAL_FILTER" config/base.json)"

    SAFETY_FILTER='
      select(.sandbox.enabled != true
          or .sandbox.failIfUnavailable != true
          or .sandbox.allowUnsandboxedCommands != false
          or .permissions.blockReadsOutsideWorkingDirectories != true
          or .permissions.blockWritesOutsideWorkingDirectories != true
          or .sandbox.network.strictAllowlist != true)
      | "安全の項目が標準の値ではない"'
    assert_empty "base.json: 安全の項目が標準の値である" "$(jq -r "$SAFETY_FILTER" config/base.json)"

    # プロジェクトの .mcp.json のサーバーは、利用者が 1 つずつ承認する。stdio のサーバーは利用者の権限で動くため。
    assert_eq "base.json: プロジェクトの .mcp.json のサーバーを一括で承認しない" false \
        "$(jq -r '.enableAllProjectMcpServers' config/base.json)"
fi

# MCP サーバーごとの値（ホストやツールの名前）は、標準にもプロファイルにも入れない。
assert_empty "config/: Redmine に固有の値がない" "$(grep -ril redmine config)"

# corepack の置き場所は、読めるが書き込めない。書き込めると、利用者が自分のターミナルで動かすパッケージマネージャーを
# 置き換えられる。
assert_eq "node: corepack の置き場所を読める" true \
    "$(jq -r '.sandbox.filesystem.allowRead | index("~/.cache/node/corepack") != null' config/profiles/node.json)"
assert_eq "node: corepack の置き場所に書き込めない" false \
    "$(jq -r '.sandbox.filesystem.allowWrite | index("~/.cache/node/corepack") != null' config/profiles/node.json)"

# サンドボックスの外で動くコマンドは、引数で接続先や実行するプログラムを変えられない形に限る。
# git fetch は、URL か --upload-pack を付けると、サンドボックスの外で任意の接続先に送信し、任意のコマンドを実行できる。
assert_empty "base.json: git fetch と git pull を引数つきの形で外に出さない" \
    "$(jq -r '(.sandbox.excludedCommands + .permissions.allow)[] | select(test("^(Bash\\()?git (fetch|pull)( .*)?\\*"))' config/base.json)"
# gh auth status は --show-token でトークンを表示する。
assert_empty "base.json: gh auth を外に出さず、allow に置かない" \
    "$(jq -r '(.sandbox.excludedCommands + .permissions.allow)[] | select(test("gh auth"))' config/base.json)"
# 履歴の書き換えは利用者に残す。git reset --soft と git commit を続けると、commit --amend と同じことができる。
assert_eq "base.json: commit --amend と reset --soft の両方を deny に置く" 4 \
    "$(jq '[.permissions.deny[] | select(. == "Bash(git commit --amend*)" or . == "Bash(git * commit --amend*)" or . == "Bash(git reset --soft*)" or . == "Bash(git * reset --soft*)")] | length' config/base.json)"
# MCP のフックが起動に失敗したとき（スクリプトがないなど）は、ツールを止める。
assert_eq "base.json: MCP のフックが失敗したら止める" true \
    "$(jq -r '[.hooks.PreToolUse[] | select(.matcher == "mcp__.*") | .hooks[0].command | endswith(" || exit 2")] | all' config/base.json)"

# 書き込みを許可する場所は、サンドボックスの外で実行されるプログラムや、利用者の PATH に入る場所を含めない。
# jvm の ./gradlew はサンドボックスの外で動くため、~/.gradle と ~/.m2 に書き込めると、その中の設定（init.d、
# gradle.properties、settings.xml）を通して外で処理を動かせる。pnpm のホーム（~/Library/pnpm など）は PATH に入る。
WRITE_DENY_LIST='["~/.gradle", "~/.m2", "~/.npm", "~/Library/pnpm", "~/.local/share/pnpm", "~/.cache/node/corepack"]'
assert_empty "profiles: 外で実行されうる場所への書き込みを許可しない" \
    "$(jq -r --argjson bad "$WRITE_DENY_LIST" '(.sandbox.filesystem.allowWrite // [])[] | select(. as $v | $bad | index($v))' config/profiles/*.json)"
