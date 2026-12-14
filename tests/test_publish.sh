# Test skills/sandbox-allow/scripts/publish.sh with repositories in a temporary directory. A fake git records the
# calls whose subcommand is push instead of pushing, and a fake gh records its arguments, so nothing goes over the
# network. tests/run.sh loads this file.

PUBLISH_WORK=$(mktemp -d "${TMPDIR:-/tmp}/publish-test.XXXXXX")
# Resolve symlinks (/tmp on macOS), because git prints the top of the work tree with symlinks resolved.
PUBLISH_WORK=$(CDPATH='' cd -P -- "$PUBLISH_WORK" && pwd -P)
PUBLISH_SCRIPT="$PWD/skills/sandbox-allow/scripts/publish.sh"
PUBLISH_REAL_GIT=$(command -v git)
PUBLISH_LOG="$PUBLISH_WORK/push.log"
PUBLISH_GH_LOG="$PUBLISH_WORK/gh.log"
mkdir -p "$PUBLISH_WORK/bin" "$PUBLISH_WORK/home"
: > "$PUBLISH_WORK/home/.gitconfig"

# The fake git skips the leading -c VALUE pairs. If the next argument is push, it records all the arguments, prints
# PUBLISH_FAKE_PUSH_OUTPUT, and ends with PUBLISH_FAKE_PUSH_STATUS. Any other call runs the real git.
cat > "$PUBLISH_WORK/bin/git" <<EOF
#!/bin/sh
skip=no
subcommand=
for arg do
    if [ "\$skip" = yes ]; then
        skip=no
        continue
    fi
    if [ "\$arg" = -c ]; then
        skip=yes
        continue
    fi
    subcommand=\$arg
    break
done
if [ "\$subcommand" = push ]; then
    printf '%s\n' "\$*" >> "\$PUBLISH_LOG"
    [ -z "\${PUBLISH_FAKE_PUSH_OUTPUT:-}" ] || printf '%s\n' "\$PUBLISH_FAKE_PUSH_OUTPUT"
    exit "\${PUBLISH_FAKE_PUSH_STATUS:-0}"
fi
exec '$PUBLISH_REAL_GIT' "\$@"
EOF
cat > "$PUBLISH_WORK/bin/gh" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$PUBLISH_GH_LOG"
echo https://github.com/o/r/pull/1
EOF
chmod +x "$PUBLISH_WORK/bin/git" "$PUBLISH_WORK/bin/gh"

# Run the real git without the settings of this machine.
publish_git() {
    HOME="$PUBLISH_WORK/home" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$PUBLISH_WORK/home/.gitconfig" \
        "$PUBLISH_REAL_GIT" "$@"
}

# Create a repository named argument 1 on the branch in argument 2 (feat/x by default), with origin on github.com and
# one commit. Set PUBLISH_REPO to its path.
publish_repo() {
    PUBLISH_REPO="$PUBLISH_WORK/$1"
    publish_git init -q -b "${2:-feat/x}" "$PUBLISH_REPO"
    publish_git -C "$PUBLISH_REPO" config user.name test
    publish_git -C "$PUBLISH_REPO" config user.email test@example.com
    publish_git -C "$PUBLISH_REPO" remote add origin https://github.com/o/r.git
    publish_git -C "$PUBLISH_REPO" commit -q --allow-empty -m init
}

# Run publish.sh in the directory of argument 1 with the remaining arguments. Empty the logs first.
publish_run() {
    : > "$PUBLISH_LOG"
    : > "$PUBLISH_GH_LOG"
    (
        cd "$1" || exit 99
        shift
        PATH="$PUBLISH_WORK/bin:$PATH" HOME="$PUBLISH_WORK/home" GIT_CONFIG_NOSYSTEM=1 \
            GIT_CONFIG_GLOBAL="$PUBLISH_WORK/home/.gitconfig" PUBLISH_LOG="$PUBLISH_LOG" \
            PUBLISH_GH_LOG="$PUBLISH_GH_LOG" "$TEST_SHELL" "$PUBLISH_SCRIPT" "$@"
    ) 2>&1
}

