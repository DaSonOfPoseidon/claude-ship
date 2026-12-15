#!/bin/sh
# Tests scripts/run-tests.sh on fake test files: it must never report a file that failed, was killed or is missing as passed.
set -u
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail=0
echo 'echo fine' >"$tmp/a.sh"
echo 'echo "why it broke"; exit 3' >"$tmp/b.sh"
echo 'kill -9 $$' >"$tmp/c.sh"
mkdir "$tmp/with space"
echo 'exit 0' >"$tmp/with space/a.sh"

# expect <exit code> <text in the output> <TEST_JOBS, or - for the default> <test file>...
expect() {
	want=$1 text=$2 jobs=$3
	shift 3
	[ "$jobs" != - ] || jobs=
	TEST_JOBS=$jobs sh "$root/scripts/run-tests.sh" "$@" >"$tmp/out" 2>&1
	rc=$?
	if [ "$rc" != "$want" ] || ! grep -qF "$text" "$tmp/out"; then
		echo "FAIL (exit $rc, want $want and '$text'): jobs '$jobs', $*"
		sed 's/^/  /' "$tmp/out"
		fail=1
	fi
}
expect 0 'all 2 passed' - "$tmp/a.sh" "$tmp/with space/a.sh"
expect 0 'all 1 passed' 1 "$tmp/a.sh"
expect 1 'why it broke' 2 "$tmp/a.sh" "$tmp/b.sh"
expect 1 '1 of 2 failed' 1 "$tmp/b.sh" "$tmp/a.sh"
expect 1 '2 of 3 failed' 3 "$tmp/a.sh" "$tmp/b.sh" "$tmp/c.sh"
# Two paths that a "/" to "+" substitution would give one name (PR #378): the first one's pass must not hide the second's failure.
mkdir "$tmp/a"
echo 'exit 0' >"$tmp/a+b.sh"
echo 'exit 1' >"$tmp/a/b.sh"
expect 1 '1 of 2 failed' 1 "$tmp/a+b.sh" "$tmp/a/b.sh"
# An xargs without -0 or -P is named as the cause.
mkdir "$tmp/bin"
printf '#!/bin/sh\nexit 1\n' >"$tmp/bin/xargs"
chmod +x "$tmp/bin/xargs"
(PATH=$tmp/bin:$PATH && expect 2 'needs an xargs' - "$tmp/a.sh" && exit "$fail") || fail=1
expect 2 'no such test' - "$tmp/a.sh" "$tmp/gone.sh"
expect 2 'positive number' 0 "$tmp/a.sh"
expect 2 'positive number' x "$tmp/a.sh"

[ "$fail" = 0 ] && echo "run-tests: ok"
exit "$fail"
