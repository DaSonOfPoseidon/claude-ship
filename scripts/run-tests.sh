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
# A file counts as passed only when it left an `ok` marker, so one that never ran or was killed counts as failed.
printf '%s\0' "$@" | xargs -0 -n 1 -P "$jobs" sh -c '
	name=$(printf %s "$1" | tr / +)
	if sh "$1" >"$out/$name.log" 2>&1; then
		: >"$out/$name.ok"
		echo "ok    $1"
	else
		echo "FAIL  $1"
	fi
' sh
failed=0
for t in "$@"; do
	name=$(printf %s "$t" | tr / +)
	[ -e "$out/$name.ok" ] && continue
	failed=$((failed + 1))
	echo
	echo "== $t failed"
	cat "$out/$name.log" 2>/dev/null
done
[ "$failed" = 0 ] || {
	echo "run-tests: $failed of $# failed" >&2
	exit 1
}
echo "run-tests: all $# passed"
