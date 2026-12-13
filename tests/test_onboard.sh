# skills/mcp-onboard/scripts/apply-list.sh を一時的な HOME で検査する。実際の ~/.claude は変更しない。
# tests/run.sh から読み込まれる。

ONBOARD_WORK=$(mktemp -d "${TMPDIR:-/tmp}/onboard-test.XXXXXX")
ONBOARD_SCRIPT=skills/mcp-onboard/scripts/apply-list.sh

# 第 1 引数の JSON で、一時的な HOME の設定を作り直す。
onboard_reset() {
    ONBOARD_HOME="$ONBOARD_WORK/home$2"
    ONBOARD_SETTINGS="$ONBOARD_HOME/.claude/settings.json"
    ONBOARD_LIST="$ONBOARD_WORK/list$2"
    mkdir -p "$ONBOARD_HOME/.claude"
    printf '%s\n' "$1" > "$ONBOARD_SETTINGS"
}

onboard_run() {
    # 記録の場所は、ほかのテストが残した SANDBOX_ALLOW_LOG によらず、一時的な HOME の下にする。
    SANDBOX_ALLOW_LOG="$ONBOARD_HOME/.claude/sandbox-allow.log" \
        "$TEST_SHELL" "$ONBOARD_SCRIPT" "$ONBOARD_LIST" --server example --home "$ONBOARD_HOME" "$@"
}

# 一覧の検査値（SHA-256 の 16 進）を、スクリプトとは別に求める。
onboard_sum() {
    if command -v shasum >/dev/null 2>&1; then
        shasum -a 256 < "$ONBOARD_LIST" | awk '{ print $1 }'
    else
        sha256sum < "$ONBOARD_LIST" | awk '{ print $1 }'
    fi
}

# 今の一覧の検査値を --expect に渡して書き込む。
onboard_apply() {
    onboard_run --apply --expect "$(onboard_sum)" "$@"
}

onboard_allow() {
    jq -c '.permissions.allow // []' "$ONBOARD_SETTINGS"
}

onboard_deny() {
    jq -c '.permissions.deny // []' "$ONBOARD_SETTINGS"
}

# 既定では書き込まない。
onboard_reset '{}' 1
cat > "$ONBOARD_LIST" <<'LIST'
# mcp-onboard: proposed split for server example
# get_item: Gets one item. annotation: readOnlyHint=true (tool definition)
mcpallow mcp__example__get_item

# create_item: Creates an item. annotation: none. guess: write ("creates")
mcpdeny	mcp__example__create_item
LIST
before=$(cat "$ONBOARD_SETTINGS")
output=$(onboard_run 2>&1)
assert_eq "既定: 終了コード 0" 0 "$?"
assert_eq "既定: 設定を変えない" "$before" "$(cat "$ONBOARD_SETTINGS")"
assert_contains "既定: 書き込まないことを示す" "$output" "written: no (dry run)"
assert_contains "既定: mcpallow の行を書き込む予定と示す" "$output" "3 mcpallow mcp__example__get_item: will be written"
assert_contains "既定: mcpdeny の行を書き込む予定と示す" "$output" "6 mcpdeny mcp__example__create_item: will be written"
if [ -e "$ONBOARD_HOME/.claude/sandbox-allow.log" ]; then fail "既定: 記録しない"; else pass; fi
assert_contains "既定: 最後に一覧の検査値を示す" "$output" "expect: $(onboard_sum)"
assert_eq "既定: 検査値は SHA-256 の 16 進 64 文字" 64 "$(printf '%s\n' "$output" | sed -n 's/^expect: //p' | tr -d '\n' | wc -c | tr -d ' ')"
# 書き込みに使う行をすべて示してから、最後の行に検査値を示す。
assert_contains "既定: 書き込みに使う行をすべて示してから検査値を示す" "$output" "entries:
  line 3 mcpallow mcp__example__get_item
  line 6 mcpdeny mcp__example__create_item
