#!/bin/sh
# Tests what makes the review gate start a review, the repos origin's URLs may name (claude-ship #11, #13), the time budget,
# the reviewers' effort, and a tool call the gate can't read.
set -u
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
repo= # the current fixture, set by the library's `fixture`
. "$root/tests/lib/gate-push.sh"

# A fetch URL that isn't the pushed repo, even one that isn't GitHub's, supplies the review's base and rules.
fixture /tmp/base.git
git -C "$repo" remote set-url --add origin https://github.com/acme/app.git
git -C "$repo" remote set-url --push origin https://github.com/acme/app.git
expect 2 'git push origin HEAD'
# A push goes to every push URL, so one the gate can't check blocks too.
fixture https://github.com/acme/app.git
git -C "$repo" remote set-url --push origin https://github.com/acme/app.git
git -C "$repo" remote set-url --push --add origin /srv/mirror.git
expect 2 'git push origin HEAD'
fixture https://github.com/acme/app.git
git -C "$repo" remote set-url --add origin https://github.com/acme/other.git
expect 2 'git push origin HEAD'

# A trailing dot on the host is still GitHub: the gate reads the repo and goes on to block the dirty tree,
# rather than letting the push through or failing to read the URL.
for url in https://github.com./acme/app.git git@github.com.:acme/app.git ssh://git@ssh.github.com.:443/acme/app.git; do
	fixture "$url"
	: >"$repo/dirty"
	expect 2 'git push origin HEAD'
	grep -q 'uncommitted changes' "$tmp/err" || {
		echo "FAIL ($url): blocked for another reason"
		sed 's/^/  /' "$tmp/err"
		fail=1
	}
done

# A data-only gh command pushes nothing, so it never starts a review, even when HEAD has no pass (#91). A fake
# `claude` records that a review started and fails, so a started review exits 2. origin's URL must stay GitHub's
# for the gate's repo checks, so the fake git fetches from a local bare repo, and the fake gh names the default branch.
mkdir -p "$tmp/rbin"
cat >"$tmp/rbin/gh" <<'EOF'
#!/bin/sh
if [ "$1 $2" = "repo view" ]; then
	echo master
	exit 0
fi
echo true
EOF
cat >"$tmp/rbin/git" <<EOF
#!/bin/sh
if [ "\$1 \$2 \$3" = "fetch -q origin" ]; then
	shift 3
	exec $(command -v git) fetch -q "$tmp/origin.git" "\$@"
fi
exec $(command -v git) "\$@"
EOF
printf '#!/bin/sh\ntouch "%s/reviewed"\nexit 1\n' "$tmp" >"$tmp/rbin/claude"
chmod +x "$tmp/rbin/gh" "$tmp/rbin/git" "$tmp/rbin/claude"
git init -q --bare -b master "$tmp/origin.git"

# fixture_unreviewed: a branch one commit ahead of origin's master, with review rules and no pass for HEAD.
fixture_unreviewed() {
	fixture https://github.com/acme/app.git nopass
	git -C "$repo" push -qf "$tmp/origin.git" HEAD:refs/heads/master
	printf '## Code Review Rules\n\n- P0: x\n' >"$repo/AGENTS.md"
	git -C "$repo" add AGENTS.md
	git -C "$repo" -c user.name=t -c user.email=t@t commit -q -m rules
}

# expect_review <exit code> <command> <started|none>: runs the gate with the fake claude, then checks whether
# a review started.
expect_review() {
	rm -f "$tmp/reviewed"
	jq -nc --arg c "$2" --arg d "$repo" '{tool_name: "Bash", tool_input: {command: $c}, cwd: $d}' |
		PATH=$tmp/rbin:$PATH sh "$root/hooks/review-gate.sh" >/dev/null 2>"$tmp/err"
	rc=$?
	if [ -e "$tmp/reviewed" ]; then got=started; else got=none; fi
	if [ "$rc" != "$1" ] || [ "$got" != "$3" ]; then
		echo "FAIL (exit $rc, want $1; review $got, want $3): $2"
		sed 's/^/  /' "$tmp/err"
		fail=1
	fi
}

