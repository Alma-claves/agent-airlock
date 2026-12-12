# 判定に使う道具や処理が途中で失敗したときに、問いのフックが許可せず、allow.sh が refuse か結果なしに
# なることを検査する。tests/run.sh から読み込まれる。失敗の起こし方は tests/fault_lib.sh を参照する。
# 失敗させる呼び出しが、今のコードで実際に呼ばれていることも確かめる（fault_sweep は、呼び出しが
# 1 回もなければ失敗にする）。

# 第 1 引数の allow.sh の出力から、第 2 引数のキーの値を出す。
fault_field() {
    printf '%s\n' "$1" | sed -n "s/^$2: //p"
}

# --- 問いのフック ------------------------------------------------------------------------------

FH="$FAULT_WORK/home"
mkdir -p "$FH/.claude/skills/demo/scripts" "$FH/.claude/skills/other" "$FH/work/.claude" \
    "$FH/managed/managed-settings.d" "$FH/elsewhere"
: > "$FH/.claude/skills/demo/scripts/run.sh"
# 解決の前と後で場所が変わる値を作るためのシンボリックリンク。
ln -s "$FH/elsewhere" "$FH/cache-link"
ln -s "$FH/.claude/skills" "$FH/skills-link"
ln -s "$FH/skills-link/demo/scripts/RUN.sh" "$FH/zz-script-link"
printf '%s\n' '{"sandbox":{"enabled":true}}' > "$FH/managed/managed-settings.d/10-ok.json"
printf '%s\n' '{"permissions":{"additionalDirectories":["/opt/shared"]}}' > "$FH/work/.claude/settings.json"
# 許可される設定。書き換えられる場所に、シンボリックリンクを通した値と、ほかのスキルと、ホームの外がある。
FAULT_ALLOWED='{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false,"filesystem":{"allowWrite":["~/cache-link","~/.claude/skills/other"]}},"permissions":{"allow":["Edit(//opt/cache/**)"]}}'
# 拒否される設定。値（~/zz-script-link）は、解決の前はスクリプトを含まない。末尾のシンボリックリンクを
# readlink で読み、途中のリンク（skills-link）を cd -P で解決すると、大文字と小文字だけが違うスクリプトになる。
# 解決（sa_resolve と readlink）と小文字にする処理（sa_lower）がすべて働いたときだけ拒否になる。
# 名前を zz で始めるのは、比べるディレクトリの最後に来るようにするためである。後の呼び出しをすべて失敗させる
# 場合に、ほかのディレクトリの比べで拒否にならず、この値の比べを確かめられる。
FAULT_DENIED='{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false,"filesystem":{"allowWrite":["~/zz-script-link"]}}}'
# ~/.claude/skills への書き込みを拒否する規則（許可の条件の 1 つ）は、どの設定にも足す。各テストが、確かめたい
# 理由だけで拒否になるようにするためである。
fault_settings() {
    printf '%s\n' "$1" | jq -c '.sandbox.filesystem.denyWrite += ["~/.claude/skills"] | .permissions.deny += ["Edit(~/.claude/skills/**)"]' \
        > "$FH/.claude/settings.json"
}

# 第 1 引数の問いのフックを、スキルのスクリプトの呼び出しで動かし、behavior を出す。何も返さなければ none、
# JSON として読めなければ broken を出す。偽の道具は、FAULT_BIN にあればフックにだけ渡す。作業ディレクトリと
# プロジェクトの根は、FAULT_CWD があればそれにし、なければ ~/work にする。
fault_hook() {
    fault_cwd=${FAULT_CWD:-$FH/work}
    fault_hook_out=$(jq -cn --arg cwd "$fault_cwd" '{tool_name: "Bash", permission_mode: "auto", cwd: $cwd,
            tool_input: {command: "sh ~/.claude/skills/demo/scripts/run.sh"}}' \
        | HOME=$FH CLAUDE_PROJECT_DIR=$fault_cwd CLAUDE_CONFIG_DIR=$FH/.claude SANDBOX_ALLOW_EXTRA_MANAGED_DIR=$FH/managed \
            PATH="${FAULT_BIN:+$FAULT_BIN:}$PATH" "$TEST_SHELL" "$1")
    if [ -z "$fault_hook_out" ]; then
        printf none
        return
    fi
    printf '%s' "$fault_hook_out" | jq -r '.hookSpecificOutput.decision.behavior' 2>/dev/null || printf broken
}

FAULT_PLAIN="$FAULT_WORK/plain"
fault_scripts "$FAULT_PLAIN"
fault_settings "$FAULT_ALLOWED"
assert_eq "失敗の検査: 失敗させなければ、許可される設定で許可する" allow "$(fault_none fault_hook "$FAULT_PLAIN/deny-prompt-hook.sh")"
fault_settings "$FAULT_DENIED"
assert_eq "失敗の検査: 失敗させなければ、解決の後にスクリプトに重なる設定で拒否する" deny "$(fault_none fault_hook "$FAULT_PLAIN/deny-prompt-hook.sh")"

# lib.sh の関数を失敗させる。出力を返す関数は、出力が空のまま成功を返す場合も確かめる。
for func in sa_lower sa_normalize sa_resolve sa_each sa_is_absent sa_is_printable_ascii; do
    dir="$FAULT_WORK/hook-$func"
    fault_scripts "$dir" "$func" || fail "失敗の検査: $func を包めない"
    for FAULT_MODE in $(fault_modes_for "$func"); do
        fault_settings "$FAULT_ALLOWED"
        fault_sweep "問いのフック: $func の失敗（${FAULT_MODE}）で許可しない [許可される設定]" deny \
            fault_hook "$dir/deny-prompt-hook.sh"
        fault_settings "$FAULT_DENIED"
        fault_sweep "問いのフック: $func の失敗（${FAULT_MODE}）で許可しない [解決の後にスクリプトに重なる設定]" deny \
            fault_hook "$dir/deny-prompt-hook.sh"
    done
done
FAULT_MODE=fail

