#!/bin/sh
# Runs the test suite, several files at a time. CI and the PR loop's `checks:` (AGENTS.md) both call it.
#
#   run-tests.sh [<test file>...]   every tests/*.sh when none is named; TEST_JOBS sets how many run at once
#
# Prints one line per file as it ends, then the output of each that failed. Exit 0 when all passed, 1 when one failed, 2
# when there is nothing to run or TEST_JOBS is no positive number.
set -u
cd "$(dirname "$0")/.." || exit 2
[ $# -gt 0 ] || set -- tests/*.sh
for t in "$@"; do
	[ -f "$t" ] || {
		echo "run-tests: no such test: $t" >&2
		exit 2
	}
done
# The tests are CPU-bound (they start thousands of short processes), so one job per core.
jobs=${TEST_JOBS:-$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)}
case $jobs in
'' | *[!0-9]* | 0*)
	echo "run-tests: TEST_JOBS must be a positive number, not '$jobs'" >&2
	exit 2
	;;
esac
out=$(mktemp -d) || exit 2
trap 'rm -rf "$out"' EXIT
export out
# Not POSIX, but GNU, busybox and BSD xargs all have them.
printf 'x\0' | xargs -0 -n 1 -P 2 true 2>/dev/null || {
	echo "run-tests: needs an xargs with -0 and -P" >&2
	exit 2
}
# A file's log and `ok` marker are named by its place in the list, so no two share them. It counts as passed only when it left
# its marker, so one that never ran or was killed counts as failed.
i=0
for t in "$@"; do
	i=$((i + 1))
	printf '%s\0%s\0' "$i" "$t"
done | xargs -0 -n 2 -P "$jobs" sh -c '
	if sh "$2" >"$out/$1.log" 2>&1; then
		: >"$out/$1.ok"
		echo "ok    $2"
	else
		echo "FAIL  $2"
	fi
' sh
failed=0
i=0
for t in "$@"; do
	i=$((i + 1))
	[ -e "$out/$i.ok" ] && continue
	failed=$((failed + 1))
	echo
	echo "== $t failed"
	cat "$out/$i.log" 2>/dev/null
done
[ "$failed" = 0 ] || {
	echo "run-tests: $failed of $# failed" >&2
	exit 1
}
echo "run-tests: all $# passed"
