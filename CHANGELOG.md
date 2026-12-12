# 変更の記録

利用者に関係する変更を、版ごとに記録する。書き方とリリースの手順は[リリースの手順](docs/release.md)に定める。

## 未リリース

### 追加

- プロファイルを作成・修正するスキル `airlock-profile` と、検査・保存のスクリプト `profile.sh`
- 自作のプロファイル（`~/.claude/agent-airlock/profiles/`）を `install.sh --profile` で選べるようにした
- `install.sh --version` で、手元の版と導入済みの版を表示する。導入した版は台帳に記録する

### 変更

- コマンドの出力とフックの文を英語にした
- `install.sh` の表示を、変わる設定を項目ごとに示す形にした。`--dry-run` では変わる値をすべて、実行したときは件数を示す
- auto mode で Bash の承認プロンプトを拒否するときの文を短くした
- Okta、Vault、Terraform の認証情報を、標準の設定で読み取りを拒否する場所と、`allow.sh` が許可の追加を断る場所に加えた

### 修正

- `install.sh --home` に相対パスを渡すと、設定がすでにあるときに失敗した
- `--profile macos` を macOS で指定すると、台帳に `macos` が 2 つ並んだ

## 0.1.0 - 2026-12-06

- 最初の版
