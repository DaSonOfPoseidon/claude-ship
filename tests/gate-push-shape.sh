#!/bin/sh
# Tests which commands the review gate reads as a canonical push, the directory and the tag a push names, and the settings
# that change what a push sends.
set -u
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
repo= # the current fixture, set by the library's `fixture`
. "$root/tests/lib/gate-push.sh"

fixture https://github.com/acme/app.git
# The gate starts a review only for a canonical push: one statement, `git push ARGS` or `cd DIR && git push ARGS` (or either
# piped on), whose git command is the first of its pipeline. Anything else passes to the pre-push check (docs/gate.md ›
# Command reading). A canonical push that the tree doesn't describe as the push shape blocks: a word that isn't literal text,
# an assignment, a negation, `&`, a redirect to a file, a here-string, a second `cd`, or a pipe into anything but tail, head,
# cat and grep.
expect 2 'git push origin "$b"'
expect 2 'git push $(echo origin) HEAD'
expect 2 'git push origin HEAD*'
expect 2 'git push origin {HEAD,main}'
expect 2 'git push origin "$(echo HEAD)"'
expect 2 'cd "$d" && git push'
expect 0 'cd ~ && git push'
expect 2 'cd -P . && git push'
expect 2 'cd a b && git push'
expect 2 'cd "" && git push'
expect 2 'cd a && cd b && git push'
expect 0 'cd a && git push && cd b'
expect 2 'x=1 git push'
expect 2 'GIT_DIR=/x git push'
expect 0 '(git push origin HEAD)'
expect 0 '{ git push; }'
expect 0 'git push origin HEAD; echo'
expect 2 'git push origin HEAD;'
expect 2 'git push & '
expect 2 '! git push origin HEAD'
expect 2 'git push origin HEAD >/tmp/out'
expect 2 'git push origin HEAD <<<x'
expect 2 'git push origin HEAD 2>&1 >out.log'
expect 2 'git push origin HEAD {v}>&1'
expect 2 'git push origin HEAD |& tail'
expect 2 'git push origin HEAD | tail -1 | tee f'
expect 2 'git push origin HEAD | sh'
expect 2 'git push | tee f'
expect 2 'git push | grep "$x"'
expect 2 'git push origin HEAD | ./tail'
expect 0 'git push origin HEAD || true'
expect 2 "git push '' HEAD"
expect 0 'cat x | git push origin HEAD'
expect 0 'if true; then git push origin HEAD; fi'
expect 0 'git push origin HEAD
git push origin HEAD'
expect 2 'git push -c push.default=matching'
expect 2 'git -c push.default=matching push'
expect 2 'git -C . -C . push origin HEAD'
expect 2 'git -C "$d" push origin HEAD'
expect 2 'git --git-dir=x push origin HEAD'
expect 2 'git push origin HEAD:other'
# The directory of `cd DIR && git push` and `git -C DIR push` is one literal path, `~` expanded to the home directory and a
# relative one resolved from the session's directory; anything else can't be followed.
cp -R "$repo" "$HOME/hrepo"
expect 0 'cd ~/hrepo && git push origin HEAD'
expect 0 'git -C ~/hrepo push origin HEAD'
expect 0 "git -C ../$(basename "$HOME")/hrepo push origin HEAD"
rm -f "$HOME"/hrepo/.git/review-gate/*.pass
expect 2 'cd ~/hrepo && git push origin HEAD'
expect 2 'git -C ~/hrepo push origin HEAD'
rm -rf "$HOME/hrepo"
expect 2 'cd ~nobody/x && git push'
expect 2 'git -C ~nobody/x push'
expect 2 'git -C "$d" push'
expect 2 'git -C "" push'
expect 2 'cd - && git push'
expect 2 'cd -P . && git push'
expect 2 'git -C a -C b push'
# A command that is not a canonical push is left to the pre-push check (docs/gate.md › Command reading), whatever else it
# mentions: a wrapper, a shell, a compound command, a script or an alias; the heredoc and the `Foo=1` word of #193 and #192.
expect 0 'git add -A && git commit -m x && git push'
expect 0 '(cd x; git push)'
expect 0 "bash -c 'git push'"
expect 0 'xargs git push </dev/null'
expect 0 './scripts/release.sh'
expect 0 'git p'
expect 0 'gh pr create --fill'
expect 0 'timeout 60 git push'
expect 0 'git commit -m "Closes=1 note" && echo Foo=bar'
expect 0 'cat >/tmp/x <<'\''EOF'\''
git push origin HEAD
EOF'
# A `cd` or `-C` that may not run is not followed: such a command is not a canonical push, so the gate leaves it to the
# pre-push check.
expect 0 'if false; then cd /tmp; fi; git push origin HEAD'
expect 0 'true || cd /tmp; git push origin HEAD'
expect 0 'true || git -C /tmp push origin HEAD'
expect 0 '{ cd /tmp; git push origin HEAD; }'
# The shape rules apply where the gate does: a repo that has not opted in, or a remote that isn't GitHub's, is left alone.
mkdir -p "$tmp/offbin"
printf '#!/bin/sh\necho false\n' >"$tmp/offbin/gh"
chmod +x "$tmp/offbin/gh"
expect_off() {
	jq -nc --arg c "$2" --arg d "$repo" '{tool_name: "Bash", tool_input: {command: $c}, cwd: $d}' |
		PATH=$tmp/offbin:$PATH sh "$root/hooks/review-gate.sh" >/dev/null 2>"$tmp/err"
	rc=$?
	if [ "$rc" != "$1" ]; then
		echo "FAIL (exit $rc, want $1; opted out): $2"
		sed 's/^/  /' "$tmp/err"
		fail=1
	fi
}
expect_off 0 'git push origin HEAD && echo done'
# A repo that never opted in is none of the gate's business, whatever its core.hooksPath says.
git -C "$repo" config core.hooksPath .husky
expect_off 0 'ls'
expect_off 0 'git commit -m x && git push'
git -C "$repo" config --unset core.hooksPath
scan=$REVIEW_GATE_SCAN_ROOT
git init -q "$scan/husky"
git -C "$scan/husky" remote add origin https://github.com/acme/husky.git
git -C "$scan/husky" config core.hooksPath .husky
expect_off 0 'ls'
git -C "$scan/husky" config --unset core.hooksPath
expect_off 0 'git push origin HEAD > out.txt'
# ...but a directory the gate can't read could be an opted-in repo, so a canonical push from one blocks there too.
expect_off 2 'cd "$d" && git push origin HEAD'
expect_off 2 'git -C "$d" push origin HEAD'
expect_off 2 'cd a && cd b && git push origin HEAD'
# `cd DIR && git push` and `git -C DIR push` are judged in DIR: only acme/inrepo has opted in here, and it is reached as
# <cd target>/sub, while the session's own `sub` is another repo.
mkdir -p "$tmp/selbin" "$tmp/inrepo"
printf '#!/bin/sh\ncase "$*" in *acme/inrepo*) echo true ;; *) echo false ;; esac\n' >"$tmp/selbin/gh"
chmod +x "$tmp/selbin/gh"
git init -q -b feat "$tmp/inrepo/sub"
git -C "$tmp/inrepo/sub" remote add origin https://github.com/acme/inrepo.git
git init -q -b feat "$repo/sub"
git -C "$repo/sub" remote add origin https://github.com/acme/app.git
jq -nc --arg c "cd $tmp/inrepo && git -C sub push origin HEAD >out.txt" --arg d "$repo" '{tool_name: "Bash", tool_input: {command: $c}, cwd: $d}' |
	PATH=$tmp/selbin:$PATH sh "$root/hooks/review-gate.sh" >/dev/null 2>"$tmp/err"
rc=$?
if [ "$rc" != 2 ] || ! grep -q 'reviews HEAD' "$tmp/err"; then
	echo "FAIL (exit $rc, want 2 for the shape): a relative -C after a cd"
	sed 's/^/  /' "$tmp/err"
	fail=1
fi
# The same push from the session's own `sub` (acme/app, not opted in under selbin) is none of the gate's business.
jq -nc --arg c "git -C sub push origin HEAD >out.txt" --arg d "$repo" '{tool_name: "Bash", tool_input: {command: $c}, cwd: $d}' |
	PATH=$tmp/selbin:$PATH sh "$root/hooks/review-gate.sh" >/dev/null 2>"$tmp/err"
rc=$?
if [ "$rc" != 0 ]; then
	echo "FAIL (exit $rc, want 0): a relative -C in a repo that did not opt in"
	sed 's/^/  /' "$tmp/err"
	fail=1
fi
# A `gh api` write with gh's `{owner}/{repo}` placeholder goes to whichever repo gh finds where it runs, so a `cd` before it counts
# even when the command is no canonical push: here the session's repo has not opted in and the `cd` target has.
gh_here() {
	jq -nc --arg c "$2" --arg d "$repo" '{tool_name: "Bash", tool_input: {command: $c}, cwd: $d}' |
		PATH=$tmp/selbin:$PATH sh "$root/hooks/review-gate.sh" >/dev/null 2>"$tmp/err"
	rc=$?
	if [ "$rc" != "$1" ]; then
		echo "FAIL (exit $rc, want $1): $2"
		sed 's/^/  /' "$tmp/err"
		fail=1
	fi
}
gh_here 0 'gh api -X POST repos/{owner}/{repo}/pulls'
gh_here 0 'cd sub && gh api -X POST repos/{owner}/{repo}/pulls'
gh_here 2 "cd $tmp/inrepo/sub && gh api -X POST repos/{owner}/{repo}/pulls"
gh_here 2 "cd $tmp/inrepo/sub; gh api -X POST repos/{owner}/{repo}/pulls | cat"
gh_here 2 "cd $tmp/inrepo && cd sub && gh api -X POST repos/{owner}/{repo}/pulls"
gh_here 2 "true || cd $tmp/inrepo/sub; gh api -X POST repos/{owner}/{repo}/pulls"
gh_here 2 "sh -c 'cd $tmp/inrepo/sub && gh api -X POST repos/{owner}/{repo}/pulls'"
gh_here 2 "sh -c \"echo x; cd $tmp/inrepo/sub; gh api -X POST repos/{owner}/{repo}/pulls\""
gh_here 0 'echo cd && gh api -X POST repos/{owner}/{repo}/pulls'
gh_here 2 'cd "$d" && gh api -X POST repos/{owner}/{repo}/pulls'
gh_here 2 "cd $tmp/inrepo/sub && cd - && gh api -X POST repos/{owner}/{repo}/pulls"
rm -rf "$repo/sub"
fixture /tmp/elsewhere.git
expect 0 'git push origin HEAD && echo done'
fixture https://github.com/acme/app.git
expect 0 'true || cd /tmp; gh pr create --title t'
expect 0 'if false; then cd /tmp; fi; gh pr create --title t'
expect 0 '{ cd /tmp; gh pr create --title t; }'
expect 2 'git push origin HEAD # x'
expect 2 'git push origin HEAD # && rm x'
expect 2 'git push origin HEAD
# x'
expect 2 '# x
git push origin HEAD'
expect 2 'git push --tags origin HEAD'
# A push of one existing tag to origin sends no HEAD, so HEAD needs no review here (this fixture has none): the pre-push
# check judges the tag's commit (claude-ship #230). Only these shapes: `git push [-f|--force] origin <tag>` and
# `... origin refs/tags/<tag>`, with `-C DIR` and `cd DIR &&` as for any push.
fixture https://github.com/acme/app.git nopass
git -C "$repo" tag v1
git -C "$repo" -c user.name=t -c user.email=t@t tag -a -m t v2
git -C "$repo" branch dev
git -C "$repo" tag dev
expect 0 'git push origin v1'
expect 0 'git push -f origin v1'
expect 0 'git push --force origin v1'
expect 0 'git push origin v1 -f'
expect 0 'git push origin refs/tags/v1'
expect 0 'git push -f origin refs/tags/v2'
expect 0 "cd $repo && git push -f origin v1"
expect 0 "git -C $repo push -f origin v1"
expect 0 'git push origin v1 2>&1 | tail -3'
expect 0 'git push origin refs/tags/dev'
# Anything else still blocks (nothing but HEAD reaches the review, which blocks a HEAD with no pass here).
expect 2 'git push origin v9'
expect 2 'git push origin refs/tags/v9'
expect 2 'git push origin refs/heads/v1'
expect 2 'git push origin HEAD:refs/tags/v1'
expect 2 'git push origin v1:refs/heads/main'
expect 2 'git push origin v1:refs/tags/v1'
expect 2 'git push origin v1 v2'
expect 2 'git push origin v1 HEAD'
expect 2 'git push origin tag v1'
expect 2 'git push upstream v1'
expect 2 'git push v1'
expect 2 'git push --tags origin'
expect 2 'git push origin v1 --tags'
expect 2 'git push --delete origin v1'
expect 2 'git push origin :v1'
expect 2 'git push origin +v1'
expect 2 'git push --force-with-lease origin v1'
expect 2 'git push -u origin v1'
expect 2 'git push --mirror origin v1'
expect 2 'git push --no-verify origin v1'
expect 2 'git push origin "$t"'
expect 2 'git push origin v*'
expect 2 'git -c push.followTags=false push origin v1'
expect 2 'git push origin v1 >/tmp/out'
# A tag push in a chain is no canonical push: the gate leaves it to the pre-push check, which judges the tag's commit.
expect 0 'git push origin v1; git push origin v1'
expect 0 'git status && git push origin v1'
expect 0 'git push origin v1 && git status'
# A bare name that is also a branch, or HEAD, isn't a tag (git calls the first ambiguous); the HEAD review applies.
expect 2 'git push origin dev'
git -C "$repo" tag HEAD
expect 2 'git push origin HEAD'
git -C "$repo" tag -d HEAD >/dev/null
# Settings that make a push send more than its words say still block a tag push.
git -C "$repo" config push.followTags true
expect 2 'git push origin v1'
git -C "$repo" config --unset push.followTags
git -C "$repo" config remote.origin.mirror true
expect 2 'git push origin v1'
git -C "$repo" config --unset remote.origin.mirror
expect 0 'git push origin v1'
git -C "$repo" remote add other https://github.com/acme/app.git
expect 2 'git push other v1'
# `-C` names the repo that is pushed from, quoted or not, so its state is the one that is checked.
fixture https://github.com/acme/app.git nopass
other=$repo
fixture https://github.com/acme/app.git
expect 2 "git -C $other push origin HEAD | tail -1"
expect 2 "git -C \"$other\" push origin HEAD"
# Quoted text that mentions a push is not a push.
expect 0 'gh pr create --title t --body "see git push"'
# (Blocked before the syntax-tree filter, which sees that no git runs: claude-ship #135.)
expect 0 'echo "git push" && echo done'
expect 0 'gh pr create --body "costs $5, see git push"'
expect 0 'gh pr create --body "see git push" && git config push.followTags true'
expect 0 'gh pr create --body "$(git config push.followTags true; git push origin HEAD)"'
# A gh comment/close body that mentions a push, however often or in whatever form, is data (#56).
expect 0 'gh issue comment 36 --body "a && git push origin HEAD and b && git push origin HEAD"'
expect 0 'gh issue comment 36 --body "./echo && git push origin HEAD and /tmp/ls && git push origin HEAD both exit 2"'
expect 0 'gh issue comment 36 --body '\''exits 2: `git push origin HEAD` exits 2'\'''
expect 0 'gh issue comment 36 --body "git push -c x upstream main"'
expect 0 'gh pr comment 7 --body "git push --force other main"'
expect 0 'gh issue close 36 --comment "fixed; git push origin HEAD was read twice: git push origin HEAD"'
expect 0 'gh pr close 7 -c "git push origin HEAD"'
# Outside that single command the chain is no canonical push: the gate lets it by and the pre-push check judges the push.
expect 0 'gh issue comment 1 --body "x" && git push origin main'
expect 0 'gh issue comment 1 --body "x" && git push origin HEAD'
expect 0 'gh issue comment 1 --body "$(git push)"'
expect 0 'gh issue comment 1 --body "`git push origin HEAD`"'
expect 0 'gh issue comment 1 --body "a git push origin HEAD b git push origin HEAD" ; git push origin main'
expect 0 'gh issue comment 1 --body x
git push origin main'
expect 0 'gh issue close 1 --comment "x" && git push origin main'
expect 0 'FOO=1 gh issue comment 1 --body "git push" && git push origin main'
expect 0 'gh -R o/r issue comment 1 --body "git push" && git push origin main'
expect 0 'gh issue comment 1 --body "git push" & git push origin main'
expect 0 'gh issue comment 1 --body "git push" | git push origin main'
expect 0 'gh issue comment 1 --body "git push" > out && git push origin main'
expect 0 'gh issue comment 1 --body-file <(git push origin main) --body "git push"'
expect 0 'gh pr merge 1 --body "git push origin HEAD and git push origin HEAD"'
# A quoted push still runs under `sh -c` and `eval`.
expect 0 'sh -c "git config push.followTags true; git push origin HEAD"'
expect 0 "bash -c 'git status && git push origin HEAD'"
expect 0 'eval "git status; git push origin HEAD"'

# Anything else in the command may change what the push sends after the gate read it.
# Codex round 2: `--output` rewrites the branch ref; an included config file can have any name.
expect 0 'git show --format=%H --no-patch --output=.git/refs/heads/feat evil && git push origin HEAD'
expect 0 "printf '[remote \"origin\"]\\nmirror = true\\n' > /tmp/settings && git push"
expect 0 'git status && git push origin HEAD'
expect 0 'git status; git push origin HEAD'
expect 0 'git ls-remote origin && git push origin HEAD'
expect 0 'git --no-pager log -1 && git -C . push origin HEAD'
expect 0 'git diff --output=.git/config && git push'
expect 0 'echo hi && git push origin HEAD'
expect 0 'true || git push origin HEAD'
expect 0 'git push origin HEAD && git status'
expect 0 'git push origin HEAD; echo done'
expect 2 'git push origin HEAD > out.txt'
expect 2 'git push origin HEAD 2>err.log'
expect 2 'git push origin HEAD >&2.txt'
expect 2 'git push origin HEAD >&1/x'
expect 2 'git push origin HEAD 2>&1.log'
expect 2 'git push origin HEAD >&2-x'
expect 2 'git push origin HEAD &>/dev/null.log'
expect 2 'git push origin HEAD >/dev/null,x'
expect 2 'git push origin HEAD 2>/dev/stderr:x'
expect 2 'git push origin HEAD &>/dev/stdout+x'
expect 2 'git push origin HEAD >&2,x'
expect 2 "git push origin HEAD >&2'.txt'"
expect 2 "git push origin HEAD >/dev/null'x'"
expect 2 "git push origin HEAD &>/dev/null'x'"
expect 0 'git push origin HEAD 2>&1; tail -1 x'
expect 2 'git push origin HEAD >> /dev/null.x'
expect 2 'git push origin HEAD | tee out.txt'
expect 2 'git push origin HEAD | sh'
expect 0 'git push origin HEAD | tail -3 && git status'
expect 0 "cd $repo && echo x && git push origin HEAD"
expect 2 'git push origin HEAD $(git status)'
expect 2 'git push origin HEAD `git status`'
expect 0 '(git status; git push origin HEAD)'
expect 2 'git push origin HEAD &'
expect 2 'git push origin HEAD < input'
expect 0 'git push origin HEAD
git status'
expect 2 'FOO=1 git push origin HEAD'
# A fetch can move the branch the gate just reviewed (`--update-head-ok`).
expect 0 'git fetch --update-head-ok origin main:feat && git push origin HEAD'
# Config written earlier in the same command is read by the push but not by the gate.
expect 0 'git config push.followTags true && git push origin HEAD'
expect 0 'git -C . config remote.origin.mirror true; git push origin HEAD'
expect 0 'git remote set-url --push origin https://github.com/acme/other.git && git push origin HEAD'
expect 0 'git branch -u origin/main && git push'
expect 0 'git commit -qm x && git push origin HEAD'
expect 0 'git symbolic-ref HEAD refs/heads/other && git push'
expect 0 'git --no-pager config push.followTags true && git push origin HEAD'
expect 0 'git -p remote set-url origin /tmp/x && git push origin HEAD'
expect 0 'git -C . --no-pager branch -u origin/main && git push'
expect 0 'sh -c "git config push.default matching" && git push'
expect 0 'echo "[push] followTags = true" >> .git/config && git push origin HEAD'
expect 0 'printf x >> ~/.gitconfig; git push origin HEAD'
expect 0 'cat x >> ~/.config/git/config; git push origin HEAD'
expect 0 'cat x >> /etc/gitconfig; git push'

[ "$fail" = 0 ] && echo "gate-push-shape: ok"
exit "$fail"
