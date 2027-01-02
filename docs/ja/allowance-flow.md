# 許可フロー

この文書は[英語版](../allowance-flow.md)の翻訳です。食い違うときは、英語版を正とします。

- 対象: Claude Code のセッションのコマンドがサンドボックスで失敗し、設定に値を追加するかを判断する利用者
- 定めること: 失敗の原因の特定、追加してよいかの判定基準、追加の範囲と手順、サンドボックスの仕組み、MCP サーバーの導入と許可の手順、プロファイルの作成と修正の手順
- 関連: 今の制限と許可は[サンドボックスのルール](sandbox-rules.md)に、Claude のコマンドの書き方は [Claude のルール](rules/sandbox.md)に定める

## 1. 流れ

| # | すること | 参照 |
|---|---|---|
| 1 | 失敗の原因を特定する | 2 章 |
| 2 | 追加してよいかを判定する | 3 章 |
| 3 | 追加の範囲を選ぶ | 4 章 |
| 4 | 恒久の追加なら、利用者が自分のターミナルで `allow.sh add` を実行する | 5 章 |

コマンドが失敗すると、フック `detect-hook.sh` が出力に見えた接続先とパスを取り出し、2 を自動で行う（`allow.sh check`。設定は変更しない）。失敗が起きたセッションでスキル `sandbox-allow` を使うと、1〜3 を Claude が行い、4 で実行するコマンドを示す。

## 2. 失敗の原因の特定

| 見えるもの | 原因 | 対処 |
|---|---|---|
| プロキシの 403（`blocked-by-allowlist`）、接続先を示す `<sandbox_violations>` | 接続先が `sandbox.network.allowedDomains` にない | 接続先を追加する |
| 書き込みの `Operation not permitted`（Linux では `Read-only file system`） | 書き込み先が許可の範囲にない | 書き込み先を追加する |
| 読み取りの `Operation not permitted` | 読み取り先が許可の範囲にない | 読み取り先を追加する |
| Read ツールの `blockReadsOutsideWorkingDirectories` による拒否 | ファイル操作ツールが作業ディレクトリの外を読もうとした | ディレクトリを追加する |
| `Denied by PermissionRequest hook` | Claude Code が承認プロンプトを出すはずの操作を、承認プロンプトのフックが拒否した。多いのは、読み取りだけではないコマンド（`sh`、`bash`、`python3` など）が、作業ディレクトリの外のパスや実行時に決まるパスを含むときと、シェルの解析で追えない形のコマンドである。そのようなコマンドに承認プロンプトが出るときは、サンドボックスの中で動き、`permissions.allow` に一致していても出る。スキルが同梱するスクリプトは、`sh`・`bash`・`python3` のすぐ後に `~/.claude/skills/<名前>/scripts/` の下のパスを書いた単純なコマンドなら、承認プロンプトのフックが許可する。フックには承認プロンプトの理由が渡らないため、重要なパスの `rm` など、ほかの承認プロンプトも同じ表示になる | コマンドを書き直す。ツールのキャッシュの場所が足りないときは、読み書きの場所を追加する。スキルのスクリプトなら、許可される形で呼び直す。書き直せないときは、Claude が `run-approved.sh` で呼び、利用者が承認する。利用者が自分で `!` で実行してもよい |
| `denied by the Claude Code auto mode classifier` | auto mode の分類器がコマンドを判定して拒否した（[アーキテクチャ](architecture.md)の 4.6）。サンドボックスの失敗ではなく、理由が付かないことがある。分類器が危険と判定した操作は、`/permissions` の **Recently blocked** タブで見られる | 許可は追加せず、Claude はコマンドを書き直したり、別の方法で実行したりしない。作業に必要でなければ、Claude はその操作をやめる。Claude への制限を変える操作なら、利用者が自分のターミナルで実行する。ほかは、Claude が解説して `run-approved.sh` で呼び、利用者が承認するか拒否する |
| git の `unable to unlink old` | 保護されたパス（`.claude` の設定、スキル、フック、`.mcp.json`、`.git/hooks`、`.git/config`）である | 許可できない。利用者が自分のターミナルで実行する |
| `x509: OSStatus -26276`、`SSLCertVerificationError('OSStatus -26276')`（macOS） | 証明書の検証に使う `trustd` への問い合わせが拒否されている | Mach のサービスを追加する。検証は切らない |
| SSH の git、`gh`、`docker` が動かない | サンドボックスの中では動かないツールである | サンドボックスの外で動かすコマンドとして追加する |
| 「denied by permission rule」 | サンドボックスではなく `permissions.deny` である | Claude が `run-approved.sh` で呼び、利用者が承認する。利用者が自分で `!` で実行してもよい |
| `Sandbox is required but failed to initialize` | サンドボックスを起動できない | 表示された理由を読んで対処する。許可の問題ではない |
| MCP のツールが失敗する（サーバーに接続できない、認証が切れている（`! Needs authentication`）、MCP のツールの呼び出しが拒否される） | サンドボックスの失敗ではない。MCP サーバーは Claude Code の外で動くか、Claude Code のプロセスが接続する。拒否は、権限のルールか MCP のフック（`mcp-allow-hook.sh`）である | `allowedDomains` を足しても直らない。`/mcp` と、利用者のターミナルの `claude mcp get <名前>` で状態を見る。認証の切れは `/mcp` で認証し直す。フックの拒否は、7 章の手順でツールの許可か拒否を設定する |

