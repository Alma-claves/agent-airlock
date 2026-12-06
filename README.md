# agent-airlock

Claude Code の Bash サンドボックスと権限の設定を、1 コマンドで導入するための構成です。

- コマンドを OS のサンドボックスの中で実行し、認証情報の読み取りと、許可していない接続先への通信を止めます
- `git push` や `gh pr merge` など、取り消せない操作と公開する操作を Claude に実行させません
- コマンドがサンドボックスで止まったときに、原因と許可してよいかを判定するスキルを導入します
- MCP サーバーを導入するときに、信頼のレビューからツールの振り分けまでを案内するスキルを導入します

## 導入すると何が変わるか

| 対象 | 標準の設定での扱い |
|---|---|
| Bash のコマンド | OS のサンドボックスの中で実行します。書き込めるのは作業ディレクトリと一時ディレクトリだけです |
| 通信 | GitHub のホストにだけ接続できます。一覧にない接続先は、確認なしで拒否します |
| 認証情報 | `~/.ssh`、`~/.aws`、`~/.config/gh`、`~/.claude.json` などを、コマンドからもファイル操作ツールからも読ませません |
| `git fetch`、`gh` の読み取り | サンドボックスの外で、承認なしで実行します（認証情報を使うため）。`git fetch` は `git fetch`・`git fetch origin` など、引数を決めた形だけです |
| `git push`、履歴の書き換え、PR の作成やマージ | Claude には実行させません。必要なときは、利用者がプロンプトで `!` を付けて実行します |
| 自動承認のモードの承認の問い | スキルに同梱したスクリプトの単純な呼び出しだけを許可し、ほかは拒否して書き直し方を返します |
| MCP のツール | 利用者が `permissions.allow` に挙げるまで止めます |

設定の値とその理由は、[サンドボックスのルール](docs/sandbox-rules.md)にあります。

## 必要なもの

| 対象 | 必要なもの |
|---|---|
| 共通 | Claude Code v2.1.314 以降、`jq` |
| macOS | macOS 15 以降は `jq` が標準で入っています。それ以前は `brew install jq` などで導入します |
| Linux、WSL2 | `bubblewrap`、`socat`、`jq`（例: `sudo apt install bubblewrap socat jq`） |

ネイティブの Windows は対象外です。

## 導入

自分のターミナルで実行します（Claude Code のセッションの中では、設定ファイルに書き込めません）。

```bash
git clone https://github.com/Alma-claves/agent-airlock.git
cd agent-airlock

sh install.sh --list-profiles                # 選べるプロファイルを確かめる
sh install.sh --dry-run --profile node       # 変更の内容を確かめる
sh install.sh --profile node                 # 導入する
```

導入したあと、Claude Code を開き直し、`/sandbox` の Config のタブで設定を確かめます。

`--profile` には、使う言語や道具を「,」で区切って指定します。macOS では、証明書の検証に使う `macos` プロファイルを自動で加えます。

| プロファイル | 用途 | 注意 |
|---|---|---|
| `node` | npm、Yarn、pnpm でのパッケージの取得 | 書き込めるのはパッケージのキャッシュだけです。corepack が新しい版を取得するときと `npx` は、自分のターミナルで実行します |
| `python` | pip、uv でのパッケージの取得 | |
| `go` | Go のモジュールの取得 | `storage.googleapis.com` は誰でもデータを置けるホストであり、このホストへの送信は防げません |
| `jvm` | Gradle、Maven での依存の取得とビルド | `./gradlew` はサンドボックスの外で動きます。Claude はビルドスクリプトを書き換えられるため、このプロファイルを選ぶと、Claude がサンドボックスの外で任意の処理を実行できます。信頼できないリポジトリでは使いません |
| `docker` | Docker の状態の確認 | コンテナの操作は、利用者が `!` で実行します |
| `macos` | macOS での証明書の検証 | |
| `local-server` | 開発サーバーの待ち受けと `localhost` での確認 | マシンで待ち受けているほかのサービスにも接続できます |