expect: $(onboard_sum)"
assert_eq "既定: 検査値が最後の行である" "expect: $(onboard_sum)" "$(printf '%s\n' "$output" | tail -n 1)"
output=$(onboard_run --dry-run 2>&1)
assert_eq "--dry-run: 設定を変えない" "$before" "$(cat "$ONBOARD_SETTINGS")"

# --expect のない --apply は、何も書き込まずに止める。
output=$(onboard_run --apply 2>&1)
assert_eq "--expect なし: 終了コード 2" 2 "$?"
assert_contains "--expect なし: 理由を示す" "$output" "--apply needs --expect"
assert_eq "--expect なし: 設定を変えない" "$before" "$(cat "$ONBOARD_SETTINGS")"

# 確かめたあとに一覧が変わったら、--apply は何も書き込まずに止める。足す行は、重複しない有効な行にする
# （照合のほかの理由で止まらないようにし、照合を外すと書き込まれて落ちる形にする）。
old_sum=$(onboard_sum)
cp "$ONBOARD_LIST" "$ONBOARD_WORK/list1.orig"
printf 'mcpdeny mcp__example__delete_item\n' >> "$ONBOARD_LIST"
output=$(onboard_run --apply --expect "$old_sum" 2>&1)
assert_eq "--expect の不一致: 終了コード 1" 1 "$?"
assert_contains "--expect の不一致: 理由を示す" "$output" "does not match --expect (${old_sum})"
assert_contains "--expect の不一致: 書き込んでいないと示す" "$output" "written: no"
assert_eq "--expect の不一致: 設定を変えない" "$before" "$(cat "$ONBOARD_SETTINGS")"
if [ -e "$ONBOARD_HOME/.claude/sandbox-allow.log" ]; then fail "--expect の不一致: 記録しない"; else pass; fi
cp "$ONBOARD_WORK/list1.orig" "$ONBOARD_LIST"

# --apply で mcpallow と mcpdeny を書き込む。
output=$(onboard_apply 2>&1)
assert_eq "--apply: 終了コード 0" 0 "$?"
assert_eq "--apply: mcpallow を allow に書き込む" '["mcp__example__get_item"]' "$(onboard_allow)"
assert_eq "--apply: mcpdeny を deny に書き込む" '["mcp__example__create_item"]' "$(onboard_deny)"
assert_contains "--apply: 書き込んだと示す" "$output" "written: yes"
assert_contains "--apply: 既定の使い道を記録する" "$(cat "$ONBOARD_HOME/.claude/sandbox-allow.log")" "set from an mcp-onboard list"
if ls "$ONBOARD_HOME/.claude/" | grep -q 'settings.json.bak'; then pass; else fail "--apply: allow.sh add のバックアップを作る"; fi

# やり直しても重複しない。
output=$(onboard_apply 2>&1)
assert_eq "再実行: 終了コード 0" 0 "$?"
assert_contains "再実行: すでにあると示す" "$output" "mcp__example__get_item: already present"
assert_eq "再実行: allow が増えない" '["mcp__example__get_item"]' "$(onboard_allow)"

# --reason を allow.sh に渡す。
onboard_reset '{}' 2
printf 'mcpdeny mcp__example__delete_item\n' > "$ONBOARD_LIST"
onboard_apply --reason "チケットの削除" >/dev/null 2>&1
assert_contains "--reason: 使い道を記録する" "$(cat "$ONBOARD_HOME/.claude/sandbox-allow.log")" "チケットの削除"

# 末尾に改行のない最後の行も読む。
onboard_reset '{}' 2b
printf 'mcpallow mcp__example__get_item\nmcpdeny mcp__example__a' > "$ONBOARD_LIST"
output=$(onboard_apply 2>&1)
assert_eq "末尾の改行なし: 終了コード 0" 0 "$?"
assert_eq "末尾の改行なし: 最後の行を deny に書き込む" '["mcp__example__a"]' "$(onboard_deny)"

