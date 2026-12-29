# サンドボックスのルール

この文書は[英語版](../sandbox-rules.md)の翻訳です。食い違うときは、英語版を正とします。

- 作成日: 2026-11-08
- 対象: このツールを適用したマシンで動かす Claude Code のすべてのセッション
- 定義の対象: ユーザー設定 `~/.claude/settings.json` の `sandbox`・`permissions`・`hooks`・`enableAllProjectMcpServers` のうち、次の 1 章の表に挙げる項目
- 位置づけ: このツールにおける、サンドボックスと権限の制限と許可の基準。設定ファイルと本書が異なるときは、差分を確認し、どちらかを修正して一致させる
- 今適用されている設定の確認: セッションの中で `/sandbox` を開き、Config のタブを見る
- 更新: 制限や許可を変更するときは、設定ファイルと本書を一緒に更新する。設定ファイルは、利用者が Claude Code の外で変更する

## 1. 適用範囲

### 1.1 本書が定めるもの

| # | 分類 | 定めること | 設定項目 |
|---|---|---|---|
| 1 | サンドボックス全体 | 有効にするか、使えないときとコマンドがサンドボックスで失敗したときの動作 | `sandbox.enabled`・`sandbox.failIfUnavailable`・`sandbox.allowUnsandboxedCommands` |
| 2 | サンドボックスのファイル | コマンドが読み書きできる場所と、読めない認証情報 | `sandbox.filesystem.allowRead`・`sandbox.filesystem.allowWrite`・`sandbox.filesystem.denyWrite`・`sandbox.credentials.files`・`sandbox.credentials.envVars` |
| 3 | サンドボックスの通信 | コマンドが接続できる先 | `sandbox.network.allowedDomains`・`sandbox.network.strictAllowlist`・`sandbox.network.allowLocalBinding`・`sandbox.network.allowMachLookup` |
| 4 | サンドボックスの外で動くコマンド | サンドボックスの外で動かすコマンド | `sandbox.excludedCommands` |
| 5 | Claude のファイル操作ツール | Read・Edit・Write が扱える範囲 | `permissions.blockReadsOutsideWorkingDirectories`・`permissions.blockWritesOutsideWorkingDirectories`・`permissions.additionalDirectories` |
| 6 | 操作の許可と禁止 | Claude が承認なしで実行できる操作と、実行できない操作。利用者の承認を得たときだけ実行する操作 | `permissions.allow`・`permissions.deny`・`permissions.ask` |
| 7 | 失敗したときの表示 | Bash がサンドボックスで失敗したときに実行するフック | `hooks.PostToolUseFailure` |
| 8 | 承認プロンプトの扱い | auto mode で Bash の承認プロンプトを許可か拒否に置き換えるフック（`run-approved.sh` のものを除く） | `hooks.PermissionRequest` |
| 9 | MCP のツール | 利用者が許可していない MCP のツールの呼び出しを拒否するフック | `hooks.PreToolUse` |
| 10 | プロジェクトの MCP サーバー | プロジェクトの `.mcp.json` のサーバーを一括で承認するか | `enableAllProjectMcpServers` |

### 1.2 本書が定めないもの

| 対象 | 記載先 | 理由 |
|---|---|---|
| 設定に値を追加する手順と、追加してよいかの判定基準 | [許可フロー](allowance-flow.md) | 本書は結果としての制限と許可を定める。手順は、設定に値を追加するときにだけ参照する |
| サンドボックスの仕組みの説明 | [許可フロー](allowance-flow.md) | 本書の規則は、仕組みを知らなくても適用できる |
| Claude のコマンドの書き方 | [Claude のルール](rules/sandbox.md) | すべてのセッションに読み込まれるルールであり、セッションの振る舞いを定める |
| サンドボックスと権限に関係しない設定（`worktree.baseRef`、ターミナルの設定など） | 各ツールの資料 | 本書の目的である制限と許可に影響しない |

## 2. 原則

### 2.1 守る対象