## 導入で行うこと

| 導入先 | 内容 |
|---|---|
| `~/.claude/settings.json` | 標準と選んだプロファイルの設定を追加します。既存の値は保ち、書き換える前にバックアップを作ります |
| `~/.claude/agent-airlock.manifest.json` | このツールが設定に加えた値の台帳です。更新と解除で、このツールの値だけを除くために使います |
| `~/.claude/skills/sandbox-allow` | 止まった原因の特定と判定を行うスキルです |
| `~/.claude/skills/mcp-onboard` | MCP サーバーの導入を案内するスキルと、振り分けの一覧をまとめて書き込むスクリプト（`scripts/apply-list.sh`）です |
| `~/.claude/rules/agent-airlock` | サンドボックスの中での作業について Claude が従うルールです |

- 台帳に載るのは、導入の前に設定になかった値だけです。導入の前から同じ値があれば、利用者の値として扱い、更新でも解除でも除きません。
- 既存の設定と値が食い違う項目があるとき、台帳を読めないとき、このツールが置いていない同名のスキルがあるときは、何も変更せずに終了します。

## 使い方

### コマンドがサンドボックスで止まったとき

フックが、出力に見えた接続先やパスを取り出し、許可に加えてよいかを判定して、その結果とスキル `sandbox-allow` を使えることを会話に加えます。判定は設定ファイルを読むだけで、設定は変更しません。

スキルは原因と最も狭い範囲を示します。恒久の許可が必要なときは、自分のターミナルで実行するコマンドを示します。

### 取り消せない操作と公開する操作

Claude は実行できません。必要なときは、利用者がプロンプトで `!` を付けて実行します。

### MCP のツール

導入すると、MCP のツールは、`~/.claude/settings.json` の `permissions.allow` に挙げるまで、フック `mcp-allow-hook.sh` が止めます。今使っている MCP のツールも止まります（`install.sh` は導入のときに `notice:` の行で知らせます）。プロジェクトの `.claude/settings.json` の allow は数えません。

ツールは、前もって振り分けずに使い始めます。

1. Claude がまだ振り分けていないツールを呼ぶと、`mcp-allow-hook.sh` が止めます。拒否の理由には、そのツールの名前を入れた 2 つのコマンドが出ます
2. そのツールが外の状態を変えないものか、変えるもの（作成、更新、削除、送信、公開）かを決めます
3. 自分のターミナルで、どちらか 1 行を、`<使い道>` を埋めて実行します。変えないツールは `mcpallow`（`permissions.allow` に足す）、変えるツールは `mcpdeny`（`permissions.deny` に足す）です。分からないものは `mcpdeny` にします

```bash
A=~/.claude/skills/sandbox-allow/scripts/allow.sh
sh "$A" add mcpallow mcp__example__get_item --reason "使い道" --yes
sh "$A" add mcpdeny mcp__example__create_item --reason "使い道"
```

使わないツールは、振り分けなくて済みます。

#### MCP サーバーを新しく導入するとき

Claude Code でスキル `mcp-onboard` を使えます。「この MCP サーバーを導入したい」と、導入のコマンドか URL を示して頼みます。スキルは、導入の前にサーバーを信頼してよいかの材料を集めて示し、追加と認証の手順を伝えます。`claude mcp add` と、振り分けの書き込みは、どちらも利用者が行います。スキルは設定を変えません。

#### ツールをまとめて振り分けるとき

ツールが多く、前もって振り分けておきたいときは、スキルに「まとめて振り分けたい」と頼みます。