# ほかのサーバーの行は、受け付けない行として、どの行も書き込まない。
onboard_reset '{}' 2c
before=$(cat "$ONBOARD_SETTINGS")
printf 'mcpdeny mcp__example__create_item\nmcpallow mcp__other__get_item\n' > "$ONBOARD_LIST"
output=$(onboard_apply 2>&1)
assert_eq "ほかのサーバー: 終了コード 1" 1 "$?"
assert_contains "ほかのサーバー: 理由を示す" "$output" "invalid: line 2: mcp__other__get_item is a tool of server other"
assert_eq "ほかのサーバー: どの行も書き込まない" "$before" "$(cat "$ONBOARD_SETTINGS")"
# 名前の前方が --server と一致するだけのサーバー（examplex）も、ほかのサーバーとして扱う。
printf 'mcpdeny mcp__examplex__get_item\n' > "$ONBOARD_LIST"
output=$(onboard_apply 2>&1)
assert_contains "ほかのサーバー（前方が一致する名前）: 受け付けない" "$output" "is a tool of server examplex"
assert_eq "ほかのサーバー（前方が一致する名前）: 書き込まない" "$before" "$(cat "$ONBOARD_SETTINGS")"

# --server は必須で、名前の形を確かめる。
output=$(SANDBOX_ALLOW_LOG="$ONBOARD_HOME/.claude/sandbox-allow.log" "$TEST_SHELL" "$ONBOARD_SCRIPT" "$ONBOARD_LIST" --home "$ONBOARD_HOME" 2>&1)
assert_eq "--server なし: 終了コード 2" 2 "$?"
assert_contains "--server なし: 理由を示す" "$output" "name the server with --server"
for bad_server in 'a__b' 'ex ample' 'ex*'; do
    "$TEST_SHELL" "$ONBOARD_SCRIPT" "$ONBOARD_LIST" --server "$bad_server" --home "$ONBOARD_HOME" >/dev/null 2>&1
    assert_eq "--server の形（${bad_server}）: 終了コード 2" 2 "$?"
done
assert_eq "--server の誤り: 書き込まない" "$before" "$(cat "$ONBOARD_SETTINGS")"

# SA_SHELL は /bin/sh か /bin/dash だけを受け付ける。
printf 'mcpdeny mcp__example__create_item\n' > "$ONBOARD_LIST"
output=$(SA_SHELL=/bin/bash onboard_apply 2>&1)
assert_eq "SA_SHELL の検証: 終了コード 2" 2 "$?"
assert_contains "SA_SHELL の検証: 理由を示す" "$output" "SA_SHELL must be /bin/sh or /bin/dash"
assert_eq "SA_SHELL の検証: 書き込まない" "$before" "$(cat "$ONBOARD_SETTINGS")"
# 許可する /bin/sh と /bin/dash は、どちらでも --apply が通る（/bin/dash がない環境では飛ばす）。
for allowed_shell in /bin/sh /bin/dash; do
    if [ ! -x "$allowed_shell" ]; then
        pass
        continue
    fi
    onboard_reset '{}' "sa${allowed_shell##*/}"
    printf 'mcpdeny mcp__example__create_item\n' > "$ONBOARD_LIST"
    output=$(SA_SHELL=$allowed_shell onboard_apply 2>&1)
    assert_eq "SA_SHELL=${allowed_shell}: 終了コード 0" 0 "$?"
    assert_eq "SA_SHELL=${allowed_shell}: 書き込む" '["mcp__example__create_item"]' "$(onboard_deny)"
done

# 検査値の道具（shasum と sha256sum）がどちらもなければ、何も書き込まずに止める。
onboard_reset '{}' nosha
before=$(cat "$ONBOARD_SETTINGS")
printf 'mcpdeny mcp__example__create_item\n' > "$ONBOARD_LIST"
mkdir -p "$ONBOARD_WORK/nosha-bin"
for tool in jq mktemp cp rm tr awk sed head cat; do
    tool_path=$(command -v "$tool") && ln -sf "$tool_path" "$ONBOARD_WORK/nosha-bin/$tool"
