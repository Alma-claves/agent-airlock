#!/bin/sh
# プロファイル（標準の設定に重ねる、言語やツールごとの追加分の JSON）を検査し、利用者が自分のターミナルで
# save を実行したときに、自作のプロファイルとして保存する。
#
# 使い方:
#   sh profile.sh check FILE [--bundled] [--home PATH]
#   sh profile.sh save FILE [--apply --expect SHA256 [--yes]] [--home PATH]
#   sh profile.sh show NAME [--home PATH]
#   sh profile.sh candidates [--home PATH]
#
#   check       FILE を検査する。何も書き込まない。install.sh も、自作のプロファイルを重ねる前に呼ぶ
#   save        FILE を ~/.claude/agent-airlock/profiles/<名前>.json に保存する。名前は FILE の名前から取る。
#               --apply がなければ、検査の結果と差分と FILE の検査値（expect:）を示すだけで、書き込まない
#   show        保存した自作のプロファイルを示す
#   candidates  ユーザー設定にあり、install.sh の台帳にない値（利用者が個別に追加した許可）を、プロファイルの形で示す
#
#   --bundled   同梱のプロファイル（config/profiles）として検査する。ワイルドカードの接続先と、~/ で始まらない
#               パスも断る
#   --expect    利用者が自分のターミナルで実行した、--apply のない save の出力の expect: の値
#   --yes       確認が要る値（confirm）があるときに要る
#   --home      ホームディレクトリ。既定は $HOME
#
# save、show、candidates は、サンドボックスの中からは読めない場所を使うため、利用者が自分のターミナルか ! で
# 実行する。Claude が実行するのは check だけである（docs/architecture.md の原則 2）。
#
# 環境変数:
#   SA_SHELL    allow.sh を実行するシェル。/bin/sh か /bin/dash だけを受け付ける。既定は /bin/sh
#
# 終了コード: 0 成功（check は ok か confirm）、1 断った値がある・書き込めない、2 使い方の誤りか、道具がない
set -u
LC_ALL=C
export LC_ALL