# Check that publish.sh refused in the repository of argument 2 and pushed nothing. Argument 3 is the expected
# user_command: none, or a part of the line.
publish_assert_refused() {
    output=$(publish_run "$2" push)
    assert_eq "$1: exit code 1" 1 "$?"
    assert_contains "$1: refused" "$output" "result: refused"
    assert_eq "$1: pushes nothing" "" "$(cat "$PUBLISH_LOG")"
    if [ "$3" = none ]; then
        assert_contains "$1: no command for the user" "$output" "user_command: none"
    else
        assert_contains "$1: gives the command for the user" "$output" "user_command: $3"
    fi
}

# Wrong usage.
publish_repo usage
output=$(publish_run "$PUBLISH_REPO")
assert_eq "no subcommand: exit code 2" 2 "$?"
assert_contains "no subcommand: shows the usage" "$output" "Usage: sh publish.sh push"
output=$(publish_run "$PUBLISH_REPO" fetch)
assert_eq "unknown subcommand: exit code 2" 2 "$?"
output=$(publish_run "$PUBLISH_REPO" push extra)
assert_eq "push with an argument: exit code 2" 2 "$?"
assert_eq "push with an argument: pushes nothing" "" "$(cat "$PUBLISH_LOG")"

# A branch that is not protected is pushed under the same name, without hooks and without forcing.
publish_repo plain
output=$(publish_run "$PUBLISH_REPO" push)
assert_eq "push: exit code 0" 0 "$?"
assert_contains "push: shows the result" "$output" "result: pushed"
assert_contains "push: shows the branch" "$output" "branch: feat/x"
log=$(cat "$PUBLISH_LOG")
assert_contains "push: turns off the hooks" "$log" "core.hooksPath=/dev/null"
assert_contains "push: turns off the file transport" "$log" "protocol.file.allow=never"
assert_contains "push: turns off the ext transport" "$log" "protocol.ext.allow=never"
assert_contains "push: does not run the pre-push hook" "$log" "--no-verify"
assert_contains "push: pushes the branch to origin under the same name" "$log" \
    "--set-upstream origin refs/heads/feat/x:refs/heads/feat/x"
assert_not_contains "push: does not force" "$log" "--force"
assert_not_contains "push: has no forced refspec" "$log" " +"

# A subdirectory of the work tree is the same repository.
mkdir -p "$PUBLISH_REPO/sub"
output=$(publish_run "$PUBLISH_REPO/sub" push)
assert_eq "push from a subdirectory: exit code 0" 0 "$?"

# Protected branches.
for branch in main master develop; do
    publish_repo "protected-$branch" "$branch"
    publish_assert_refused "push on $branch" "$PUBLISH_REPO" "git -C "
    assert_contains "push on $branch: the command pushes the branch" "$output" " push -u origin $branch"
done
publish_repo default-branch trunk
publish_git -C "$PUBLISH_REPO" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/trunk
publish_assert_refused "push on the default branch of origin" "$PUBLISH_REPO" "git -C "

# HEAD that is not a branch, and a branch name that is not accepted.
publish_repo detached
publish_git -C "$PUBLISH_REPO" checkout -q --detach
publish_assert_refused "push with a detached HEAD" "$PUBLISH_REPO" none
publish_repo quote "it's"
publish_assert_refused "push on a branch with a quote" "$PUBLISH_REPO" none

# Settings keys that run a command or change the destination.
key_number=0
for setting in "core.sshCommand evil" "include.path /tmp/x" "remote.origin.pushurl https://github.com/o/r.git" \
    "url.https://example.com/.insteadOf https://github.com/" "core.hooksPath .husky" "core.fsmonitor evil"; do
    key=${setting%% *}
    key_number=$((key_number + 1))
    publish_repo "key-$key_number"
    publish_git -C "$PUBLISH_REPO" config "$key" "${setting#* }"
    publish_assert_refused "push with $key" "$PUBLISH_REPO" none
