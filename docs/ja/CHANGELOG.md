# 変更の記録

この文書は[英語版](../../CHANGELOG.md)の翻訳です。食い違うときは、英語版を正とします。

利用者に関係する変更を、版ごとに記録する。書き方とリリースの手順は[リリースの手順](release.md)に定める。

## 未リリース

## 0.4.0 - 2027-01-02

### 追加

- `sandbox-allow` スキルの `run-approved.sh` を足した。利用者が承認プロンプトで承認したあとに、1 つのコマンドをサンドボックスの外で実行する。`!` が使えない Remote Control からも使える。`permissions.deny` が拒否するコマンドも、この方法で実行できる。コマンドがファイルを動かすときは、先に SHA-256 と照合する。`sh install.sh` で入る

### 変更

- auto mode で、`run-approved.sh` の承認プロンプトを利用者に表示するようにした。ほかの Bash の承認プロンプトは、これまでどおりフックが許可か拒否にする
- Claude が `!` での実行を頼んでいたコマンドを、`run-approved.sh` で呼ぶようにした。対話の入力が要るものと、`allow.sh add` のように利用者のターミナルで実行するものは除く。利用者が自分で `!` で実行することもできる
- 標準の設定の `permissions.ask` に、`run-approved.sh` の規則を 1 件置いた。ほかの規則があるときは、これまでどおり `install.sh` が警告する
- ルールとスキル `sandbox-allow` で、auto mode の分類器による拒否とフックによる拒否の見分け方を Claude に伝えるようにした。分類器に拒否されたとき、Claude は別の方法で実行し直さない。作業に必要なら、`run-approved.sh` で利用者の承認を求める。文書にも、分類器が判定する範囲を書いた。`sh install.sh` を実行すると、新しいルールとスキルが入る
- リポジトリを `https://github.com/almetta-flannel/agent-airlock.git` に移した。すでにクローンしたものの URL を直すには、その中で `git remote set-url origin https://github.com/almetta-flannel/agent-airlock.git` を実行する

## 0.3.0 - 2026-12-14

### 追加

- `sandbox-allow` スキルの `publish.sh` を足した。Claude が、リポジトリの設定、リモート、ブランチ、本文のファイルを検査してから、承認なしで現在のブランチを push し PR を作れる。`git push` と `gh pr create` そのものは拒否したまま。`sh install.sh` で入る

### 変更

- `--profile` なしの `sh install.sh` で、使っているプロファイルを残すようにした。`--profile` は足し、`--remove-profile` は一部を外し、`--remove-all-profiles` はすべて削除する。これまでは、並べなかったプロファイルが外れた

## 0.2.0 - 2026-12-13

### 追加

- プロファイルを作成・修正するスキル `airlock-profile` と、検査・保存のスクリプト `profile.sh`
- 自作のプロファイル（`~/.claude/agent-airlock/profiles/`）を `install.sh --profile` で選べるようにした
- `install.sh --version` で、手元の版と導入済みの版を表示する。導入した版は台帳に記録する

### 変更

- 文書を英語にした。日本語版は `README.ja.md` と `docs/ja/` にある
- スキルと Claude 向けのルールを英語にした。読むための日本語版は `docs/ja/` にある
- コマンドの出力とフックの文を英語にした
- `install.sh` の表示を、変わる設定を項目ごとに示す形にした。`--dry-run` では変わる値をすべて、実行したときは件数を示す
- auto mode で Bash の承認プロンプトを拒否するときの文を短くした
- Okta、Vault、Terraform の認証情報を、標準の設定で読み取りを拒否する場所と、`allow.sh` が許可の追加を断る場所に加えた

### 修正

- `install.sh --home` に相対パスを渡すと、設定がすでにあるときに失敗した
- `--profile macos` を macOS で指定すると、台帳に `macos` が 2 つ並んだ

## 0.1.0 - 2026-12-06

- 最初の版