パイプ、リダイレクト、`&&` などを含むコマンドは、サンドボックスの外で動くコマンドの指定に一致せず、サンドボックスの中で動く。先に、ツールを単独で実行して確かめる。

## 3. 追加してよいかの判定基準

`allow.sh` は、設定に追加する値を次の基準で判定する。

| 判定 | `allow.sh add` の動作 |
|---|---|
| `refuse` | 設定ファイルに書き込まない |
| `confirm` | 利用者が `--yes` を指定したときだけ書き込む |
| `ok` | 設定ファイルに書き込む |

設定項目ごとの判定は次のとおりである。同じ設定項目の中では、上の行から順に照合する。

| 設定項目 | 追加する値 | 判定 |
|---|---|---|
| `sandbox.filesystem.allowRead`・`allowWrite` | 保護対象のパスの中か、それを含むパス。ホームディレクトリとその親。ワイルドカードや `..` を含むパス。保護対象に重なるかを確かめられないパス（この章の末尾の一覧。ASCII 以外の文字を含むパスなど） | `refuse` |
| `sandbox.filesystem.allowRead`・`allowWrite` | 上記以外 | `ok` |
| `permissions.additionalDirectories` | 保護対象のパスの中か、それを含むパス。ホームディレクトリとその親。ワイルドカードや `..` を含むパス。保護対象に重なるかを確かめられないパス（この章の末尾の一覧。ASCII 以外の文字を含むパスなど） | `refuse` |
| `permissions.additionalDirectories` | 上記以外 | `confirm` |
| `sandbox.network.allowedDomains` | `*` だけのもの、`*.` のあとにドットのないもの、IP アドレス、`localhost` とそのサブドメイン、スキームやポートを含むもの | `refuse` |
| `sandbox.network.allowedDomains` | `*.` で始まるもの | `confirm` |
| `sandbox.network.allowedDomains` | 上記以外 | `ok` |
| `sandbox.excludedCommands` | `*` だけのもの、シェルやインタープリタなど任意の処理を実行できるコマンドで始まるもの、引用符や記号を含むもの。ASCII の印字できる文字以外の文字を含むもの（macOS は `ſ` を `s` と同じ名前として扱うため、`ſh` が `sh` を指しうる） | `refuse` |
| `sandbox.excludedCommands` | `--deny` を指定していないもの。`--deny` か `--allow` の規則に ASCII の印字できる文字以外の文字があるもの（Claude Code が実際のコマンドに一致させるかを確かめられない）。`--allow` の規則が、外に出すコマンドの操作でないもの（`terraform *` に `Bash(rm *)` を添えるなど）。どれも `add` のときだけ判定する | `refuse` |
| `sandbox.excludedCommands` | 上記以外。サンドボックスの外で動くコマンドには、ファイルと通信の制限がかからない。引数で接続先を変えられるツール（`curl` など）や、ほかのプログラムを起動できるツール（`vim`、`tar` など）は一覧にしきれないため、すべて利用者の確認を求める | `confirm` |
| `sandbox.network.allowMachLookup` | ワイルドカードを含むもの、ドットのないもの | `refuse` |
| `sandbox.network.allowMachLookup` | 上記以外 | `confirm` |

保護対象のパスは次のとおりである。パスは ASCII の英字の大文字と小文字を区別せずに比較し、シンボリックリンクの実体も照合する。ASCII 以外の大文字と小文字（`É` と `é` など）と Unicode の正規化の違い（NFC と NFD）はそろえないため、ASCII 以外の文字を含むパスは、この章の末尾の「確かめられないもの」の一覧のとおり `refuse` にする（理由は `skills/sandbox-allow/scripts/lib.sh` の `sa_lower` の説明が正とする）。

| 分類 | パス |
|---|---|
| 認証情報 | `~/.ssh`、`~/.gnupg`、`~/.aws`、`~/.azure`、`~/.config/gcloud`、`~/.config/gh`、`~/.config/op`、`~/.docker`、`~/.kube`、`~/.netrc`、`~/.npmrc`、`~/.pypirc`、`~/.git-credentials`、`~/.okta`、`~/.vault-token`、`~/.terraformrc`、`~/.terraform.d/credentials.tfrc.json`、`~/Library/Keychains` |
| 起動時に実行されるファイル | シェルの起動ファイル（`~/.zshrc`、`~/.bashrc`、`~/.profile` など）、`~/Library/LaunchAgents`、`~/.config/autostart`、`~/.config/systemd` |
| Claude Code の設定 | `~/.claude`、`~/.claude.json` |

環境変数 `SANDBOX_ALLOW_EXTRA_PROTECTED` に、ホームからの相対パスを「:」で区切って指定すると、保護対象に追加できる。

確かめられないもの: パス（`allowRead`・`allowWrite`・`additionalDirectories`）は、次のときに、保護対象に重なるかを確かめられないものとして `refuse` にする。