done

# Remotes that are not on github.com.
for url in /tmp/x.git https://gitlab.com/o/r.git "ext::sh -c evil" https://github.com/o; do
    publish_repo remote-url
    publish_git -C "$PUBLISH_REPO" remote set-url origin "$url"
    publish_assert_refused "push to $url" "$PUBLISH_REPO" none
    rm -rf "$PUBLISH_REPO"
done
publish_repo two-urls
publish_git -C "$PUBLISH_REPO" config --add remote.origin.url https://github.com/o/s.git
publish_assert_refused "push to origin with two URLs" "$PUBLISH_REPO" none

# The other forms of github.com URLs are accepted.
for url in git@github.com:o/r.git git@github.com:o/r ssh://git@github.com/o/r ssh://git@github.com/o/r.git \
    https://github.com/o/r; do
    publish_repo github-url
    publish_git -C "$PUBLISH_REPO" remote set-url origin "$url"
    output=$(publish_run "$PUBLISH_REPO" push)
    assert_eq "push to $url: exit code 0" 0 "$?"
    rm -rf "$PUBLISH_REPO"
done

# Hooks and Git LFS.
publish_repo pre-push
mkdir -p "$PUBLISH_REPO/.git/hooks"
: > "$PUBLISH_REPO/.git/hooks/pre-push"
publish_assert_refused "push with a pre-push hook" "$PUBLISH_REPO" "git -C "
publish_repo lfs
mkdir -p "$PUBLISH_REPO/assets"
printf '%s\n' '*.png filter=lfs diff=lfs merge=lfs -text' > "$PUBLISH_REPO/assets/.gitattributes"
publish_git -C "$PUBLISH_REPO" add assets/.gitattributes
publish_git -C "$PUBLISH_REPO" commit -q -m lfs
publish_assert_refused "push with Git LFS" "$PUBLISH_REPO" "git -C "

# Outside a repository and in a bare repository.
mkdir -p "$PUBLISH_WORK/plain-directory"
publish_assert_refused "push outside a repository" "$PUBLISH_WORK/plain-directory" none
publish_git init -q --bare "$PUBLISH_WORK/bare.git"
publish_assert_refused "push in a bare repository" "$PUBLISH_WORK/bare.git" none

# A worktree is checked with its own settings too.
publish_repo with-worktree
publish_git -C "$PUBLISH_REPO" worktree add -q -b feat/wt "$PUBLISH_WORK/worktree"
output=$(publish_run "$PUBLISH_WORK/worktree" push)
assert_eq "push from a worktree: exit code 0" 0 "$?"
assert_contains "push from a worktree: pushes its branch" "$(cat "$PUBLISH_LOG")" "refs/heads/feat/wt:refs/heads/feat/wt"
publish_git -C "$PUBLISH_REPO" config extensions.worktreeConfig true
publish_git -C "$PUBLISH_WORK/worktree" config --worktree core.sshCommand evil
publish_assert_refused "push from a worktree with a key in config.worktree" "$PUBLISH_WORK/worktree" none

# A push that is not a fast-forward is left to the user.
publish_repo non-fast-forward
output=$(
    export PUBLISH_FAKE_PUSH_STATUS=1
    export PUBLISH_FAKE_PUSH_OUTPUT=' ! [rejected]        feat/x -> feat/x (non-fast-forward)'
    publish_run "$PUBLISH_REPO" push
)
assert_eq "non-fast-forward: exit code 1" 1 "$?"
assert_contains "non-fast-forward: refused" "$output" "result: refused"
assert_contains "non-fast-forward: rebasing is for the user" "$output" "Rebasing or force-pushing is for the user"
assert_contains "non-fast-forward: gives the command for the user" "$output" "user_command: git -C "

