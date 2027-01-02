#!/bin/sh
# Push the current branch, or open a PR from it, after checking the repository. Claude runs it outside the sandbox
# without approval, in the two forms listed in sandbox.excludedCommands and permissions.allow of the base settings.
#
# git push and gh pr create read credentials, so they must run outside the sandbox. Allowing them directly would let
# a repository made from inside the sandbox (under $TMPDIR, or a bare repository inside the working directory, where
# the sandbox can write the settings and the hooks) run any command outside the sandbox through its settings, and
# would let --body-file publish a file that the sandbox cannot read. So this script checks the repository, the remote,
# the branch, the hooks, and the body file first (section 10 of docs/architecture.md), and refuses what it cannot
# check. git push and gh pr create themselves stay denied.
#
# Usage:
#   sh publish.sh push
#   sh publish.sh pr --base BRANCH --title TEXT --body-file PATH [--draft]
#
#   push         Push the current branch to origin under the same name, without hooks and without forcing
#   pr           Open a PR from the current branch to BRANCH with gh pr create
#   --base       The branch the PR goes into
#   --title      The title of the PR
#   --body-file  A file inside the work tree with the body of the PR. A relative path is taken from the current
#                directory with symlinks resolved
#   --draft      Open the PR as a draft
#
# The output is key: value lines, after the output of git or gh.
#   result: pushed, created, refused, or failed
#   reason: why it refused
#   user_command: the line to run through run-approved.sh with the approval of the user when it refused, or none when
#                 it refused before the checks up to the branch had passed
# Exit codes: 0 pushed or created, 1 refused or failed, 2 wrong usage or a missing tool
set -u
LC_ALL=C
export LC_ALL

USAGE="Usage: sh publish.sh push | sh publish.sh pr --base BRANCH --title TEXT --body-file PATH [--draft]"
PROTECTED_BRANCHES="main master develop"
MAX_BASE_LENGTH=255
MAX_TITLE_LENGTH=256
MAX_BODY_BYTES=65536
NON_FAST_FORWARD_REASON="the remote branch has commits that this branch does not have. Rebasing or force-pushing is for the user"