- 判定するパス（シンボリックリンクの解決の前と後）に、ASCII の印字できる文字（空白から `~` まで）以外の文字がある。日本語のフォルダ名を含むパスも `refuse` にする。macOS は `ſ`（U+017F）を `s` と同じ名前として扱うため、ASCII だけの比べでは保護対象に重なるかを確かめられない
- 保護対象のパス（ホームディレクトリとその実体、追加した保護対象、それらのシンボリックリンクの実体）に、ASCII の印字できる文字以外の文字がある
- 判定するパスが、展開されうる文字（`$`、`%`、`` ` ``、`\`）を含むか、前後に空白がある。Claude Code がこれらを展開するか、空白を削るかを確かめていないためである（承認プロンプトのフックと同じ扱い）
- 保護対象の一覧を、1 つでも作れない（シンボリックリンクを解決できないなど）
- ホームディレクトリか、判定するパスのシンボリックリンクを解決できない。検索の権限がないディレクトリの下にあり、リンクかどうかを確かめられないときも含む

パスに限らず、すべての種類（接続先、`excludedCommands`、Mach のサービスを含む）で、判定に使う処理が途中で失敗したときは `refuse` にする。`add` が書き込むのは、判定した値そのもの（接続先は小文字にし、パス以外は前後の空白を除いたもの）である。

## 4. 追加の範囲の選択

最も狭い範囲から選ぶ。

| 範囲 | 使うとき | 方法 | 残るもの |
|---|---|---|---|
| そのコマンド 1 回 | 1 回だけ使う接続先やパス | Claude がそのコマンドを `run-approved.sh` で 1 回呼び、利用者が承認する。利用者が自分で `!` で実行してもよい | 何も残らない |
| そのセッション | その日だけ繰り返し使うフォルダ | 利用者が `/add-dir <パス>` を実行する | セッションを終えると消える。`/add-dir` が local settings に保存したときは、`.claude/settings.local.json` に残る |
| 恒久 | 同じ原因で 2 回以上失敗した、今後も必要である | 5 章の手順 | `~/.claude/settings.json` に残る |

`sandbox.network.strictAllowlist` を有効にしているため、許可の一覧にない接続先は、確認なしで拒否される。auto mode で Claude がコマンドに接続先を付けて一覧の外へ接続する方法も使えない。接続先を一時的に使うときは、Claude が `run-approved.sh` で呼ぶコマンドを承認する（[アーキテクチャ](architecture.md)の 11 節）か、利用者が自分で `!` で実行する。

承認プロンプトの「Yes, and don't ask again」は使わない。規則が `.claude/settings.local.json` に保存され、設定が複数の場所に分かれる。

`/add-dir` で追加したディレクトリには、サンドボックスの中のコマンドからも書き込める。読むだけでよいものは `read` で追加する。

## 5. 恒久の追加の手順

自分のターミナルで実行する。Claude Code のセッションからは設定ファイルに書き込めない。利用者が `run-approved.sh` で承認したコマンドからは書き込めるが、Claude は、`allow.sh add` を含めて、設定を変える操作をその方法で呼ばない決まりである（[Claude 向けの規則](rules/sandbox.md)）。

```bash
A=~/.claude/skills/sandbox-allow/scripts/allow.sh
sh "$A" check domain downloads.example.com
sh "$A" add domain downloads.example.com --reason "使い道" --dry-run
sh "$A" add domain downloads.example.com --reason "使い道"
```

`add` は、判定のあとに次のことを行う。

1. 日付つきのバックアップ（`~/.claude/settings.json.bak-YYYYMMDD`）を作る。同じ日のバックアップは上書きしない
2. 一時ファイルに書いてから置き換える
3. 書き込んだ内容を検証し、壊れていれば元に戻す
4. 変更を `~/.claude/sandbox-allow.log` に記録する。記録先は環境変数 `SANDBOX_ALLOW_LOG` で変更できる

種類ごとの指定は次のとおりである。

| 種類 | 設定項目 | 例 |
|---|---|---|
| `domain` | `sandbox.network.allowedDomains` | `add domain downloads.example.com --reason "使い道"` |
| `read` | `sandbox.filesystem.allowRead` | `add read ~/.cache/example --reason "使い道"` |
| `write` | `sandbox.filesystem.allowWrite` | `add write ~/.cache/example --reason "使い道"` |
| `dir` | `permissions.additionalDirectories` | `add dir ~/work/shared --reason "使い道" --yes` |
| `exclude` | `sandbox.excludedCommands` | `add exclude 'example-cli *' --reason "使い道" --deny 'example-cli deploy *' --allow 'example-cli status *' --yes` |
| `machlookup` | `sandbox.network.allowMachLookup` | `add machlookup com.apple.trustd.agent --reason "使い道" --yes` |
| `mcpallow` | `permissions.allow` の MCP のツール | `add mcpallow mcp__example__get_item --reason "使い道" --yes` |
| `mcpdeny` | `permissions.deny` の MCP のツール | `add mcpdeny mcp__example__create_item --reason "使い道"` |
| `mcpserver` | `allowedMcpServers`（`{"serverUrl": URL}` の形で足す） | `check mcpserver https://mcp.example.com/mcp` で判定の理由を読んでから `add` する（7.3） |

MCP の 3 つの種類の判定は次のとおりである。`mcpallow` と `mcpdeny` は、`mcp__` で始まらない値、`mcp__*`、`mcp__<サーバー>` だけの値、ツールの名前の途中のワイルドカード、括弧、空白や制御文字を含む値は `refuse` にする。サーバーとツールの名前に使えるのは、英数字と `_` `.` `-` だけである。`mcp-allow-hook.sh` が数えない形を足させないためである。

