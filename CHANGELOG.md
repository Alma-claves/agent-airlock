# 変更の記録

利用者に関係する変更を、版ごとに記録する。書き方とリリースの手順は[リリースの手順](docs/release.md)に定める。

## 未リリース

### 追加

- プロファイルを作成・修正するスキル `airlock-profile` と、検査・保存のスクリプト `profile.sh`
- 自作のプロファイル（`~/.claude/agent-airlock/profiles/`）を `install.sh --profile` で選べるようにした
- `install.sh --version` で、手元の版と導入済みの版を表示する。導入した版は台帳に記録する

### 変更

- auto mode で Bash の承認プロンプトを拒否するときの文を短くした
- Okta、Vault、Terraform の認証情報を、標準の設定で読み取りを拒否する場所と、`allow.sh` が許可の追加を断る場所に加えた

## 0.1.0 - 2026-12-06

- 最初の版