| # | 守る対象 | 防ぐこと |
|---|---|---|
| 1 | 作業ディレクトリの外のファイルと認証情報 | 作業に関係のないファイルの変更と、認証情報の読み取り |
| 2 | 許可していない外部への通信 | 意図しない送信先へのデータの持ち出しと、意図しない取得元からのダウンロード |
| 3 | 取り消せない操作と公開する操作 | 利用者が確認していない削除、履歴の書き換え、公開 |
| 4 | 同時に動くほかのセッション | あるセッションの操作による、ほかのセッションの作業や設定への干渉 |

### 2.2 判断の原則

設定を決めるときや、設定に値を追加するかを判断するときは、次の原則に従う。

| # | 原則 | 理由 |
|---|---|---|
| 5 | コマンドは、サンドボックスの中で実行する。サンドボックスの外で実行するのは、サンドボックスの中では動かないツールと、利用者が `run-approved.sh` で承認した 1 つずつのコマンドに限る | 境界を OS のサンドボックスで強制するため、モデルの判断やコマンド名によらず制限が保たれる |
| 6 | サンドボックスを使えないときは、Claude Code を起動しない | サンドボックスなしで動いていることに、利用者が気づかない状態を防ぐ |
| 7 | 操作は「承認なしで実行できる」か「実行できない」のどちらかにし、承認を挟む設定は置かない。例外は、利用者が承認したあとに 1 つのコマンドを実行する、`sandbox-allow` スキルの `run-approved.sh` だけである（[アーキテクチャ](architecture.md)の 11 節）。auto mode では、ルールとフックが決めない残りの Bash のコマンドを、Claude Code の分類器が判定する（アーキテクチャの 4.6） | サンドボックスの中の操作は OS のサンドボックスが範囲を制限するため、確認を要しない。範囲を制限できない操作は、利用者が内容を確認して 1 回ごとに決める。`!` は Remote Control では使えないため、決めるには承認プロンプトが要る。プロンプトを出すのを 1 つのスクリプトに限れば、読める程度の数に収まる |
| 8 | 取り消せない操作と公開する操作は、Claude の判断では実行させない。Claude が `run-approved.sh` で呼び、利用者が承認したときだけ動く。利用者が `!` で実行してもよい。外の状態を変える MCP のツールの操作は、どちらでも代わりに実行できないため、利用者がそのサービスの画面で行う。例外は、`sandbox-allow` スキルの `publish.sh` による現在のブランチの push と PR の作成である。このスクリプトは、リポジトリ、リモート、ブランチ、本文のファイルを検査してから `git push` と `gh pr create` を実行する（[アーキテクチャ](architecture.md)の 10 節） | 実行の判断を利用者に残す。`run-approved.sh` の呼び出しの `--` の後のコマンドに `permissions.deny` は一致せず、`!` で実行したコマンドには権限のルールが適用されない。どちらも実行するのは Bash のコマンドであり、MCP のツールは呼べない。push したブランチは削除でき、PR は閉じられる。スクリプトは検査できないものを断る |
| 9 | サンドボックスの外で動くコマンドは、操作ごとに `permissions.allow` か `permissions.deny` で扱いを定める。`run-approved.sh` だけは `permissions.ask` に置く | サンドボックスの外で動くコマンドには、ファイルと通信の制限がかからない |
| 10 | `permissions.deny` の `git` の規則には、`git * <操作>` の形も並べる | `git -C <パス> <操作>` のように前に引数を挟んだ形は、`Bash(git <操作> *)` に一致しない |
| 11 | 認証情報は、サンドボックスと Claude のファイル操作ツールの両方で拒否する | Read などのファイル操作ツールは、サンドボックスの対象外である |
| 12 | 接続先は、完全なホスト名で列挙する。例外として、利用者が `*.` で始まる接続先を追加するときは、`--yes` の指定を必須とする | ワイルドカードは、意図していない送信先を含む。サブドメインが変わる接続先では、利用者が範囲を理解したうえで指定できるようにする |
| 13 | 許可は、最も狭い範囲から選ぶ。範囲は、そのコマンド 1 回、そのセッション、恒久の順に広げる | 使わなくなった許可が残ることを防ぐ |
| 14 | Claude に自分の権限を変更させない。設定ファイルは、利用者が Claude Code の外で変更する | セッションが自分の権限を広げることを防ぐ |
| 15 | 使う言語やプロジェクトによらず同じ値で使え、保護か動作に必要な値を標準とする。それ以外はプロファイルか、利用者の個別の追加とする | 標準を小さく保ち、利用者が必要なものだけを追加できるようにする |
| 16 | MCP のツールは、外の状態を変えるものを `permissions.deny` に、読み取りだけのものを `permissions.allow` に、ツールの完全な名前（`mcp__<サーバー>__<ツール>`）で 1 つずつ挙げる。サーバー単位の `mcp__<サーバー>__*` は allow に置かない。deny にも置かない | MCP のツールは OS のサンドボックスの外で動き、どちらにも挙げないツールは、auto mode では分類器の判定で承認プロンプトなしに動く。allow のサーバー単位の規則は、サーバーがあとで足した書き込みのツールも通す。deny は allow より先に評価されるため、サーバー単位の deny は allow に挙げた読み取りのツールも拒否する |

