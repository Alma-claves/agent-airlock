# リリースの手順

この文書は[英語版](../release.md)の翻訳です。食い違うときは、英語版を正とします。

- 対象: このリポジトリに変更を加える人と、版を出す人
- 定めること: ブランチの役割、変更の記録、版の番号、版を出す手順、GitHub の設定

## 1. ブランチとタグ

| 場所 | 役割 | 入れるもの |
|---|---|---|
| `main` | リリース済みの内容。利用者の `git clone` と `git pull` が受け取る。GitHub の既定のブランチ | `develop` からのリリースの PR と、緊急の修正（`fix/`）の PR だけ |
| `develop` | 次の版の変更を集める | 日々の PR |
| `vX.Y.Z` のタグ | 版を固定する | `main` のコミットに付ける |

既定のブランチが `main` のため、PR の宛先は初めに `main` になっている。日々の PR では `develop` に変える。`main` への PR は、`develop` か `fix/` からのもの以外を CI（`base-branch`）が止める。

## 2. 日々の変更

1. `develop` から `<type>/<slug>` のブランチを作る
2. 利用者に関係する変更は、同じ PR で `CHANGELOG.md` の「未リリース」に 1 行で書く。見出しは、英語版では `### Added`、`### Changed`、`### Fixed`、日本語版では `### 追加`、`### 変更`、`### 修正` を使う。利用者が更新のときに行う作業があれば、その行に書く
3. [変更の送り方](CONTRIBUTING.md)に従って、`develop` に PR を出す。CI（`test`）が macOS と Linux で全テストを実行する
4. 文書、スキル、ルールを変えるときは、同じ PR で日本語版（`README.ja.md` か `docs/ja/`）にも同じ変更を入れる。見出し、表、コマンド、コードの語が違うと、`tests/test_translations.sh` が失敗する

## 3. 版の番号

| 変更 | 上げる番号（`1.0.0` より前） |
|---|---|
| 機能の追加、既存の動作や設定の値が変わる変更 | `0.X.0` |
| 修正だけ | `0.x.Y` |

## 4. 版を出す

変更をまとめて出す。例は `0.2.0` である。

1. `develop` から `chore/release-0.2.0` のブランチを作り、次を実行する。`VERSION` が変わり、CHANGELOG の「未リリース」の中身が `0.2.0` の版になる

   ```bash
   sh tools/release.sh prepare 0.2.0
   ```

2. CHANGELOG を読み直し、`chore: release v0.2.0` でコミットして、`develop` に PR を出して取り込む
3. `develop` から `main` に PR を出し、**Create a merge commit** で取り込む。squash と rebase は使わない。`main` と `develop` の履歴が分かれ、次の版で同じ変更が食い違うためである
4. `main` の先頭にタグを付けて push する

   ```bash
   git fetch origin
   git tag -a v0.2.0 -m v0.2.0 origin/main
   git push origin v0.2.0
   ```

5. CI（`release`）が、タグと `VERSION` と CHANGELOG が合うこと、タグが `main` にあること、全テストが通ることを確かめ、CHANGELOG の中身で GitHub のリリースを作る

CI が失敗したときは、リリースは作られない。一時的な失敗なら、Actions の画面で実行し直す。中身の誤りなら、タグを動かさずに、修正を入れた次の番号の版を出す。

## 5. 緊急の修正

セキュリティに関わる修正など、次の版を待てないときに使う。

1. `main` から `fix/<slug>` のブランチを作り、修正と、両方の CHANGELOG の「未リリース」の行を書く
2. 同じブランチで `sh tools/release.sh prepare 0.2.1` を実行し、`main` に PR を出してマージコミットで取り込む
3. 4 章の 4 と同じく、タグを付けて push する
4. `main` から `develop` に PR を出して、マージコミットで取り込む。両方の CHANGELOG のどちらかが食い違ったときは、`develop` の「未リリース」の中身を一番上に残し、その下に修正の版を置く

## 6. GitHub の設定

リポジトリの Settings で、一度だけ設定する。

| 対象 | 設定 |
|---|---|
| `main` と `develop` の保護（Rules → Rulesets） | PR を必須にし、取り込み方はマージコミットだけにする。force push と削除を禁止する |
| 必須の検査 | `main` と `develop` の両方に、`base-branch` と、`test (ubuntu-latest, /bin/sh)`、`test (ubuntu-latest, /bin/dash)`、`test (macos-latest, /bin/sh)`、`test (macos-latest, /bin/dash)`。検査の名前は、CI が一度動いた後に選べる |
| `v*` のタグの保護 | 更新と削除を禁止する |
| Pull Requests | Allow merge commits を有効にする |