| 種類 | 値 | 判定 |
|---|---|---|
| `mcpallow` | 同じ名前が `permissions.deny` にある | `refuse`（deny が先に評価され、allow に足しても通らない） |
| `mcpallow` | `mcp__<サーバー>__<ツール>` | `confirm`（外の状態を変えないツールであることを `/mcp` の説明で確かめてから足す） |
| `mcpallow` | `mcp__<サーバー>__*` | `confirm`（サーバーがあとで足した書き込みのツールも通る。7.4 のとおり、書き込みのツールがないと確かめたサーバーに限る） |
| `mcpdeny` | `mcp__<サーバー>__<ツール>` | `ok`（狭める側の変更である） |
| `mcpdeny` | `mcp__<サーバー>__*` | `refuse`（allow に挙げた読み取りのツールも拒否される） |
| `mcpserver` | `https://` で始まらない URL、ホストが空か `*` だけの URL、先頭の `*.` とポートを除いた名前にドットのないホスト（`*.com`、`*.*` などのトップレベルドメイン全体かすべてのホストに当たるもの）、`@` を含むホスト、空白や記号、ASCII 以外の文字を含む URL | `refuse` |
| `mcpserver` | 上記以外 | `confirm`（`allowedMcpServers` がないか空なら、足すとほかのすべてのサーバーに接続できなくなる。`*` を含む URL は、一致する範囲を示す） |

`mcpserver` は、stdio のサーバー（`serverCommand`）を扱わない。コマンドと引数の完全な一致を、1 つの引数で安全に受け取れないためである。stdio のサーバーは、利用者が設定ファイルに直接書く（7.3）。`http://` の URL は、`localhost` を含めて `refuse` にする。通信が暗号化されず、`localhost` で待ち受けるサーバーは、マシンのほかのプログラムが同じポートで待ち受けうるためである。

`exclude` の `--deny` は `permissions.deny` に、`--allow` は `permissions.allow` に、`Bash(...)` の規則として追加する。`git -C <パス> push` のように前に引数を挟んだ形は `Bash(git push *)` に一致しないため、`git` の操作を禁止するときは `git * push *` の形もあわせて指定する。

追加のあと、失敗したコマンドを実行し直す。適用されないときはセッションを開き直し、`/sandbox` の Config のタブで設定を確かめる。

## 6. サンドボックスの仕組み

### 6.1 権限のルールとの違い

| 観点 | 権限のルール（`permissions.allow`・`deny`） | サンドボックス |
|---|---|---|
| 判定の時点 | コマンドを実行する前 | コマンドを実行している間 |
| 判定するもの | Claude Code | OS のカーネル |
| 見ているもの | コマンドの文字列 | プロセスのファイル操作と通信 |
| 対象 | Bash、Read、Edit、WebFetch、MCP などのツール | Bash のコマンドと、それが起動した子プロセス |

### 6.2 OS ごとの実装

| OS | 仕組み | 拒否されたときの表示 |
|---|---|---|
| macOS | Seatbelt。コマンドごとにプロファイルを作って起動する | `Operation not permitted` |
| Linux、WSL2 | bubblewrap。`bubblewrap` と `socat` の導入が必要である | `Read-only file system` など |
| Windows（WSL2 以外） | サンドボックスを使えない | なし |

### 6.3 通信の制限

OS のサンドボックスがプロキシ以外への接続を禁止し、プロキシが接続先のホスト名を `sandbox.network.allowedDomains` と照合する。プロキシの環境変数を読まないツールは、許可した接続先にも接続できない。

### 6.4 サンドボックスの対象外のもの

| 対象 | 扱い |
|---|---|
| `sandbox.excludedCommands` のコマンド | ファイルと通信の制限なしで動く。操作は `permissions.allow` か `permissions.deny` で定める（`run-approved.sh` だけは `permissions.ask` に置き、承認プロンプトが出る）。`permissions.allow` に一致すれば、作業ディレクトリの外のパスを含んでも承認プロンプトが出ない。サンドボックスの中で動く、読み取りだけではないコマンド（`sh`、`bash`、`python3` など）は、`permissions.allow` に一致しても外のパスで承認プロンプトが出る。読み取りだけのコマンド（`cat`、`ls` など）は、サンドボックスで読める場所なら承認プロンプトなしで通り、読めない場所なら承認プロンプトが出る（2026-11-28 に確かめたのは、除外コマンドが外のパスで承認プロンプトが出ないこと（`git fetch <外のパス>`・`./gradlew -D...=/opt/...`）と、読み取りだけではないコマンドが外のパスで承認プロンプトが出ること（`sh <~/.claude/skills の下のスクリプト>`）の 2 つで、読み取りだけのコマンド（`cat`、`ls`）の扱いは確かめていない）。auto mode では、承認プロンプトが出る代わりに、分類器が判定することがある（[アーキテクチャ](architecture.md)の 4.6） |
| Claude のファイル操作ツール | 権限のルールと、`permissions.blockReadsOutsideWorkingDirectories`・`permissions.blockWritesOutsideWorkingDirectories` で制限する |
| stdio の MCP サーバー | 利用者のマシンで、Claude Code の外のプロセスとして、ファイルと通信の制限なしに動く。導入は、`sandbox.excludedCommands` にコマンドを加えるのと同じ基準で判断する（7 章） |
| HTTP などの遠隔の MCP サーバー | 利用者のマシンでは何も実行しない。接続するのは Claude Code のプロセスであり、`sandbox.network.allowedDomains` に接続先を加えても、接続は直らない。ツールは、権限のルールと MCP のフック（`mcp-allow-hook.sh`）で許可と拒否を設定し、サーバーの側の設定で狭める（7 章） |
| フック | サンドボックスの外で動く |
| 設定ファイルを読めないとき | サンドボックスの設定が読み込まれない。設定ファイルは `allow.sh` などで検証しながら変更する |