done
output=$(PATH="$ONBOARD_WORK/nosha-bin" SANDBOX_ALLOW_LOG="$ONBOARD_HOME/.claude/sandbox-allow.log" \
    "$TEST_SHELL" "$ONBOARD_SCRIPT" "$ONBOARD_LIST" --server example --home "$ONBOARD_HOME" \
    --apply --expect 0000000000000000000000000000000000000000000000000000000000000000 2>&1)
assert_eq "検査値の道具なし: 終了コード 2" 2 "$?"
assert_contains "検査値の道具なし: 理由を示す" "$output" "neither shasum nor sha256sum was found"
assert_eq "検査値の道具なし: 書き込まない" "$before" "$(cat "$ONBOARD_SETTINGS")"

# 説明の行と空の行にも文字の検査をかけ、外れていれば、どの行も書き込まない。
onboard_reset '{}' comment
before=$(cat "$ONBOARD_SETTINGS")
for bad_line in '# ctrl \001 here' '# 説明' ' \r'; do
    printf "mcpdeny mcp__example__create_item\n${bad_line}\nmcpdeny mcp__example__delete_item\n" > "$ONBOARD_LIST"
    output=$(onboard_apply 2>&1)
    assert_eq "説明の行の文字（${bad_line}）: 終了コード 1" 1 "$?"
    assert_contains "説明の行の文字（${bad_line}）: 理由を示す" "$output" "invalid: line 2: has a control character or a non-ASCII character"
    assert_eq "説明の行の文字（${bad_line}）: どの行も書き込まない" "$before" "$(cat "$ONBOARD_SETTINGS")"
done

# 形の正しくない行があれば、どの行も書き込まない。
onboard_reset '{}' 3
before=$(cat "$ONBOARD_SETTINGS")
while IFS='|' read -r label line expected; do
    [ -n "$label" ] || continue
    printf 'mcpallow mcp__example__get_item\n%s\nmcpdeny mcp__example__create_item\n' "$line" > "$ONBOARD_LIST"
    output=$(onboard_apply 2>&1)
    assert_eq "形の誤り（${label}）: 終了コード 1" 1 "$?"
    assert_eq "形の誤り（${label}）: どの行も書き込まない" "$before" "$(cat "$ONBOARD_SETTINGS")"
    assert_contains "形の誤り（${label}）: 行を示す" "$output" "invalid: line 2: "
    assert_contains "形の誤り（${label}）: 理由を示す" "$output" "$expected"
    assert_contains "形の誤り（${label}）: 書き込んでいないと示す" "$output" "written: no"
done <<'LIST'
欄が 1 つ|mcpallow|not two fields
欄が 3 つ|mcpallow mcp__example__get_item extra|not two fields
サーバーだけ|mcpdeny mcp__example|not a full name
ツールが空|mcpdeny mcp__example__|not a full name
mcp__ がない|mcpdeny example__get_item|not a full name
名前の途中のワイルドカード|mcpdeny mcp__example__get*|not a full name
括弧|mcpdeny mcp__example__get(x)|not a full name
ASCII 以外|mcpdeny mcp__example__取得|has a control character or a non-ASCII
重複|mcpdeny mcp__example__get_item|appears on another line
字下げした説明|  # note line|not two fields
LIST

printf 'mcpallow mcp__example__get_item\nmcpdeny mcp__example__a\001b\n' > "$ONBOARD_LIST"
output=$(onboard_apply 2>&1)
assert_eq "形の誤り（制御文字）: 終了コード 1" 1 "$?"
assert_eq "形の誤り（制御文字）: どの行も書き込まない" "$before" "$(cat "$ONBOARD_SETTINGS")"