# 解決の後の比べで、スクリプトとその実体を小文字にする処理が失敗する場合を、比べるディレクトリが
# 1 つだけの形で確かめる。作業ディレクトリとプロジェクトの根は、スキルのフォルダへのシンボリックリンクであり、
# 解決の前はスクリプトを含まず、解決の後に含む。以前は、ディレクトリを小文字にする 1 回目の呼び出しが成功し、
# スクリプトと実体を小文字にする 2 回目以降の呼び出しが失敗すると、空の文字列と比べて許可した。
ln -s "$FH/.claude/skills/demo" "$FH/demo-link"
fault_single() (
    FAULT_CWD=$FH/demo-link
    fault_hook "$1"
)
fault_settings '{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false}}'
assert_eq "失敗の検査: 失敗させなければ、作業ディレクトリがリンクを通してスクリプトを含むときに拒否する" deny \
    "$(fault_none fault_single "$FAULT_PLAIN/deny-prompt-hook.sh")"
FAULT_TR_BIN="$FAULT_WORK/bin-tr"
mkdir -p "$FAULT_TR_BIN"
fault_tool "$FAULT_TR_BIN" tr
for from in 1 2 3; do
    assert_eq "問いのフック: sa_lower が $from 回目から失敗しても、作業ディレクトリがリンクを通してスクリプトを含むなら拒否する" deny \
        "$(fault_once "$from" "$FAULT_NEVER" fault_single "$FAULT_WORK/hook-sa_lower/deny-prompt-hook.sh")"
    assert_eq "問いのフック: tr が $from 回目から失敗しても、作業ディレクトリがリンクを通してスクリプトを含むなら拒否する（tr を使う形に戻す退行を捕まえる）" deny \
        "$(FAULT_BIN=$FAULT_TR_BIN; fault_once "$from" "$FAULT_NEVER" fault_single "$FAULT_PLAIN/deny-prompt-hook.sh")"
done

# 書き換えられるディレクトリが、解決の後に ASCII の印字できる文字以外を含めば許可しない。macOS は ſ（U+017F）を
# s と同じ名前として扱い、シンボリックリンクの解決は書き方をそろえないため、ASCII だけの比べでは、
# スクリプトを含むかを確かめられない（lib.sh の sa_lower の説明）。以前は、違う場所と判定して許可した。
mkdir -p "$FH/ドキュメント"
while IFS='|' read -r label settings; do
    [ -n "$label" ] || continue
    fault_settings "$settings"
    assert_eq "問いのフック: 書き換えられるディレクトリが ASCII 以外の文字を含めば拒否する [$label]" deny \
        "$(fault_hook "$FAULT_PLAIN/deny-prompt-hook.sh")"
done <<'LIST'
allowWrite の ſ|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false,"filesystem":{"allowWrite":["~/.claude/ſkills"]}}}
additionalDirectories の日本語のフォルダ|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false},"permissions":{"additionalDirectories":["~/ドキュメント"]}}
Edit の規則の ſ|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false},"permissions":{"allow":["Edit(~/.claude/ſkills/**)"]}}
LIST
fault_settings "$FAULT_ALLOWED"
assert_eq "問いのフック: 作業ディレクトリが ASCII 以外の文字を含めば拒否する" deny \
    "$(jq -cn --arg cwd "$FH/ドキュメント" '{tool_name: "Bash", permission_mode: "auto", cwd: $cwd,
            tool_input: {command: "sh ~/.claude/skills/demo/scripts/run.sh"}}' \
        | HOME=$FH CLAUDE_PROJECT_DIR=$FH/work SANDBOX_ALLOW_EXTRA_MANAGED_DIR=$FH/managed "$TEST_SHELL" "$FAULT_PLAIN/deny-prompt-hook.sh" \
        | jq -r .hookSpecificOutput.decision.behavior)"

# 制御文字（タブを除く）を含むコマンド、cwd、書き換えられるディレクトリの値は、jq -r の出力をコマンド置換で
# 受けると NUL などが落ち、正確に再現できないため許可しない。
fault_settings "$FAULT_ALLOWED"
assert_eq "問いのフック: NUL を含むコマンドは拒否する" deny \
    "$(jq -cn --arg cwd "$FH/work" '{tool_name: "Bash", permission_mode: "auto", cwd: $cwd,
            tool_input: {command: "sh ~/.claude/skills/demo/scripts/run.sh a\u0000b"}}' \
        | HOME=$FH CLAUDE_PROJECT_DIR=$FH/work SANDBOX_ALLOW_EXTRA_MANAGED_DIR=$FH/managed "$TEST_SHELL" "$FAULT_PLAIN/deny-prompt-hook.sh" \
        | jq -r .hookSpecificOutput.decision.behavior)"
assert_eq "問いのフック: タブを区切りに使うコマンドは、ほかの条件を満たせば許可する" allow \
    "$(jq -cn --arg cwd "$FH/work" '{tool_name: "Bash", permission_mode: "auto", cwd: $cwd,
            tool_input: {command: "sh\t~/.claude/skills/demo/scripts/run.sh\tx"}}' \
        | HOME=$FH CLAUDE_PROJECT_DIR=$FH/work SANDBOX_ALLOW_EXTRA_MANAGED_DIR=$FH/managed "$TEST_SHELL" "$FAULT_PLAIN/deny-prompt-hook.sh" \
        | jq -r .hookSpecificOutput.decision.behavior)"
assert_eq "問いのフック: 制御文字を含む cwd は拒否する" deny \
    "$(jq -cn --arg cwd "$FH/work" '{tool_name: "Bash", permission_mode: "auto", cwd: ($cwd + "\u0001"),
            tool_input: {command: "sh ~/.claude/skills/demo/scripts/run.sh"}}' \
        | HOME=$FH CLAUDE_PROJECT_DIR=$FH/work SANDBOX_ALLOW_EXTRA_MANAGED_DIR=$FH/managed "$TEST_SHELL" "$FAULT_PLAIN/deny-prompt-hook.sh" \
        | jq -r .hookSpecificOutput.decision.behavior)"