fixture_unreviewed
expect_review 0 'gh pr comment 7 --body "git push --force other main"' none
expect_review 0 'gh issue create --title t --body "then git push"' none
expect_review 0 'gh issue close 36 --comment "fixed; git push origin HEAD"' none
# `gh pr create` starts no review: the PR covers a HEAD that the pre-push check already refused to push unreviewed.
expect_review 0 'gh pr create --title t --body "x"' none
expect_review 0 'gh pr create --title t --body "see git push"' none
# A real push still gets its review.
expect_review 2 'git push origin HEAD' started
# A push that shares its call with another command isn't reviewed, and blocks up front instead (#349, below).
expect_review 2 'gh pr comment 7 --body "x" && git push origin HEAD' none

# The gate starts a review only for a canonical push (docs/gate.md › Command reading). A `git push` command that shares its call
# with others starts none either, and blocks up front while HEAD has no pass: the pre-push check (hooks/git-hook.sh) would
# refuse it, after the commands before it ran (#349). Every other command passes, whatever its text says, because that check
# refuses an unreviewed push however it started. None of these starts a review, though HEAD has no pass.
expect_review 2 'git add -A && git commit -qm x && git push' none
expect_review 2 'git add -A && git commit -qm x && git push origin HEAD 2>&1 | tail -5' none
expect_review 0 'cd /tmp && git add -A && git push' none
expect_review 0 '(cd x; git push)' none
expect_review 0 "bash -c 'git push'" none
expect_review 0 'eval "git push"' none
expect_review 0 'xargs git push </dev/null' none
expect_review 0 './scripts/release.sh' none
expect_review 0 'git p' none
expect_review 0 'gh pr create --fill' none
expect_review 0 'timeout 60 git push' none
expect_review 0 'sudo git push' none
expect_review 0 'env git push' none
expect_review 2 'time git push' none
expect_review 0 'flock /tmp/l git push' none
expect_review 0 'ssh host git push' none
expect_review 0 'find . -name x -exec git push \;' none
expect_review 0 'echo "git push" | sh' none
expect_review 2 'git push origin HEAD; echo done' none
expect_review 2 'git push origin HEAD && git status' none
expect_review 2 'git status && git push origin HEAD' none
expect_review 2 'true || git push origin HEAD' none
expect_review 2 'if true; then git push origin HEAD; fi' none
expect_review 2 'f(){ git push; }; f' none
expect_review 2 'cat x | git push origin HEAD' none
expect_review 0 'x=git; $x push' none
expect_review 0 '$(echo git) push' none
# A heredoc written to a file, whose body mentions a push or a PR (claude-ship #193), and a word shaped like an assignment
# (#192), are not a push either.
expect_review 0 'cat >/tmp/x <<'\''EOF'\''
## Plan

Run `gh pr create --title "x" | tee y; (cd z)` then $HOME and git push origin HEAD;
EOF
wc -l /tmp/x' none
expect_review 0 'd=/tmp; cat > "$d/plan.md" <<'\''EOF'\''
Never run gh api -X DELETE repos/a/b here.
EOF' none
expect_review 0 'git commit -m "Closes=1 note" && echo Foo=bar' none
expect_review 0 'echo "run git push later"' none
expect_review 0 'grep -n "gh api" hooks/review-gate.sh' none
expect_review 0 'echo "gh api -X DELETE repos/a/b"' none
expect_review 0 "printf '%s\\n' 'gh pr create' >/tmp/y" none
# A canonical push still gets its review, in each spelling the shape allows.
expect_review 2 'git push' started
expect_review 2 'git push -u origin HEAD' started
expect_review 2 "cd $repo && git push" started
expect_review 2 "git -C $repo push" started
expect_review 2 'git push 2>&1 | tail -5' started
expect_review 2 '/usr/bin/git push' started
expect_review 2 '"git" push' started
expect_review 2 'g\it push' started
# ...and one the shape can't read still blocks, before any review.
expect_review 2 'git push origin "$b"' none
expect_review 2 'cd "$d" && git push' none
expect_review 2 'cd a && cd b && git push' none
expect_review 2 'git push --all' none
expect_review 2 'git push --tags' none
expect_review 2 'git push --mirror' none
expect_review 2 'git push other HEAD' none
expect_review 2 'git push --no-verify' none
# A real gh call still gets the `gh api` scan.
expect_review 2 'gh api -X DELETE repos/acme/app/git/refs/heads/x' none
expect_review 2 'echo "gh api" && gh api -X DELETE repos/acme/app/git/refs/heads/x' none