# Find the location of the script without outside tools (dirname). If a tool failed, the lib.sh in the working
# directory would be loaded. This runs before lib.sh is loaded, so it cannot be shared: allow.sh, deny-prompt-hook.sh,
# detect-hook.sh, mcp-allow-hook.sh, publish.sh, and apply-list.sh of the mcp-onboard skill have the same code. When
# you change it, change all 6 places.
# Only the way to stop on a failure differs by the role of the script (exit 2 in allow.sh, apply-list.sh, and
# publish.sh, exit 0 in detect-hook.sh and deny-prompt-hook.sh, deny_fallback in mcp-allow-hook.sh).
# $0 has no / when a script in the working directory was run by its name alone. It also has no / when the shell
# found it in PATH, so stop if the script is not in the working directory.
case $0 in
    */*) SCRIPT_DIR=${0%/*} ;;
    *)
        [ -f "./$0" ] || exit 2
        SCRIPT_DIR=.
        ;;
esac
SCRIPT_DIR=$(CDPATH='' cd -- "${SCRIPT_DIR:-/}" && pwd -P) && [ -n "$SCRIPT_DIR" ] || exit 2
# Loading a lib.sh that cannot be read stops the shell. Load it only when it can be read.
[ -f "$SCRIPT_DIR/lib.sh" ] && [ -r "$SCRIPT_DIR/lib.sh" ] && . "$SCRIPT_DIR/lib.sh" || exit 2

# Variables that change the repository, the settings, or the transport that git uses. Claude cannot set them for a
# command that runs outside the sandbox, but they are removed so that the checks below see what git push sees.
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT GIT_SSH GIT_SSH_COMMAND \
    GIT_ASKPASS GIT_EXEC_PATH GIT_PROXY_COMMAND

USER_COMMAND=none

usage_error() {
    printf '%s\n' "$USAGE" >&2
    exit 2
}

refuse() {
    sa_out result refused
    sa_out reason "$1"
    sa_out user_command "$USER_COMMAND"
    exit 1
}

# Run git so that it does not find a bare repository by itself and does not start an fsmonitor.
safe_git() {
    git -c safe.bareRepository=explicit -c core.fsmonitor=false "$@"
}

# Return true if the name can be a branch name for publish.sh: it starts with a letter or a digit and has only
# letters, digits, and . _ / -. A name that starts with + or - could be read as a forced refspec or an option.
is_accepted_branch_name() {
    case $1 in
        "" | [!A-Za-z0-9]* | *[!A-Za-z0-9._/-]*) return 1 ;;
    esac
    return 0
}

# Return true if the key of a repository setting is one that publish.sh accepts. git config --name-only prints the
# section and the key in lower case. Keys such as core.sshCommand, core.fsmonitor, credential.helper, include.path,
# url.<base>.insteadOf, and remote.<name>.pushurl run a command or change the destination, so only the listed keys
# pass, and keys that Git adds later are refused too.
is_accepted_key() {
    case $1 in
        core.repositoryformatversion | core.filemode | core.bare | core.logallrefupdates | core.ignorecase | \
            core.precomposeunicode | core.symlinks | extensions.worktreeconfig | user.name | user.email | \
            pull.rebase | pull.ff | fetch.prune) return 0 ;;
        remote.*.url | remote.*.fetch | remote.*.gh-resolved | remote.*.prune | remote.*.tagopt) return 0 ;;
        branch.*.remote | branch.*.merge | branch.*.rebase | branch.*.description | branch.*.vscode-merge-base | \
            branch.*.github-pr-owner-number) return 0 ;;
        submodule.*.url | submodule.*.active) return 0 ;;
    esac
    return 1
}

# Print the first key in the settings file of argument 1 that is not accepted. Return false if the file cannot be read.
first_unaccepted_key() {
    _keys=$(git config --file "$1" --list --name-only 2>/dev/null) || return 1
    printf '%s\n' "$_keys" | while IFS= read -r _key; do
        [ -n "$_key" ] || continue
        if ! is_accepted_key "$_key"; then
            printf '%s\n' "$_key"
            break
        fi
    done
}

check_settings_file() {
    [ -e "$1" ] || return 0
    _bad=$(first_unaccepted_key "$1") || refuse "cannot read the repository settings in $1"
    [ -z "$_bad" ] || refuse "the repository settings have a key that publish.sh does not accept: $_bad"
}

# Find the repository and check its settings. Sets TOP, GIT_DIR_PATH, and COMMON_DIR.
check_repository() {
    _inside=$(safe_git rev-parse --is-inside-work-tree 2>/dev/null) || _inside=false
    [ "$_inside" = true ] || refuse "the current directory is not inside the work tree of a repository that is not bare"
    _bare=$(safe_git rev-parse --is-bare-repository 2>/dev/null) || _bare=unknown
    [ "$_bare" = false ] || refuse "the repository is bare"
    TOP=$(safe_git rev-parse --show-toplevel 2>/dev/null) && [ -n "$TOP" ] || refuse "cannot find the top of the work tree"
    GIT_DIR_PATH=$(safe_git rev-parse --absolute-git-dir 2>/dev/null) && [ -n "$GIT_DIR_PATH" ] \
        || refuse "cannot find the Git directory"
    COMMON_DIR=$(safe_git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) && [ -n "$COMMON_DIR" ] \
        || refuse "cannot find the common Git directory"
    [ -f "$COMMON_DIR/config" ] || refuse "the repository has no settings file"
    check_settings_file "$COMMON_DIR/config"
    check_settings_file "$COMMON_DIR/config.worktree"
    check_settings_file "$GIT_DIR_PATH/config.worktree"
    _core_bare=$(git config --file "$COMMON_DIR/config" --type=bool --get core.bare 2>/dev/null) || _core_bare=false
    [ "$_core_bare" = false ] || refuse "the repository settings say that it is bare"
}

# Print owner/repo if the URL in argument 1 is a GitHub URL that publish.sh accepts. Return false otherwise.
github_slug() {
    case $1 in
        https://github.com/*) _rest=${1#https://github.com/} ;;
        git@github.com:*) _rest=${1#git@github.com:} ;;
        ssh://git@github.com/*) _rest=${1#ssh://git@github.com/} ;;
        *) return 1 ;;
    esac
    _rest=${_rest%.git}
    _owner=${_rest%%/*}
    _repo=${_rest#*/}
    [ "$_owner" != "$_rest" ] || return 1
    case $_owner in
        "" | *[!A-Za-z0-9_.-]*) return 1 ;;
    esac
    case $_repo in
        "" | *[!A-Za-z0-9_.-]*) return 1 ;;
    esac
    printf '%s/%s\n' "$_owner" "$_repo"
}

