#!/bin/sh
# Keeps the skill's docs small enough to load on demand (claude-ship #364).
#  1. Size budgets: SKILL.md loads whole at the start of every session that uses the skill, and the files it routes to load
#     whenever a step needs them, so each file has a ceiling. A file that outgrows it fails here, with the two ways out.
#  2. Section pointers: a `<doc>.md › Section` pointer to one of the split docs must name a heading that doc has, so a
#     section that moves or is renamed doesn't leave its pointers behind.
set -u
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail=0

# --- 1. Size budgets ---------------------------------------------------------------------------------------------------
# One line per file: path, then its budget in bytes. A budget is the file's size when it was split off, times 1.15,
# rounded up to 100. An agent's budget is its size when this was added, times 1.15.
cat >"$tmp/budgets" <<'EOF'
skills/claude-ship/SKILL.md 3400
skills/ship/bootstrap.md 4400
skills/ship/manual.md 14100
skills/ship/orchestrate.md 16000
skills/ship/orchestrate-plan.md 3200
skills/ship/orchestrate-report.md 11700
skills/ship/orchestrate-fallback.md 3400
skills/ship/orchestrate-recovery.md 7700
skills/ship/local-mode.md 4900
agents/ship-implementer.md 26000
agents/ship-codex.md 22200
agents/ship-lint-author.md 9100
agents/ship-local-implementer.md 3300
agents/ship-explorer.md 2100
EOF
while read -r file budget; do
	if [ ! -f "$root/$file" ]; then
		echo "FAIL: $file doesn't exist (budget $budget)"
		fail=1
		continue
	fi
	size=$(wc -c <"$root/$file" | tr -d ' ')
	[ "$size" -le "$budget" ] || {
		echo "FAIL: $file is $size bytes, over its budget of $budget"
		echo "  Move text to a file that is read on demand (and route to it), or raise the budget in tests/doc-budget.sh in this PR, with the reason."
		fail=1
	}
done <"$tmp/budgets"

# --- 2. Section pointers -----------------------------------------------------------------------------------------------
# The docs whose sections are pointed at. Every *.md of these names (tracked, or new and not ignored) is read for its headings.
names='SKILL|bootstrap|manual|orchestrate[a-z-]*|local-mode|filing|pitfall-lint'
git -C "$root" ls-files --cached --others --exclude-standard >"$tmp/tracked" || {
	echo "FAIL: git ls-files failed in $root"
	exit 1
}

# heading_list <file>: one line per heading outside a code fence, shortened to the name a pointer uses: the leading
# `N. ` stripped, cut at the first ` (` or `:`, backticks removed.
heading_list() {
	awk '
		/^(```|~~~)/ { fence = !fence; next }
		!fence && /^#+ / {
			h = $0
			sub(/^#+ +/, "", h)
			sub(/^[0-9]+\. +/, "", h)
			i = index(h, " (")
			if (i) h = substr(h, 1, i - 1)
			i = index(h, ":")
			if (i) h = substr(h, 1, i - 1)
			gsub(/`/, "", h)
			sub(/ +$/, "", h)
			if (h != "") print h
		}' "$1"
}

# headings: "<doc name><TAB><short heading>" for every split doc.
: >"$tmp/headings"
grep -E "(^|/)($names)\.md\$" "$tmp/tracked" | while read -r f; do
	b=$(basename "$f" .md)
	heading_list "$root/$f" | while IFS= read -r h; do
		printf '%s\t%s\n' "$b" "$h"
	done
done >"$tmp/headings"

# pointers: every `<doc>.md › text` (or ` > `, backtick after the name optional) in a tracked *.md or *.sh, checked
# against that doc's headings. The text passes when it starts with a heading (an `N. ` before it is ignored). A pointer
# into any other file (AGENTS.md › ...) isn't matched.
grep -E '\.(md|sh)$' "$tmp/tracked" | while read -r f; do
	[ -f "$root/$f" ] || continue
	awk -v file="$f" -v names="$names" -v hfile="$tmp/headings" '
		BEGIN {
			while ((getline line < hfile) > 0) {
				i = index(line, "\t")
				n = substr(line, 1, i - 1)
				list[n] = list[n] substr(line, i + 1) "\n"
			}
			re = "(" names ")\\.md`? (›|>) "
		}
		{
			rest = $0
			while (match(rest, re)) {
				ptr = substr(rest, RSTART, RLENGTH)
				rest = substr(rest, RSTART + RLENGTH)
				name = ptr
				sub(/\.md.*$/, "", name)
				text = rest
				sub(/^[`*_]+/, "", text)
				sub(/^[0-9]+\. +/, "", text)
				ok = 0
				n = split(list[name], hs, "\n")
				for (k = 1; k <= n; k++)
					if (hs[k] != "" && index(text, hs[k]) == 1) ok = 1
				if (!ok) {
					shown = substr(rest, 1, 40)
					printf "FAIL: %s:%d points to %s.md › %s: no such section\n", file, NR, name, shown
				}
			}
		}' "$root/$f"
done >"$tmp/pointers"
if [ -s "$tmp/pointers" ]; then
	cat "$tmp/pointers"
	fail=1
fi

# --- 3. The clean-report shortcut -------------------------------------------------------------------------------------
# Step 4 of the loop sends a `clean` report with green CI straight to step 6. A `background:` line that names ids is a stop
# sign for any report, a clean one included (#308), as is a notice that it is "waiting on its own background work", so the
# shortcut must name the stop sign as an exception.
shortcut=$(awk '/^4\. \*\*Read its report/ { on = 1 } on && /^   \| / { exit } on { print }' "$root/skills/ship/orchestrate.md")
case $shortcut in
*"go to 6"*"background-work stop sign"*|*"background-work stop sign"*"go to 6"*) ;;
*)
	echo "FAIL: skills/ship/orchestrate.md step 4: the \`clean\` shortcut to step 6 must exclude the background-work stop sign (#308)"
	fail=1
	;;
esac

[ "$fail" = 0 ] && echo "ok: doc-budget"
exit "$fail"