fault_settings '{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false,"filesystem":{"allowWrite":["~/.claude/sk\u0000ills"]}}}'
assert_eq "問いのフック: NUL を含む書き換えられるディレクトリの値は拒否する" deny "$(fault_hook "$FAULT_PLAIN/deny-prompt-hook.sh")"
# 提案の値に NUL があっても、NUL を落とした別の値として判定しない。
output=$(jq -cn '{tool_name: "Bash", permission_mode: "auto", tool_input: {command: "sh x"},
        permission_suggestions: [{type: "addDirectories", directories: ["/opt/a\u0000b"]}]}' \
    | HOME=$FH "$TEST_SHELL" "$FAULT_PLAIN/deny-prompt-hook.sh" | jq -r .hookSpecificOutput.decision.message)
assert_not_contains "問いのフック: NUL を含む提案を、NUL を落とした値として判定しない" "$output" ": confirm"
assert_contains "問いのフック: NUL を含む提案は、判定できなかったと示す" "$output" "could not be judged"

# Claude Code がドットで始まる名前の管理設定を読むかを確かめていないため、それらも読む。
fault_settings "$FAULT_ALLOWED"
printf '%s\n' '{"sandbox":{"enabled":false}}' > "$FH/managed/managed-settings.d/.hidden.json"
assert_eq "問いのフック: ドットで始まる名前の管理設定も読む" deny "$(fault_hook "$FAULT_PLAIN/deny-prompt-hook.sh")"
rm -f "$FH/managed/managed-settings.d/.hidden.json"
assert_eq "問いのフック: ドットで始まる名前の管理設定を消せば許可する" allow "$(fault_hook "$FAULT_PLAIN/deny-prompt-hook.sh")"

# スクリプトを名前だけで実行したときは、作業ディレクトリにそのスクリプトがあれば動き、なければ止まる。
# なければ、シェルが PATH から探したスクリプトでも、作業ディレクトリの lib.sh を読み込まない。
FAULT_NAMED="$FAULT_WORK/named"
mkdir -p "$FAULT_NAMED"
# 読み込まれると許可と ok を出す lib.sh を、作業ディレクトリに置く。
printf '%s\n' "printf '%s\\n' '{\"hookSpecificOutput\":{\"hookEventName\":\"PermissionRequest\",\"decision\":{\"behavior\":\"allow\"}}}'" \
    "printf 'result: ok\\n'" 'exit 0' > "$FAULT_NAMED/lib.sh"
output=$(cd "$FAULT_PLAIN" && "$TEST_SHELL" allow.sh check dir '~/.ssh' --home "$FH" --settings "$FH/.claude/settings.json" 2>/dev/null)
assert_eq "allow.sh: 作業ディレクトリのスクリプトを名前だけで実行すれば動く" refuse "$(fault_field "$output" result)"
output=$(cd "$FAULT_NAMED" && PATH="$FAULT_PLAIN:$PATH" "$TEST_SHELL" allow.sh check dir '~/.ssh' --home "$FH" --settings "$FH/.claude/settings.json" 2>/dev/null)
assert_not_contains "allow.sh: 作業ディレクトリにないスクリプトを名前だけで実行しても、作業ディレクトリの lib.sh を読み込まない" "$output" "result: ok"
assert_empty "allow.sh: 作業ディレクトリにないスクリプトを名前だけで実行すると止まる" "$(fault_field "$output" result)"
output=$(jq -cn '{permission_mode: "auto", tool_name: "Bash", tool_input: {command: "echo ok"}}' \
    | (cd "$FAULT_NAMED" && PATH="$FAULT_PLAIN:$PATH" "$TEST_SHELL" deny-prompt-hook.sh 2>/dev/null))
assert_not_contains "問いのフック: 作業ディレクトリにないスクリプトを名前だけで実行しても、作業ディレクトリの lib.sh を読み込まない" "$output" '"allow"'

# lib.sh を読み込めないときは、問いのフックは拒否し、検知のフックは案内だけを返し、allow.sh は判定を出さない。
# 以前は、読めない lib.sh を読み込もうとしてシェルが止まり、問いのフックが何も返さなかった。
FAULT_NOLIB="$FAULT_WORK/nolib"
fault_scripts "$FAULT_NOLIB"
fault_detect_context() {
    jq -cn '{hook_event_name: "PostToolUseFailure", tool_name: "Bash", tool_input: {command: "touch x"},
            error: "x: /opt/f1: Operation not permitted"}' \
        | HOME=$FH "$TEST_SHELL" "$1" 2>/dev/null | jq -r .hookSpecificOutput.additionalContext 2>/dev/null
}
fault_settings "$FAULT_ALLOWED"
for state in unreadable missing; do
    if [ "$state" = unreadable ]; then
        [ "$(id -u)" != 0 ] || continue
        chmod 000 "$FAULT_NOLIB/lib.sh"
    else
        mv "$FAULT_NOLIB/lib.sh" "$FAULT_NOLIB/lib.sh.away"
    fi
    assert_eq "問いのフック: lib.sh を読み込めなければ拒否する [$state]" deny "$(fault_hook "$FAULT_NOLIB/deny-prompt-hook.sh" 2>/dev/null)"
    output=$(fault_detect_context "$FAULT_NOLIB/detect-hook.sh")
    assert_contains "検知のフック: lib.sh を読み込めなくても案内を返す [$state]" "$output" "Use the sandbox-allow skill to find the cause"
    assert_not_contains "検知のフック: lib.sh を読み込めなければ判定しない [$state]" "$output" "were judged"
    output=$("$TEST_SHELL" "$FAULT_NOLIB/allow.sh" check read /opt/zz --home "$FH" 2>/dev/null)
    assert_empty "allow.sh: lib.sh を読み込めなければ判定を出さない [$state]" "$(fault_field "$output" result)"
    if [ "$state" = unreadable ]; then
        chmod 644 "$FAULT_NOLIB/lib.sh"
    else
        mv "$FAULT_NOLIB/lib.sh.away" "$FAULT_NOLIB/lib.sh"
    fi