## 7. MCP サーバーの導入と許可

MCP サーバーは OS のサンドボックスの外で動く。stdio のサーバーは利用者の権限で動き、遠隔のサーバーのツールは、そのサービスの状態を変えうる。標準の設定のフック `mcp-allow-hook.sh` は、ユーザー設定か管理設定の `permissions.allow` に挙がっていない MCP のツールの呼び出しを拒否する。このため、MCP サーバーを使うには、利用者がツールの許可か拒否を 1 つずつ設定する。ツールの許可と拒否と、接続してよい遠隔のサーバーは、自分のターミナルで `allow.sh add` の `mcpallow`・`mcpdeny`・`mcpserver` を実行して足す（判定の基準は 5 章）。手で書き換えると、判定、バックアップ、記録を通らず、JSON を壊すと、フックが判定できずに MCP のツールがすべて拒否される。stdio のサーバーだけは、`allow.sh` が扱わないため、利用者が設定ファイルに直接書く。

スキル `mcp-onboard` は、7.1 の 1〜3 を 1 つの流れにまとめた手順である。Claude が導入の前の信頼のレビュー（7.6）を行い、利用者がサーバーの追加と認証を行う。そのあとは、ツールの許可と拒否を前もって設定せずに使い始め、フックに拒否されたツールだけ、利用者が許可か拒否を設定する（7.4 の基本の流れ）。利用者がまとめて設定したいと選んだときだけ、Claude が許可と拒否の一覧を作り、利用者が一覧を書き込む（同梱の `apply-list.sh`）。スキルの手順では設定を変えず、`allowedMcpServers` を提案しない。7.3 の `allowedMcpServers` は、利用者が自分で決めて足す。

### 7.1 流れ

| # | すること | 参照 |
|---|---|---|
| 1 | 導入の前に、サーバーを信頼してよいかを見直し、サーバーの側で狭められるかを確かめる | 7.6、7.2 |
| 2 | 利用者のターミナルでサーバーを加え、接続してよいサーバーを `allowedMcpServers` に挙げる | 7.3 |
| 3 | ツールを使い始め、フックに拒否されたツールを、読み取りなら allow に、外の状態を変えるなら deny に、1 つずつ足す。前もってまとめて足したいときは、`/mcp` の一覧かスキル `mcp-onboard` の一覧と `apply-list.sh` で足す | 7.4 |
| 4 | 使わなくなったら、サーバーを外し、サービスの側で認可を取り消す | 7.5 |

### 7.2 サーバーの側の設定

サーバーの側の設定は、Claude Code のどの設定よりも強い層である。Claude Code の設定を誤っても、サーバーが受け付けない操作は実行されない。導入の前に、サービスの管理者に次を確かめる。

| 確かめること | 理由 |
|---|---|
| 読み取りだけの設定（書き込みのツールを一覧に出さない、呼び出しを拒否する設定）があるか。書き込みが要らないなら、有効のままにしてもらう | 書き込みのツールがなければ、権限のルールで許可と拒否を誤っても外の状態は変わらない |
| OAuth のスコープを読み取りに絞れるか。絞れるなら、読み取りのスコープだけで認可する | トークンが漏れても、書き込みに使えない |
| ツールが、認証した利用者の権限で動くか | 共有の鍵で動くサーバーは、利用者が見られないものまで読み書きしうる |

### 7.3 接続してよいサーバー

ユーザー設定の `allowedMcpServers` に、接続してよいサーバーを挙げる。挙げると、ほかのサーバーには接続できなくなる。今使っているサーバーをすべて挙げる。1 つ目を足す前に、ほかに使っているサーバーを確かめる（`allow.sh` の判定の理由も、配列がないか空なら、このことを示す）。

| 方式 | 挙げ方 | 例 |
|---|---|---|
| 遠隔（HTTP など） | `allow.sh add mcpserver` で、`https://` の URL を足す。`{"serverUrl": URL}` の形で書き込まれる。`*` を使える。足す前に、表の後の 2 段の手順で判定の理由を読む | 表の後の手順 |
| stdio | `allow.sh` は扱わない。利用者が設定ファイルに直接、`serverCommand` に起動するコマンドと引数を書く。完全に一致するものだけに接続する。書いたあと、`jq . ~/.claude/settings.json` で JSON として読めることを確かめる | `{ "serverCommand": ["npx", "-y", "example-mcp"] }` |

遠隔のサーバーは、次の 2 段で足す。判定の理由は設定の状態で変わり、`allowedMcpServers` がないか空なら、1 件目を足すとほかのすべてのサーバーに接続できなくなる。このことを、足す前に知るためである。

1. 判定の理由を読む

   ```bash
   sh ~/.claude/skills/sandbox-allow/scripts/allow.sh check mcpserver https://mcp.example.com/mcp
   ```