# Another failure is reported as failed.
publish_repo push-fails
output=$(
    export PUBLISH_FAKE_PUSH_STATUS=128
    export PUBLISH_FAKE_PUSH_OUTPUT='fatal: could not read Username'
    publish_run "$PUBLISH_REPO" push
)
assert_eq "push fails: exit code 1" 1 "$?"
assert_contains "push fails: shows the result" "$output" "result: failed"

# Check that pr refused in the directory of argument 2 with the arguments after it, and ran no gh.
publish_assert_pr_refused() {
    label=$1
    shift
    output=$(publish_run "$@")
    assert_eq "$label: exit code 1" 1 "$?"
    assert_contains "$label: refused" "$output" "result: refused"
    assert_eq "$label: runs no gh" "" "$(cat "$PUBLISH_GH_LOG")"
}

# Check that pr stopped with wrong usage and ran no gh.
publish_assert_pr_usage() {
    label=$1
    shift
    output=$(publish_run "$@")
    assert_eq "$label: exit code 2" 2 "$?"
    assert_eq "$label: runs no gh" "" "$(cat "$PUBLISH_GH_LOG")"
}

publish_repo pr
PR_TOP=$PUBLISH_REPO
printf '%s\n' 'The body.' > "$PR_TOP/body.md"

# A PR goes from the current branch to the base, in the repository of origin.
output=$(publish_run "$PR_TOP" pr --base develop --title 'feat: x' --body-file body.md)
assert_eq "pr: exit code 0" 0 "$?"
assert_contains "pr: shows the result" "$output" "result: created"
assert_contains "pr: shows the output of gh" "$output" "https://github.com/o/r/pull/1"
assert_eq "pr: runs gh pr create with the repository of origin and the current branch" \
    "pr create --repo o/r --base develop --head feat/x --title feat: x --body-file $PR_TOP/body.md" \
    "$(cat "$PUBLISH_GH_LOG")"
output=$(publish_run "$PR_TOP" pr --base develop --title 'feat: x' --body-file body.md --draft)
assert_eq "pr --draft: exit code 0" 0 "$?"
case $(cat "$PUBLISH_GH_LOG") in
    *" --draft") pass ;;
    *) fail "pr --draft: passes --draft to gh" "$(cat "$PUBLISH_GH_LOG")" ;;
esac
mkdir -p "$PR_TOP/sub"
output=$(publish_run "$PR_TOP/sub" pr --base develop --title 'feat: x' --body-file ../body.md)
assert_eq "pr from a subdirectory with a relative body file: exit code 0" 0 "$?"
assert_contains "pr from a subdirectory: the body file is an absolute path" "$(cat "$PUBLISH_GH_LOG")" \
    "--body-file $PR_TOP/body.md"

# Wrong usage.
publish_assert_pr_usage "pr without --base" "$PR_TOP" pr --title t --body-file body.md
publish_assert_pr_usage "pr without --title" "$PR_TOP" pr --base develop --body-file body.md
publish_assert_pr_usage "pr without --body-file" "$PR_TOP" pr --base develop --title t
publish_assert_pr_usage "pr with --base twice" "$PR_TOP" pr --base develop --base main --title t --body-file body.md
publish_assert_pr_usage "pr with --fill" "$PR_TOP" pr --base develop --title t --body-file body.md --fill
publish_assert_pr_usage "pr with --base and no value" "$PR_TOP" pr --title t --body-file body.md --base

# The base and the title.
publish_assert_pr_refused "pr to a base that starts with -" "$PR_TOP" pr --base -x --title t --body-file body.md
publish_assert_pr_refused "pr to a base with a space" "$PR_TOP" pr --base 'a b' --title t --body-file body.md
publish_assert_pr_refused "pr to the current branch" "$PR_TOP" pr --base feat/x --title t --body-file body.md
publish_assert_pr_refused "pr with an empty title" "$PR_TOP" pr --base develop --title '' --body-file body.md
publish_assert_pr_refused "pr with a newline in the title" "$PR_TOP" pr --base develop --title 'a
b' --body-file body.md
assert_contains "pr with a newline in the title: no command for the user" "$output" "user_command: none"
long_title=$(printf '%257s' '' | tr ' ' a)
publish_assert_pr_refused "pr with a title of 257 characters" "$PR_TOP" pr --base develop --title "$long_title" \
    --body-file body.md