# パスを付けて呼ばれたときだけ動く。名前だけで呼ばれると、スクリプトの場所を確かめられない。
case $0 in
    */*) ;;
    *) exit 2 ;;
esac
SCRIPT_DIR=$(CDPATH='' cd -- "${0%/*}/" && pwd -P) && [ -n "$SCRIPT_DIR" ] || exit 2
# 導入先でもリポジトリでも、skills/ の下に sandbox-allow が並ぶ。
ALLOW_DIR="$SCRIPT_DIR/../../sandbox-allow/scripts"
[ -f "$ALLOW_DIR/lib.sh" ] && [ -f "$ALLOW_DIR/allow.sh" ] || {
    printf '%s\n' "error: the sandbox-allow skill was not found. Install it with install.sh" >&2
    exit 2
}
. "$ALLOW_DIR/lib.sh" || exit 2

USAGE="Usage: sh profile.sh check FILE [--bundled] | save FILE [--apply --expect SHA256 [--yes]] | show NAME | candidates"
# 同梱のプロファイルの名前。自作のプロファイルには使えない（tests/test_profile.sh が config/profiles と比べる）。
BUNDLED_NAMES="docker go jvm local-server macos node python"
# 書き込みを許可すると、サンドボックスの外で動くプログラムやその設定を置き換えられる場所（ホームからの相対パス）。
# 中も、それを含む場所も断る。
UNSAFE_WRITE_TREES=".gradle:.m2:.npm/_npx:.cache/node/corepack:Library/Caches/ms-playwright:.cache/ms-playwright"
# PATH に入る場所。その場所か、それを含む場所を断る。中の store などは断らない。
UNSAFE_WRITE_HOMES="Library/pnpm:.local/share/pnpm"

usage_error() {
    sa_die "$1
$USAGE" 2
}

# --- 検査 -----------------------------------------------------------------------------------

# 形の誤りを 1 行に 1 つ出す。形が正しければ何も出さない。
STRUCTURE_FILTER='
  def unknown_keys($path; $known):
    (keys_unsorted - $known)[] | "\(($path + [.]) | join(".")) cannot be set in a profile";
  def object_at($path; $known):
    getpath($path) as $node
    | if $node == null then empty
      elif ($node | type) != "object" then "\($path | join(".")) must be an object"
      else $node | unknown_keys($path; $known) end;
  def list_at($path):
    (try getpath($path) catch null) as $node
    | ($path | join(".")) as $name
    | if $node == null then empty
      elif ($node | type) != "array" or any($node[]; type != "string") then "\($name) must be an array of strings"
      else
        ($node[] | select(. == "" or test("[[:cntrl:]]") or test("^\\s|\\s$"))
          | "\($name) has an empty value, or a value with a control character or surrounding spaces"),
        ($node | group_by(.)[] | select(length > 1) | "\($name) lists \(.[0]) more than once")
      end;
  if type != "object" then "must be a JSON object"
  else
    (if any(..; . == null) then "null is not allowed" else empty end),
    unknown_keys([]; ["sandbox", "permissions"]),
    object_at(["sandbox"]; ["excludedCommands", "filesystem", "network"]),
    object_at(["permissions"]; ["allow", "deny"]),
    (if (.sandbox | type) == "object" then
      object_at(["sandbox", "filesystem"]; ["allowRead", "allowWrite"]),
      object_at(["sandbox", "network"]; ["allowedDomains", "allowMachLookup", "allowLocalBinding"]),
      (if (.sandbox.network | type) == "object" and (.sandbox.network | has("allowLocalBinding"))
          and .sandbox.network.allowLocalBinding != true
        then "sandbox.network.allowLocalBinding can only be true" else empty end)
    else empty end),
    list_at(["sandbox", "excludedCommands"]),
    list_at(["sandbox", "filesystem", "allowRead"]),
    list_at(["sandbox", "filesystem", "allowWrite"]),
    list_at(["sandbox", "network", "allowedDomains"]),
    list_at(["sandbox", "network", "allowMachLookup"]),
    list_at(["permissions", "allow"]),
    list_at(["permissions", "deny"])
  end'

# 規則どうしの食い違いを 1 行に 1 つ出す。形の検査を通ったものだけに使う。
RULE_FILTER='
  def body: ltrimstr("Bash(") | rtrimstr(")");
  (.sandbox.excludedCommands // []) as $excluded
  | (.permissions.allow // []) as $allow
  | (.permissions.deny // []) as $deny
  | (($allow + $deny)[] | select(test("^Bash\\(.+\\)$") | not)
      | "permissions: \(.) is not a Bash(...) rule"),
    (($allow + $deny)[] | select(test("^Bash\\([\\s*]*\\)$"))
      | "permissions: \(.) is too broad"),
    ($allow[] | . as $rule | body as $body
      | select(any($excluded[]; rtrimstr(" *") as $prefix
          | $body == $prefix or ($body | startswith($prefix + " "))) | not)
      | "permissions.allow: \($rule) is not an operation of a command in excludedCommands"),
    ($excluded[] | . as $pattern | ("Bash(" + rtrimstr(" *")) as $prefix
      | select(any(($allow + $deny)[]; startswith($prefix)) | not)
      | "excludedCommands: \($pattern) has no allow or deny rule in permissions"),
    ($deny[] | select(test("^Bash\\(git (?!\\* )")) | . as $rule
      | ("Bash(git * " + ltrimstr("Bash(git ")) as $wide
      | select(($deny | index($wide)) == null)
      | "permissions.deny: \($rule) needs \($wide) next to it"),
    (if ([.. | scalars] | length) == 0 then "no values to set" else empty end)'

# 判定する値を「種類 値」の行で出す。種類は allow.sh の KIND である。
VALUES_FILTER='
  (.sandbox.network.allowedDomains // [] | .[] | "domain \(.)"),
  (.sandbox.filesystem.allowRead // [] | .[] | "read \(.)"),
  (.sandbox.filesystem.allowWrite // [] | .[] | "write \(.)"),
  (.sandbox.excludedCommands // [] | .[] | "exclude \(.)"),
  (.sandbox.network.allowMachLookup // [] | .[] | "machlookup \(.)")'

# 追加する設定の件数。docs/sandbox-rules.md の 3.2 の「追加する設定」の列と同じ書き方にする。
SUMMARY_FILTER='
  def count($name; $values): if ($values | length) > 0 then "`\($name)` \($values | length)" else empty end;
  [ count("allowedDomains"; .sandbox.network.allowedDomains),
    count("allowRead"; .sandbox.filesystem.allowRead),
    count("allowWrite"; .sandbox.filesystem.allowWrite),
    count("excludedCommands"; .sandbox.excludedCommands),
    count("allow"; .permissions.allow),
    count("deny"; .permissions.deny),
    count("allowMachLookup"; .sandbox.network.allowMachLookup),
    (if .sandbox.network.allowLocalBinding == true then "`allowLocalBinding` true" else empty end)
  ] | join(", ")'

# 第 1 引数の名前を検査し、使えなければ理由を出して偽を返す。
check_name() {
    case "$1" in
        "" | *[!a-z0-9-]*)
            printf 'use only lowercase letters, digits and - in the name: %s' "$1"
            return 1
            ;;
    esac
    [ "$BUNDLED" -eq 0 ] || return 0
    case " $BUNDLED_NAMES " in
        *" $1 "*)
            printf '%s is the name of a bundled profile. Use another name' "$1"
            return 1
            ;;
    esac
}

# ~ で始まるパスを、ホームを基準に展開し、シンボリックリンクを解決して小文字にする。できなければ偽を返す。
comparable_path() {
    case "$1" in
        "~") _expanded=$HOME_DIR ;;
        "~/"*) _expanded="$HOME_DIR/${1#"~/"}" ;;
        *) _expanded=$1 ;;
    esac
    _resolved=$(sa_resolve "$_expanded") && [ -n "$_resolved" ] || return 1
    sa_lower "$_resolved"
}

# 第 1 引数の書き込みの場所が、外で動くプログラムを置き換えられる場所なら、理由を出して真を返す。比べられない
# ときも真を返す。
unsafe_write_reason() (
    target=$(comparable_path "$1") && [ -n "$target" ] || { printf 'the location cannot be checked'; exit 0; }
    tree_is_apart() {
        _bad=$(comparable_path "~/$1") && [ -n "$_bad" ] || return 1
        ! sa_is_within "$target" "$_bad" && ! sa_is_within "$_bad" "$target"
    }
    home_is_apart() {
        _bad=$(comparable_path "~/$1") && [ -n "$_bad" ] || return 1
        ! sa_is_within "$_bad" "$target"
    }
    path_is_apart() {
        case "$1" in
            /*) ;;
            *) return 0 ;;
        esac
        _bad=$(comparable_path "$1") && [ -n "$_bad" ] || return 1
        ! sa_is_within "$_bad" "$target"
    }
    if ! sa_each : tree_is_apart "$UNSAFE_WRITE_TREES" || ! sa_each : home_is_apart "$UNSAFE_WRITE_HOMES"; then
        printf 'could replace a program that runs outside the sandbox, or its settings'
        exit 0
    fi
    if ! sa_each : path_is_apart "$PATH"; then
        printf 'is a PATH directory or contains one'
        exit 0
    fi
    exit 1
)

# 1 つの値を判定し、「判定 理由」を出す。
judge_value() {
    if [ "$BUNDLED" -eq 1 ]; then
        case "$1 $2" in
            "domain "*\**) printf 'refuse a bundled profile cannot use a wildcard host'; return ;;
            "read ~/"* | "write ~/"*) ;;
            "read "* | "write "*) printf 'refuse paths in a bundled profile must start with ~/'; return ;;
        esac
    fi
    _output=$("$SA_SHELL" "$ALLOW_DIR/allow.sh" check "$1" "$2" --home "$HOME_DIR" 2>/dev/null </dev/null) || _output=""
    _result=$(printf '%s\n' "$_output" | sed -n 's/^result: //p')
    _reason=$(printf '%s\n' "$_output" | sed -n 's/^reason: //p')
    case "$_result" in
        ok | confirm) ;;
        refuse) printf 'refuse %s' "$_reason"; return ;;
        *) printf 'refuse could not be judged'; return ;;
    esac
    if [ "$1" = write ] && _unsafe=$(unsafe_write_reason "$2"); then
        printf 'refuse %s' "$_unsafe"
        return
    fi
    printf '%s %s' "$_result" "$_reason"
}

# 第 1 引数のファイルを、第 2 引数の名前のプロファイルとして検査し、結果を示す。RESULT に ok、confirm、refuse の
# どれかを入れる。
run_check() {
    RESULT=ok
    if ! reason=$(check_name "$2"); then
        sa_out invalid "$reason"
        RESULT=refuse
    fi
    if ! jq empty "$1" 2>/dev/null || ! errors=$(jq -r "$STRUCTURE_FILTER" "$1" 2>/dev/null); then
        errors="not valid JSON"
    fi
    if [ -z "$errors" ] && ! errors=$(jq -r "$RULE_FILTER" "$1" 2>/dev/null); then
        errors="the rules could not be checked"
    fi
    if [ -n "$errors" ]; then
        printf '%s\n' "$errors" | sed 's/^/invalid: /'
        RESULT=refuse
        sa_out result "$RESULT"
        return
    fi
    jq -r "$VALUES_FILTER" "$1" > "$WORK_DIR/values" || sa_die "cannot read the values"
    while read -r kind value; do
        judged=$(judge_value "$kind" "$value")
        verdict=${judged%% *}
        sa_out "$verdict" "$kind ${value} (${judged#* })"
        case "$verdict" in
            refuse) RESULT=refuse ;;
            confirm) [ "$RESULT" = refuse ] || RESULT=confirm ;;
        esac
    done < "$WORK_DIR/values"
    if [ "$(jq -r '.sandbox.network.allowLocalBinding' "$1")" = true ]; then
        sa_out confirm "allowLocalBinding true (commands can also connect to other services listening on this machine)"
        [ "$RESULT" = refuse ] || RESULT=confirm
    fi
    sa_out settings "$(jq -r "$SUMMARY_FILTER" "$1")"
    sa_out result "$RESULT"
}

# --- 保存 -----------------------------------------------------------------------------------

# 第 1 引数のファイルの SHA-256 を 16 進の 64 文字で出す。求められなければ偽を返す。
sha256_of() {
    if command -v shasum >/dev/null 2>&1; then
        _sum=$(shasum -a 256 < "$1") || return 1
    else
        _sum=$(sha256sum < "$1" 2>/dev/null) || return 1
    fi
    _sum=${_sum%% *}
    [ "${#_sum}" -eq 64 ] || return 1
    printf '%s' "$_sum"
}

# 今の台帳のプロファイルに、第 1 引数の名前を加えた一覧を「,」で区切って出す。macos は install.sh が自動で加える。
next_profiles() {
    _manifest="$HOME_DIR/.claude/agent-airlock.manifest.json"
    [ -f "$_manifest" ] || { printf '%s' "$1"; return; }
    jq -r --arg name "$1" '[.profiles[]? | select(. != "macos" and . != $name)] + [$name] | join(",")' "$_manifest" 2>/dev/null \
        || printf '%s' "$1"
}

run_save() {
    name=$(profile_name "$TARGET")
    cp "$TARGET" "$WORK_DIR/profile" || sa_die "cannot copy $TARGET"
    run_check "$WORK_DIR/profile" "$name"
    [ "$RESULT" != refuse ] || { sa_out written no; return 1; }
    checksum=$(sha256_of "$WORK_DIR/profile") || sa_die "cannot compute the checksum (shasum or sha256sum is needed)" 2
    destination=$(sa_resolve "$PROFILES_DIR/$name.json") && [ -n "$destination" ] || sa_die "cannot resolve the destination"
    sa_out destination "$destination"
    if [ "$APPLY" -eq 0 ]; then
        before="$WORK_DIR/empty"
        : > "$before"
        [ ! -f "$destination" ] || before=$destination
        printf 'diff:\n'
        diff -u "$before" "$WORK_DIR/profile" | sed -e '1,2d' -e 's/^/  /'
        sa_out written "no (dry run)"
        [ "$RESULT" = ok ] || sa_out notice "some values need confirmation. Read the reasons, and add --yes when you save"
        sa_out expect "$checksum"
        return 0
    fi
    if [ "$EXPECT" != "$checksum" ]; then
        sa_out written no
        sa_die "the checksum of $TARGET does not match --expect. Run without --apply again and check it"
    fi
    if [ "$RESULT" = confirm ] && [ "$YES" -eq 0 ]; then
        sa_out written no
        sa_die "some values need confirmation. Read the reasons, and add --yes to save"
    fi
    mkdir -p "$PROFILES_DIR" || sa_die "cannot create $PROFILES_DIR"
    if [ -f "$destination" ]; then
        backup=$(sa_backup "$destination") || sa_die "cannot back up $destination"
        sa_out backup "$backup"
    fi
    sa_write_atomic "$destination" "$WORK_DIR/profile" || sa_die "cannot write to $destination"
    sa_out written yes
    profiles=$(next_profiles "$name")
    sa_out next "run these in the agent-airlock repository, checking the first before the second"
    printf '  sh install.sh --dry-run --profile %s\n  sh install.sh --profile %s\n' "$profiles" "$profiles"
}

run_show() {
    reason=$(check_name "$TARGET") || usage_error "$reason"
    [ -f "$PROFILES_DIR/$TARGET.json" ] || sa_die "no profile of your own has this name: $TARGET"
    cat "$PROFILES_DIR/$TARGET.json"
}

# 台帳にない値を、プロファイルの形で出す。$manifest は台帳（ないときは null）の配列である。
CANDIDATES_FILTER='
  . as $settings
  | ($manifest[0].values // []) as $owned
  | def added($path):
      [$settings | getpath($path) // [] | .[] | . as $value
        | select(any($owned[]; .path == $path and .element == $value) | not)];
    def bash_rules: map(select(type == "string" and startswith("Bash(")));
    ["sandbox", "network", "allowLocalBinding"] as $binding
    | (added(["permissions", "allow"]) + added(["permissions", "deny"])) as $rules
    | {profile:
        ({sandbox: {
            excludedCommands: added(["sandbox", "excludedCommands"]),
            filesystem: {
              allowRead: added(["sandbox", "filesystem", "allowRead"]),
              allowWrite: added(["sandbox", "filesystem", "allowWrite"])},
            network: {
              allowedDomains: added(["sandbox", "network", "allowedDomains"]),
              allowMachLookup: added(["sandbox", "network", "allowMachLookup"]),
              allowLocalBinding: (($settings | getpath($binding)) == true and (any($owned[]; .path == $binding) | not))}},
          permissions: {
            allow: (added(["permissions", "allow"]) | bash_rules),
            deny: (added(["permissions", "deny"]) | bash_rules)}}
        | walk(if type == "object" then with_entries(select(.value != [] and .value != {} and .value != false)) else . end)),
       skipped:
        (($rules | length) - ($rules | bash_rules | length)
          + (added(["permissions", "additionalDirectories"]) | length)
          + ($settings.allowedMcpServers // [] | length))}'

run_candidates() {
    settings="$HOME_DIR/.claude/settings.json"
    manifest="$HOME_DIR/.claude/agent-airlock.manifest.json"
    cat "$settings" > "$WORK_DIR/settings" 2>/dev/null || sa_die "cannot read $settings. Run this in your own terminal or with !"
    if [ -e "$manifest" ]; then
        cat "$manifest" > "$WORK_DIR/manifest" 2>/dev/null || sa_die "cannot read $manifest. Run this in your own terminal or with !"
    else
        printf 'null\n' > "$WORK_DIR/manifest"
        sa_out notice "there is no manifest, so values added by install.sh are included" >&2
    fi
    jq --slurpfile manifest "$WORK_DIR/manifest" "$CANDIDATES_FILTER" "$WORK_DIR/settings" > "$WORK_DIR/candidates" 2>/dev/null \
        || sa_die "$settings or $manifest is malformed"
    jq .profile "$WORK_DIR/candidates"
    sa_out skipped "$(jq .skipped "$WORK_DIR/candidates") (kinds a profile cannot hold, such as MCP rules and added directories)"
}

# --- 引数 -----------------------------------------------------------------------------------

# FILE の名前から .json を除いたものを出す。
profile_name() {
    _name=${1##*/}
    printf '%s' "${_name%.json}"
}