# The reviewers share one time budget (claude-ship #103): REVIEW_GATE_BUDGET seconds from the gate's start, each
# run capped at 1100 s and at what is left, and no run starts with fewer than REVIEW_GATE_MIN_SECS left. A fake
# `timeout` logs the limit it was given, a fake `date` (FAKE_DATE_STEP) moves the clock a fixed step per call, and
# the fake claude in fbin returns one finding for the finder and fails the verifier.
cat >"$tmp/rbin/timeout" <<EOT
#!/bin/sh
echo "\$1" >>"$tmp/timeouts"
shift
exec "\$@"
EOT
mkdir -p "$tmp/fbin"
cat >"$tmp/fbin/date" <<EOT
#!/bin/sh
[ -n "\${FAKE_DATE_STEP:-}" ] || exec $(command -v date) "\$@"
n=\$(cat "$tmp/clock" 2>/dev/null || echo 0)
echo "\$n"
echo \$((n + FAKE_DATE_STEP)) >"$tmp/clock"
EOT
cat >"$tmp/fbin/claude" <<EOT
#!/bin/sh
touch "$tmp/reviewed"
case " \$* " in
*" sonnet "*) printf '{"structured_output":{"findings":[{"file":"a","line":1,"severity":"P2","summary":"s","failure_scenario":"f"}]}}' ;;
*) exit 1 ;;
esac
EOT
chmod +x "$tmp/rbin/timeout" "$tmp/fbin/date" "$tmp/fbin/claude"

# expect_budget <env assignments, or -> <exit code> <review started|none> <timeouts, space-separated, or none>
# <text in stderr>: runs a real push in a fresh unreviewed fixture with the fake claude, date and timeout.
expect_budget() {
	fixture_unreviewed
	# A change to a non-doc file, so it gets the finder and the verifier, not the docs check.
	echo 'echo x' >"$repo/x.sh"
	git -C "$repo" add x.sh
	git -C "$repo" -c user.name=t -c user.email=t@t commit -q -m code
	rm -f "$tmp/reviewed" "$tmp/timeouts" "$tmp/clock"
	[ "$1" != - ] || set -- "FOO=1" "$2" "$3" "$4" "$5"
	jq -nc --arg c 'git push origin HEAD' --arg d "$repo" '{tool_name: "Bash", tool_input: {command: $c}, cwd: $d}' |
		env "$1" PATH="$tmp/fbin:$tmp/rbin:$PATH" sh "$root/hooks/review-gate.sh" >/dev/null 2>"$tmp/err"
	rc=$?
	if [ -e "$tmp/reviewed" ]; then got=started; else got=none; fi
	limits=$(cat "$tmp/timeouts" 2>/dev/null | tr '\n' ' ')
	limits=${limits% }
	if [ "$rc" != "$2" ] || [ "$got" != "$3" ] || [ "${limits:-none}" != "$4" ] || ! grep -q "$5" "$tmp/err"; then
		echo "FAIL ($1): exit $rc (want $2), review $got (want $3), timeouts '${limits:-none}' (want '$4'), stderr wants '$5'"
		sed 's/^/  /' "$tmp/err"
		fail=1
	fi
}
# Within budget, each reviewer gets the full 1100 s (the fake verifier exits 1, so the review fails, not times out).
expect_budget - 2 started '1100 1100' 'verifier reviewer failed'
# The budget is spent before the first reviewer: it never starts.
expect_budget REVIEW_GATE_BUDGET=100 2 none none 'ran out of time'
expect_budget REVIEW_GATE_BUDGET=119 2 none none 'ran out of time'
# Time passed in the finder is gone from the verifier's allowance, and a verifier with nothing left never starts.
expect_budget FAKE_DATE_STEP=1100 2 started 1100 'ran out of time'
expect_budget FAKE_DATE_STEP=1000 2 started '1100 200' 'verifier reviewer failed'
expect_budget REVIEW_GATE_MIN_SECS=3000 2 none none 'ran out of time'
# A budget that isn't a number blocks rather than reading as zero or as no limit.
expect_budget REVIEW_GATE_BUDGET=abc 2 none none 'REVIEW_GATE_BUDGET'
expect_budget REVIEW_GATE_BUDGET=0100 2 none none 'REVIEW_GATE_BUDGET'
# Zero is a number but not a time limit: `timeout 0` means no limit at all, so a zero budget blocks, and so does a zero
# minimum (the only case here that pins the check keeping `left` and the `timeout` above 0: with the default minimum
# of 120 s, a `left` of 0 blocks anyway).
expect_budget REVIEW_GATE_BUDGET=0 2 none none 'at least 1'
expect_budget REVIEW_GATE_MIN_SECS=0 2 none none 'at least 1'
# A clock that has used the whole budget blocks as 'ran out of time'.
expect_budget FAKE_DATE_STEP=2200 2 none none 'ran out of time'

