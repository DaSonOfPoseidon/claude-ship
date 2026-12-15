#!/bin/sh
# Tests the review gate's checks around a push: what may stand next to it (claude-ship #14, #25), `--no-verify`, and the
# pre-push check that must be on (core.hooksPath). The other parts are tests/gate-push-*.sh.
set -u
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
repo= # the current fixture, set by the library's `fixture`
. "$root/tests/lib/gate-push.sh"

fixture https://github.com/acme/app.git
expect 0 'git push -u origin HEAD'
# Allowed next to a push: a leading `cd <dir> &&`, harmless redirects, and trailing pipes into read-only filters.
expect 0 "cd $repo && git push origin HEAD"
expect 0 'git push origin HEAD 2>&1'
expect 0 'git push origin HEAD >/dev/null 2>&1'
expect 0 'git push origin HEAD 2>/dev/null'
expect 0 'git push origin HEAD > /dev/stdout'
expect 0 'git push origin HEAD 2>&1 | tail -3'
expect 0 'git push origin HEAD >&2'
expect 0 'git push origin HEAD >&-'
expect 0 'git push origin HEAD 2>&1 | tail -3 2>&1'
expect 0 'git push origin HEAD 2>&1 | grep -v hint | head -5'
expect 0 'git -C . push origin HEAD | cat'
expect 0 "cd $repo && git push -u origin HEAD 2>&1 | tail -3"
# The shape is read from the syntax tree, so quoting and line continuations don't change it: a quoted directory with
# spaces (#39), a push continued onto a second line (#42), `--quiet` and `--verbose` (#83), and a quoted redirect
# target (#99). Equivalent spellings pass; anything else in the command still blocks.
cp -R "$repo" "$tmp/dir with space"
expect 0 "cd \"$tmp/dir with space\" && git push origin HEAD"
expect 0 "cd '../dir with space' && git push -u origin HEAD 2>&1 | tail -3"
expect 0 'git push -u \
origin HEAD'
expect 0 'git push --quiet origin HEAD'
expect 0 'git push --verbose origin HEAD'
expect 0 "git push origin HEAD >'/dev/null'"
expect 0 'git push origin HEAD 2>"/dev/null" | tail -1'
expect 0 'git push origin HEAD 2>&1 | tail -3 | head -1'
expect 0 "'git' push \"origin\" HEAD"
expect 0 'git pu\
sh origin HEAD'
expect 0 'git push origin HEAD 3>&-'
# The git hook that checks Claude's pushes (hooks/git-hook.sh) must stay on: `--no-verify` and a write of
# core.hooksPath skip it, so they block, with or without a push, in any spelling the tree shows. Reading the setting
# and text that only mentions the name are fine. `commit --no-verify` and `-n` skip the pre-commit lint, so they block
# too (below).
expect 2 'git push --no-verify origin HEAD'
expect 2 'git push origin HEAD --no-verify'
expect 2 'git -C . push --no-verify'
expect 2 'git push -u --no-verify origin HEAD'
expect 2 "cd $repo && git push --no-verify"
expect 2 'git push origin HEAD --no-verify 2>&1 | tail -3'
expect 2 'sh -c "git push --no-verify"'
expect 2 'sudo git push --no-verify'
expect 2 'git config --global core.hooksPath /dev/null'
expect 2 'git config core.hooksPath /dev/null'
expect 2 'git config --unset core.hookspath'
expect 2 'git config --global --unset-all core.hooksPath'
expect 2 'git config --global --add core.hooksPath /x'
expect 2 'git config --replace-all CORE.HOOKSPATH /x'
expect 2 'git config -f /tmp/c core.hooksPath /x'
expect 2 'git config set core.hooksPath /x'
expect 2 'git config unset core.hooksPath'
expect 2 'git -c core.hooksPath=/dev/null push'
expect 2 'git -c core.hooksPath=/dev/null status'
expect 2 'git -c core.hookspath=/dev/null status'
expect 2 'git -ccore.hooksPath=/dev/null status'
expect 2 'git -c user.name=t -c core.hooksPath= status'
expect 2 'git --config-env=core.hooksPath=X status'
expect 2 'git --config-env core.hooksPath=X status'
expect 2 'git -C . -c core.hooksPath=/x commit -m x'
expect 2 'sh -c "git config --global core.hooksPath /dev/null"'
expect 2 'env FOO=1 git config core.hooksPath /x'
expect 0 'git config --get core.hooksPath'
expect 0 'git config --global --get core.hooksPath'
expect 0 'git config --get-all core.hooksPath'
expect 0 'git config --get-regexp hooks'
expect 0 'git config --list'
expect 0 'git config -l'
expect 0 'git config core.hooksPath'
expect 0 'git config --global core.hooksPath'
expect 0 'git config get core.hooksPath'
expect 0 'git config user.name t'
expect 0 'git -c user.name=t status'
expect 0 'git grep hooksPath'
expect 0 'git log --grep hooksPath'
expect 0 'grep -n hooksPath docs/gate.md'
expect 0 'echo "core.hooksPath"'
# `git commit --no-verify` and `-n` (alone or in a short bundle) skip the pre-commit lint and the repo's own hooks, so
# they block in any repo (#269). A short bundle counts when `n` comes before a letter that takes a value (m F C c t u S);
# the word after a bare -m/-F/-C/-c/-t and the words after `--` are values and operands. Abbreviated long options are
# out of scope (AGENTS.md > Gate scope).
expect 2 'git commit --no-verify -m x'
expect 2 'git commit -m x --no-verify'
expect 2 'git commit -n -m x'
expect 2 'git commit -nm x'
expect 2 'git commit -anm x'
expect 2 'git commit -m x -n'
expect 2 'git commit --amend -n --no-edit'
expect 2 'git -C . commit -n -m x'
expect 2 "cd $repo && git commit -n"
expect 2 'git commit -m x -- a && git commit -n'
expect 2 'sh -c "git commit -n -m x"'
expect 2 'git commit -am x -n'
expect 2 'git commit -S -n -m x'
expect 2 'git commit -qn -m x'
expect 0 'git commit -m -n'
expect 0 'git commit -mn'
expect 0 'git commit -m "fix -n"'
expect 0 'git commit -m "fix --no-verify"'
expect 0 'git commit -- -n'
expect 0 'git commit -- --no-verify'
expect 0 'git commit -am x'
expect 0 'git commit -am -n'
expect 0 'git commit -S -m x'
expect 0 'git commit -F -n'
expect 0 'git commit -C -n'
expect 0 'git commit -uno -m x'
expect 0 'git commit --message -n'
expect 0 'git commit --amend --no-edit'
expect 0 'git status -n'
expect 0 'git clean -n'
expect 0 'git push -n origin HEAD'
expect 0 'echo "git commit -n"'
expect 0 'git log --grep "commit --no-verify"'
expect 2 'git commit -n'
grep -q 'pre-commit' "$tmp/err" && grep -q '! git commit --no-verify' "$tmp/err" || {
	echo "FAIL: the commit --no-verify block lacks its advice"
	sed 's/^/  /' "$tmp/err"
	fail=1
}
# A repo that is not opted in, and a directory that is no repo, are held to it too: the lint runs in every repo.
nogit=$tmp/nogit
mkdir -p "$nogit"
keep=$repo
fixture https://example.com/acme/app.git
expect 2 'git commit --no-verify -m x'
expect 2 'git commit -n -m x'
expect 0 'git commit -m x'
repo=$nogit
expect 2 'git commit --no-verify -m x'
expect 0 'git commit -m x'
repo=$keep
# The check before a push: the gate wants the hook active where the push runs (core.hooksPath at ours, with an
# executable pre-push), else a push would skip the review the hook enforces. The harness HOME above has both.
gitcfg=$HOME/.gitconfig
cp "$gitcfg" "$tmp/gitconfig.good"
: >"$gitcfg"
expect 2 'git push -u origin HEAD'
grep -q "in $repo (core.hooksPath is '')" "$tmp/err" && grep -q 'install.sh' "$tmp/err" || {
	echo "FAIL: the unset-hooksPath block lacks its advice"
	sed 's/^/  /' "$tmp/err"
	fail=1
}
git config -f "$gitcfg" core.hooksPath /elsewhere
expect 2 'git push -u origin HEAD'
grep -q "in $repo (core.hooksPath is '/elsewhere')" "$tmp/err" || {
	echo "FAIL: the block doesn't name the other path"
	sed 's/^/  /' "$tmp/err"
	fail=1
}
cp "$tmp/gitconfig.good" "$gitcfg"
chmod -x "$HOME/.claude/git-hooks/pre-push"
expect 2 'git push -u origin HEAD'
rm -f "$HOME/.claude/git-hooks/pre-push"
expect 2 'git push -u origin HEAD'
# Every Bash command in an opted-in repo is held to it, not only a push: a push that is no canonical push is left to the
# pre-push check, so the check must be on whatever the command says (docs/gate.md › Pre-push check). Here the executable
# pre-push is gone, so a plain `ls` blocks too.
expect 2 'git status'
expect 2 'ls'
printf '#!/bin/sh\nexit 0\n' >"$HOME/.claude/git-hooks/pre-push"
chmod +x "$HOME/.claude/git-hooks/pre-push"
# A repo-level override of core.hooksPath is what git would use, so it counts.
git -C "$repo" config core.hooksPath /elsewhere
expect 2 'git push -u origin HEAD'
# A repo's own core.hooksPath (husky and the like) switches the pre-push check off for any push, however it starts: every command
# blocks, with advice for the user, and the global setup passes everything that is no canonical push.
git -C "$repo" config core.hooksPath .husky
expect 2 'git commit -m x && git push'
expect 2 "bash -c 'git push'"
expect 2 'ls'
grep -q 'core.hooksPath is .\.husky' "$tmp/err" && grep -q 'unset' "$tmp/err" || {
	echo "FAIL: the block for a repo-local core.hooksPath lacks its advice"
	sed 's/^/  /' "$tmp/err"
	fail=1
}
git -C "$repo" config --unset core.hooksPath
# A checkout under the scan root (REVIEW_GATE_SCAN_ROOT, set by gate_git_hooks; /srv/CodeServer in use) whose local config overrides
# core.hooksPath blocks every command once the repo is opted in, wherever the command goes: no `cd` or `git -C` is read.
scan=$REVIEW_GATE_SCAN_ROOT
git init -q -b feat "$scan/husky"
git -C "$scan/husky" remote add origin https://github.com/acme/other.git
git -C "$scan/husky" config core.hooksPath .husky
expect 2 "cd -P $scan/husky && git commit -m x && git push"
# The round-3 P0 shape: a canonical push after `cd -P`, then more commands.
expect 2 "cd -P $scan/husky && git push && git status"
expect 2 'ls'
expect 2 './scripts/release.sh'
expect 2 "git -C $scan/husky status"
grep -q "$scan/husky" "$tmp/err" && grep -q '\.husky' "$tmp/err" && grep -q 'unset' "$tmp/err" || {
	echo "FAIL: the block for another checkout's core.hooksPath lacks its path or advice"
	sed 's/^/  /' "$tmp/err"
	fail=1
}
# A config.worktree override counts, and so does one in a checkout's linked-worktree config.
git -C "$scan/husky" config --unset core.hooksPath
expect 0 'ls'
printf '[core]\n\thooksPath = .husky\n' >"$scan/husky/.git/config.worktree"
expect 2 'ls'
rm -f "$scan/husky/.git/config.worktree"
mkdir -p "$scan/husky/.git/worktrees/w1"
printf '[core]\n\thooksPath = /elsewhere\n' >"$scan/husky/.git/worktrees/w1/config.worktree"
expect 2 'ls'
rm -rf "$scan/husky/.git/worktrees"
# The deployed path itself is no override, and a key in another section is not one.
git -C "$scan/husky" config core.hooksPath "$HOME/.claude/git-hooks"
expect 0 'ls'
git -C "$scan/husky" config --unset core.hooksPath
git -C "$scan/husky" config alias.hooksPath .husky
expect 0 'ls'
git -C "$scan/husky" config --unset alias.hooksPath
# No override anywhere: everything that is no canonical push passes.
expect 0 "cd -P $scan/husky && git commit -m x && git push"
expect 0 'git push -u origin HEAD'
expect 0 'ls'
expect 0 'git commit -m x && git push'
expect 0 "bash -c 'git push'"
# The deployed location follows CLAUDE_HOME, as install.sh does.
mkdir -p "$tmp/chome/git-hooks"
printf '#!/bin/sh\nexit 0\n' >"$tmp/chome/git-hooks/pre-push"
chmod +x "$tmp/chome/git-hooks/pre-push"
jq -nc --arg c 'git push -u origin HEAD' --arg d "$repo" '{tool_name: "Bash", tool_input: {command: $c}, cwd: $d}' |
	CLAUDE_HOME=$tmp/chome PATH=$tmp/bin:$PATH sh "$root/hooks/review-gate.sh" >/dev/null 2>"$tmp/err"