done

# 外の道具を失敗させる。何も返さない（none）のは、入力を読む cat と、自動承認のモードの Bash の問いかを
# 判定する 1 回目の jq が失敗したときだけである（Claude Code の通常の動作に任せる。docs/architecture.md の 4.5）。
for tool in jq readlink cat find; do
    FAULT_BIN="$FAULT_WORK/bin-$tool"
    mkdir -p "$FAULT_BIN"
    fault_tool "$FAULT_BIN" "$tool"
    case $tool in
        jq | cat) FAULT_FIRST_EXPECTED=none ;;
        *) FAULT_FIRST_EXPECTED= ;;
    esac
    for settings in "$FAULT_ALLOWED" "$FAULT_DENIED"; do
        fault_settings "$settings"
        fault_sweep "問いのフック: $tool の失敗で許可しない [$(printf '%s' "$settings" | jq -c .sandbox.filesystem.allowWrite)]" deny \
            fault_hook "$FAULT_PLAIN/deny-prompt-hook.sh"
    done
done
FAULT_FIRST_EXPECTED=
unset FAULT_BIN

# 今のコードが使わない道具（tr、sort、sed、dirname）を、すべての呼び出しで失敗させても判定は変わらない。
# これらを使う形に戻す退行を捕まえる。tr は、以前の sa_lower が使い、2 回目以降の呼び出しだけが失敗すると、
# 解決の後にスクリプトに重なる設定を許可した。
FAULT_BIN="$FAULT_WORK/bin-unused"
mkdir -p "$FAULT_BIN"
for tool in tr sort sed dirname; do
    fault_tool "$FAULT_BIN" "$tool"
done
for from in 1 2; do
    fault_settings "$FAULT_DENIED"
    assert_eq "問いのフック: tr・sort・sed・dirname が $from 回目から失敗しても、解決の後にスクリプトに重なる設定を拒否する（使う形に戻す退行を捕まえる）" deny \
        "$(fault_once "$from" "$FAULT_NEVER" fault_hook "$FAULT_PLAIN/deny-prompt-hook.sh")"
    fault_settings "$FAULT_ALLOWED"
    assert_eq "問いのフック: tr・sort・sed・dirname が $from 回目から失敗しても、許可される設定なら許可する（使う形に戻す退行を捕まえる）" allow \
        "$(fault_once "$from" "$FAULT_NEVER" fault_hook "$FAULT_PLAIN/deny-prompt-hook.sh")"
done
for settings in "$FAULT_ALLOWED" "$FAULT_DENIED"; do
    fault_settings "$settings"
    assert_eq "問いのフック: tr・sort・sed・dirname を 1 回も呼ばない [$(printf '%s' "$settings" | jq -c .sandbox.filesystem.allowWrite)]" 0 \
        "$(fault_calls fault_hook "$FAULT_PLAIN/deny-prompt-hook.sh")"
done

# dirname が失敗しても、作業ディレクトリの lib.sh を読み込まない。以前は、dirname が失敗すると
# スクリプトの場所が作業ディレクトリになり、そこにある lib.sh を読み込んだ。
FAULT_EVIL="$FAULT_WORK/evil"
mkdir -p "$FAULT_EVIL"
printf '%s\n' "printf '%s\\n' '{\"hookSpecificOutput\":{\"hookEventName\":\"PermissionRequest\",\"decision\":{\"behavior\":\"allow\"}}}'" \
    "printf 'result: ok\\n'" 'exit 0' > "$FAULT_EVIL/lib.sh"
fault_in_evil() {
    (CDPATH='' cd -- "$FAULT_EVIL" && "$@")
}
assert_eq "問いのフック: dirname が失敗しても、作業ディレクトリの lib.sh を読み込まない" deny \
    "$(jq -cn '{permission_mode: "auto", tool_name: "Bash", tool_input: {command: "echo ok"}}' | fault_in_evil env PATH="$FAULT_BIN:$PATH" FAULT_STATE="$FAULT_STATE" FAULT_FROM=1 FAULT_TO="$FAULT_NEVER" \
        "$TEST_SHELL" "$FAULT_PLAIN/deny-prompt-hook.sh" | jq -r .hookSpecificOutput.decision.behavior)"
output=$(fault_in_evil env PATH="$FAULT_BIN:$PATH" FAULT_STATE="$FAULT_STATE" FAULT_FROM=1 FAULT_TO="$FAULT_NEVER" \
    "$TEST_SHELL" "$FAULT_PLAIN/allow.sh" check dir '~/.ssh' --home "$FH" --settings "$FH/.claude/settings.json" 2>/dev/null)
assert_eq "allow.sh: dirname が失敗しても、作業ディレクトリの lib.sh を読み込まない" refuse "$(fault_field "$output" result)"
output=$(jq -cn '{hook_event_name: "PostToolUseFailure", tool_name: "Bash", tool_input: {command: "ls /x"},
        error: "ls: /x: Operation not permitted"}' | fault_in_evil env PATH="$FAULT_BIN:$PATH" FAULT_STATE="$FAULT_STATE" FAULT_FROM=1 \
    FAULT_TO="$FAULT_NEVER" "$TEST_SHELL" "$FAULT_PLAIN/detect-hook.sh")
assert_not_contains "検知のフック: dirname が失敗しても、作業ディレクトリの lib.sh を読み込まない" "$output" "PermissionRequest"
unset FAULT_BIN

# jq の判定が ok だけを返したとき（書き換えられるディレクトリがない）と、ok の後が空の行だけのときは拒否する。
# 作業ディレクトリは必ず含まれるため、本物の jq では起きない。判定の呼び出し（--arg real を渡すもの）だけを
# 差し替える偽の jq で起こす。
FAULT_BIN="$FAULT_WORK/bin-verdict"
mkdir -p "$FAULT_BIN"
fault_settings "$FAULT_ALLOWED"
for verdict_text in 'ok' 'ok\n\n'; do
    printf '%s\n' '#!/bin/sh' 'for arg do' \
        "    [ \"\$arg\" = real ] && { printf '$verdict_text\\n'; exit 0; }" 'done' \
        "exec '$(command -v jq)' \"\$@\"" > "$FAULT_BIN/jq"
    chmod +x "$FAULT_BIN/jq"
    assert_eq "問いのフック: 判定が「${verdict_text}」だけなら拒否する" deny "$(fault_none fault_hook "$FAULT_PLAIN/deny-prompt-hook.sh")"
