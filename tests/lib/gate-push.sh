# shellcheck shell=sh
# Sourced by tests/gate-push*.sh, which set $root and $tmp first: a fake gh and git, a HOME the gate accepts, and the helpers that
# run the gate on one command. The caller ends with `exit "$fail"`.
. "$root/tests/lib/shfmt.sh"
. "$root/tests/lib/gitenv.sh"
mkdir -p "$tmp/bin" "$tmp/home"
link_shfmt "$tmp/home"
printf '#!/bin/sh\necho true\n' >"$tmp/bin/gh"
chmod +x "$tmp/bin/gh"
# The gate fetches origin's default branch (`git fetch -q origin ...`) once a push has no pass, and the fixtures' origin is a real
# GitHub URL: that fetch would ask github.com for credentials, which once hung this test for minutes. Every case that gets that
# far wants the fetch to fail, so a git ahead of the real one in PATH fails it at once. The cases that need a fetch to work
# (rbin in tests/gate-push-review.sh) name a local repo instead of `origin`, which passes through.
mkdir -p "$tmp/netbin"
cat >"$tmp/netbin/git" <<EOF
#!/bin/sh
if [ "\$1 \$2 \$3" = "fetch -q origin" ]; then
	echo "fatal: no network in tests/gate-push*.sh" >&2
	exit 128
fi
exec $(command -v git) "\$@"
EOF
chmod +x "$tmp/netbin/git"
PATH=$tmp/netbin:$PATH
GIT_TERMINAL_PROMPT=0
export PATH GIT_TERMINAL_PROMPT
export HOME="$tmp/home"
# The gate wants the pre-push check active before it lets a push through (docs/gate.md › Pre-push check).
gate_git_hooks "$HOME"
fail=0
n=0

# fixture <origin URL> [nopass]: a new repo on branch feat with one commit, whose review already passed unless nopass.
fixture() {
	n=$((n + 1))
	repo=$tmp/repo$n
	git init -q -b feat "$repo"
	git -C "$repo" -c user.name=t -c user.email=t@t commit -q --allow-empty -m x
	git -C "$repo" remote add origin "$1"
	mkdir -p "$repo/.git/review-gate"
	[ "${2:-}" = nopass ] || : >"$repo/.git/review-gate/$(git -C "$repo" rev-parse HEAD).pass"
}

# expect <exit code> <command>: runs the gate on a Bash call of the command in the current fixture.
expect() {
	jq -nc --arg c "$2" --arg d "$repo" '{tool_name: "Bash", tool_input: {command: $c}, cwd: $d}' |
		PATH=$tmp/bin:$PATH sh "$root/hooks/review-gate.sh" >/dev/null 2>"$tmp/err"
	rc=$?
	if [ "$rc" != "$1" ]; then
		echo "FAIL (exit $rc, want $1) in $(git -C "$repo" remote get-url --all origin | tr '\n' ' '): $2"
		sed 's/^/  /' "$tmp/err"
		fail=1
	fi
}