[ $? = 2 ] && grep -q "core.hooksPath is '$HOME/.claude/git-hooks'" "$tmp/err" || {
	echo "FAIL: CLAUDE_HOME's git-hooks isn't the directory the gate wants"
	sed 's/^/  /' "$tmp/err"
	fail=1
}
git config -f "$gitcfg" core.hooksPath "$tmp/chome/git-hooks"
jq -nc --arg c 'git push -u origin HEAD' --arg d "$repo" '{tool_name: "Bash", tool_input: {command: $c}, cwd: $d}' |
	CLAUDE_HOME=$tmp/chome PATH=$tmp/bin:$PATH sh "$root/hooks/review-gate.sh" >/dev/null 2>"$tmp/err"
[ $? = 0 ] || {
	echo "FAIL: a push with CLAUDE_HOME's hooks active was blocked"
	sed 's/^/  /' "$tmp/err"
	fail=1
}
cp "$tmp/gitconfig.good" "$gitcfg"
# core.hooksPath is judged where git reads it, per checkout (claude-ship #241): with extensions.worktreeConfig a worktree's own
# config.worktree beats the shared .git/config, so a shared `.husky` is no override in a worktree that sets the deployed path, and
# a deployed shared value is no protection in one that sets `.husky`. A linked worktree of the session's repo:
deployed=$HOME/.claude/git-hooks
# A push in a repo the session's own is not (a `cd`), where the hook is off, names that repo and its value (claude-ship #239).
fixture https://github.com/acme/app.git
session_repo=$repo
fixture https://github.com/acme/app.git
git -C "$repo" config core.hooksPath .husky
other=$repo
repo=$session_repo
expect 2 "cd $other && git push origin HEAD"
grep -q "in $other (core.hooksPath is '.husky')" "$tmp/err" || {
	echo "FAIL: the push-site block doesn't name the repo and its value"
	sed 's/^/  /' "$tmp/err"
	fail=1
}
fixture https://github.com/acme/app.git
main_repo=$repo
git -C "$main_repo" worktree add -q "$tmp/wt1" -b wtbranch
git -C "$main_repo" config extensions.worktreeConfig true
git -C "$main_repo" config core.hooksPath .husky
repo=$tmp/wt1
expect 2 'ls'
git -C "$repo" config --worktree core.hooksPath "$deployed"
expect 0 'ls'
expect 0 'git push -u origin HEAD'
git -C "$main_repo" config core.hooksPath "$deployed"
git -C "$repo" config --worktree core.hooksPath .husky
expect 2 'ls'
expect 2 'git push -u origin HEAD'
grep -q "in $repo (core.hooksPath is '.husky')" "$tmp/err" || {
	echo "FAIL: the block for a worktree's config.worktree doesn't name the worktree and its value"
	sed 's/^/  /' "$tmp/err"
	fail=1
}
git -C "$repo" config --worktree --unset core.hooksPath
expect 0 'ls'
# An explicitly empty value is an override too, not "no override": its effective value is empty, and the empty one differs from the
# deployed path all the same.
git -C "$repo" config --worktree --unset core.hooksPath
git -C "$main_repo" config core.hooksPath ""
expect 2 'ls'
expect 2 'git push -u origin HEAD'
git -C "$main_repo" config core.hooksPath "$deployed"
git -C "$repo" config --worktree core.hooksPath ""
expect 2 'ls'
git -C "$repo" config --worktree --unset core.hooksPath
expect 0 'ls'
git -C "$main_repo" config --unset core.hooksPath
git -C "$main_repo" config --unset extensions.worktreeConfig
# The same for the checkouts under the scan root: the main one and a linked worktree each count by their own value.
git -C "$scan/husky" config extensions.worktreeConfig true
git -C "$scan/husky" config core.hooksPath .husky
expect 2 'ls'
git -C "$scan/husky" config --worktree core.hooksPath "$deployed"
expect 0 'ls'
git -C "$scan/husky" config --worktree core.hooksPath ""
expect 2 'ls'
git -C "$scan/husky" config --worktree core.hooksPath "$deployed"
git -C "$scan/husky" -c user.name=t -c user.email=t@t commit -q --allow-empty -m x
git -C "$scan/husky" worktree add -q "$tmp/wt2" -b wtbranch2
# A newer git copies the main checkout's config.worktree into a new worktree's: start wt2 with none of its own, whatever git does.
rm -f "$scan/husky/.git/worktrees/wtbranch2/config.worktree" "$scan/husky/.git/worktrees/wt2/config.worktree"
expect 2 'ls'
git -C "$tmp/wt2" config --worktree core.hooksPath "$deployed"
expect 0 'ls'
git -C "$tmp/wt2" config --worktree core.hooksPath .husky
git -C "$scan/husky" config core.hooksPath "$deployed"
expect 2 'ls'
git -C "$tmp/wt2" config --worktree --unset core.hooksPath
expect 0 'ls'
git -C "$scan/husky" worktree remove --force "$tmp/wt2"
git -C "$scan/husky" config --unset core.hooksPath
git -C "$scan/husky" config --unset extensions.worktreeConfig
rm -f "$scan/husky/.git/config.worktree"
expect 0 'ls'
git -C "$main_repo" worktree remove --force "$tmp/wt1"
repo=$main_repo
# A global core.hooksPath set through an include or the system config is the global one all the same (claude-ship #224): the
# gate takes the fast path for it, so GitHub is not asked for the repo's opt-in. A gh that is called fails the case.
mkdir -p "$tmp/nogh"
printf '#!/bin/sh\ntouch "%s/gh-called"\nexit 1\n' "$tmp" >"$tmp/nogh/gh"
chmod +x "$tmp/nogh/gh"
# expect_nogh <exit code>: `ls` in the current fixture, under the harness HOME's global config.
expect_nogh() {
	rm -f "$tmp/gh-called"
	jq -nc --arg d "$repo" '{tool_name: "Bash", tool_input: {command: "ls"}, cwd: $d}' |
		PATH=$tmp/nogh:$PATH sh "$root/hooks/review-gate.sh" >/dev/null 2>"$tmp/err"
	rc=$?
	if [ "$rc" != "$1" ] || { [ "$1" = 0 ] && [ -e "$tmp/gh-called" ]; }; then
		echo "FAIL (exit $rc, want $1; gh $([ -e "$tmp/gh-called" ] && echo called || echo "not called")): ls with the global config in $gitcfg"
		sed 's/^/  /' "$tmp/err"
		fail=1
	fi
}
expect_nogh 0
git config -f "$tmp/gitconfig.inc" core.hooksPath "$deployed"
printf '[include]\n\tpath = %s\n' "$tmp/gitconfig.inc" >"$gitcfg"
expect_nogh 0
# A global value that is some other directory is no fast path: the repo is asked for (the failing gh blocks).
git config -f "$tmp/gitconfig.inc" core.hooksPath /elsewhere
expect_nogh 2
cp "$tmp/gitconfig.good" "$gitcfg"
# The system config counts when the global one sets nothing, and loses to a global value.
: >"$tmp/gitconfig.empty"
git config -f "$tmp/gitconfig.sys" core.hooksPath "$deployed"
jq -nc --arg d "$repo" '{tool_name: "Bash", tool_input: {command: "ls"}, cwd: $d}' >"$tmp/ls.json"
rm -f "$tmp/gh-called"
GIT_CONFIG_GLOBAL=$tmp/gitconfig.empty GIT_CONFIG_SYSTEM=$tmp/gitconfig.sys PATH=$tmp/nogh:$PATH sh -c 'unset GIT_CONFIG_NOSYSTEM; exec sh "$0" <"$1"' "$root/hooks/review-gate.sh" "$tmp/ls.json" >/dev/null 2>"$tmp/err"
[ $? = 0 ] && [ ! -e "$tmp/gh-called" ] || {
	echo "FAIL: a deployed hooksPath in the system config didn't take the fast path"
	sed 's/^/  /' "$tmp/err"
	fail=1
}
GIT_CONFIG_GLOBAL=$tmp/gitconfig.inc GIT_CONFIG_SYSTEM=$tmp/gitconfig.sys PATH=$tmp/bin:$PATH sh -c 'unset GIT_CONFIG_NOSYSTEM; exec sh "$0" <"$1"' "$root/hooks/review-gate.sh" "$tmp/ls.json" >/dev/null 2>"$tmp/err"
[ $? = 2 ] || {
	echo "FAIL: a global hooksPath elsewhere lost to the system config's"
	sed 's/^/  /' "$tmp/err"
	fail=1
}

[ "$fail" = 0 ] && echo "gate-push: ok"
exit "$fail"