output=$(publish_run "$PR_TOP" pr --base develop --title "${long_title#a}" --body-file body.md)
assert_eq "pr with a title of 256 characters: exit code 0" 0 "$?"

# The body file.
printf '%s\n' 'Outside.' > "$PUBLISH_WORK/outside.md"
publish_assert_pr_refused "pr with a body file outside the work tree" "$PR_TOP" pr --base develop --title t \
    --body-file "$PUBLISH_WORK/outside.md"
ln -s "$PUBLISH_WORK/outside.md" "$PR_TOP/link.md"
publish_assert_pr_refused "pr with a symlink as the body file" "$PR_TOP" pr --base develop --title t \
    --body-file link.md
ln -s "$PUBLISH_WORK" "$PR_TOP/linked-directory"
publish_assert_pr_refused "pr with a symlink in the path of the body file" "$PR_TOP" pr --base develop --title t \
    --body-file linked-directory/outside.md
printf '%s\n' 'Hard.' > "$PR_TOP/hard.md"
ln "$PR_TOP/hard.md" "$PUBLISH_WORK/hard-link.md"
publish_assert_pr_refused "pr with a body file that has a hard link" "$PR_TOP" pr --base develop --title t \
    --body-file hard.md
printf '%65537s' '' > "$PR_TOP/large.md"
publish_assert_pr_refused "pr with a body file of 65537 bytes" "$PR_TOP" pr --base develop --title t \
    --body-file large.md
printf '%65536s' '' > "$PR_TOP/limit.md"
output=$(publish_run "$PR_TOP" pr --base develop --title t --body-file limit.md)
assert_eq "pr with a body file of 65536 bytes: exit code 0" 0 "$?"
publish_assert_pr_refused "pr with a body file that does not exist" "$PR_TOP" pr --base develop --title t \
    --body-file missing.md
publish_assert_pr_refused "pr with the work tree as the body file" "$PR_TOP" pr --base develop --title t \
    --body-file .

# The command for the user is quoted for the shell and keeps --draft.
publish_assert_pr_refused "pr with a quote in the title" "$PR_TOP" pr --base develop --title "it's x" \
    --body-file "$PUBLISH_WORK/outside.md" --draft
assert_contains "pr with a quote in the title: the title is quoted" "$output" "--title 'it'\\''s x'"
case $output in
    *"user_command: "*" --draft"*) pass ;;
    *) fail "pr with --draft that is refused: the command for the user keeps --draft" "$output" ;;
esac

# The current branch.
publish_repo pr-detached
printf '%s\n' 'Body.' > "$PUBLISH_REPO/body.md"
publish_git -C "$PUBLISH_REPO" checkout -q --detach
publish_assert_pr_refused "pr with a detached HEAD" "$PUBLISH_REPO" pr --base develop --title t --body-file body.md
assert_contains "pr with a detached HEAD: no command for the user" "$output" "user_command: none"
publish_repo pr-main main
printf '%s\n' 'Body.' > "$PUBLISH_REPO/body.md"
output=$(publish_run "$PUBLISH_REPO" pr --base develop --title t --body-file body.md)
assert_eq "pr from main: exit code 0 (the name of the head is not refused)" 0 "$?"
assert_contains "pr from main: the head is main" "$(cat "$PUBLISH_GH_LOG")" "--head main"

# The settings and the remote are checked as for push.
publish_repo pr-key
printf '%s\n' 'Body.' > "$PUBLISH_REPO/body.md"
publish_git -C "$PUBLISH_REPO" config core.sshCommand evil
publish_assert_pr_refused "pr with core.sshCommand" "$PUBLISH_REPO" pr --base develop --title t --body-file body.md

rm -rf "$PUBLISH_WORK"