# mcpserver、ほかの種類、mcp__<サーバー>__* の行は書き込まない。
while IFS='|' read -r label line expected; do
    [ -n "$label" ] || continue
    printf 'mcpdeny mcp__example__create_item\n%s\n' "$line" > "$ONBOARD_LIST"
    output=$(onboard_apply 2>&1)
    assert_eq "受け付けない行（${label}）: 終了コード 1" 1 "$?"
    assert_eq "受け付けない行（${label}）: どの行も書き込まない" "$before" "$(cat "$ONBOARD_SETTINGS")"
    assert_contains "受け付けない行（${label}）: 理由を示す" "$output" "invalid: line 2: $expected"
done <<'LIST'
mcpserver|mcpserver https://mcp.example.com/mcp|mcpserver is not accepted
ほかの種類 domain|domain example.com|kind domain is not accepted
ほかの種類 exclude|exclude gh|kind exclude is not accepted
サーバー単位の allow|mcpallow mcp__example__*|whole-server entry mcp__example__* is not accepted
サーバー単位の deny|mcpdeny mcp__example__*|whole-server entry mcp__example__* is not accepted
LIST

# 受け付ける行がない一覧は止める。
printf '# comments only\n\n' > "$ONBOARD_LIST"
output=$(onboard_apply 2>&1)
assert_eq "空の一覧: 終了コード 1" 1 "$?"
assert_contains "空の一覧: 理由を示す" "$output" "the list has no mcpallow or mcpdeny line"
assert_eq "空の一覧: 書き込まない" "$before" "$(cat "$ONBOARD_SETTINGS")"
if [ -e "$ONBOARD_HOME/.claude/sandbox-allow.log" ]; then fail "空の一覧: 記録しない"; else pass; fi

# allow.sh が refuse にした行は書き込まず、ほかの行を書き込み、終わりに一覧で示す。
onboard_reset '{"permissions":{"deny":["mcp__example__update_item"]}}' 4
cat > "$ONBOARD_LIST" <<'LIST'
mcpallow mcp__example__update_item
mcpallow mcp__example__get_item
mcpdeny mcp__example__create_item
LIST
output=$(onboard_run 2>&1)
assert_eq "refuse（既定）: 終了コード 1" 1 "$?"
assert_contains "refuse（既定）: refuse の行を一覧で示す" "$output" "line 1 mcpallow mcp__example__update_item: The same name is already in permissions.deny"
assert_eq "refuse（既定）: 書き込まない" '[]' "$(onboard_allow)"
output=$(onboard_apply 2>&1)
assert_eq "refuse: 終了コード 1" 1 "$?"
assert_contains "refuse: その行を飛ばしたと示す" "$output" "1 mcpallow mcp__example__update_item: refuse (not written)"
assert_contains "refuse: 終わりに一覧で示す" "$output" "refused:
  line 1 mcpallow mcp__example__update_item"
assert_contains "refuse: 一部だけ書き込んだと示す" "$output" "written: partial"
assert_eq "refuse: refuse の行を allow に書き込まない" '["mcp__example__get_item"]' "$(onboard_allow)"
assert_eq "refuse: ほかの行は書き込む" '["mcp__example__update_item","mcp__example__create_item"]' "$(onboard_deny)"

# allow.sh が失敗したら、残りの行で allow.sh を呼ばずに止める。permissions.allow が配列でない設定では、
# 1 行目の mcpallow だけが失敗し（refuse ではない終了コード 1）、2 行目の mcpdeny は呼ばれれば書き込める。
# このため、2 行目が書き込まれず、2 行目の結果の行も出ないことで、2 行目を呼んでいないことを確かめる。
onboard_reset '{"permissions":{"allow":"x"}}' 5
before=$(cat "$ONBOARD_SETTINGS")
printf 'mcpallow mcp__example__get_item\nmcpdeny mcp__example__create_item\n' > "$ONBOARD_LIST"
output=$(onboard_apply 2>&1)
assert_eq "allow.sh の失敗: 終了コード 1" 1 "$?"
assert_contains "allow.sh の失敗: 1 行目の失敗を示す" "$output" "line: 1 mcpallow mcp__example__get_item: failed"
assert_contains "allow.sh の失敗: 止めたことを示す" "$output" "the remaining lines were not written"
assert_not_contains "allow.sh の失敗: 2 行目で allow.sh を呼ばない" "$output" "line: 2 "
assert_eq "allow.sh の失敗: 2 行目を deny に書き込まない" "$before" "$(cat "$ONBOARD_SETTINGS")"

