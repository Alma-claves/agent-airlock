# skills/sandbox-allow/scripts/deny-prompt-hook.sh とその登録を検査する。tests/run.sh から読み込まれる。

PROMPT_HOOK=skills/sandbox-allow/scripts/deny-prompt-hook.sh

prompt_run() {
    printf '%s' "$1" | "$TEST_SHELL" "$PROMPT_HOOK"
}

prompt_request() {
    jq -cn --arg mode "$1" --arg tool "${2:-Bash}" \
        '{hook_event_name: "PermissionRequest", permission_mode: $mode, tool_name: $tool, tool_input: {command: "echo ok"}}'
}

output=$(prompt_run "$(prompt_request auto)")
assert_eq "問いのフック: イベント名を返す" PermissionRequest "$(printf '%s' "$output" | jq -r .hookSpecificOutput.hookEventName)"
assert_eq "問いのフック: 自動承認のモードの Bash の問いを拒否する" deny "$(printf '%s' "$output" | jq -r .hookSpecificOutput.decision.behavior)"

message=$(printf '%s' "$output" | jq -r .hookSpecificOutput.decision.message)
assert_eq "問いのフック: 拒否の文を短い決まった文にする" "Denied instead of showing an approval prompt. Rewrite the command as described in the rules under \"Commands that are denied\", or give the user one line to run with !." "$message"
assert_contains "問いのフック: ルールの節を示す" "$message" "under \"Commands that are denied\""
assert_contains "問いのフック: 利用者の実行を案内する" "$message" "one line to run with !"
assert_not_contains "問いのフック: 提案がなければ判定しない" "$message" "were judged"
assert_contains "ルール: 拒否の文が示す節がある" "$(cat rules/sandbox.md)" "### Commands that are denied"
fallback=$(sed -n "s/^FALLBACK_DENY='\(.*\)'\$/\1/p" "$PROMPT_HOOK")
assert_eq "問いのフック: 固定の文も拒否する" deny "$(printf '%s' "$fallback" | jq -r .hookSpecificOutput.decision.behavior)"
assert_contains "問いのフック: 固定の文もルールの節を示す" "$(printf '%s' "$fallback" | jq -r .hookSpecificOutput.decision.message)" "under \"Commands that are denied\""
assert_contains "問いのフック: 固定の文は組み立てられなかったと示す" "$fallback" "could not be built"

for mode in default acceptEdits plan dontAsk bypassPermissions; do
    assert_empty "問いのフック: $mode では何もしない" "$(prompt_run "$(prompt_request "$mode")")"
done

assert_empty "問いのフック: ほかのツールは無視する" "$(prompt_run "$(prompt_request auto Edit)")"
assert_empty "問いのフック: モードがなければ何もしない" "$(prompt_run '{"tool_name":"Bash"}')"

for input in '{broken' '' '[]' 'null'; do
    output=$(prompt_run "$input" 2>&1)
    status=$?
    assert_empty "問いのフック: 不正な入力では何も出さない [$input]" "$output"
    assert_eq "問いのフック: 不正な入力でも成功する [$input]" 0 "$status"
done

assert_eq "base.json: 問いのフックを Bash に登録する" Bash "$(jq -r '.hooks.PermissionRequest[0].matcher' config/base.json)"
assert_contains "base.json: 問いのフックのスクリプトを指す" "$(jq -r '.hooks.PermissionRequest[0].hooks[0].command' config/base.json)" "scripts/deny-prompt-hook.sh"

# Claude Code が提案したディレクトリの追加を allow.sh check dir で判定する。
PROMPT_HOME=$(mktemp -d "${TMPDIR:-/tmp}/prompt-test.XXXXXX")
prompt_suggested() {
    jq -cn --arg home "$PROMPT_HOME" '{tool_name: "Bash", permission_mode: "auto", tool_input: {command: "sh x"},
        permission_suggestions: [
          {type: "addDirectories", directories: [($home + "/.claude/skills/a/scripts"), "/opt/shared"], destination: "session"},
          {type: "addRules", rules: [{toolName: "Bash", ruleContent: "sh x"}], behavior: "allow", destination: "localSettings"}]}' \
        | HOME=$PROMPT_HOME "$TEST_SHELL" "$PROMPT_HOOK"
}
output=$(prompt_suggested)
message=$(printf '%s' "$output" | jq -r .hookSpecificOutput.decision.message)
assert_eq "問いのフック: 提案があっても拒否する" deny "$(printf '%s' "$output" | jq -r .hookSpecificOutput.decision.behavior)"
assert_contains "問いのフック: Claude Code の設定のディレクトリは refuse と示す" "$message" "/.claude/skills/a/scripts: refuse"
assert_contains "問いのフック: ほかのディレクトリは confirm と示す" "$message" "dir /opt/shared: confirm"
output=$(jq -cn '{tool_name: "Bash", permission_mode: "auto", tool_input: {command: "sh x"},
    permission_suggestions: [{type: "addDirectories", directories: ["/opt/d1", "/opt/d2", "/opt/d3", "/opt/d4"]}]}' \
    | HOME=$PROMPT_HOME "$TEST_SHELL" "$PROMPT_HOOK" | jq -r .hookSpecificOutput.decision.message)
assert_contains "問いのフック: 3 件目までは判定する" "$output" "dir /opt/d3:"
assert_not_contains "問いのフック: 判定は 3 件までにする" "$output" "/opt/d4"
assert_contains "問いのフック: 判定しなかった提案の数を示す" "$output" "1 more suggestion(s) not judged (limit: 3)."
output=$(printf '%s' '{"tool_name":"Bash","permission_mode":"auto","permission_suggestions":"broken"}' | "$TEST_SHELL" "$PROMPT_HOOK")
assert_eq "問いのフック: 提案の形が不正でも拒否する" deny "$(printf '%s' "$output" | jq -r .hookSpecificOutput.decision.behavior)"
rm -rf "$PROMPT_HOME"

# 判定に使うファイルがなくても、拒否は返す。
LONE_DIR=$(mktemp -d "${TMPDIR:-/tmp}/prompt-lone.XXXXXX")
cp "$PROMPT_HOOK" "$LONE_DIR/"
output=$(prompt_request auto | "$TEST_SHELL" "$LONE_DIR/deny-prompt-hook.sh")
assert_eq "問いのフック: lib.sh がなくても拒否する" deny "$(printf '%s' "$output" | jq -r .hookSpecificOutput.decision.behavior)"
cp skills/sandbox-allow/scripts/detect-hook.sh "$LONE_DIR/"
context=$(jq -cn '{hook_event_name: "PostToolUseFailure", tool_name: "Bash", tool_input: {command: "true"}, error: "Operation not permitted"}' \
    | "$TEST_SHELL" "$LONE_DIR/detect-hook.sh" | jq -r .hookSpecificOutput.additionalContext)
assert_contains "フック: lib.sh がなくても案内する" "$context" "sandbox-allow"
rm -rf "$LONE_DIR"

# スキルが同梱するスクリプトの単純な呼び出しだけを許可する。
SKILL_HOME=$(mktemp -d "${TMPDIR:-/tmp}/skill-home.XXXXXX")
SKILL_HOME=$(CDPATH='' cd -P -- "$SKILL_HOME" && pwd -P)
mkdir -p "$SKILL_HOME/.claude/skills/demo/scripts/sub" "$SKILL_HOME/work/sub" "$SKILL_HOME/elsewhere/scripts" \
    "$SKILL_HOME/managed/managed-settings.d"