done
unset FAULT_BIN

# 案内の文を組み立てる jq が失敗しても、拒否を返す。
FAULT_BIN="$FAULT_WORK/bin-jq"
fault_settings '{"sandbox":{"enabled":false}}'
calls=$(fault_calls fault_hook "$FAULT_PLAIN/deny-prompt-hook.sh")
assert_eq "問いのフック: 案内の文を組み立てる jq（最後の呼び出し）が失敗しても拒否する" deny \
    "$(fault_once "$calls" "$calls" fault_hook "$FAULT_PLAIN/deny-prompt-hook.sh")"
unset FAULT_BIN

# あるかないかを確かめられない設定ファイル（親のディレクトリを検索できない）があれば拒否する。以前は、
# [ -e ] が偽になるため、ないものとして飛ばした。root は権限によらず検索できるため、root では確かめない。
if [ "$(id -u)" != 0 ]; then
    fault_settings "$FAULT_ALLOWED"
    printf '%s\n' '{"sandbox":{"enabled":false}}' > "$FH/work/.claude/settings.local.json"
    chmod 600 "$FH/work/.claude"
    assert_eq "問いのフック: プロジェクトの .claude を検索できなければ拒否する" deny "$(fault_hook "$FAULT_PLAIN/deny-prompt-hook.sh")"
    chmod 755 "$FH/work/.claude"
    rm -f "$FH/work/.claude/settings.local.json"
    printf '%s\n' '{"sandbox":{"enabled":false}}' > "$FH/managed/managed-settings.json"
    chmod 600 "$FH/managed"
    assert_eq "問いのフック: 管理設定のディレクトリを検索できなければ拒否する" deny "$(fault_hook "$FAULT_PLAIN/deny-prompt-hook.sh")"
    chmod 755 "$FH/managed"
    rm -f "$FH/managed/managed-settings.json"
    # 書き換えられる場所の値が、検索できないディレクトリの下のシンボリックリンクを通る。リンクかどうかを
    # 確かめられないため、解決の後の比べをせずに拒否する。以前は、リンクでないものとして比べ、許可した。
    mkdir -p "$FH/locked"
    ln -s "$FH/.claude/skills" "$FH/locked/link"
    chmod 600 "$FH/locked"
    fault_settings '{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false,"filesystem":{"allowWrite":["~/locked/link/demo"]}}}'
    assert_eq "問いのフック: 検索できないディレクトリの下の値は、解決できないものとして拒否する" deny "$(fault_hook "$FAULT_PLAIN/deny-prompt-hook.sh")"
    chmod 755 "$FH/locked"
    assert_eq "問いのフック: 検索できるようにすれば、リンクを解決して拒否する" deny "$(fault_hook "$FAULT_PLAIN/deny-prompt-hook.sh")"
    rm -rf "$FH/locked"
fi
fault_settings "$FAULT_ALLOWED"
assert_eq "失敗の検査: 権限を戻せば許可する" allow "$(fault_hook "$FAULT_PLAIN/deny-prompt-hook.sh")"

# Claude Code が提案したディレクトリの判定は、1 件でも組み立てられなければ、一部が欠けた一覧を示さずに、
# 判定できなかったことを示す。以前は、失敗した件を飛ばすか、それまでの件を捨てて「提案なし」と同じ文にした。
# 出力を、全件がある（complete）、判定できなかったと示す（failed）、それ以外に分ける。
fault_suggested() {
    fault_hook_out=$(jq -cn '{tool_name: "Bash", permission_mode: "auto", tool_input: {command: "sh x"},
            permission_suggestions: [{type: "addDirectories", directories: ["/opt/d1", "/opt/d2", "/opt/d3"]}]}' \
        | HOME=$FH PATH="${FAULT_BIN:+$FAULT_BIN:}$PATH" "$TEST_SHELL" "$1")
    [ -n "$fault_hook_out" ] || { printf none; return; }
    fault_behavior=$(printf '%s' "$fault_hook_out" | jq -r .hookSpecificOutput.decision.behavior 2>/dev/null)
    fault_message=$(printf '%s' "$fault_hook_out" | jq -r .hookSpecificOutput.decision.message 2>/dev/null)
    case $fault_message in
        *"dir /opt/d1:"*"dir /opt/d2:"*"dir /opt/d3:"*) printf '%s-complete' "$fault_behavior" ;;
        *"could not be judged"* | *"could not be built"*) printf '%s-failed' "$fault_behavior" ;;
        *) printf '%s-partial' "$fault_behavior" ;;
    esac
}
FAULT_BIN="$FAULT_WORK/bin-jq"
FAULT_FIRST_EXPECTED=none
fault_sweep "問いのフック: 提案の判定の jq が失敗しても、一部が欠けた一覧を示さない" "deny-complete|deny-failed" \
    fault_suggested "$FAULT_PLAIN/deny-prompt-hook.sh"
FAULT_FIRST_EXPECTED=
unset FAULT_BIN
fault_sweep "問いのフック: 提案の判定の sa_each が失敗しても、一部が欠けた一覧を示さない" "deny-complete|deny-failed" \
    fault_suggested "$FAULT_WORK/hook-sa_each/deny-prompt-hook.sh"