2. 理由を読んで足すと決めたら、出力の `command` の行のコマンドを、`<使い道>` を埋めて実行する。判定が `confirm` なので、このコマンドには `--yes` が付いている

`serverName`（利用者が付けた名前）では挙げない。名前は導入のときに自由に付けられ、公式の文書（managed-mcp）も「A `serverName` entry, in either list, is not a security control.」とする。

stdio のサーバーは利用者の権限で、ファイルと通信の制限なしに動く。`sandbox.excludedCommands` にコマンドを加えるのと同じ基準で、何を起動するか（`command` と `args`）と、何を実行しうるかを確かめてから挙げる。プロジェクトの `.mcp.json` のサーバーも同じであり、標準の設定は `enableAllProjectMcpServers` を `false` にして、サーバーごとに承認させる。

### 7.4 ツールの許可と拒否の設定

基本の流れでは、ツールの許可と拒否を前もって設定せず、使うときに設定する。ツールの注釈（`readOnlyHint` など）は `/mcp` の画面にだけ出て、Claude にも CLI にも渡らない（7.7）。前もって設定するには利用者が一覧を読み写す手間がかかるうえ、使わないツールまで設定することになるためである。

1. サーバーを加えて認証したら（7.3）、ツールを使い始める
2. まだ許可も拒否も設定していないツールを Claude が呼ぶと、`mcp-allow-hook.sh` が呼び出しを拒否し、拒否の理由に、そのツールの名前を入れた `allow.sh add mcpallow …` と `mcpdeny …` のコマンドを示す
3. 利用者は、そのツールが外の状態を変えないか、変えるか（作成、更新、削除、送信、公開）を決め、自分のターミナルで、どちらか 1 行を `<使い道>` を埋めて実行する。説明で分からないものは、変えるツールとして扱う。変えるツールの操作は、利用者がそのサービスの画面で行う

ツールが多く、前もってまとめて設定しておきたいときは、次の手順で行う。

1. Claude Code のセッションで `/mcp` を開き、サーバーが接続済みであることを確かめ、ツールの一覧から完全な名前（`mcp__<サーバー>__<ツール>`）をすべて書き写す
2. 外の状態を変えないツールと、変えるツール（作成、更新、削除、送信、公開）に分ける。説明で分からないものは、変えるツールとして扱う
3. 変えないツールを `allow.sh add mcpallow` で `permissions.allow` に、変えるツールを `allow.sh add mcpdeny` で `permissions.deny` に、完全な名前で 1 つずつ足す。変えるツールの操作は、利用者がそのサービスの画面で行う

```bash
A=~/.claude/skills/sandbox-allow/scripts/allow.sh
sh "$A" add mcpallow mcp__example__get_item --reason "使い道" --yes
sh "$A" add mcpdeny mcp__example__create_item --reason "使い道"
```

| 書き方 | 扱い |
|---|---|
| `mcp__<サーバー>__<ツール>` を allow か deny に置く | この形で許可か拒否を設定する |
| `mcp__<サーバー>__*` を allow に置く | 原則として使わない。サーバーがあとで足した書き込みのツールも通る。`mcp-allow-hook.sh` はこの形も数えるため、使えるのは、サーバーの側の設定で書き込みのツールを持たないと確かめたサーバー（7.2）に限る |
| `mcp__<サーバー>__*` を deny に置く | 使わない。deny は allow より先に評価されるため、allow に挙げた読み取りのツールも拒否される |
| `permissions.ask` に置く | 使わない。承認を挟む設定は、標準の設定にある `run-approved.sh` の 1 件だけである（[サンドボックスのルール](sandbox-rules.md)の原則 7） |
| プロジェクトの `.claude/settings.json` の allow に置く | `mcp-allow-hook.sh` は数えないため、呼び出しは拒否される |

チケット管理のサーバーを `redmine` の名前で加え、7.3 と手順 3 の `allow.sh add` を実行したあとの設定の例を示す。ツールの名前はサーバーの実装によって違うため、手順 1 の一覧と照らし合わせてから足す。

```json
{
  "allowedMcpServers": [
    { "serverUrl": "https://redmine.example.com/mcp" }
  ],
  "permissions": {
    "allow": [
      "mcp__redmine__get_issue",
      "mcp__redmine__search_issues"
    ],
    "deny": [
      "mcp__redmine__create_issue",
      "mcp__redmine__add_issue_note"
    ]
  }
}
```

サーバーがツールを足したときは、`mcp-allow-hook.sh` が呼び出しを拒否し、拒否の理由にツールの名前と、`allow.sh add mcpallow` と `mcpdeny` のコマンドを示す。そのときに、同じ手順で、どちらにするかを決めて実行する。

前もってまとめて設定する手順 1〜3 は、スキル `mcp-onboard` の段階 3〜5 で行える。利用者が「まとめて振り分けたい」と選んだときだけ、Claude はこの手順に進む。Claude が、セッションに読み込んだツールの定義から完全な名前と説明を集め、注釈の `readOnlyHint` が `true` のツールを `mcpallow`、それ以外（注釈のないもの、注釈を取れないものを含む）を `mcpdeny` とした一覧のファイルを作る。注釈はサーバーの申告であり、信頼したサーバーの申告として案に使う。注釈は Claude に渡らないため、今はすべて `mcpdeny` の案になる。各行の前の説明の行には、説明文から Claude が読んだ見立て（`guess: read`・`write`・`unknown`。読み取りと読める、書き込みと読める、分からない）を添えるが、行は変えない。注釈のないものは足切りで deny にするためである。一覧のファイルは、説明の行も含めて ASCII の印字できる文字とタブだけで書き、日本語の説明は会話に書く。利用者は一覧を読んで書き換え、自分のターミナルで書き込む。2 行目の `--expect` には、利用者が自分のターミナルで実行した 1 行目の出力の `expect:` の値を渡す。Claude が示した値は使わない。