# Check the URL and the push URL of origin. Sets REPO_SLUG.
check_remote() {
    _urls=$(safe_git config --get-all remote.origin.url 2>/dev/null) || refuse "the repository has no remote named origin"
    case $_urls in
        *"$SA_NL"*) refuse "origin has more than one URL" ;;
    esac
    _fetch_url=$(safe_git remote get-url origin 2>/dev/null) || refuse "cannot read the URL of origin"
    _push_url=$(safe_git remote get-url --push origin 2>/dev/null) || refuse "cannot read the push URL of origin"
    REPO_SLUG=$(github_slug "$_fetch_url") || refuse "the URL of origin is not a github.com URL that publish.sh accepts"
    _push_slug=$(github_slug "$_push_url") || refuse "the push URL of origin is not a github.com URL that publish.sh accepts"
    [ "$_push_slug" = "$REPO_SLUG" ] || refuse "the URL and the push URL of origin point to different repositories"
}

# Find the current branch. Sets BRANCH.
current_branch() {
    BRANCH=$(safe_git symbolic-ref --quiet --short HEAD 2>/dev/null) && [ -n "$BRANCH" ] || refuse "HEAD is not a branch"
    is_accepted_branch_name "$BRANCH" || refuse "the branch name has characters that publish.sh does not accept"
}

# Refuse when the repository needs hooks to push: hooks do not run outside the sandbox, because a hook in the work
# tree can be rewritten from inside the sandbox, and Git LFS sends its files from the pre-push hook.
check_hooks() {
    if safe_git config --get core.hooksPath >/dev/null 2>&1; then
        refuse "core.hooksPath is set. Hooks do not run from publish.sh, so pushing this repository needs the approval of the user"
    fi
    [ ! -e "$COMMON_DIR/hooks/pre-push" ] && [ ! -L "$COMMON_DIR/hooks/pre-push" ] \
        || refuse "the repository has a pre-push hook. Hooks do not run from publish.sh, so pushing this repository needs the approval of the user"
    _attributes=$(cd "$TOP" && safe_git ls-files -- .gitattributes '*/.gitattributes') \
        || refuse "cannot list the .gitattributes files"
    _lfs=$(printf '%s\n' "$_attributes" | while IFS= read -r _file; do
        [ -n "$_file" ] || continue
        if grep -q 'filter=lfs' "$TOP/$_file" 2>/dev/null; then
            printf '%s\n' "$_file"
            break
        fi
    done)
    [ -z "$_lfs" ] || refuse "the repository uses Git LFS ($_lfs). Hooks do not run from publish.sh, so pushing this repository needs the approval of the user"
}

run_push() {
    [ $# -eq 0 ] || usage_error
    command -v git >/dev/null 2>&1 || sa_die "git was not found" 2
    check_repository
    check_remote
    current_branch
    USER_COMMAND="git -C $(sa_quote "$TOP") push -u origin $(sa_quote "$BRANCH")"
    for _protected in $PROTECTED_BRANCHES; do
        [ "$BRANCH" != "$_protected" ] || refuse "pushing to $BRANCH is for the user"
    done
    if _default=$(safe_git symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null); then
        [ "${_default#refs/remotes/origin/}" != "$BRANCH" ] \
            || refuse "$BRANCH is the default branch of origin. Pushing to it is for the user"
    fi
    check_hooks
    _output=$(git -c core.hooksPath=/dev/null -c core.fsmonitor=false -c protocol.file.allow=never \
        -c protocol.ext.allow=never -c safe.bareRepository=explicit \
        push --no-verify --set-upstream origin "refs/heads/$BRANCH:refs/heads/$BRANCH" 2>&1)
    _status=$?
    [ -z "$_output" ] || printf '%s\n' "$_output"
    if [ "$_status" -eq 0 ]; then
        sa_out result pushed
        sa_out branch "$BRANCH"
        exit 0
    fi
    case $_output in
        *non-fast-forward* | *"fetch first"*) refuse "$NON_FAST_FORWARD_REASON" ;;
    esac
    sa_out result failed
    exit 1
}

# Print the number of characters of argument 1 in UTF-8 (the bytes that do not continue a character).
character_count() {
    _count=$(printf '%s' "$1" | tr -d '\200-\277' | wc -c) || return 1
    sa_trim "$_count"
}