# Reasoning effort (claude-ship #72): no reviewer passes --effort by default (the finder runs at its model's default;
# `high` was tried in #72 and reverted on the evals), and every cost row says which effort its run had (`default` when
# none was passed). The fake claude in ebin
# logs each call's arguments as one record, then finds one thing (finder), confirms it (verifier) or finds nothing (docs
# check).
mkdir -p "$tmp/ebin"
cat >"$tmp/ebin/claude" <<EOT
#!/bin/sh
printf '%s\n' "\$@" >>"$tmp/eargv"
echo "--" >>"$tmp/eargv"
p=\$(cat)
case \$p in
*"## Findings to verify"*) printf '{"structured_output":{"verdicts":[{"index":0,"verdict":"confirmed","reason":"r"}]}}' ;;
*)
	case " \$* " in
	*" sonnet "*) printf '{"structured_output":{"findings":[{"file":"a","line":1,"severity":"P2","summary":"s","failure_scenario":"f"}]}}' ;;
	*) printf '{"structured_output":{"findings":[]}}' ;;
	esac
	;;
esac
EOT
chmod +x "$tmp/ebin/claude"

# effort_run <file to change>: a push of one changed file (x.sh is code, README.md is docs) through the gate with the
# fake claude; leaves its calls in $tmp/eargv (one line per call) and the cost rows in the gate's costs file.
effort_run() {
	fixture_unreviewed
	# The rules commit is on origin's master, so the push is only the change below (a docs-only push gets the docs check).
	git -C "$repo" push -qf "$tmp/origin.git" HEAD:refs/heads/master
	echo 'echo x' >"$repo/$1"
	git -C "$repo" add "$1"
	git -C "$repo" -c user.name=t -c user.email=t@t commit -q -m change
	rm -f "$tmp/eargv" "$HOME/.claude/state/review-costs.jsonl"
	jq -nc --arg c 'git push origin HEAD' --arg d "$repo" '{tool_name: "Bash", tool_input: {command: $c}, cwd: $d}' |
		PATH="$tmp/ebin:$tmp/rbin:$PATH" sh "$root/hooks/review-gate.sh" >/dev/null 2>"$tmp/err"
	rc=$?
	awk '/^--$/ { print line; line = ""; next } { line = line " " $0 } END { if (line != "") print line }' "$tmp/eargv" >"$tmp/ecalls"
}
# effort_rows <want>: the cost rows' "<stage>=<effort>" pairs, in order.
effort_rows() {
	got=$(jq -r '"\(.stage)=\(.effort)"' "$HOME/.claude/state/review-costs.jsonl" 2>/dev/null | tr '\n' ' ')
	got=${got% }
	if [ "$got" != "$1" ]; then
		echo "FAIL: the cost rows' effort is '$got' (want '$1')"
		fail=1
	fi
}
effort_run x.sh
[ "$(wc -l <"$tmp/ecalls")" = 2 ] || {
	echo "FAIL: a code push made $(wc -l <"$tmp/ecalls") reviewer calls (want 2: finder and verifier)"
	sed 's/^/  /' "$tmp/err"
	fail=1
}
[ -z "$(grep -e '--effort' "$tmp/ecalls")" ] || {
	echo "FAIL: a reviewer call passes --effort by default:"
	sed 's/^/  /' "$tmp/ecalls"
	fail=1
}
effort_rows 'finder=default verifier=default'
effort_run README.md
[ "$(wc -l <"$tmp/ecalls")" = 1 ] && ! grep -q -e '--effort' "$tmp/ecalls" || {
	echo "FAIL: the docs check's call passes --effort (or there is not exactly one call):"
	sed 's/^/  /' "$tmp/ecalls"
	fail=1
}
effort_rows 'docs-check=default'