## 3. 一覧

値は `config/` のファイルを正とする。

### 3.1 標準（`config/base.json`）

| # | 分類 | 設定項目 | 値 | 件数 | 理由 | 注意点 |
|---|---|---|---|---|---|---|
| 1 | サンドボックス全体 | `sandbox.enabled` | `true` | 1 | コマンドを、OS のサンドボックスが強制する境界の中で実行する | なし |
| 2 | サンドボックス全体 | `sandbox.failIfUnavailable` | `true` | 1 | サンドボックスなしで動いていることに、利用者が気づかない状態を防ぐ | サンドボックスを起動できない環境では、Claude Code も起動しない |
| 3 | サンドボックス全体 | `sandbox.allowUnsandboxedCommands` | `false` | 1 | サンドボックスで失敗したコマンドを、利用者が `run-approved.sh` で承認しない限り（17）、制限のない状態で再実行させない | なし |
| 4 | サンドボックスのファイル | `sandbox.filesystem.denyWrite` | `~/.claude/skills` | 1 | 14 が承認プロンプトなしで許可するスキルのスクリプトを、サンドボックスの中のコマンドから書き換えさせない。書き込める場所の中のパスへの書き込みも拒否される | 14 の許可の条件の 1 つである。この規則と、12 の `Edit(~/.claude/skills/**)` の両方がユーザー設定か管理設定にないと、auto mode でスキルのスクリプトの承認プロンプトを 14 が拒否する（アーキテクチャの 4.5 と 4.6 と制約 82） |
| 5 | 認証情報 | `sandbox.credentials.files` | 主要な CLI の認証情報のファイルとフォルダ、git の認証情報、Claude Code の認証情報と MCP サーバーの定義（`~/.claude.json`。`--header` で渡したトークンが平文で入る）（`mode` は `deny`） | 19 | Claude Code が既定で隠すのは、SSH、AWS、Google Cloud、Azure、Okta、Vault、Terraform、GnuPG と、Claude Code のサインインの情報だけである（`sandbox.credentials.preset`。v2.1.341 以降）。npm、`gh`、HTTPS の git、Docker、Kubernetes などの認証情報は隠さない。既定が隠すものも、以前の版と、設定で既定を外した場合のために列挙する | 認証が要るパッケージの取得は、サンドボックスの中では失敗する。12 の `Read(...)` の規則も、Claude Code がサンドボックスの読み取りの拒否（`sandbox.filesystem.denyRead`）に加えるため、サンドボックスでは 2 つの設定で拒否される。片方を外しても拒否されるように、両方を置く。`allow.sh` が読み書きの追加を断るパス（保護対象）は、この一覧の 19 件を含む（`~/.claude.json` と `~/.claude/.credentials.json` は `~/.claude.json` と `~/.claude` として含む）。保護対象の `~/Library/Keychains` は、読み取りを拒否したときの影響（macOS の証明書の検証など）を確かめていないため、この一覧には入れない |
| 6 | 認証情報 | `sandbox.credentials.envVars` | GitHub、npm、AWS のトークンの環境変数（`mode` は `deny`） | 6 | コマンドは Claude Code の環境変数を引き継ぐため、トークンを渡さないようにする | なし |
| 7 | 通信 | `sandbox.network.allowedDomains` | GitHub のホスト | 5 | 接続先の既定は空であり、リポジトリの取得に必要なホストだけを標準とする。一覧にない接続先は、8 で確認なしに拒否する | 許可した接続先へのデータの送信は防げない |
| 8 | 通信 | `sandbox.network.strictAllowlist` | `true` | 1 | 7 の一覧にない接続先を、確認なしで拒否する。これがないと、auto mode では Claude がコマンドごとに一覧の外の接続先（IP アドレスを含む）を付けられ、分類器が認めれば人の承認なしに接続できる | Claude Code v2.1.219 以降で使え、リポジトリの設定ファイルに書いても適用されない |
| 9 | サンドボックスの外で動くコマンド | `sandbox.excludedCommands` | 引数を決めた `git fetch` の 6 つの形（`git fetch`、`git fetch origin`、`--prune`、`--all` の組み合わせ）、`git push`、`gh` の読み取りのサブコマンド（`permissions.allow` の `gh` と同じ 10 件）、`sandbox-allow` スキルの `publish.sh` の 2 つの形（`push` と、引数を付けた `pr`）、同じスキルの `run-approved.sh` | 20 | SSH の接続と、`git` や `gh` の認証情報の読み取りは、サンドボックスの中ではできない。`git fetch` はワイルドカードを付けない。URL を付けると接続先の一覧の外に送信でき、`--upload-pack` を付けると任意のコマンドをサンドボックスの外で実行できるためである。`git pull` は外に出さない。取得は `git fetch` で行い、取り込みはサンドボックスの中の `git merge` で行う。`gh` は読み取りのサブコマンドだけを外に出す。`gh auth status` は `--show-token` でトークンを表示するため外に出さない。一覧にない `gh` のサブコマンド（`gh issue delete` など）はサンドボックスの中で実行され、認証情報を読めずに失敗する。`publish.sh` は、`git push` と `gh pr create` が認証情報を読むため、サンドボックスの外で動かす。実行するものを検査し（アーキテクチャの 10 節）、`git push` と `gh pr create` そのものは拒否したままにする。`run-approved.sh` は、中で実行できないコマンド、`permissions.deny` が拒否するコマンド、作業に必要で auto mode の分類器が拒否したコマンドのためのものなので外で動かし、17 によって、どの呼び出しも利用者の承認を待つ | コマンド全体がパターンに一致するときだけサンドボックスの外で動く。パイプ、リダイレクト、`&&` でつないだコマンドはサンドボックスの中で動く。`git fetch origin main` のように一覧にない形もサンドボックスの中で動き、認証が要るリポジトリでは失敗する |
| 10 | ファイル操作ツール | `permissions.blockReadsOutsideWorkingDirectories`・`permissions.blockWritesOutsideWorkingDirectories` | どちらも `true` | 2 | Read などのファイル操作ツールはサンドボックスの対象外であり、作業ディレクトリの外の読み取りと書き込みを別に拒否する。書き込みの側は、どの権限のモードでも、Write・Edit・NotebookEdit による Claude Code の設定ファイルへの書き込みを拒否する。これがないと、auto mode では設定ファイルへの書き込みを分類器が判定し、承認されれば書き込める | 読み取りの側は Claude Code v2.1.257 以降、書き込みの側は v2.1.314 以降で使える。書き込みの側は、シェルのコマンド、MCP のツール、フックが起動するプログラムには適用されない。サンドボックスの中のコマンドも、ホームの下を読めなくなる。サンドボックスの中で動く、読み取りだけではない Bash のコマンド（`sh`、`bash`、`python3` など）は、外のパスや実行時に決まるパスを含むと、`permissions.allow` に一致していても承認プロンプトが出ることがある（14 で拒否に置き換える）。auto mode では、代わりに分類器が判定することがある（アーキテクチャの 4.6）。スキルが同梱するスクリプトも作業ディレクトリの外にあるため、承認プロンプトが出たときは、14 が決まった形の呼び出しだけを許可する |
| 11 | 操作 | `permissions.allow` | `git fetch` の 6 つの形、`gh` の読み取りの操作、`publish.sh` の 2 つの形 | 18 | 外部の状態を変更せず、公開もしない。`publish.sh` は検査の後にだけ公開する | 11 と 12 のどちらにも一致しない操作は、権限のモードに従う |
| 12 | 操作 | `permissions.deny` | 認証情報の読み取り、`git`・`gh` の破壊的・公開的な操作、`~/.claude/skills` の書き換え（`Edit(~/.claude/skills/**)`） | 66 | 取り消せない操作と公開する操作の実行を、利用者に残す。履歴の書き換え（`git commit --amend`、`git rebase`、`git reset --soft`）も利用者に残す。`git reset --soft` と `git commit` を続けると、`--amend` と同じ書き換えができるためである。スキルのスクリプトは 14 が承認プロンプトなしで許可するため、ファイル操作ツールで書き換えさせない | 利用者が承認すれば `run-approved.sh` で実行でき、利用者が `!` で実行することもできる。例外は `~/.claude/skills` の書き換えである。Claude への制限を変えるため、Claude は `run-approved.sh` で呼ばず、利用者が自分のターミナルで行う。`gh api` は読み取りにも使えるが、書き込みと区別できないため禁止する |
| 13 | 失敗時の表示 | `hooks.PostToolUseFailure` | スキル `sandbox-allow` の `detect-hook.sh` | 1 | コマンドがサンドボックスで失敗したときに、出力に見えた接続先とパスを `allow.sh check` で判定し、その結果と対処に使えるスキルを会話に表示する | フックはサンドボックスの外で動く。判定は設定ファイルを読むだけで、書き込まない |
| 14 | 承認プロンプト | `hooks.PermissionRequest` | スキル `sandbox-allow` の `deny-prompt-hook.sh` | 1 | auto mode に残る Bash の承認プロンプトを、許可か拒否に置き換え、原則 7 を保つ。パスで書いた `run-approved.sh` の単純な呼び出しにだけは何も返さず、17 のプロンプトを利用者に見せる。許可するのは、スキルが同梱するスクリプトを、サンドボックスの中で実行する単純なコマンドだけである。Claude Code がディレクトリの追加を提案していれば、`allow.sh check dir` の判定を拒否の文に加える。拒否の文の本文は、`rules/sandbox.md` の「Commands that are denied」に従って書き直すか、`run-approved.sh` を通して利用者の承認を求めることだけを伝える | 承認プロンプトの理由はフックに渡らないため、重要なパスの `rm` など、ほかの承認プロンプトが出る Bash の操作をすべて拒否する。拒否された操作は `run-approved.sh` で呼ぶか、利用者が `!` で実行する。許可の条件は、アーキテクチャの 4.5 を正とする。条件の 1 つは、`~/.claude/skills` への書き込みを拒否する 2 つの規則（4 の `sandbox.filesystem.denyWrite` の `~/.claude/skills` と、12 の `Edit(~/.claude/skills/**)`）がユーザー設定か管理設定にあることであり、標準はこの 2 つを含む。ほかのモードでは動作せず、auto mode で分類器が判定するコマンドも、このフックには届かない（アーキテクチャの 4.6） |
| 15 | プロジェクトの MCP サーバー | `enableAllProjectMcpServers` | `false` | 1 | プロジェクトの `.mcp.json` のサーバーを一括で承認しない。stdio のサーバーは利用者の権限でファイルと通信の制限なしに動くため、承認は、`sandbox.excludedCommands` にコマンドを加えるのと同じ重さで、サーバーごとに行う | 承認プロンプトでは、サーバーが何を起動するか（`command` と `args`）を確かめてから承認する |
| 16 | MCP のツール | `hooks.PreToolUse` | スキル `sandbox-allow` の `mcp-allow-hook.sh`（マッチャー `mcp__.*`） | 1 | ユーザー設定か管理設定の `permissions.allow` に、完全な名前か `mcp__<サーバー>__*` で挙がっていない MCP のツールの呼び出しを拒否し、原則 7 と 16 を保つ。プロジェクトの設定の allow は数えない。複製したリポジトリが自分で許可を広げられないようにするためである。コマンドの末尾の `\|\| exit 2` は、スクリプトがないときや異常に終わったときも呼び出しを拒否するためのものである（終了コード 2 以外の失敗では、Claude Code は呼び出しを拒否しない） | 導入すると、今使っている MCP のツールも、allow に挙げるまで呼び出せない（`install.sh` が導入のときに知らせる）。拒否の理由に、利用者が自分のターミナルで実行する `allow.sh add mcpallow` と `mcpdeny` のコマンドを示す。設定を読めないときや `jq` がないときは拒否する。通すときは何も返さず、deny の規則はそのまま適用される。条件は、アーキテクチャの 4.5 を正とする |
| 17 | 利用者が承認する操作 | `permissions.ask` | スキル `sandbox-allow` の `run-approved.sh` | 1 | auto mode でも Remote Control でも、どの呼び出しにも承認プロンプトが出る。`--` の後のコマンドは、利用者が承認したときだけサンドボックスの外で動く。原則 7 のただ 1 つの例外である | 承認したコマンドには、ファイルと通信の制限がない。ファイルを照合してから実行するまでの短い間の書き換えと、照合するファイルが呼び出す別のファイルの書き換えは防げない。`make` や `npm run` が設定ファイルから読む処理と、`env` や `sudo` が包むコマンドの中身は照合しない。要約と影響範囲は Claude が書くもので、正しさは保証されない。ほかの規則をここに足さない（`install.sh` が警告する）。`run-approved.sh` を `permissions.allow` に足さない。動きと限界は、アーキテクチャの 11 節を正とする |