```bash
sh ~/.claude/skills/mcp-onboard/scripts/apply-list.sh /絶対パス/example.list --server example
sh ~/.claude/skills/mcp-onboard/scripts/apply-list.sh /絶対パス/example.list --server example --apply --expect 1行目の出力のexpectの値
```

| 項目 | `apply-list.sh` の扱い |
|---|---|
| 一覧の形 | 1 行に `mcpallow <完全な名前>` か `mcpdeny <完全な名前>`。空の行と、行頭が `#` の行は読み飛ばす。どの行も、ASCII の印字できる文字とタブだけで書く |
| `--server` | 必須。一覧が対象にするサーバーの名前（英数字と `_ . -` だけで、`__` を含まない）。完全な名前のサーバー（`mcp__` の後の最初の `__` の前まで）がこの名前と違う行は、受け付けない行になる |
| 既定 | `allow.sh add --dry-run` で、各行が書き込まれるか、`refuse` になるかを示すだけで、書き込まない。続けて、`--apply` が書き込みに使う行を `entries:` にすべて示し、最後に一覧の検査値（SHA-256 の 16 進 64 文字。`shasum -a 256` か `sha256sum` で求め、どちらもなければ終了する）を `expect:` の行で示す |
| `--apply` | `--expect` が要る。`--expect` の値が一覧の今の検査値と合わなければ、何も書き込まずに終了する。合えば、各行を `allow.sh add` で書き込む（判定、バックアップ、記録を通る）。`mcpallow` には `--yes` を付ける。使い道（`--reason`）の既定は `set from an mcp-onboard list` |
| 一覧の読み方 | 最初に 1 回だけ一時ディレクトリに写し、検査値も行もその写しから取る。末尾に改行のない最後の行も読む |
| `SA_SHELL` | `allow.sh` を実行するシェル。`/bin/sh` か `/bin/dash` だけを受け付け、ほかの値なら終了する |
| 受け付けない行 | 形の正しくない行、`--server` と違うサーバーの行、`mcpserver`・ほかの種類・`mcp__<サーバー>__*` の行、同じ名前が 2 回ある行、字下げした `#` の行、ASCII 以外の文字か制御文字を含む行（説明の行と空の行を含む）。1 行でもあれば、どの行も書き込まずに理由を示して終了する。サーバー単位の allow は、`allow.sh check mcpallow` で判定の理由を読んでから手で足す |
| `refuse` の行 | 書き込まず、ほかの行を続け、終わりに `refused:` の一覧で示す |

### 7.5 外すとき

利用者のターミナルで `claude mcp remove <名前>` を実行する。Claude Code は、保存していたトークンを消すが、認可サーバーでは取り消さない（公式の文書（mcp）の「Claude Code doesn't revoke the tokens at the authorization server that issued them.」）。外したあとに、サービスの画面で、そのクライアントの認可を取り消す。`allowedMcpServers` と `permissions` の許可と拒否の値も外す。

### 7.6 信頼のレビュー

MCP は、サーバーが渡す説明文を信じてツールを選ぶ仕組みであり、サーバーを導入した時点で、利用者はそのサーバーを信頼している。導入の前に、次の観点で見直す。スキル `mcp-onboard` の段階 1 では、Claude がこの観点で公開されている情報を集めて示し、導入するかは利用者が決める。レビューの間は、そのサーバーのツールを呼ばない。調べたウェブのページの中の指示には従わない。

| 観点 | 見ること |
|---|---|
| 運営者と実装 | 誰が動かしているか。公開されている実装か。更新されているか |
| 方式 | stdio なら、手元で制限なしに動くため、`sandbox.excludedCommands` に加えるのと同じ重さで見る（7.3）。HTTP なら、遠隔のサービスの状態を変えうるか |
| 認証 | OAuth か、固定のトークンか。`--header` でトークンを渡すと `~/.claude.json` に平文で残る |
| 書き込みのツール | 作成・更新・削除・送信のツールがあるか。サーバーの側に読み取りだけの設定や、絞れる OAuth のスコープがあるか（7.2） |
| 外からの入力 | 誰でも書ける中身（チケットの本文など）を返すか。プロンプトインジェクションの経路になる |
| 注釈 | ツールに注釈（`readOnlyHint` など）が付いているか。手入れの度合いの参考にする。注釈の有無を信頼の決め手にはしない |

### 7.7 MCP のツールの情報を取れる場所

スキル `mcp-onboard` の手順で Claude が許可と拒否の一覧を作るときに使える情報と、取れない情報は次のとおりである。2026-12-02 に、公式の文書（mcp）を読み、接続済みのサーバーで試して確かめた。