# A gate that can't read the tool call blocks it instead of reading it as nothing (claude-ship #103): with no jq at
# all (nojq holds only what the script runs before it looks for jq), with a jq that fails, and with input jq rejects.
mkdir -p "$tmp/nojq" "$tmp/jbin"
for t in cat dirname date; do
	ln -s "$(command -v "$t")" "$tmp/nojq/$t"
done
printf '#!/bin/sh\nexit 127\n' >"$tmp/jbin/jq"
chmod +x "$tmp/jbin/jq"

# expect_input <exit code> <stderr text> <bin dir, or - for the usual PATH> <input JSON>
expect_input() {
	if [ "$3" = - ]; then
		printf '%s' "$4" | PATH=$tmp/rbin:$PATH /bin/sh "$root/hooks/review-gate.sh" >/dev/null 2>"$tmp/err"
	else
		printf '%s' "$4" | PATH=$3 /bin/sh "$root/hooks/review-gate.sh" >/dev/null 2>"$tmp/err"
	fi
	rc=$?
	if [ "$rc" != "$1" ] || { [ -n "$2" ] && ! grep -q "$2" "$tmp/err"; }; then
		echo "FAIL (exit $rc, want $1; stderr wants '$2', bin $3): $4"
		sed 's/^/  /' "$tmp/err"
		fail=1
	fi
}
bash_call=$(jq -nc --arg d "$repo" '{tool_name: "Bash", tool_input: {command: "ls"}, cwd: $d}')
write_call=$(jq -nc '{tool_name: "Write", tool_input: {file_path: "/tmp/x", content: "x"}}')
mcp_call=$(jq -nc '{tool_name: "mcp__x__y", tool_input: {}}')
for call in "$bash_call" "$write_call" "$mcp_call"; do
	expect_input 2 'needs jq' "$tmp/nojq" "$call"
	expect_input 2 "couldn't read" "$tmp/jbin:$tmp/rbin:$PATH" "$call"
done
expect_input 2 "couldn't read" - 'not json'
expect_input 2 "couldn't read" - ''
expect_input 2 "couldn't read" - '{}'
# Valid JSON that jq reads but not as a tool call of that shape is as unreadable.
expect_input 2 "couldn't read" - '{"tool_name":"Bash","tool_input":"git push origin HEAD"}'
expect_input 2 "couldn't read" - '{"tool_name":"Write","tool_input":{"file_path":"/p/.claude/settings.json","edits":5}}'
expect_input 2 "couldn't read" - '{"tool_name":"mcp__x__push_files","tool_input":"x"}'
# A tool the gate doesn't look at still passes, and so does a Bash call that isn't a push.
expect_input 0 '' - '{"tool_name":"Read","tool_input":{"file_path":"/tmp/x"}}'
expect_input 0 '' - "$bash_call"
# Nothing is pushed, so a dirty tree is no reason to block a data-only command, but it still blocks a push.
: >"$repo/dirty"
expect_review 0 'gh pr comment 7 --body "git push origin HEAD"' none
expect_review 2 'git push origin HEAD' none

[ "$fail" = 0 ] && echo "gate-push-review: ok"
exit "$fail"