# 使い方の誤り。
"$TEST_SHELL" "$ONBOARD_SCRIPT" >/dev/null 2>&1
assert_eq "使い方: 一覧がなければ終了コード 2" 2 "$?"
"$TEST_SHELL" "$ONBOARD_SCRIPT" "$ONBOARD_WORK/nosuch" --server example >/dev/null 2>&1
assert_eq "使い方: 読めない一覧は終了コード 2" 2 "$?"
onboard_run --yes >/dev/null 2>&1
assert_eq "使い方: 不明なオプションは終了コード 2" 2 "$?"
onboard_run "$ONBOARD_LIST" >/dev/null 2>&1
assert_eq "使い方: 一覧を 2 つ指定すると終了コード 2" 2 "$?"
output=$("$TEST_SHELL" "$ONBOARD_SCRIPT" 2>&1)
assert_contains "使い方: 誤りのときの使い方に --server と --expect を示す" "$output" "LIST --server NAME [--dry-run | --apply --expect SHA256]"

# bash 3.2 は、変数の名前の直後の ASCII 以外のバイトを名前の一部として読む（test_allow.sh と同じ検査）。
assert_empty "apply-list.sh: 変数の直後に ASCII 以外の文字を置かない" \
    "$(LC_ALL=C grep -nE '\$[A-Za-z_][A-Za-z0-9_]*[^ -~]' "$ONBOARD_SCRIPT" | LC_ALL=C grep -vE '^[0-9]+:[[:space:]]*#')"

# スキルの文書。
ONBOARD_SKILL=$(cat skills/mcp-onboard/SKILL.md)
for stage in "Stage 1: Trust review" "Stage 2: Add and authenticate" "Stage 3: List of what to allow and deny" "Stage 4: Write them all at once" "Stage 5: Verify"; do
    assert_contains "SKILL.md: $stage がある" "$ONBOARD_SKILL" "## $stage"
done
assert_contains "SKILL.md: 基本の流れ（使うときに許可か拒否を設定する）の節がある" "$ONBOARD_SKILL" "## Basic flow: allow or deny when used"
assert_contains "SKILL.md: 基本の流れで、止められたツールを拒否の理由のコマンドで許可か拒否に設定する" "$ONBOARD_SKILL" "allow.sh add mcpallow mcp__example__get_item"
assert_contains "SKILL.md: 段階 2 の終わりに、まとめて設定できることを示す" "$ONBOARD_SKILL" "ask \"Sort them all at once with mcp-onboard. example\""
assert_contains "SKILL.md: 基本の流れで、どちらにするかを Claude が決めない" "$ONBOARD_SKILL" "Claude does not decide which one"
assert_contains "SKILL.md: 基本の流れで、分からないものは mcpdeny にする" "$ONBOARD_SKILL" "If it is unclear, use \`mcpdeny\`"
assert_contains "SKILL.md: 基本の流れで、説明文はツールの定義から取る" "$ONBOARD_SKILL" "the description in the tool definition"
assert_contains "SKILL.md: まとめて設定する手順の節がある" "$ONBOARD_SKILL" "## Set them all at once (only when chosen)"
assert_contains "SKILL.md: まとめて設定する手順は、選ばれたときだけ進む" "$ONBOARD_SKILL" "Go on only when the user chose these steps. Otherwise, do not go on to stage 3"
# 節の順は、段階 2、基本の流れ、まとめて設定する手順、段階 3 である。
assert_eq "SKILL.md: 基本の流れが段階 2 とまとめて設定する手順の間にある" \
    "## Stage 2: Add and authenticate (the user)|## Basic flow: allow or deny when used|## Set them all at once (only when chosen)|## Stage 3: List of what to allow and deny" \
    "$(printf '%s\n' "$ONBOARD_SKILL" | grep -E '^## (Stage [23]|Basic flow|Set them all)' | tr '\n' '|' | sed 's/|$//')"