### 3.2 プロファイル（`config/profiles/`）

必要なものだけを選んで、標準に追加する。「追加する設定」の数値は、各設定項目に追加する件数である。

下の表は同梱のプロファイルである。利用者は、同じ形の自作のプロファイルを `~/.claude/agent-airlock/profiles/<名前>.json` に置き、同梱のものと一緒に選べる。置ける項目と検査の条件、作成と修正の手順は、[許可フロー](allowance-flow.md)の 8 章に定める。

| # | プロファイル | 用途 | 追加する設定 | 理由 | 注意点 |
|---|---|---|---|---|---|
| 18 | `node` | npm・Yarn・pnpm でのパッケージの取得 | `allowedDomains` 2、`allowRead` 8、`allowWrite` 7 | 取得先とキャッシュの場所が、ツールごとに決まっている | `~/Library` の下のパスは macOS だけで使う。`~/.nvm/versions/node` は Node.js 本体の実行に使うため、読み取りだけを許可する。書き込みは、パッケージのキャッシュ（`~/.npm/_cacache`、pnpm の `store` など）に限る。npm の `_npx`、pnpm のホーム（グローバルのコマンドを置き、`PATH` に入る）、corepack の置き場所（パッケージマネージャー本体）は、利用者が自分のターミナルで実行するプログラムを置き換えられるため、書き込みを許可しない。corepack が新しい版を取得するときと `npx` は、利用者が自分のターミナルで実行する |
| 19 | `python` | pip・uv でのパッケージの取得 | `allowedDomains` 2、`allowRead` 3、`allowWrite` 3 | 取得先とキャッシュの場所が、ツールごとに決まっている | `~/Library` の下のパスは macOS だけで使う |
| 20 | `go` | Go のモジュールの取得 | `allowedDomains` 3、`allowRead` 3、`allowWrite` 3 | 取得先とキャッシュの場所が決まっている | `storage.googleapis.com` は誰でもデータを置ける汎用のホストであり、このホストへの送信は防げない |
| 21 | `jvm` | Gradle・Maven での依存の取得とビルド | `allowedDomains` 6、`excludedCommands` 1、`allow` 1、`deny` 2 | Gradle と、そこから起動する JDK やツールは、サンドボックスの中では失敗することがある | `./gradlew` はビルドスクリプトを含めて、ファイルと通信の制限なしで動く。Claude は作業ディレクトリのビルドスクリプトを書き換えられるため、このプロファイルを選ぶと、Claude がサンドボックスの外で任意の処理を実行できる。信頼できないリポジトリでは使わない。`deny` の 2 件は誤操作を防ぐためのものであり、境界ではない（タスク名の省略形や大文字で書くと一致しない）。`~/.gradle` と `~/.m2` には、サンドボックスの中から書き込ませない。書き込めると、その中の設定（`init.d`、`gradle.properties`、`settings.xml`）を通して、ほかのプロジェクトのビルドでも処理を動かせるためである |
| 22 | `docker` | Docker の状態の確認 | `excludedCommands` 6、`allow` 6、`deny` 22 | Docker はサンドボックスの中では動かない。コンテナの操作はサンドボックスで制限できないため、状態の確認だけを認める。サンドボックスの外で実行するのは `permissions.allow` と同じ確認のサブコマンドだけであり、ほかのサブコマンドはサンドボックスの中で失敗する | コンテナの操作は、利用者の承認を得て Claude が `run-approved.sh` で呼べる。利用者が `!` で実行することもできる |
| 23 | `macos` | macOS での証明書の検証 | `allowMachLookup` 1 | macOS の証明書の検証は `trustd` に問い合わせるため、これを拒否すると Go や pip が証明書の検証に失敗する | サンドボックスは、列挙したサービスの動作を制限しない |
| 24 | `local-server` | 開発サーバーの待ち受けと `localhost` での確認 | `allowLocalBinding` true | 開発サーバーの待ち受けと、`localhost` での確認に必要である | マシンで待ち受けているほかのサービスにも接続できる。この設定は macOS でだけ効果がある |