parse_options() {
    while [ $# -gt 0 ]; do
        case "$1" in
            --home | --expect)
                [ $# -ge 2 ] || usage_error "$1 needs a value"
                if [ "$1" = --home ]; then HOME_DIR=$2; else EXPECT=$2; fi
                shift 2
                ;;
            --bundled) BUNDLED=1; shift ;;
            --apply) APPLY=1; shift ;;
            --yes) YES=1; shift ;;
            -*) usage_error "unknown argument: $1" ;;
            *)
                [ -z "$TARGET" ] || usage_error "give only one target: $1"
                TARGET=$1
                shift
                ;;
        esac
    done
}

check_usage() {
    case "$COMMAND" in
        check | save)
            [ -f "$TARGET" ] && [ -r "$TARGET" ] || usage_error "cannot read the file: $TARGET"
            case "$TARGET" in
                *.json) ;;
                *) usage_error "name the file <name>.json: $TARGET" ;;
            esac
            ;;
        show) [ -n "$TARGET" ] || usage_error "no profile name was given" ;;
        candidates) [ -z "$TARGET" ] || usage_error "unknown argument: $TARGET" ;;
        *) usage_error "unknown command: $COMMAND" ;;
    esac
    [ "$BUNDLED" -eq 0 ] || [ "$COMMAND" = check ] || usage_error "--bundled works only with check"
    if [ "$APPLY" -eq 1 ] || [ "$YES" -eq 1 ] || [ -n "$EXPECT" ]; then
        [ "$COMMAND" = save ] || usage_error "--apply, --expect and --yes work only with save"
    fi
    if [ "$APPLY" -eq 1 ] && [ -z "$EXPECT" ]; then
        usage_error "--apply needs --expect. Run without --apply first and pass its expect: value"
    fi
}