1. スキルが、振り分けの一覧のファイルを作ります。各行に、ツールの説明と、説明文から読んだ見立て（Claude の推測）が付きます。ツールの注釈（`readOnlyHint`）は Claude に渡らないため、行はすべて `mcpdeny` の案になります
2. 一覧を確かめ、外の状態を変えないツールの行を `mcpallow` に書き換えます
3. 自分のターミナルで、次の 1 行目を実行します。書き込みに使う行（`entries:`）と、一覧の検査値（`expect:` の行）を示すだけで、書き込みません

   ```bash
   sh ~/.claude/skills/mcp-onboard/scripts/apply-list.sh /絶対パス/example.list --server example
   ```

4. `entries:` を確かめたら、2 行目の `--expect` の値を、自分で実行した 1 行目の出力の `expect:` の値に置き換えて実行します。Claude が示した値は使いません。1 行目のあとに一覧が変わっていれば、何も書き込まずに止まります

   ```bash
   sh ~/.claude/skills/mcp-onboard/scripts/apply-list.sh /絶対パス/example.list --server example --apply --expect 1行目の出力のexpectの値
   ```

一覧のファイルは、説明の行も含めて ASCII の文字だけで書かれます（日本語の説明は、スキルが会話に書きます）。`--server` には、一覧のサーバーの名前を指定します。

#### 接続してよい遠隔のサーバーを絞るとき

`allow.sh add mcpserver` で `allowedMcpServers` に足せます。先に `check` で判定の理由を読んでください。`allowedMcpServers` がないか空のときに 1 件目を足すと、ほかのすべての MCP サーバーに接続できなくなります。

```bash
sh "$A" check mcpserver https://mcp.example.com/mcp
```

出力の `reason` を読み、足すと決めたら、出力の `command` の行のコマンドを、`<使い道>` を埋めて実行します。

手順と判定の基準は、[許可フロー](docs/allowance-flow.md)の 5 章と 7 章にあります。

## 更新

```bash
git pull
sh install.sh --dry-run --profile node       # 変更の内容を確かめる
sh install.sh --profile node
```

台帳にあり、今回の構成にない値（標準やプロファイルから外した値、`--profile` から外したプロファイルの値）は、設定から除かれます。利用者が加えた値と、利用者が書き換えたこのツールの値には触れません。書き換えた値は除かずに残し、そのことを表示します。

台帳のない以前の版で導入していたときは、更新の前に一度だけ取り込みます。取り込む値を確かめてから実行してください。

```bash
sh install.sh --adopt --dry-run --profile node
sh install.sh --adopt --profile node
```

取り込みでは、今の設定にある値のうち、標準、すべてのプロファイル、以前の版の値（`config/legacy.json`）のどれかに一致するものを、このツールの値として台帳に記録します。今回選ばなかったプロファイルの値は、取り込んだうえで除かれます。利用者が同じ値を自分で加えていた場合も、このツールの値として扱われます。台帳のない導入を解除するときも、`sh install.sh --uninstall --adopt` で同じように取り込んでから除きます。

## 解除

```bash
sh install.sh --uninstall --dry-run          # 除く値を確かめる
sh install.sh --uninstall
```

台帳にある値だけを設定から除き、スキル、ルール、台帳を消します。利用者が加えた値と書き換えた値は残ります。何も変えずに導入して解除すると、設定は導入の前と同じ内容に戻ります。

## 文書

| 文書 | 内容 |
|---|---|
| [サンドボックスのルール](docs/sandbox-rules.md) | 制限と許可の基準、値とその理由 |
| [許可フロー](docs/allowance-flow.md) | 設定に値を追加するときの手順と判定基準、サンドボックスの仕組み、MCP サーバーの導入 |
| [Claude のルール](rules/sandbox.md) | サンドボックスの中での Claude のコマンドの書き方 |
| [アーキテクチャ](docs/architecture.md) | 構成要素、制限の層、導入と許可の処理の流れ、構成上の制約（防げないこと） |

## テスト

```bash
for s in /bin/sh /bin/dash; do TEST_SHELL="$s" "$s" tests/run.sh; done
```

テストは一時的なディレクトリで実行し、実際の `~/.claude` は変更しません。

## ライセンス

[MIT License](LICENSE)