### 3.3 標準にもプロファイルにも含めないもの

利用者が必要に応じて、許可フローに沿って個別に追加する。

| # | 対象 | 設定項目 | 含めない理由 |
|---|---|---|---|
| 25 | 作業ディレクトリのほかに使うフォルダ | `permissions.additionalDirectories` | 場所が利用者ごとに異なり、追加するとサンドボックスの中のコマンドからも書き込めるようになる |
| 26 | 組織内のパッケージの取得元、その他の接続先 | `sandbox.network.allowedDomains` | 接続先が利用者ごとに異なる |
| 27 | 特定のツールのキャッシュ | `sandbox.filesystem.allowRead`・`sandbox.filesystem.allowWrite` | 使うツールが利用者ごとに異なる |
| 28 | MCP サーバーごとのツールの許可と禁止 | `permissions.allow`・`permissions.deny` の `mcp__<サーバー>__<ツール>` | ツールの名前はサーバーの実装ごとに違い、導入する MCP サーバーも利用者ごとに異なる。利用者が、導入したサーバーの `/mcp` のツールの一覧を見て、原則 16 のとおりに、`allow.sh add mcpallow` と `mcpdeny` で個別に追加する（[許可フロー](allowance-flow.md)の 7 章） |
| 29 | 接続してよい MCP サーバー | `allowedMcpServers` | 使うサーバーが利用者ごとに異なる。利用者が、遠隔のサーバーは `allow.sh add mcpserver` で、stdio のサーバーは設定ファイルに直接書いて、個別に追加する（[許可フロー](allowance-flow.md)の 7 章） |