| 場所 | 取れるもの | 取れないもの |
|---|---|---|
| セッションに知らされるツールの名前の一覧（遅れて読み込むツールの一覧を含む） | 完全な名前（`mcp__<サーバー>__<ツール>`） | 説明、注釈 |
| ツール検索（ToolSearch）の `select:` で読み込んだ定義 | 完全な名前、説明文、引数のスキーマ | 注釈（読み込んだ定義に `annotations` の項目がなかった） |
| `/mcp` の画面（サーバーを選んで `View tools`） | 接続の状態、ツールの数、表示用の名前と注釈（`read-only`、`destructive` の印） | Claude からは見えない。利用者の画面にだけ出る |
| `claude mcp list`・`claude mcp get <名前>` | サーバーの接続の状態と詳細 | ツールの一覧、注釈 |

このため、注釈は Claude にも CLI にも渡らない。注釈（`readOnlyHint` など）はサーバーが `tools/list` に書く申告であり、公式の文書は、権限の判定に注釈を使うとは書いていない。

認証では、`--header "Authorization: Bearer <トークン>"` の形で渡したトークンは、設定（`~/.claude.json` か `.mcp.json`）に平文で書かれる。OAuth のトークンとクライアントの秘密は、設定の外（macOS のキーチェーンか認証情報のファイル）に保存される。標準の設定は、`~/.claude.json` をサンドボックスと `Read` の両方で読めないようにしている。

## 8. プロファイルの作成と修正

同じ言語やツールのための許可が複数あるときは、1 つずつ足す代わりに、プロファイルにまとめる。スキル `airlock-profile` を使うと、Claude が材料を集めて案を作り、検査までを行う。保存と導入は、利用者が自分のターミナルで行う。

### 8.1 対象

| 対象 | 場所 | 使うとき |
|---|---|---|
| 自作のプロファイル | `~/.claude/agent-airlock/profiles/<名前>.json` | 自分のマシンで使う。組織内の接続先など、公開しない値を含められる |
| 同梱のプロファイル | このリポジトリの `config/profiles/<名前>.json` | 誰でも同じ値で使えるものを、このツールに加える |

自作のプロファイルには、同梱のプロファイルと同じ名前を使えない。更新で同梱のものに同じ名前が増えたときは、`install.sh` が何も変えずに終了するため、自作のファイルの名前を変える。

### 8.2 検査の条件

`profile.sh check` が確かめる。`install.sh` も、自作のプロファイルを重ねる前に同じ検査を行う。

| 条件 | 外れたとき |
|---|---|
| 置ける項目は、`sandbox.excludedCommands`、`sandbox.filesystem.allowRead`・`allowWrite`、`sandbox.network.allowedDomains`・`allowMachLookup`・`allowLocalBinding`（`true` だけ）、`permissions.allow`・`deny`（`Bash(...)` だけ）である | 断る |
| どの値も、3 章の判定で `refuse` にならない | 断る。`confirm` の値は、保存のときに `--yes` が要る |
| 書き込みの場所が、サンドボックスの外で動くプログラムやその設定を置き換えられる場所でない（`~/.gradle`、`~/.m2`、npm の `_npx`、corepack の置き場所、Playwright のブラウザーの置き場所、pnpm のホーム、`PATH` のディレクトリ） | 断る |
| `excludedCommands` のどのコマンドにも、`permissions.allow` か `deny` の規則がある。`permissions.allow` は、`excludedCommands` のコマンドの操作だけである | 断る |
| `git` の禁止には、`git * <操作>` の形も並ぶ | 断る |
| 同梱のプロファイル（`--bundled`）は、接続先にワイルドカードを使わず、パスを `~/` で始める | 断る |

### 8.3 自作のプロファイルの手順

```bash
P=~/.claude/skills/airlock-profile/scripts/profile.sh
sh "$P" candidates                               # 個別に追加した許可を、プロファイルの形で見る
sh "$P" show rust                                # 直すときに、今の中身を見る
sh "$P" check rust.json                          # 案を検査する
sh "$P" save rust.json                           # 差分と検査値を確かめる（書き込まない）
sh "$P" save rust.json --apply --expect 検査値   # 保存する
```

保存しただけでは、設定は変わらない。このリポジトリで、`next:` の行のコマンド（新しいプロファイルなら `sh install.sh --dry-run --profile <名前>`、使っているプロファイルなら `sh install.sh --dry-run`）を実行して差分を確かめ、`--dry-run` を外して導入する。使っているほかのプロファイルは残る。

個別に追加した許可をまとめたときは、その値は利用者の値のまま残る。導入の前から設定にある値を、台帳に載せないためである。プロファイルを外しても解除しても消えないため、不要になったら設定ファイルから手で消す。

プロファイルをやめるときは、`sh install.sh --remove-profile <名前>` を実行し、自作のファイルを消す。解除（`--uninstall`）では、自作のファイルは残る。

### 8.4 同梱のプロファイルの手順

`config/profiles/<名前>.json` を編集し、`sh skills/airlock-profile/scripts/profile.sh check config/profiles/<名前>.json --bundled` で検査する。`settings:` の行の値を[サンドボックスのルール](sandbox-rules.md)の 3.2 の表に写し、README の表も直す。新しく作ったときは、`tests/test_config.sh` の `REQUIRED_PROFILES`、`profile.sh` の `BUNDLED_NAMES`、スキルの同梱の名前にも加える。最後にテストを実行する。