main() {
    [ $# -ge 1 ] || usage_error "no command was given"
    COMMAND=$1
    shift
    TARGET=""
    HOME_DIR=${HOME:-}
    BUNDLED=0
    APPLY=0
    YES=0
    EXPECT=""
    parse_options "$@"
    check_usage
    command -v jq >/dev/null 2>&1 || sa_die "jq was not found" 2
    { [ -n "$HOME_DIR" ] && [ -d "$HOME_DIR" ]; } || sa_die "HOME is empty or not a directory"
    # パスを解決する処理は、相対パスを / からのパスとして読む。
    case $HOME_DIR in
        /*) ;;
        *) HOME_DIR="$(pwd)/$HOME_DIR" ;;
    esac
    SA_SHELL=${SA_SHELL:-/bin/sh}
    case "$SA_SHELL" in
        /bin/sh | /bin/dash) ;;
        *) sa_die "SA_SHELL must be /bin/sh or /bin/dash: $SA_SHELL" 2 ;;
    esac
    PROFILES_DIR="$HOME_DIR/.claude/agent-airlock/profiles"
    WORK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/airlock-profile.XXXXXX") || sa_die "cannot create a temporary directory" 2
    trap 'rm -rf "$WORK_DIR"' EXIT

    case "$COMMAND" in
        check)
            run_check "$TARGET" "$(profile_name "$TARGET")"
            [ "$RESULT" != refuse ]
            ;;
        save) run_save ;;
        show) run_show ;;
        candidates) run_candidates ;;
    esac
}

main "$@"