: > "$SKILL_HOME/.claude/skills/demo/scripts/run.sh"
: > "$SKILL_HOME/.claude/skills/demo/scripts/sub/tool.py"
: > "$SKILL_HOME/elsewhere/scripts/run.sh"
ln -s "$SKILL_HOME/elsewhere" "$SKILL_HOME/.claude/skills/linked"
# ~/.claude/skills への書き込みを拒否する規則（許可の条件の 1 つ）。ユーザー設定に書く設定には、形を壊さずに
# 足せるときは必ず足す（SKILL_DENY_MERGE）。各テストが、確かめたい理由だけで拒否になるようにするためである。
# テストのための管理設定（SANDBOX_ALLOW_EXTRA_MANAGED_DIR）の規則は、条件に数えないため、そこには置かない。
SKILL_DENY='{"sandbox":{"filesystem":{"denyWrite":["~/.claude/skills"]}},"permissions":{"deny":["Edit(~/.claude/skills/**)"]}}'
SKILL_DENY_MERGE='
  if type == "object" and ((.sandbox // {}) | type == "object") and ((.sandbox.filesystem // {}) | type == "object")
     and ((.permissions // {}) | type == "object") and ((.sandbox.filesystem.denyWrite // []) | type == "array")
     and ((.permissions.deny // []) | type == "array")
  then .sandbox.filesystem.denyWrite += ["~/.claude/skills"] | .permissions.deny += ["Edit(~/.claude/skills/**)"]
  else . end'
# 第 1 引数の設定に拒否の規則を足して、第 2 引数のファイルに書く。JSON として読めなければ、そのまま書く。
skill_write_with_deny() {
    printf '%s\n' "$1" | jq -c "$SKILL_DENY_MERGE" > "$2" 2>/dev/null || printf '%s\n' "$1" > "$2"
}
SKILL_OK='{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false,"excludedCommands":["gh pr view *"]}}'
skill_settings() {
    skill_write_with_deny "$1" "$SKILL_HOME/.claude/settings.json"
}
# 第 1 引数はコマンド、第 2 引数は cwd、第 3 引数はプロジェクトの根、第 4 引数は HOME である。
# SKILL_EXTRA は tool_input に加えるものである。
SKILL_EXTRA='{}'
skill_request() {
    jq -cn --arg command "$1" --arg cwd "${2-$SKILL_HOME/work}" --argjson extra "$SKILL_EXTRA" \
        '{tool_name: "Bash", permission_mode: "auto", cwd: $cwd, tool_input: ({command: $command} + $extra)}'
}
skill_behavior() {
    skill_request "$@" | HOME=${4:-$SKILL_HOME} CLAUDE_PROJECT_DIR=${3-$SKILL_HOME/work} \
        SANDBOX_ALLOW_EXTRA_MANAGED_DIR=$SKILL_HOME/managed "$TEST_SHELL" "$PROMPT_HOOK" \
        | jq -r .hookSpecificOutput.decision.behavior
}
SKILL_SCRIPT="$SKILL_HOME/.claude/skills/demo/scripts/run.sh"
skill_settings "$SKILL_OK"

while IFS='|' read -r label command; do
    [ -n "$label" ] || continue
    assert_eq "問いのフック: スキルのスクリプトを許可する [$label]" allow "$(skill_behavior "$command")"
done <<LIST
sh と ~ の形|sh ~/.claude/skills/demo/scripts/run.sh check domain example.com
絶対パス|sh $SKILL_SCRIPT
bash と引用符つきの引数|bash ~/.claude/skills/demo/scripts/run.sh --reason 'a b'
python3 と下のフォルダ|python3 ~/.claude/skills/demo/scripts/sub/tool.py candidates
LIST
assert_eq "問いのフック: スキルのスクリプトを許可する [前後の空白]" allow \
    "$(skill_behavior "$(printf '  \t%s \t ' 'sh ~/.claude/skills/demo/scripts/run.sh')")"

while IFS='|' read -r label command; do
    [ -n "$label" ] || continue
    assert_eq "問いのフック: スキルのスクリプトでも拒否する [$label]" deny "$(skill_behavior "$command")"
done <<LIST
;|sh ~/.claude/skills/demo/scripts/run.sh; rm -rf ~
&&|sh ~/.claude/skills/demo/scripts/run.sh && rm x
パイプ|sh ~/.claude/skills/demo/scripts/run.sh | sh
リダイレクト|sh ~/.claude/skills/demo/scripts/run.sh > ~/.zshrc
コマンド置換|sh ~/.claude/skills/demo/scripts/run.sh \$(cat x)
バッククォート|sh ~/.claude/skills/demo/scripts/run.sh \`id\`
変数|sh ~/.claude/skills/demo/scripts/run.sh \$HOME
ワイルドカード|sh ~/.claude/skills/demo/scripts/run.sh *
バックスラッシュ|sh ~/.claude/skills/demo/scripts/run.sh a\\b
-c|sh -c ~/.claude/skills/demo/scripts/run.sh
オプションが先|bash -x ~/.claude/skills/demo/scripts/run.sh
ほかのインタープリタ|node ~/.claude/skills/demo/scripts/run.sh
環境変数の指定|X=1 sh ~/.claude/skills/demo/scripts/run.sh
scripts の外|sh ~/.claude/skills/demo/run.sh
..|sh ~/.claude/skills/demo/scripts/../../../../elsewhere/scripts/run.sh
.|sh ~/.claude/skills/demo/./scripts/run.sh
ないファイル|sh ~/.claude/skills/demo/scripts/missing.sh
フォルダ|sh ~/.claude/skills/demo/scripts/sub
シンボリックリンク|sh ~/.claude/skills/linked/scripts/run.sh
引用符で囲んだパス|sh '~/.claude/skills/demo/scripts/run.sh'
LIST

newline_command=$(printf 'sh ~/.claude/skills/demo/scripts/run.sh\nrm -rf ~')
assert_eq "問いのフック: スキルのスクリプトでも拒否する [改行]" deny "$(skill_behavior "$newline_command")"

# サンドボックスの外で動かす指定は、false と明示されているか、ないときだけ許可する。
SKILL_EXTRA='{"dangerouslyDisableSandbox":false}'
assert_eq "問いのフック: dangerouslyDisableSandbox が false なら許可する" allow "$(skill_behavior "sh $SKILL_SCRIPT")"
for value in true null '"false"' 0 '{}'; do
    SKILL_EXTRA="{\"dangerouslyDisableSandbox\":$value}"
    assert_eq "問いのフック: dangerouslyDisableSandbox が $value なら拒否する" deny "$(skill_behavior "sh $SKILL_SCRIPT")"
done
SKILL_EXTRA='{}'

while IFS='|' read -r label settings; do
    [ -n "$label" ] || continue
    skill_settings "$settings"
    assert_eq "問いのフック: ユーザー設定で拒否する [$label]" deny "$(skill_behavior "sh $SKILL_SCRIPT")"
done <<'LIST'
サンドボックスが無効|{"sandbox":{"enabled":false,"failIfUnavailable":true,"allowUnsandboxedCommands":false}}
サンドボックスの有効が確かめられない|{"sandbox":{"failIfUnavailable":true,"allowUnsandboxedCommands":false}}
allowUnsandboxedCommands が true|{"sandbox":{"enabled":true,"allowUnsandboxedCommands":true}}
allowUnsandboxedCommands がない（既定は true）|{"sandbox":{"enabled":true}}
excludedCommands に一致しうる|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false,"excludedCommands":["sh *"]}}
excludedCommands の旧い形に一致しうる|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false,"excludedCommands":["sh:*"]}}
excludedCommands が配列でない|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false,"excludedCommands":"sh *"}}
追加したディレクトリの中|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false},"permissions":{"additionalDirectories":["~/.claude/skills"]}}
追加したディレクトリが $HOME の形|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false},"permissions":{"additionalDirectories":["$HOME/.claude/skills"]}}
追加したディレクトリが ${HOME} の形|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false},"permissions":{"additionalDirectories":["${HOME}/.claude/skills"]}}
追加したディレクトリが %HOME% の形|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false},"permissions":{"additionalDirectories":["%HOME%/.claude/skills"]}}
追加したディレクトリがバッククォート|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false},"permissions":{"additionalDirectories":["`echo ~`/.claude/skills"]}}
追加したディレクトリの先頭の空白|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false},"permissions":{"additionalDirectories":[" ~/.claude/skills"]}}
追加したディレクトリのバックスラッシュ|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false},"permissions":{"additionalDirectories":["~/.claude/skills/de\\mo"]}}
追加したディレクトリの ~ を作業ディレクトリからの相対パスとしても読む|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false},"permissions":{"additionalDirectories":["~/../../.claude/skills"]}}
追加したディレクトリの大文字と小文字だけが違う形|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false},"permissions":{"additionalDirectories":["~/.claude/Skills"]}}
追加したディレクトリが ~名前 の形|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false},"permissions":{"additionalDirectories":["~nobody/x"]}}
failIfUnavailable がない|{"sandbox":{"enabled":true,"allowUnsandboxedCommands":false}}
failIfUnavailable が false|{"sandbox":{"enabled":true,"failIfUnavailable":false,"allowUnsandboxedCommands":false}}
読めない|not json
LIST
skill_settings '{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false},"permissions":{"additionalDirectories":["~/.claude/skills/other", "/opt/shared"]}}'
assert_eq "問いのフック: 追加したディレクトリがスクリプトを含まなければ許可する" allow "$(skill_behavior "sh $SKILL_SCRIPT")"
rm -f "$SKILL_HOME/.claude/settings.json"
assert_eq "問いのフック: ユーザー設定がなければ拒否する" deny "$(skill_behavior "sh $SKILL_SCRIPT")"

skill_settings "$SKILL_OK"
assert_eq "問いのフック: excludedCommands の旧い形に一致しなければ許可する" allow \
    "$(skill_settings '{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false,"excludedCommands":["gh:*"]}}'; skill_behavior "sh $SKILL_SCRIPT")"
skill_settings '{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false,"excludedCommands":["python3:*"]}}'
assert_eq "問いのフック: excludedCommands の python3:* に一致しうるなら拒否する" deny \
    "$(skill_behavior "python3 ~/.claude/skills/demo/scripts/sub/tool.py candidates")"

# 相対パスの追加ディレクトリは、作業ディレクトリとプロジェクトの根のそれぞれを基準にする。
# 基準ごとに、片方の基準でだけスクリプトを含む形にする。
skill_settings "$SKILL_OK"
assert_eq "問いのフック: 作業ディレクトリが根の下でも、ほかの条件を満たせば許可する" allow \
    "$(skill_behavior "sh $SKILL_SCRIPT" "$SKILL_HOME/work/sub" "$SKILL_HOME/work")"
assert_eq "問いのフック: プロジェクトの根が作業ディレクトリの下でも、ほかの条件を満たせば許可する" allow \
    "$(skill_behavior "sh $SKILL_SCRIPT" "$SKILL_HOME/work" "$SKILL_HOME/work/sub")"
skill_settings '{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false},"permissions":{"additionalDirectories":["../.claude/skills"]}}'
assert_eq "問いのフック: 相対パスの追加ディレクトリはプロジェクトの根を基準にする" deny \
    "$(skill_behavior "sh $SKILL_SCRIPT" "$SKILL_HOME/work/sub" "$SKILL_HOME/work")"
assert_eq "問いのフック: 相対パスの追加ディレクトリは作業ディレクトリを基準にする" deny \
    "$(skill_behavior "sh $SKILL_SCRIPT" "$SKILL_HOME/work" "$SKILL_HOME/work/sub")"

skill_settings "$SKILL_OK"
assert_eq "問いのフック: 作業ディレクトリの中なら拒否する" deny "$(skill_behavior "sh $SKILL_SCRIPT" "$SKILL_HOME/.claude")"
assert_eq "問いのフック: プロジェクトの根の中なら拒否する" deny "$(skill_behavior "sh $SKILL_SCRIPT" "$SKILL_HOME/work" "$SKILL_HOME")"
# / はすべての絶対パスを含む（sa_is_within の / の扱い）。cwd に / を渡すのは、このテストだけにする。
assert_eq "問いのフック: 作業ディレクトリが / なら拒否する" deny "$(skill_behavior "sh $SKILL_SCRIPT" "/")"
assert_eq "問いのフック: cwd がなければ拒否する" deny \
    "$(jq -cn --arg command "sh $SKILL_SCRIPT" '{tool_name: "Bash", permission_mode: "auto", tool_input: {command: $command}}' \
        | HOME=$SKILL_HOME CLAUDE_PROJECT_DIR=$SKILL_HOME/work "$TEST_SHELL" "$PROMPT_HOOK" | jq -r .hookSpecificOutput.decision.behavior)"
assert_eq "問いのフック: cwd が絶対パスでなければ拒否する" deny "$(skill_behavior "sh $SKILL_SCRIPT" "work")"
assert_eq "問いのフック: プロジェクトの根が分からなければ拒否する" deny "$(skill_behavior "sh $SKILL_SCRIPT" "$SKILL_HOME/work" "")"
assert_eq "問いのフック: プロジェクトの根が絶対パスでなければ拒否する" deny "$(skill_behavior "sh $SKILL_SCRIPT" "$SKILL_HOME/work" "work")"
skill_config_dir() {
    skill_request "sh $SKILL_SCRIPT" | HOME=$SKILL_HOME CLAUDE_PROJECT_DIR=$SKILL_HOME/work CLAUDE_CONFIG_DIR=$1 \
        SANDBOX_ALLOW_EXTRA_MANAGED_DIR=$SKILL_HOME/managed "$TEST_SHELL" "$PROMPT_HOOK" | jq -r .hookSpecificOutput.decision.behavior
}
assert_eq "問いのフック: CLAUDE_CONFIG_DIR がほかの場所なら拒否する" deny "$(skill_config_dir "$SKILL_HOME/other")"
assert_eq "問いのフック: CLAUDE_CONFIG_DIR が ~/.claude なら許可する" allow "$(skill_config_dir "$SKILL_HOME/.claude")"
assert_eq "問いのフック: CLAUDE_CONFIG_DIR が末尾の / や .. を含む ~/.claude でも許可する" allow \
    "$(skill_config_dir "$SKILL_HOME/work/../.claude/")"

# 書き込みを許可した場所（sandbox.filesystem.allowWrite と、ファイルを書き換えるツールの許可の規則）が
# スクリプトを含みうるなら拒否する。ほかのスキルだけを指す値なら許可する。
mkdir -p "$SKILL_HOME/.claude/skills/other/scripts"
skill_write_settings() {
    jq -cn --argjson write "$1" --argjson allow "$2" \
        '{sandbox: {enabled: true, failIfUnavailable: true, allowUnsandboxedCommands: false, filesystem: {allowWrite: $write}},
          permissions: {allow: $allow}}' | jq -c "$SKILL_DENY_MERGE" > "$SKILL_HOME/.claude/settings.json"
}
while IFS='|' read -r label write allow expected; do
    [ -n "$label" ] || continue
    skill_write_settings "$write" "$allow"
    assert_eq "問いのフック: 書き込みを許可した場所 [$label]" "$expected" "$(skill_behavior "sh $SKILL_SCRIPT")"
done <<LIST
allowWrite がない|[]|[]|allow
allowWrite が ~/.claude/skills|["~/.claude/skills"]|[]|deny
allowWrite が親の ~/.claude|["~/.claude"]|[]|deny
allowWrite が ~|["~"]|[]|deny
allowWrite が ~/|["~/"]|[]|deny
allowWrite がそのスキル|["~/.claude/skills/demo"]|[]|deny
allowWrite がそのスクリプト|["~/.claude/skills/demo/scripts/run.sh"]|[]|deny
allowWrite が末尾の / つき|["~/.claude/skills/"]|[]|deny
allowWrite が絶対パス|["$SKILL_HOME/.claude/skills/demo"]|[]|deny
allowWrite が // の絶対パス|["/$SKILL_HOME/.claude"]|[]|deny
allowWrite が /|["/"]|[]|deny
allowWrite がユーザー設定からの相対パス|["skills"]|[]|deny
allowWrite が ./ の相対パス|["./skills/demo"]|[]|deny
allowWrite がプロジェクトからの相対パス|["../.claude/skills"]|[]|deny
allowWrite のワイルドカード|["~/.claude/skills/*/scripts"]|[]|deny
allowWrite の末尾の /**|["~/.claude/skills/demo/**"]|[]|deny
allowWrite のワイルドカードの後の ..|["/opt/*/../..$SKILL_HOME"]|[]|deny
allowWrite の / をユーザー設定からのパスとしても読む|["/skills"]|[]|deny
allowWrite が \$HOME の形|["\$HOME/.claude/skills"]|[]|deny
allowWrite が \${HOME} の形（{ をワイルドカードとして拒否する）|["\${HOME}/.claude/skills"]|[]|deny
allowWrite が %HOME% の形|["%HOME%/.claude/skills"]|[]|deny
allowWrite がバッククォート|["\`echo ~\`/.claude/skills"]|[]|deny
allowWrite のバックスラッシュ|["~/.claude/skills/de\\\\mo"]|[]|deny
allowWrite のブレース|["~/.claude/skills/d{emo,}"]|[]|deny
allowWrite の先頭の空白|[" ~/.claude/skills"]|[]|deny
allowWrite の末尾の空白|["~/.claude/skills/demo "]|[]|deny
allowWrite がスクリプトの大文字と小文字だけが違う形|["~/.claude/skills/demo/scripts/RUN.sh"]|[]|deny
allowWrite がフォルダの大文字と小文字だけが違う形|["~/.claude/SKILLS/demo"]|[]|deny
allowWrite がほかのスキル|["~/.claude/skills/other"]|[]|allow
allowWrite がほかのスキルのワイルドカード|["~/.claude/skills/other/**"]|[]|allow
allowWrite がホームの外|["/opt/cache", "~/.cache"]|[]|allow
allowWrite が /System/Volumes/Data の下（同じ場所を違う書き方で指しうる）|["/System/Volumes/Data/opt/cache"]|[]|deny
Edit がない|[]|["Read(~/.claude/**)", "Bash(git status)"]|allow
Edit のパターンがない|[]|["Edit"]|deny
Write のパターンがない|[]|["Write"]|deny
Edit(*)|[]|["Edit(*)"]|deny
Edit(**)|[]|["Edit(**)"]|deny
Edit の空のパターン|[]|["Edit()"]|deny
Edit が ~/.claude/skills|[]|["Edit(~/.claude/skills/**)"]|deny
Edit が親の ~/.claude|[]|["Edit(~/.claude/**)"]|deny
Edit が ~|[]|["Edit(~)"]|deny
Edit がそのスキル|[]|["Edit(~/.claude/skills/demo/**)"]|deny
Edit がそのスクリプト|[]|["Edit(~/.claude/skills/demo/scripts/run.sh)"]|deny
Write がそのスキル|[]|["Write(~/.claude/skills/demo/**)"]|deny
MultiEdit がそのスキル|[]|["MultiEdit(~/.claude/skills/demo/**)"]|deny
NotebookEdit がそのスキル|[]|["NotebookEdit(~/.claude/skills/demo/**)"]|deny
Edit が // の絶対パス|[]|["Edit(/$SKILL_HOME/.claude/skills/**)"]|deny
Edit がユーザー設定からの / のパス|[]|["Edit(/skills/**)"]|deny
Edit が作業ディレクトリからの相対パス|[]|["Edit(../.claude/skills/**)"]|deny
Edit の途中のワイルドカード|[]|["Edit(~/.claude/*/demo/**)"]|deny
Edit のワイルドカードの後の ..|[]|["Edit(~/x/**/../../.claude/**)"]|deny
Edit の否定|[]|["Edit(!~/.claude/skills/other/**)"]|deny
Edit のバックスラッシュ|[]|["Edit(~/.claude/skills/de\\\\mo/**)"]|deny
Edit の / を絶対パスとしても読む|[]|["Edit($SKILL_HOME/.claude/skills/**)"]|deny
Edit が \$HOME の形|[]|["Edit(\$HOME/.claude/skills/**)"]|deny
Edit が \${HOME} の形（{ をワイルドカードとして拒否する）|[]|["Edit(\${HOME}/.claude/skills/**)"]|deny
Edit が %HOME% の形|[]|["Edit(%HOME%/.claude/skills/**)"]|deny
Edit がバッククォート|[]|["Edit(\`echo ~\`/.claude/skills/**)"]|deny
Edit のブレース|[]|["Edit(~/.claude/skills/d{emo,}/**)"]|deny
Edit の先頭の空白|[]|["Edit( ~/.claude/skills/**)"]|deny
Edit の末尾の空白|[]|["Edit(~/.claude/skills/demo )"]|deny
規則の先頭の空白|[]|[" Edit(~/.claude/skills/**)"]|deny
規則の先頭のタブ|[]|["\tEdit(~/.claude/skills/**)"]|deny
規則の先頭の空白（取り出せないため、ほかのスキルでも拒否する）|[]|[" Edit(~/.claude/skills/other/**)"]|deny
規則のツールの名前が小文字|[]|["edit(~/.claude/skills/**)"]|deny
規則のツールの名前に大文字が混じる|[]|["eDiT(~/.claude/skills/demo/**)"]|deny
規則の Write の名前に大文字が混じる|[]|["wRITE(~/.claude/skills/demo/**)"]|deny
小文字のツールの名前の規則がほかのスキル|[]|["edit(~/.claude/skills/other/**)"]|allow
Edit の形が不正|[]|["Edit(~/.claude/skills/other/**"]|deny
Edit がフォルダの大文字と小文字だけが違う形|[]|["Edit(~/.Claude/Skills/demo/**)"]|deny
Edit がほかのスキル|[]|["Edit(~/.claude/skills/other/**)"]|allow
Edit が作業ディレクトリの中|[]|["Edit(src/**)", "Edit(./docs/**)", "Edit(*.md)"]|allow
Edit がホームの外|[]|["Edit(//opt/cache/**)"]|allow
LIST
while IFS='|' read -r label settings; do
    [ -n "$label" ] || continue
    skill_write_with_deny "$settings" "$SKILL_HOME/.claude/settings.json"
    assert_eq "問いのフック: 書き込みの許可の値の形が不正なら拒否する [$label]" deny "$(skill_behavior "sh $SKILL_SCRIPT")"
done <<'LIST'
allowWrite が文字列|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false,"filesystem":{"allowWrite":"/opt"}}}
allowWrite に文字列でない要素|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false,"filesystem":{"allowWrite":[1]}}}
permissions.allow が文字列|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false},"permissions":{"allow":"Edit"}}
allowWrite がオブジェクト|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false,"filesystem":{"allowWrite":{"a":"/opt"}}}}
permissions.allow がオブジェクト|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false},"permissions":{"allow":{"a":"Bash(ls)"}}}
permissions.allow に文字列でない要素|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false},"permissions":{"allow":[{"Edit":"x"}]}}
LIST
# filesystem がオブジェクトでない形は、同じファイルに拒否の規則を足せない。拒否の規則はユーザー設定に置き、
# 形の崩れた値はプロジェクトの設定に置いて、形の検査だけで拒否になることを確かめる。
skill_settings "$SKILL_OK"
mkdir -p "$SKILL_HOME/work/.claude"
printf '%s\n' '{"sandbox":{"filesystem":[]}}' > "$SKILL_HOME/work/.claude/settings.json"
assert_eq "問いのフック: 書き込みの許可の値の形が不正なら拒否する [プロジェクトの filesystem がオブジェクトでない]" deny \
    "$(skill_behavior "sh $SKILL_SCRIPT")"
rm -f "$SKILL_HOME/work/.claude/settings.json"
assert_eq "問いのフック: 形の崩れたプロジェクトの設定を消せば許可する" allow "$(skill_behavior "sh $SKILL_SCRIPT")"
# 相対パスの基準（プロジェクトの根と作業ディレクトリ）を、1 つずつ確かめる。値は、~/.claude と絶対パスを
# 基準にするとスクリプトを含まない（ホームの親の .claude を指す）。作業ディレクトリとプロジェクトの根に
# 違う値を渡し、1 つ目の組は根の基準でだけ、2 つ目の組は作業ディレクトリの基準でだけスクリプトを含む。
# 両方に同じ値を渡すと、どの基準でも含まないため許可する。
while IFS='|' read -r label write allow; do
    [ -n "$label" ] || continue
    skill_write_settings "$write" "$allow"
    assert_eq "問いのフック: プロジェクトの根を基準にして拒否する [$label]" deny \
        "$(skill_behavior "sh $SKILL_SCRIPT" "$SKILL_HOME/work" "$SKILL_HOME/work/sub")"
    assert_eq "問いのフック: 作業ディレクトリを基準にして拒否する [$label]" deny \
        "$(skill_behavior "sh $SKILL_SCRIPT" "$SKILL_HOME/work/sub" "$SKILL_HOME/work")"
    assert_eq "問いのフック: どの基準でもスクリプトを含まなければ許可する [$label]" allow \
        "$(skill_behavior "sh $SKILL_SCRIPT" "$SKILL_HOME/work" "$SKILL_HOME/work")"
done <<'LIST'
allowWrite の相対パス|["../../.claude/skills"]|[]
allowWrite の ./ の相対パス|["./../../.claude/skills"]|[]
allowWrite の / のパス|["/../../.claude/skills"]|[]
Edit の相対パス|[]|["Edit(../../.claude/skills/**)"]
Edit の ./ の相対パス|[]|["Edit(./../../.claude/skills/**)"]
Edit の / のパス|[]|["Edit(/../../.claude/skills/**)"]
LIST
# プロジェクトの設定の規則も見る。値は、作業ディレクトリ（work/sub）を基準にしたときだけスクリプトを含む。
skill_settings "$SKILL_OK"
mkdir -p "$SKILL_HOME/work/.claude"
printf '%s\n' '{"sandbox":{"filesystem":{"allowWrite":["../../.claude/skills/demo"]}}}' > "$SKILL_HOME/work/.claude/settings.json"
assert_eq "問いのフック: プロジェクトの allowWrite の相対パスがスクリプトを含むなら拒否する" deny \
    "$(skill_behavior "sh $SKILL_SCRIPT" "$SKILL_HOME/work/sub" "$SKILL_HOME/work")"
printf '%s\n' '{"permissions":{"allow":["Edit(/../../.claude/skills/**)"]}}' > "$SKILL_HOME/work/.claude/settings.json"
assert_eq "問いのフック: プロジェクトの Edit の / のパスがスクリプトを含むなら拒否する" deny \
    "$(skill_behavior "sh $SKILL_SCRIPT" "$SKILL_HOME/work/sub" "$SKILL_HOME/work")"
rm -f "$SKILL_HOME/work/.claude/settings.json"
assert_eq "問いのフック: プロジェクトの設定を消せば許可する" allow \
    "$(skill_behavior "sh $SKILL_SCRIPT" "$SKILL_HOME/work/sub" "$SKILL_HOME/work")"
# シンボリックリンクを通した値は、解決の後でも比べる。
ln -s "$SKILL_HOME/.claude/skills" "$SKILL_HOME/skills-link"
skill_write_settings '["~/skills-link/demo"]' '[]'
assert_eq "問いのフック: シンボリックリンクを通した allowWrite でも拒否する" deny "$(skill_behavior "sh $SKILL_SCRIPT")"
skill_write_settings '[]' '["Edit(~/skills-link/demo/**)"]'
assert_eq "問いのフック: シンボリックリンクを通した Edit の規則でも拒否する" deny "$(skill_behavior "sh $SKILL_SCRIPT")"
# 解決の後の比べも、大文字と小文字を区別しない。解決の前の文字列はスクリプトを含まず、解決の後に
# 大文字と小文字だけが違うパスになる。
skill_write_settings '["~/skills-link/demo/scripts/RUN.sh"]' '[]'
assert_eq "問いのフック: 解決の後に大文字と小文字だけが違うスクリプトになる allowWrite でも拒否する" deny "$(skill_behavior "sh $SKILL_SCRIPT")"
rm -f "$SKILL_HOME/skills-link"
skill_settings "$SKILL_OK"
# スクリプトにハードリンクがあれば、別の名前から中身を書き換えられうるため許可しない。
ln "$SKILL_SCRIPT" "$SKILL_HOME/run-hardlink.sh"
assert_eq "問いのフック: スクリプトにハードリンクがあれば拒否する" deny "$(skill_behavior "sh $SKILL_SCRIPT")"
rm -f "$SKILL_HOME/run-hardlink.sh"
assert_eq "問いのフック: ハードリンクを消せば許可する" allow "$(skill_behavior "sh $SKILL_SCRIPT")"

# プロジェクトの設定は、cd したあとも根から読む。
mkdir -p "$SKILL_HOME/work/.claude"
printf '%s\n' '{"sandbox":{"enabled":false}}' > "$SKILL_HOME/work/.claude/settings.local.json"
assert_eq "問いのフック: プロジェクトの設定で無効なら拒否する" deny "$(skill_behavior "sh $SKILL_SCRIPT")"
assert_eq "問いのフック: サブディレクトリに cd しても根の設定を読む" deny "$(skill_behavior "sh $SKILL_SCRIPT" "$SKILL_HOME/work/sub")"
printf '%s\n' '{"sandbox":{"excludedCommands":["bash ~/.claude/skills/*"]}}' > "$SKILL_HOME/work/.claude/settings.local.json"
assert_eq "問いのフック: プロジェクトの excludedCommands に一致しうるなら拒否する" deny "$(skill_behavior "bash ~/.claude/skills/demo/scripts/run.sh")"
printf '%s\n' '{"sandbox":{"allowUnsandboxedCommands":true}}' > "$SKILL_HOME/work/.claude/settings.local.json"
assert_eq "問いのフック: プロジェクトの設定で allowUnsandboxedCommands が true なら拒否する" deny "$(skill_behavior "sh $SKILL_SCRIPT")"
printf '%s\n' 'not json' > "$SKILL_HOME/work/.claude/settings.local.json"
assert_eq "問いのフック: プロジェクトの設定を読めなければ拒否する" deny "$(skill_behavior "sh $SKILL_SCRIPT")"
rm -f "$SKILL_HOME/work/.claude/settings.local.json"
mkdir -p "$SKILL_HOME/work/sub/.claude"
printf '%s\n' '{"sandbox":{"enabled":false}}' > "$SKILL_HOME/work/sub/.claude/settings.json"
assert_eq "問いのフック: cwd の設定も読む" deny "$(skill_behavior "sh $SKILL_SCRIPT" "$SKILL_HOME/work/sub")"
rm -rf "$SKILL_HOME/work/sub/.claude"
assert_eq "問いのフック: 設定を戻せば許可する" allow "$(skill_behavior "sh $SKILL_SCRIPT")"

# 管理設定に条件を破る値があれば拒否する。
while IFS='|' read -r label file settings; do
    [ -n "$label" ] || continue
    printf '%s\n' "$settings" > "$SKILL_HOME/managed/$file"
    assert_eq "問いのフック: 管理設定で拒否する [$label]" deny "$(skill_behavior "sh $SKILL_SCRIPT")"
    rm -f "$SKILL_HOME/managed/$file"
done <<'LIST'
managed-settings.json の enabled が false|managed-settings.json|{"sandbox":{"enabled":false}}
managed-settings.json の allowUnsandboxedCommands が true|managed-settings.json|{"sandbox":{"allowUnsandboxedCommands":true}}
managed-settings.json の failIfUnavailable が false|managed-settings.json|{"sandbox":{"failIfUnavailable":false}}
managed-settings.d の excludedCommands|managed-settings.d/10-x.json|{"sandbox":{"excludedCommands":["sh *"]}}
managed-settings.d の additionalDirectories|managed-settings.d/20-x.json|{"permissions":{"additionalDirectories":["~/.claude"]}}
managed-settings.d の読めない設定|managed-settings.d/30-x.json|not json
LIST
printf '%s\n' '{"sandbox":{"enabled":true}}' > "$SKILL_HOME/managed/managed-settings.d/40-ok.json"
assert_eq "問いのフック: 管理設定が条件を満たせば許可する" allow "$(skill_behavior "sh $SKILL_SCRIPT")"
# managed-settings.d を読めない、または一覧できないときは、読まない設定が残るため拒否する。
# root は権限によらず読めるため、root では確かめない。
if [ "$(id -u)" != 0 ]; then
    for mode in 000 300 600; do
        chmod "$mode" "$SKILL_HOME/managed/managed-settings.d"
        assert_eq "問いのフック: managed-settings.d の権限が $mode なら拒否する" deny "$(skill_behavior "sh $SKILL_SCRIPT")"
        chmod 755 "$SKILL_HOME/managed/managed-settings.d"
    done
fi
rm -f "$SKILL_HOME/managed/managed-settings.d/40-ok.json"
rmdir "$SKILL_HOME/managed/managed-settings.d"
: > "$SKILL_HOME/managed/managed-settings.d"
assert_eq "問いのフック: managed-settings.d がフォルダでなければ拒否する" deny "$(skill_behavior "sh $SKILL_SCRIPT")"
rm -f "$SKILL_HOME/managed/managed-settings.d"
mkdir "$SKILL_HOME/managed/managed-settings.d"

# HOME がシンボリックリンクの下にあっても、ホームより下にリンクがなければ許可する。
ln -s "$SKILL_HOME" "$SKILL_HOME/../$(basename "$SKILL_HOME")-link"
LINK_HOME="$(dirname "$SKILL_HOME")/$(basename "$SKILL_HOME")-link"
assert_eq "問いのフック: HOME がシンボリックリンクの下でも許可する" allow \
    "$(skill_behavior "sh ~/.claude/skills/demo/scripts/run.sh" "$SKILL_HOME/work" "$SKILL_HOME/work" "$LINK_HOME")"
assert_eq "問いのフック: HOME がシンボリックリンクの下でも、実体の作業ディレクトリの中なら拒否する" deny \
    "$(skill_behavior "sh ~/.claude/skills/demo/scripts/run.sh" "$SKILL_HOME/.claude" "$SKILL_HOME/work" "$LINK_HOME")"
assert_eq "問いのフック: HOME がシンボリックリンクの下でも、リンクの側の作業ディレクトリの中なら拒否する" deny \
    "$(skill_behavior "sh $SKILL_SCRIPT" "$LINK_HOME/.claude" "$SKILL_HOME/work" "$SKILL_HOME")"
rm -f "$LINK_HOME"

# スクリプトか実体のパスに ASCII 以外の文字（0x80 以上のバイト）があれば、ほかの条件を満たしても拒否する。
# 解決の後の比べは ASCII の大文字と小文字だけをそろえ、ASCII 以外の大文字と小文字や Unicode の正規化の違いは
# そろえないためである（lib.sh の sa_lower の説明）。ホームはどれも SKILL_HOME の下に作り、末尾の後始末で消す。
# 第 1 引数はホームのフォルダの名前である。ホームを作り、実体のパスを出力する。
make_skill_home() {
    mkdir -p "$SKILL_HOME/$1/.claude/skills/demo/scripts" "$SKILL_HOME/$1/work"
    : > "$SKILL_HOME/$1/.claude/skills/demo/scripts/run.sh"
    skill_write_with_deny "$SKILL_OK" "$SKILL_HOME/$1/.claude/settings.json"
    CDPATH='' cd -P -- "$SKILL_HOME/$1" && pwd -P
}
# 第 1 引数はホームである。スクリプトを ~ の形で呼び、作業ディレクトリとプロジェクトの根はホームの work とする。
home_behavior() {
    skill_behavior "sh ~/.claude/skills/demo/scripts/run.sh" "$1/work" "$1/work" "$1"
}
NFC_HOME=$(make_skill_home "home-é")
NFD_HOME=$(make_skill_home "$(printf 'home-e\314\201')")
ASCII_HOME=$(make_skill_home home-ascii)
assert_eq "問いのフック: ASCII 以外の文字（NFC の é）を含むホームの下のスクリプトは拒否する" deny "$(home_behavior "$NFC_HOME")"
assert_eq "問いのフック: ASCII 以外の文字（NFD の é）を含むホームの下のスクリプトは拒否する" deny "$(home_behavior "$NFD_HOME")"
# HOME は ASCII だけで、実体が ASCII 以外の文字を含む場所にある。
ln -s "$NFC_HOME" "$SKILL_HOME/ascii-link"
assert_eq "問いのフック: 実体のパスが ASCII 以外の文字を含むスクリプトは拒否する" deny \
    "$(skill_behavior "sh ~/.claude/skills/demo/scripts/run.sh" "$NFC_HOME/work" "$NFC_HOME/work" "$SKILL_HOME/ascii-link")"
assert_eq "問いのフック: ASCII だけのパスなら、ほかの条件を満たせば許可する" allow "$(home_behavior "$ASCII_HOME")"
# ASCII 以外かの判定と小文字にする処理は、外の道具を使わない。以前は tr を使い、tr -d の失敗で「ASCII だけ」に
# 倒れたり、tr 'A-Z' 'a-z' の 2 回目以降の失敗で許可したりした。tr をすべての呼び出しで失敗させる場合と、
# 2 回目以降だけ失敗させる場合の両方で、判定が変わらないことを確かめる（tr を使う形に戻す退行を捕まえる）。
# tr を使う処理の失敗そのものは、tests/test_faults.sh が lib.sh の関数を失敗させて確かめる。
mkdir -p "$SKILL_HOME/fake-bin"
fault_tool "$SKILL_HOME/fake-bin" tr
for from in 1 2; do
    assert_eq "問いのフック: tr が $from 回目から失敗しても、ASCII 以外の文字を含むホームの下のスクリプトは拒否する（tr を使う形に戻す退行を捕まえる）" deny \
        "$(PATH="$SKILL_HOME/fake-bin:$PATH"; export PATH; fault_once "$from" "$FAULT_NEVER" home_behavior "$NFC_HOME")"
    assert_eq "問いのフック: tr が $from 回目から失敗しても、ASCII だけのパスなら許可する（tr を使う形に戻す退行を捕まえる）" allow \
        "$(PATH="$SKILL_HOME/fake-bin:$PATH"; export PATH; fault_once "$from" "$FAULT_NEVER" home_behavior "$ASCII_HOME")"
done
assert_eq "問いのフック: tr を 1 回も呼ばない" 0 "$(PATH="$SKILL_HOME/fake-bin:$PATH"; export PATH; fault_calls home_behavior "$ASCII_HOME")"

# excludedCommands のパターンの最初の語が、インタープリタの名前に一致しうれば拒否する。Claude Code が
# パターンを完全一致で比べるか前方一致で比べるかを確かめていないため、「python3」のような語だけのパターンも、
# 引数のあるコマンドに一致しうるものとして扱う。以前は、パターン全体を完全一致の正規表現にして比べ、許可した。
while IFS='|' read -r label excluded command expected; do
    [ -n "$label" ] || continue
    skill_settings "{\"sandbox\":{\"enabled\":true,\"failIfUnavailable\":true,\"allowUnsandboxedCommands\":false,\"excludedCommands\":$excluded}}"
    assert_eq "問いのフック: excludedCommands の最初の語 [$label]" "$expected" "$(skill_behavior "$command")"
done <<'LIST'
python3 だけ|["python3"]|python3 ~/.claude/skills/demo/scripts/sub/tool.py candidates|deny
sh だけ|["sh"]|sh ~/.claude/skills/demo/scripts/run.sh|deny
bash だけ|["bash"]|bash ~/.claude/skills/demo/scripts/run.sh|deny
ほかの引数のパターン|["sh ~/other"]|sh ~/.claude/skills/demo/scripts/run.sh|deny
大文字と小文字だけが違う|["SH"]|sh ~/.claude/skills/demo/scripts/run.sh|deny
前の空白|["  sh"]|sh ~/.claude/skills/demo/scripts/run.sh|deny
絶対パスの語|["/bin/sh"]|sh ~/.claude/skills/demo/scripts/run.sh|deny
語の中の *|["py*"]|python3 ~/.claude/skills/demo/scripts/sub/tool.py|deny
語の中の ?|["ba?h"]|bash ~/.claude/skills/demo/scripts/run.sh|deny
* だけ|["*"]|sh ~/.claude/skills/demo/scripts/run.sh|deny
[ を含む語|["[s]h"]|sh ~/.claude/skills/demo/scripts/run.sh|deny
空のパターン|[""]|sh ~/.claude/skills/demo/scripts/run.sh|deny
旧い形|["python3:*"]|python3 ~/.claude/skills/demo/scripts/sub/tool.py|deny
ほかのインタープリタの語|["bash"]|sh ~/.claude/skills/demo/scripts/run.sh|allow
ほかの道具の語|["gh pr view *", "shellcheck"]|sh ~/.claude/skills/demo/scripts/run.sh|allow
語の一部だけが同じ|["python3.12"]|python3 ~/.claude/skills/demo/scripts/sub/tool.py|allow
{ を含む語|["{s}h"]|sh ~/.claude/skills/demo/scripts/run.sh|deny
\ を含む語|["s\\h"]|sh ~/.claude/skills/demo/scripts/run.sh|deny
引用符で囲んだ語|["\"sh\" *"]|sh ~/.claude/skills/demo/scripts/run.sh|deny
改行で区切った語|["sh\n*"]|sh ~/.claude/skills/demo/scripts/run.sh|deny
コマンド全体に一致しうる（最初の語は一致しない）|["*run.sh"]|sh ~/.claude/skills/demo/scripts/run.sh|deny
LIST
skill_settings "$SKILL_OK"

# インタープリタは PATH から探されるため、PATH の先頭からインタープリタが見つかるディレクトリまでと、
# インタープリタの実体が、書き換えられる場所（ここでは作業ディレクトリ）にあれば拒否する。以前は、
# スクリプトの場所だけを確かめ、作業ディレクトリに置いた sh も許可した。
mkdir -p "$SKILL_HOME/work/bin" "$SKILL_HOME/work/empty-bin" "$SKILL_HOME/safe-bin" "$SKILL_HOME/link-bin" "$SKILL_HOME/no-sh" \
    "$SKILL_HOME/noexec-bin"
: > "$SKILL_HOME/noexec-bin/sh"
ln -s "$SKILL_HOME/work/empty-bin" "$SKILL_HOME/dir-link"
SYSTEM_SH=$(command -v sh)
printf '#!/bin/sh\nexit 0\n' > "$SKILL_HOME/work/bin/sh"
chmod +x "$SKILL_HOME/work/bin/sh"
cp "$SKILL_HOME/work/bin/sh" "$SKILL_HOME/safe-bin/sh"
ln -s "$SKILL_HOME/work/bin/sh" "$SKILL_HOME/link-bin/sh"
# jq と sh のほかの道具は、元の PATH から探させる。
JQ_DIR=$(command -v jq)
JQ_DIR=${JQ_DIR%/*}
# sh のほかの、フックが使う道具だけを置いたディレクトリ。
mkdir -p "$SKILL_HOME/tools"
for tool in cat find jq readlink; do
    ln -s "$(command -v "$tool")" "$SKILL_HOME/tools/$tool"
done
# 第 1 引数は PATH、第 2 引数はコマンドである。
skill_path_behavior() {
    skill_request "$2" | HOME=$SKILL_HOME CLAUDE_PROJECT_DIR=$SKILL_HOME/work PATH=$1 \
        SANDBOX_ALLOW_EXTRA_MANAGED_DIR=$SKILL_HOME/managed "$TEST_SHELL" "$PROMPT_HOOK" \
        | "$JQ_DIR/jq" -r .hookSpecificOutput.decision.behavior
}
while IFS='|' read -r label path expected; do
    [ -n "$label" ] || continue
    assert_eq "問いのフック: インタープリタの場所 [$label]" "$expected" "$(skill_path_behavior "$path" "sh $SKILL_SCRIPT")"
done <<LIST
作業ディレクトリの sh が先に見つかる|$SKILL_HOME/work/bin:$PATH|deny
見つかる前に作業ディレクトリがある（後から sh を置ける）|$SKILL_HOME/work/empty-bin:$PATH|deny
書き換えられない場所の sh の実体が作業ディレクトリにある|$SKILL_HOME/link-bin:$PATH|deny
相対パスの部分が先にある|bin:$PATH|deny
空の部分がある|:$PATH|deny
sh が見つからない|$SKILL_HOME/no-sh:$SKILL_HOME/tools|deny
書き換えられない場所の sh が先に見つかる|$SKILL_HOME/safe-bin:$PATH|allow
作業ディレクトリが sh の見つかる場所より後にある|${SYSTEM_SH%/*}:$SKILL_HOME/work/bin:$PATH|allow
見つかる場所より後ろの相対パスの部分は調べない|${SYSTEM_SH%/*}:bin:$PATH|allow
実行できない sh は飛ばす|$SKILL_HOME/noexec-bin:$PATH|allow
作業ディレクトリへのシンボリックリンクのディレクトリが先にある|$SKILL_HOME/dir-link:$PATH|deny
末尾の空の部分がある|$PATH:|deny
途中の空の部分がある|${SYSTEM_SH%/*}::$PATH|deny
/System/Volumes/Data の下のディレクトリが先にある|/System/Volumes/Data${SYSTEM_SH%/*}:$PATH|deny
LIST
assert_eq "問いのフック: インタープリタの場所 [制御文字を含む]" deny \
    "$(skill_path_behavior "$(printf '%s\001:%s' "$SKILL_HOME/safe-bin" "$PATH")" "sh $SKILL_SCRIPT")"
# PATH のディレクトリは、作業ディレクトリのほかの書き換えられる場所とも比べる。
mkdir -p "$SKILL_HOME/wbin"
while IFS='|' read -r label settings; do
    [ -n "$label" ] || continue
    skill_settings "$settings"
    assert_eq "問いのフック: インタープリタの場所 [$label]" deny "$(skill_path_behavior "$SKILL_HOME/wbin:$PATH" "sh $SKILL_SCRIPT")"
done <<'LIST'
allowWrite の中のディレクトリが先にある|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false,"filesystem":{"allowWrite":["~/wbin"]}}}
additionalDirectories の中のディレクトリが先にある|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false},"permissions":{"additionalDirectories":["~/wbin"]}}
Edit の規則の中のディレクトリが先にある|{"sandbox":{"enabled":true,"failIfUnavailable":true,"allowUnsandboxedCommands":false},"permissions":{"allow":["Edit(~/wbin/**)"]}}
LIST
skill_settings "$SKILL_OK"
assert_eq "問いのフック: インタープリタの場所 [書き換えられる場所でなければ、同じディレクトリでも許可する]" allow \
    "$(skill_path_behavior "$SKILL_HOME/wbin:$PATH" "sh $SKILL_SCRIPT")"
rmdir "$SKILL_HOME/wbin"
if [ "$(id -u)" != 0 ]; then
    chmod 000 "$SKILL_HOME/no-sh"
    assert_eq "問いのフック: インタープリタの場所 [検索できないディレクトリが先にある]" deny \
        "$(skill_path_behavior "$SKILL_HOME/no-sh:$PATH" "sh $SKILL_SCRIPT")"
    assert_eq "問いのフック: インタープリタの場所 [検索できないディレクトリが見つかる場所より後ろにある]" allow \
        "$(skill_path_behavior "${SYSTEM_SH%/*}:$SKILL_HOME/no-sh:$PATH" "sh $SKILL_SCRIPT")"
    chmod 755 "$SKILL_HOME/no-sh"
fi
# python3 と bash も同じく探す。
mkdir -p "$SKILL_HOME/work/py-bin"
printf '#!/bin/sh\nexit 0\n' > "$SKILL_HOME/work/py-bin/python3"
cp "$SKILL_HOME/work/py-bin/python3" "$SKILL_HOME/work/py-bin/bash"
chmod +x "$SKILL_HOME/work/py-bin/python3" "$SKILL_HOME/work/py-bin/bash"
assert_eq "問いのフック: インタープリタの場所 [作業ディレクトリの python3]" deny \
    "$(skill_path_behavior "$SKILL_HOME/work/py-bin:$PATH" "python3 ~/.claude/skills/demo/scripts/sub/tool.py")"
assert_eq "問いのフック: インタープリタの場所 [作業ディレクトリの bash]" deny \
    "$(skill_path_behavior "$SKILL_HOME/work/py-bin:$PATH" "bash $SKILL_SCRIPT")"
rm -rf "$SKILL_HOME/work/bin" "$SKILL_HOME/work/empty-bin" "$SKILL_HOME/work/py-bin" "$SKILL_HOME/safe-bin" \
    "$SKILL_HOME/link-bin" "$SKILL_HOME/no-sh" "$SKILL_HOME/tools" "$SKILL_HOME/noexec-bin" "$SKILL_HOME/dir-link"

# ユーザー設定か管理設定に、~/.claude/skills へのサンドボックスの書き込みの拒否（denyWrite）と、Edit の権限の
# 拒否の両方がなければ拒否する。拒否の規則は、フックから見えない経路（--add-dir、--settings など）が足す許可より
# 優先されるためである。値は「~」の形で、決まった書き方のものだけを数える。
printf '%s\n' "$SKILL_OK" > "$SKILL_HOME/.claude/settings.json"
assert_eq "問いのフック: 拒否の規則がなければ拒否する" deny "$(skill_behavior "sh $SKILL_SCRIPT")"
# 第 1 引数は denyWrite の配列、第 2 引数は permissions.deny の配列である。ユーザー設定に書く。
skill_deny_settings() {
    jq -cn --argjson write "$1" --argjson deny "$2" \
        '{sandbox: {enabled: true, failIfUnavailable: true, allowUnsandboxedCommands: false, filesystem: {denyWrite: $write}},
          permissions: {deny: $deny}}' > "$SKILL_HOME/.claude/settings.json"
}
while IFS='|' read -r label write deny expected; do
    [ -n "$label" ] || continue
    skill_deny_settings "$write" "$deny"
    assert_eq "問いのフック: ユーザー設定の拒否の規則 [$label]" "$expected" "$(skill_behavior "sh $SKILL_SCRIPT")"
done <<LIST
両方がある|["~/.claude/skills"]|["Edit(~/.claude/skills/**)"]|allow
親の ~/.claude|["~/.claude"]|["Edit(~/.claude/**)"]|allow
ホーム|["~"]|["Edit(~/**)"]|allow
末尾の / つき|["~/.claude/skills/"]|["Bash(git push *)", "Edit(~/.claude/skills/**)"]|allow
denyWrite だけ|["~/.claude/skills"]|[]|deny
Edit の拒否だけ|[]|["Edit(~/.claude/skills/**)"]|deny
denyWrite がほかのスキル|["~/.claude/skills/other"]|["Edit(~/.claude/skills/**)"]|deny
Edit の拒否がほかのスキル|["~/.claude/skills"]|["Edit(~/.claude/skills/other/**)"]|deny
denyWrite が絶対パス（数えない）|["$SKILL_HOME/.claude/skills"]|["Edit(~/.claude/skills/**)"]|deny
denyWrite のワイルドカード（数えない）|["~/.claude/skills/**"]|["Edit(~/.claude/skills/**)"]|deny
Edit の拒否が /** のない形（数えない）|["~/.claude/skills"]|["Edit(~/.claude/skills)"]|deny
Edit の拒否のツールの名前が小文字（数えない）|["~/.claude/skills"]|["edit(~/.claude/skills/**)"]|deny
Write の拒否（数えない）|["~/.claude/skills"]|["Write(~/.claude/skills/**)"]|deny
LIST
printf '%s\n' "$SKILL_OK" > "$SKILL_HOME/.claude/settings.json"
mkdir -p "$SKILL_HOME/work/.claude"
printf '%s\n' "$SKILL_DENY" > "$SKILL_HOME/work/.claude/settings.json"
assert_eq "問いのフック: プロジェクトの設定だけの拒否の規則は数えない" deny "$(skill_behavior "sh $SKILL_SCRIPT")"
rm -f "$SKILL_HOME/work/.claude/settings.json"
# テストのための管理設定（環境変数で指す場所）の規則も数えない。環境変数で指せる場所の規則で、条件を
# 満たせないようにするためである。決まった場所の管理設定を数えることは、テストでは書き込めないため確かめない。
printf '%s\n' "$SKILL_DENY" > "$SKILL_HOME/managed/managed-settings.d/50-deny.json"
assert_eq "問いのフック: テストのための管理設定の拒否の規則は数えない" deny "$(skill_behavior "sh $SKILL_SCRIPT")"
printf '%s\n' "$SKILL_DENY" > "$SKILL_HOME/managed/managed-settings.json"
assert_eq "問いのフック: テストのための管理設定の managed-settings.json の拒否の規則も数えない" deny "$(skill_behavior "sh $SKILL_SCRIPT")"
rm -f "$SKILL_HOME/managed/managed-settings.d/50-deny.json" "$SKILL_HOME/managed/managed-settings.json"
skill_settings "$SKILL_OK"
while IFS='|' read -r label settings; do
    [ -n "$label" ] || continue
    mkdir -p "$SKILL_HOME/work/.claude"
    printf '%s\n' "$settings" > "$SKILL_HOME/work/.claude/settings.json"
    assert_eq "問いのフック: 拒否の規則の値の形が不正なら拒否する [$label]" deny "$(skill_behavior "sh $SKILL_SCRIPT")"
    rm -f "$SKILL_HOME/work/.claude/settings.json"
done <<'LIST'
denyWrite が文字列|{"sandbox":{"filesystem":{"denyWrite":"~/.claude/skills"}}}
permissions.deny に文字列でない要素|{"permissions":{"deny":[1]}}
LIST
assert_eq "問いのフック: 拒否の規則を戻せば許可する" allow "$(skill_behavior "sh $SKILL_SCRIPT")"

# 標準の設定（config/base.json）だけで、許可の条件を満たす。
skill_settings "$(cat config/base.json)"
assert_eq "問いのフック: 標準の設定だけで、スキルのスクリプトを許可する" allow "$(skill_behavior "sh $SKILL_SCRIPT")"
printf '%s\n' "$(cat config/base.json)" > "$SKILL_HOME/.claude/settings.json"
assert_eq "問いのフック: 標準の設定には、拒否の規則が入っている（足さずに許可する）" allow "$(skill_behavior "sh $SKILL_SCRIPT")"
skill_settings "$SKILL_OK"

# インタープリタが読み込むファイルや探す場所を変える環境変数が、フックの環境か設定の env にあれば拒否する。
# DYLD_* は確かめない。macOS の SIP は、保護された /bin/sh や /bin/zsh を起動するときに DYLD_* を環境から外すため、
# フックにも、Bash のツールのシェルの子にも渡らない。
for name in BASH_ENV ENV PYTHONPATH PYTHONSTARTUP LD_PRELOAD SHELLOPTS; do
    assert_eq "問いのフック: フックの環境に $name があれば拒否する" deny \
        "$(skill_request "sh $SKILL_SCRIPT" | env "$name=/x" HOME=$SKILL_HOME CLAUDE_PROJECT_DIR=$SKILL_HOME/work \
            SANDBOX_ALLOW_EXTRA_MANAGED_DIR=$SKILL_HOME/managed "$TEST_SHELL" "$PROMPT_HOOK" | jq -r .hookSpecificOutput.decision.behavior)"
done
while IFS='|' read -r label env expected; do
    [ -n "$label" ] || continue
    skill_settings "{\"sandbox\":{\"enabled\":true,\"failIfUnavailable\":true,\"allowUnsandboxedCommands\":false},\"env\":$env}"
    assert_eq "問いのフック: 設定の env [$label]" "$expected" "$(skill_behavior "sh $SKILL_SCRIPT")"
done <<'LIST'
BASH_ENV|{"BASH_ENV":"/tmp/x"}|deny
PYTHONPATH|{"PYTHONPATH":""}|deny
PATH|{"PATH":"/usr/bin:/bin"}|deny
ほかの変数|{"FOO":"1"}|allow
オブジェクトでない|["BASH_ENV"]|deny
LIST
skill_settings "$SKILL_OK"

output=$(jq -cn --arg command "sh $SKILL_SCRIPT" '{tool_name: "Bash", permission_mode: "default", cwd: "/w", tool_input: {command: $command}}' \
    | HOME=$SKILL_HOME CLAUDE_PROJECT_DIR=$SKILL_HOME/work "$TEST_SHELL" "$PROMPT_HOOK")
assert_empty "問いのフック: 自動承認でないモードではスキルのスクリプトにも何もしない" "$output"
rm -rf "$SKILL_HOME"