# Read the arguments of pr. Sets BASE, TITLE, BODY_FILE, and DRAFT.
read_pr_arguments() {
    _base_set=no
    _title_set=no
    _body_set=no
    DRAFT=no
    while [ $# -gt 0 ]; do
        case $1 in
            --base)
                [ $# -ge 2 ] && [ "$_base_set" = no ] || usage_error
                BASE=$2
                _base_set=yes
                shift 2
                ;;
            --title)
                [ $# -ge 2 ] && [ "$_title_set" = no ] || usage_error
                TITLE=$2
                _title_set=yes
                shift 2
                ;;
            --body-file)
                [ $# -ge 2 ] && [ "$_body_set" = no ] || usage_error
                BODY_FILE=$2
                _body_set=yes
                shift 2
                ;;
            --draft)
                [ "$DRAFT" = no ] || usage_error
                DRAFT=yes
                shift
                ;;
            *) usage_error ;;
        esac
    done
    [ "$_base_set" = yes ] && [ "$_title_set" = yes ] && [ "$_body_set" = yes ] || usage_error
}

# Check the body file. gh runs outside the sandbox, so a file outside the work tree, a symlink, or a hard link could
# publish a file that the sandbox cannot read. Sets BODY_PATH (absolute, without . and ..).
check_body_file() {
    _resolved=$(sa_resolve "$BODY_PATH") && [ "$_resolved" = "$BODY_PATH" ] \
        || refuse "the path of the body file has a symlink"
    sa_is_within "$BODY_PATH" "$TOP" && [ "$BODY_PATH" != "$TOP" ] \
        || refuse "the body file must be inside the work tree ($TOP)"
    [ -f "$BODY_PATH" ] && [ ! -L "$BODY_PATH" ] || refuse "the body file is not a regular file"
    _links=$(find "$BODY_PATH" -prune -links 1 -print 2>/dev/null) && [ "$_links" = "$BODY_PATH" ] \
        || refuse "the body file has another hard link"
    _size=$(wc -c < "$BODY_PATH") || refuse "cannot read the size of the body file"
    _size=$(sa_trim "$_size")
    [ "$_size" -le "$MAX_BODY_BYTES" ] || refuse "the body file is larger than $MAX_BODY_BYTES bytes"
}

run_pr() {
    read_pr_arguments "$@"
    command -v git >/dev/null 2>&1 || sa_die "git was not found" 2
    command -v gh >/dev/null 2>&1 || sa_die "gh was not found" 2
    check_repository
    check_remote
    current_branch
    case $BODY_FILE in
        /*) BODY_PATH=$BODY_FILE ;;
        *)
            _cwd=$(pwd -P) && [ -n "$_cwd" ] || refuse "cannot find the current directory"
            BODY_PATH="$_cwd/$BODY_FILE"
            ;;
    esac
    BODY_PATH=$(sa_normalize "$BODY_PATH") && [ -n "$BODY_PATH" ] || refuse "cannot read the path of the body file"
    # A value with a control character would split the command over lines, so give no command then.
    if ! sa_has_control "$BASE$TITLE$BODY_PATH"; then
        USER_COMMAND="cd $(sa_quote "$TOP") && gh pr create --base $(sa_quote "$BASE") --title $(sa_quote "$TITLE")"
        USER_COMMAND="$USER_COMMAND --body-file $(sa_quote "$BODY_PATH")"
        [ "$DRAFT" = no ] || USER_COMMAND="$USER_COMMAND --draft"
    fi
    is_accepted_branch_name "$BASE" || refuse "the base branch has characters that publish.sh does not accept"
    [ "${#BASE}" -le "$MAX_BASE_LENGTH" ] || refuse "the base branch is longer than $MAX_BASE_LENGTH characters"
    [ "$BASE" != "$BRANCH" ] || refuse "the base branch is the current branch"
    [ -n "$TITLE" ] || refuse "the title is empty"
    ! sa_has_control "$TITLE" || refuse "the title has a control character"
    _length=$(character_count "$TITLE") && [ -n "$_length" ] || refuse "cannot count the characters of the title"
    [ "$_length" -le "$MAX_TITLE_LENGTH" ] || refuse "the title is longer than $MAX_TITLE_LENGTH characters"
    check_body_file
    unset GH_REPO GH_HOST
    set -- gh pr create --repo "$REPO_SLUG" --base "$BASE" --head "$BRANCH" --title "$TITLE" --body-file "$BODY_PATH"
    [ "$DRAFT" = no ] || set -- "$@" --draft
    _output=$("$@" 2>&1)
    _status=$?
    [ -z "$_output" ] || printf '%s\n' "$_output"
    if [ "$_status" -eq 0 ]; then
        sa_out result created
        exit 0
    fi
    sa_out result failed
    exit 1
}

[ $# -gt 0 ] || usage_error
case $1 in
    push)
        shift
        run_push "$@"
        ;;
    pr)
        shift
        run_pr "$@"
        ;;
    *) usage_error ;;
esac