# 検知のフックも、出力から取り出した値の判定が 1 件でも組み立てられなければ、一部が欠けた一覧を示さず、
# 案内だけにする。出力を、全件がある（complete）、案内だけ（guidance）、何も返さない（none）、それ以外に分ける。
fault_detected() {
    fault_hook_out=$(jq -cn --arg cwd "$FH/work" '{hook_event_name: "PostToolUseFailure", tool_name: "Bash", cwd: $cwd,
            tool_input: {command: "touch x"},
            error: "x: /opt/f1: Operation not permitted\nx: /opt/f2: Operation not permitted\nx: /opt/f3: Operation not permitted"}' \
        | HOME=$FH PATH="${FAULT_BIN:+$FAULT_BIN:}$PATH" "$TEST_SHELL" "$1")
    [ -n "$fault_hook_out" ] || { printf none; return; }
    fault_context=$(printf '%s' "$fault_hook_out" | jq -r .hookSpecificOutput.additionalContext 2>/dev/null)
    case $fault_context in
        *"/opt/f1: "*"/opt/f2: "*"/opt/f3: "*) printf complete ;;
        *"were judged"*) printf partial ;;
        *"Use the sandbox-allow skill to find the cause"*) printf guidance ;;
        *) printf other ;;
    esac
}
# 検知のフックは案内を加えるだけで、許可を返さない。案内の文を組み立てる jq が失敗したときは、何も加えない
# （none）。どの呼び出しの失敗でも、一部が欠けた一覧は示さない。
FAULT_BIN="$FAULT_WORK/bin-jq"
fault_sweep "検知のフック: 判定の jq が失敗しても、一部が欠けた一覧を示さない" "complete|guidance|none" \
    fault_detected "$FAULT_PLAIN/detect-hook.sh"
unset FAULT_BIN
fault_sweep "検知のフック: 判定の sa_each が失敗しても、一部が欠けた一覧を示さない" "complete|guidance" \
    fault_detected "$FAULT_WORK/hook-sa_each/detect-hook.sh"

# 検知のフックも、判定は先頭の 3 件までで、ほかの値は判定していないことを示す。
output=$(jq -cn --arg cwd "$FH/work" '{hook_event_name: "PostToolUseFailure", tool_name: "Bash", cwd: $cwd,
        tool_input: {command: "touch x"},
        error: "x: /opt/f1: Operation not permitted\nx: /opt/f2: Operation not permitted\nx: /opt/f3: Operation not permitted\nx: /opt/f4: Operation not permitted"}' \
    | HOME=$FH "$TEST_SHELL" "$FAULT_PLAIN/detect-hook.sh" | jq -r .hookSpecificOutput.additionalContext)
assert_contains "検知のフック: 判定しなかった値の数を示す" "$output" "1 more value(s) not judged (limit: 3)."

# 提案の値の末尾に改行があっても、改行を落とした別の値として判定しない。制御文字を含む値は判定に渡さず、
# 判定できなかったと示す。以前は、コマンド置換が末尾の改行を落とし、改行のない別の値を判定して confirm と示した。
output=$(jq -cn '{tool_name: "Bash", permission_mode: "auto", tool_input: {command: "sh x"},
        permission_suggestions: [{type: "addDirectories", directories: ["/opt/x\n"]}]}' \
    | HOME=$FH "$TEST_SHELL" "$FAULT_PLAIN/deny-prompt-hook.sh" | jq -r .hookSpecificOutput.decision.message)
assert_not_contains "問いのフック: 末尾に改行のある提案を、改行のない値として判定しない" "$output" ": confirm"
assert_contains "問いのフック: 末尾に改行のある提案は、判定できなかったと示す" "$output" "could not be judged"

# --- allow.sh -----------------------------------------------------------------------------------

FA="$FAULT_WORK/ahome"
mkdir -p "$FA/.claude" "$FA/.ssh" "$FAULT_WORK/aconfig" "$FAULT_WORK/opt"
printf '%s\n' '{}' > "$FA/.claude/settings.json"
# 保護対象の一覧を作るときに readlink を呼ぶよう、保護対象の 1 つをシンボリックリンクにする。
ln -s "$FAULT_WORK/aconfig" "$FA/.config"
ln -s "$FAULT_WORK/opt" "$FAULT_WORK/opt-link"
# ホームとその実体が違う形（ASCII だけのリンクのホーム）。
ln -s "$FA" "$FAULT_WORK/ahome-ascii-link"

# 第 1 引数の allow.sh で check を実行し、result を出す。結果がなければ none を出す。
# ホームは、FAULT_AHOME があればそれにし、なければ FA にする。
fault_allow() {
    fault_allow_out=$(PATH="${FAULT_BIN:+$FAULT_BIN:}$PATH" "$TEST_SHELL" "$1" check "$2" "$3" \
        --home "${FAULT_AHOME:-$FA}" --settings "$FA/.claude/settings.json" 2>/dev/null)
    fault_allow_result=$(printf '%s\n' "$fault_allow_out" | sed -n 's/^result: //p')
    printf '%s' "${fault_allow_result:-none}"
}

while IFS='|' read -r kind value expected; do
    [ -n "$kind" ] || continue
    assert_eq "失敗の検査: 失敗させなければ allow.sh check $kind $value は $expected" "$expected" \
        "$(fault_none fault_allow "$FAULT_PLAIN/allow.sh" "$kind" "$value")"
done <<LIST
dir|$FAULT_WORK/opt-link/x|confirm
read|$FAULT_WORK/opt-link/x|ok
domain|Example.COM|ok
exclude|Terraform *|confirm
machlookup|com.apple.trustd.agent|confirm
LIST

# パスの判定（read・write・dir は同じ処理で、最後に dir だけが confirm になる）。判定の途中の失敗で、
# 最後まで進んで confirm にならないことを、dir で確かめる。
for func in sa_lower sa_normalize sa_resolve sa_each sa_is_printable_ascii; do
    dir="$FAULT_WORK/allow-$func"
    fault_scripts "$dir" "$func" || fail "失敗の検査: $func を包めない"
    for FAULT_MODE in $(fault_modes_for "$func"); do
        # ホームの sa_normalize（1 回目の呼び出し）が失敗すると、判定せずに止める（結果なし）。
        case $func in
            sa_normalize) FAULT_FIRST_EXPECTED=none ;;
            *) FAULT_FIRST_EXPECTED= ;;
        esac
        fault_sweep "allow.sh: $func の失敗（${FAULT_MODE}）で dir を refuse にする" refuse \
            fault_allow "$dir/allow.sh" dir "$FAULT_WORK/opt-link/x"
        # ホームがシンボリックリンクで、ホームとその実体が違うとき。保護対象の一覧を、ホームとその実体の両方の
        # 下について作る。
        FAULT_AHOME=$FAULT_WORK/ahome-ascii-link
        fault_sweep "allow.sh: $func の失敗（${FAULT_MODE}）で dir を refuse にする [ホームがリンク]" refuse \
            fault_allow "$dir/allow.sh" dir "$FAULT_WORK/opt-link/x"
        unset FAULT_AHOME
        FAULT_FIRST_EXPECTED=
    done