assert_contains "SKILL.md: 一覧の説明の行に見立てを添える" "$ONBOARD_SKILL" "\`guess: read\` (reads as a read)"
assert_contains "SKILL.md: 見立てで行を変えない" "$ONBOARD_SKILL" "Write the guess only in the comment line, and do not change the entry itself"
assert_contains "SKILL.md: 見立ては推測だと一覧の先頭に書く" "$ONBOARD_SKILL" "# guess: Claude's reading of the description. it is not a reason to allow."
# 例の一覧で、見立てが読み取りの行も mcpdeny のままである。
assert_contains "SKILL.md: 例で、読み取りと読める行も mcpdeny のまま" "$ONBOARD_SKILL" "guess: read (\"gets one item\")
mcpdeny mcp__example__get_item"
# 一覧のファイルはすべての行を ASCII で書く。例の一覧（コードブロックの中）にも ASCII 以外の文字がない。
assert_contains "SKILL.md: 一覧のファイルは ASCII だけで書く" "$ONBOARD_SKILL" "Write every line of the list file, including comment lines and blank lines, with only printable ASCII characters and tabs"
assert_empty "SKILL.md: 例の一覧が ASCII だけである" \
    "$(printf '%s\n' "$ONBOARD_SKILL" | sed -n '/^# mcp-onboard: proposed split/,/^\`\`\`$/p' | LC_ALL=C grep -n '[^ -~	]')"
# 段階 4: expect の値は、利用者が自分のターミナルで実行した既定の実行の出力から取る。
assert_contains "SKILL.md: expect の値は利用者の既定の実行の出力から取る" "$ONBOARD_SKILL" "with the value of \`expect:\` from the output of the first line that the user ran in their own terminal"
assert_contains "SKILL.md: Claude は expect の値を示さない" "$ONBOARD_SKILL" "Claude does not show the value of \`expect:\`"

# 場所を求める処理の写しの数を書いた注記は、5 か所の一覧である。
assert_empty "スクリプト: 写しの数を 4 か所と書いた注記がない" \
    "$(grep -n 'change all 4 places' skills/sandbox-allow/scripts/*.sh "$ONBOARD_SCRIPT")"
for script in skills/sandbox-allow/scripts/allow.sh skills/sandbox-allow/scripts/deny-prompt-hook.sh \
    skills/sandbox-allow/scripts/detect-hook.sh skills/sandbox-allow/scripts/mcp-allow-hook.sh "$ONBOARD_SCRIPT"; do
    assert_contains "${script}: 写しの数を 5 か所と書く" "$(cat "$script")" "change all 5 places"
done

for aspect in "Operator and implementation" "Type" "Authentication" "Write tools" "Outside input" "Annotations"; do
    assert_contains "SKILL.md: 信頼のレビューの観点 $aspect がある" "$ONBOARD_SKILL" "| $aspect |"
done
# スクリプトの呼び方は、問いのフックが許可する単純な形（rules/sandbox.md の「Commands that are denied」）で書く。
assert_empty "SKILL.md: apply-list.sh の呼び方が単純な形である" \
    "$(printf '%s\n' "$ONBOARD_SKILL" | grep 'apply-list.sh' | grep '^sh ' | grep -v '^sh ~/.claude/skills/mcp-onboard/scripts/apply-list.sh [^|;&$<>*]*$')"
assert_contains "SKILL.md: apply-list.sh の呼び方を示す" "$ONBOARD_SKILL" "sh ~/.claude/skills/mcp-onboard/scripts/apply-list.sh /"

rm -rf "$ONBOARD_WORK"