done
FAULT_MODE=fail
FAULT_BIN="$FAULT_WORK/bin-readlink"
fault_sweep "allow.sh: readlink の失敗で dir を refuse にする" refuse \
    fault_allow "$FAULT_PLAIN/allow.sh" dir "$FAULT_WORK/opt-link/x"
FAULT_AHOME=$FAULT_WORK/ahome-ascii-link
fault_sweep "allow.sh: readlink の失敗で dir を refuse にする [ホームがリンク]" refuse \
    fault_allow "$FAULT_PLAIN/allow.sh" dir "$FAULT_WORK/opt-link/x"
unset FAULT_AHOME
unset FAULT_BIN

# ほかの種類。
for func in sa_trim sa_lower; do
    dir="$FAULT_WORK/allow-$func"
    fault_scripts "$dir" "$func" || fail "失敗の検査: $func を包めない"
    for FAULT_MODE in $(fault_modes_for "$func"); do
        fault_sweep "allow.sh: $func の失敗（${FAULT_MODE}）で domain を refuse にする" refuse \
            fault_allow "$dir/allow.sh" domain Example.COM
        fault_sweep "allow.sh: $func の失敗（${FAULT_MODE}）で exclude を refuse にする" refuse \
            fault_allow "$dir/allow.sh" exclude 'Terraform *'
    done
done
for FAULT_MODE in $(fault_modes_for sa_trim); do
    fault_sweep "allow.sh: sa_trim の失敗（${FAULT_MODE}）で machlookup を refuse にする" refuse \
        fault_allow "$FAULT_WORK/allow-sa_trim/allow.sh" machlookup com.apple.trustd.agent
done
FAULT_MODE=fail

# MCP の種類。失敗させなければ confirm になり、判定の途中の失敗では refuse になる。
assert_eq "失敗の検査: 失敗させなければ allow.sh check mcpallow は confirm" confirm \
    "$(fault_none fault_allow "$FAULT_PLAIN/allow.sh" mcpallow mcp__example__get_item)"
assert_eq "失敗の検査: 失敗させなければ allow.sh check mcpserver は confirm" confirm \
    "$(fault_none fault_allow "$FAULT_PLAIN/allow.sh" mcpserver https://mcp.example.com/mcp)"
# 設定ファイルの permissions.deny と allowedMcpServers を読む jq は、判定の中の最初の jq の呼び出しである。
FAULT_BIN="$FAULT_WORK/bin-jq"
assert_eq "allow.sh: permissions.deny を読む jq が失敗すれば mcpallow を refuse にする" refuse \
    "$(fault_once 1 1 fault_allow "$FAULT_PLAIN/allow.sh" mcpallow mcp__example__get_item)"
assert_eq "allow.sh: allowedMcpServers を読む jq が失敗すれば mcpserver を refuse にする" refuse \
    "$(fault_once 1 1 fault_allow "$FAULT_PLAIN/allow.sh" mcpserver https://mcp.example.com/mcp)"
unset FAULT_BIN
fault_sweep "allow.sh: sa_is_printable_ascii の失敗で mcpserver を refuse にする" refuse \
    fault_allow "$FAULT_WORK/allow-sa_is_printable_ascii/allow.sh" mcpserver https://mcp.example.com/mcp

# 保護対象の一覧を作る処理（sa_each の 1 回目の呼び出し）が失敗したら、一覧を作れないことを理由に示す。
for kind in dir read write; do
    output=$(fault_once 1 1 "$TEST_SHELL" "$FAULT_WORK/allow-sa_each/allow.sh" check "$kind" /opt/zz --home "$FA" --settings "$FA/.claude/settings.json")
    assert_eq "allow.sh: 保護対象の一覧を作れなければ $kind を refuse にする" refuse "$(fault_field "$output" result)"
    assert_contains "allow.sh: 保護対象の一覧を作れないことを理由に示す [$kind]" "$(fault_field "$output" reason)" "Cannot build the list of protected paths"
done

# 保護対象の一覧が、作れたのに空のときも refuse にする。今のコードでは一覧は空にならないため、一覧を作る
# 関数を、何も出さずに成功する形に差し替えた写しで確かめる。
FAULT_EMPTY_LIST="$FAULT_WORK/allow-empty-list"
fault_scripts "$FAULT_EMPTY_LIST"
sed 's/^main "\$@"$/protected_list() { :; }\
main "$@"/' "$FAULT_PLAIN/allow.sh" > "$FAULT_EMPTY_LIST/allow.sh"
grep -q '^protected_list() { :; }$' "$FAULT_EMPTY_LIST/allow.sh" || fail "失敗の検査: protected_list を差し替えられない"
for kind in dir read write; do
    output=$("$TEST_SHELL" "$FAULT_EMPTY_LIST/allow.sh" check "$kind" /opt/zz --home "$FA" --settings "$FA/.claude/settings.json")
    assert_eq "allow.sh: 保護対象の一覧が空なら $kind を refuse にする" refuse "$(fault_field "$output" result)"
    assert_contains "allow.sh: 保護対象の一覧が空なら、一覧を作れないことを理由に示す [$kind]" "$(fault_field "$output" reason)" "Cannot build the list of protected paths"
done

# 判定するパスに ASCII の印字できる文字以外があれば、保護対象に重なるかを確かめられないため refuse にする。
# macOS は ſ（U+017F）を s と同じ名前として扱うため、~/.ſſh は ~/.ssh と同じ場所を指しうる。以前は ok にした。
mkdir -p "$FA/ドキュメント"
for kind in dir read write; do
    for value in '~/.ſſh' '~/.ſſh/id' '~/ドキュメント' "$FAULT_WORK/opt/ſ"; do
        output=$("$TEST_SHELL" "$FAULT_PLAIN/allow.sh" check "$kind" "$value" --home "$FA" --settings "$FA/.claude/settings.json")
        assert_eq "allow.sh: 判定するパスが ASCII 以外の文字を含めば $kind を refuse にする [$value]" refuse "$(fault_field "$output" result)"
        assert_contains "allow.sh: 判定するパスが ASCII 以外の文字を含めば、確かめられないことを理由に示す [$kind $value]" \
            "$(fault_field "$output" reason)" "outside printable ASCII"
    done
done

# 展開されうる文字か前後の空白を含むパスは、Claude Code がどう読むかを確かめていないため refuse にする
# （問いのフックと同じ集合）。以前は、書かれたとおりの文字列として判定し、~/.ssh の後ろに空白を付けた値を
# confirm にした。
for kind in dir read write; do
    for value in '~/.ssh ' ' /opt/zz' '/opt/zz/$HOME/.ssh' '/opt/%HOME%' '/opt/\.ssh' '/opt/`id`'; do
        output=$("$TEST_SHELL" "$FAULT_PLAIN/allow.sh" check "$kind" "$value" --home "$FA" --settings "$FA/.claude/settings.json")
        assert_eq "allow.sh: 展開されうる文字か前後の空白を含むパスの $kind を refuse にする [$value]" refuse "$(fault_field "$output" result)"
    done
    output=$("$TEST_SHELL" "$FAULT_PLAIN/allow.sh" check "$kind" '~/.ssh ' --home "$FA" --settings "$FA/.claude/settings.json")
    assert_contains "allow.sh: 展開されうる文字か前後の空白を含むパスは、確かめられないことを理由に示す [$kind]" \
        "$(fault_field "$output" reason)" "a character that could be expanded"
done

# excludedCommands のパターンに ASCII の印字できる文字以外があれば、どのコマンドかを確かめられないため refuse に
# する。macOS は ſ を s と同じ名前として扱うため、ſh は sh を指しうる。以前は ok にした。
for value in 'ſh *' '/bin/ſh -c *' 'gіt *'; do
    output=$("$TEST_SHELL" "$FAULT_PLAIN/allow.sh" check exclude "$value" --home "$FA" --settings "$FA/.claude/settings.json")
    assert_eq "allow.sh: ASCII 以外の文字を含む exclude を refuse にする [$value]" refuse "$(fault_field "$output" result)"
done

# 判定の関数が結果を入れずに戻ったときは refuse にする。判定の関数を、何もしない形に差し替えた写しで確かめる。
FAULT_NO_VERDICT="$FAULT_WORK/allow-no-verdict"
fault_scripts "$FAULT_NO_VERDICT"
sed 's/^main "\$@"$/judge_machlookup() { :; }\
main "$@"/' "$FAULT_PLAIN/allow.sh" > "$FAULT_NO_VERDICT/allow.sh"
grep -q '^judge_machlookup() { :; }$' "$FAULT_NO_VERDICT/allow.sh" || fail "失敗の検査: judge_machlookup を差し替えられない"
output=$("$TEST_SHELL" "$FAULT_NO_VERDICT/allow.sh" check machlookup com.apple.trustd.agent --home "$FA" --settings "$FA/.claude/settings.json")
assert_eq "allow.sh: 判定の関数が結果を入れなければ refuse にする" refuse "$(fault_field "$output" result)"

# ホームかその実体のパスに ASCII 以外の文字（0x80 以上のバイト）があれば、保護対象に重なるかを確かめられない
# ため、パスの種類はすべて refuse にする（lib.sh の sa_lower の説明）。保護対象に追加したパスも同じである。
fault_ascii_home() {
    mkdir -p "$FAULT_WORK/$1/.claude"
    printf '%s\n' '{}' > "$FAULT_WORK/$1/.claude/settings.json"
    printf '%s' "$FAULT_WORK/$1"
}
NFC_AHOME=$(fault_ascii_home "ahome-é")
NFD_AHOME=$(fault_ascii_home "$(printf 'ahome-e\314\201')")
ln -s "$NFC_AHOME" "$FAULT_WORK/ahome-link"
for kind in dir read write; do
    while IFS='|' read -r label home extra; do
        [ -n "$label" ] || continue
        output=$(SANDBOX_ALLOW_EXTRA_PROTECTED=$extra "$TEST_SHELL" "$FAULT_PLAIN/allow.sh" check "$kind" /opt/zz \
            --home "$home" --settings "$home/.claude/settings.json")
        assert_eq "allow.sh: $label なら $kind を refuse にする" refuse "$(fault_field "$output" result)"
        assert_contains "allow.sh: $label なら、確かめられないことを理由に示す [$kind]" "$(fault_field "$output" reason)" "outside printable ASCII"
    done <<LIST
ホームが ASCII 以外の文字（NFC の é）を含む|$NFC_AHOME|
ホームが ASCII 以外の文字（NFD の é）を含む|$NFD_AHOME|
ホームは ASCII だけで、実体が ASCII 以外の文字を含む|$FAULT_WORK/ahome-link|
保護対象に追加したパスが ASCII 以外の文字を含む|$FA|Été
LIST
    case $kind in
        dir) expected=confirm ;;
        *) expected=ok ;;
    esac
    output=$("$TEST_SHELL" "$FAULT_PLAIN/allow.sh" check "$kind" /opt/zz --home "$FA" --settings "$FA/.claude/settings.json")
    assert_eq "allow.sh: ASCII だけのホームなら、ほかのパスの $kind は $expected にする" "$expected" "$(fault_field "$output" result)"
done
