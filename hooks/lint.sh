#!/bin/sh
# Source: github.com/DaSonOfPoseidon/claude-ship (hooks/), deployed into ~/.claude by its install.sh from main.
#
# Hygiene lint for added lines: `lint.sh staged [--only <rule>] [--remote]`, `lint.sh diff <range>`, `lint.sh rules
# <path>` or `lint.sh check [--only <rule>]`. Only lines a diff adds are checked (git diff -U0 of the index against
# HEAD, or of a range such as origin/main...HEAD), so code that is already there never fails; the one exception is the
# coded rule `doc-size`, which measures a whole file in bytes after the change (an AGENTS.md as the chain of AGENTS.md
# files down to it) and reports it only when the change made it bigger and it is then 24576 bytes or more (see
# hooks/lint-rules). `--only` reports one rule and ignores the others.
# `--remote` reads the project file from GitHub's default branch first, falling back to the local refs below with a note
# on stderr (the git hook stubs pass it for Claude's commits). Each hit prints as `path:line: rule (error|warn): what to do instead`, the line, and a
# summary. Exit 0: clean or warnings only. 1: an error-level hit. 2: couldn't lint (usage, git or awk failed), which
# callers treat as a refusal. `rules` prints the effective level of every rule for a path and the config line that set it.
# Config layers, a later one winning line by line: hooks/lint-rules (next to this script), the install's
# ${CLAUDE_HOME:-$HOME/.claude}/claude-ship/lint, and the project's .github/claude-ship/lint as it is on the default
# branch (a branch can't weaken its own lint). The grammar is documented in hooks/lint-rules and the README.
# `lint.sh check` is the author's tool for a candidate rule, so it reads the checkout's .github/claude-ship/lint instead
# (the one place a branch's own rules count, and only to test them; staged, diff and hook never do). It runs every case
# of the checkout's .github/claude-ship/lint-tests (`hit|miss <rule> <path> <text>`, through the same code as a real
# diff: `case FAIL <line>: ...` for each one that fails), then scans every tracked file of the working tree as if all its
# lines were added and lists the hits under `scan:` with a count per rule. Exit 0: every case passed (scan hits never
# fail it). 1: a case failed or is malformed or names an undefined rule, a config line is malformed, or --only names an
# unknown rule. 2: couldn't run. `--only` limits the cases and the scan to one rule.
# `lint.sh hook` is the PostToolUse hook for Write, Edit and MultiEdit (JSON on stdin): it reports only the lines that edit
# wrote (by the line numbers of the result's structuredPatch when it has them, else by matching the new text), as
# {"decision":"block",...} for errors (warnings ride along as additionalContext) or as additionalContext for warnings alone, prints nothing when the edit is clean, and always exits 0 (a failure of its own is an additionalContext
# note, never a block: the write is already done).
# Design notes: docs/scripts.md › hooks/lint.sh.
set -uf
LC_ALL=C
export LC_ALL

usage() {
	echo "usage: lint.sh staged [--only <rule>] [--remote] | check [--only <rule>] | diff <range> | rules <path> | hook" >&2
	exit 2
}
# hook_note <text>: the hook's way to say something without blocking. Fixed text when jq is missing.
hook_note() {
	jq -cn --arg c "lint hook: $*" '{hookSpecificOutput: {hookEventName: "PostToolUse", additionalContext: $c}}' 2>/dev/null ||
		printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PostToolUse","additionalContext":"lint hook: could not run"}}'
}
die() {
	if [ "${mode:-}" = hook ]; then
		hook_note "$*"
		exit 0
	fi
	echo "lint: $*" >&2
	exit 2
}

mode=${1:-}
only=
remote=
case $mode in
staged | check)
	shift
	while [ $# -gt 0 ]; do
		case $1 in
		--only)
			[ $# -ge 2 ] || usage
			only=$2
			shift 2
			case $only in
			'' | *[!A-Za-z0-9_.-]*) usage ;;
			esac
			;;
		--remote)
			[ "$mode" = staged ] || usage
			remote=1
			shift
			;;
		*) usage ;;
		esac
	done
	;;
diff)
	[ $# -eq 2 ] || usage
	case $2 in
	'' | -*) usage ;;
	esac
	;;
rules) [ $# -eq 2 ] && [ -n "$2" ] || usage ;;
hook) [ $# -eq 1 ] || usage ;;
*) usage ;;
esac

here=$(cd "$(dirname "$0")" && pwd) || die "can't find the script's directory"
t=$(mktemp -d) || die "mktemp failed"
trap 'rm -rf "$t"' EXIT
if [ "$mode" = hook ]; then trap 'exit 0' HUP INT TERM; else trap 'exit 2' HUP INT TERM; fi

# --- hook mode: what the tool call wrote (jq reads the JSON on stdin) ---
# The rest runs in the file's own directory, so its repository (not the session's) gives the project layer.
if [ "$mode" = hook ]; then
	command -v jq >/dev/null 2>&1 || die "jq is not installed"
	cat >"$t/in" || die "can't read its input"
	jq -r '(.tool_input.file_path // ""), (.cwd // "")' "$t/in" >"$t/fields" 2>/dev/null || die "can't read its input as JSON"
	hfp=$(sed -n 1p "$t/fields")
	hcwd=$(sed -n 2p "$t/fields")
	# Not a file tool call: nothing to lint.
	[ -n "$hfp" ] || exit 0
	[ -n "$hcwd" ] || hcwd=$PWD
	case $hfp in
	/*) ;;
	*) hfp=$hcwd/$hfp ;;
	esac
	[ -f "$hfp" ] || exit 0
	# The fallback when the result has no usable patch (below), and the first pass either way. The new text: content (Write),
	# new_string (Edit) or each edits[].new_string (MultiEdit, read defensively), and the
	# old text the same way; a field of another type is skipped. An edit may change only part of a line, so each new text
	# becomes records that say how a file line may contain it: S (a one-line text: anywhere in the line), F (the first line
	# of several: the line's end), M (a middle line: the whole line) and L (the last line: the line's start). A text with
	# nothing in it (a deletion) can have exposed a violation anywhere, so it is the record A: every line is a candidate.
	jq -r 'def recs: split("\n") as $a | if (($a | map(length) | add) // 0) == 0 then "A" elif ($a | length) == 1 then "S" + $a[0] else ("F" + $a[0]), ($a[1:-1][] | "M" + .), ("L" + $a[-1]) end;
		[.tool_input | objects | (.content, .new_string, (.edits[]? | objects | .new_string))] | map(select(type == "string")) | .[] | recs' "$t/in" >"$t/new" 2>/dev/null || die "can't read its input as JSON"
	jq -r '[.tool_input | objects | (.old_string, (.edits[]? | objects | .old_string))] | map(select(type == "string")) | join("\n")' "$t/in" >"$t/old" 2>/dev/null || die "can't read its input as JSON"
	# The edit's own lines, when the result carries them: .tool_response.structuredPatch is an array of hunks
	# {newStart, lines} whose lines start with `+` (written), ` ` (context) or `-` (removed). Each `+` line becomes a
	# record `<line number>TAB<text>`. A value of any other shape, a hunk that writes nothing (a deletion can expose a
	# violation anywhere, so it needs the matching) or a jq failure leaves $t/patch empty: the matching is the
	# fallback, never "lint nothing".
	jq -r 'def hunk: reduce .lines[] as $l ({n: .newStart, r: [], a: false};
			($l[0:1]) as $c
			| if $c == "+" then (.r += [{n: .n, t: $l[1:]}] | .n += 1 | if ($l | length) > 1 then .a = true else . end)
			elif $c == "-" or $c == "\\" then .
			else .n += 1 end);
		(.tool_response | objects | .structuredPatch) as $p
		| if ($p | type) == "array" and ($p | length) > 0 and all($p[]; type == "object" and (.newStart | type) == "number" and .newStart >= 0 and .newStart == (.newStart | floor) and (.lines | type) == "array" and all(.lines[]; type == "string"))
		then [$p[] | hunk] as $h | if all($h[]; .a) then $h[] | .r[] | "\(.n)\t\(.t)" else empty end
		else empty end' "$t/in" >"$t/patch" 2>/dev/null || : >"$t/patch"
	hcwdp=$(cd "$hcwd" 2>/dev/null && pwd -P) || hcwdp=
	hbase=$(basename "$hfp")
	cd "$(dirname "$hfp")" 2>/dev/null || die "can't enter the directory of $hfp"
	hdirp=$(pwd -P)
	LINT_OUT_E=$t/out_e
	LINT_OUT_W=$t/out_w
	export LINT_OUT_E LINT_OUT_W
	: >"$LINT_OUT_E"
	: >"$LINT_OUT_W"
fi

in_git=
git rev-parse --git-dir >/dev/null 2>&1 && in_git=1
if [ "$mode" != rules ] && [ "$mode" != hook ] && [ -z "$in_git" ]; then
	die "not in a git repository"
fi

# --- the diff (staged and diff modes) ---
# The options pin the output's shape whatever the user's git config says: fixed a/ b/ prefixes, repo-relative paths,
# no textconv or external diff, no rename detection, no submodule lines, no context between hunks (diff.interHunkContext),
# quoted paths only where git must. Type changes (T) are kept: a symlink that becomes a file adds that file's lines.
if [ "$mode" != rules ]; then
	gitd() {
		git -c core.quotePath=false -c diff.noprefix=false -c diff.mnemonicPrefix=false -c diff.relative=false \
			diff -U0 --inter-hunk-context=0 --no-color --no-ext-diff --no-textconv --no-renames --diff-filter=ACMRT \
			--ignore-submodules=all --src-prefix=a/ --dst-prefix=b/ "$@"
	}
	if [ "$mode" = hook ]; then
		# Without a usable patch (see the jq above) the candidate lines are the file's lines that the new text contains (all
		# of a line, or the part an edit changed); with one, a later step replaces them with the patch's own lines. In
		# a repo they are the ones the diff against HEAD adds (so an earlier, uncommitted edit's lines are not reported again,
		# unless this edit repeats them). A file git doesn't track yet (and doesn't ignore) or a repo with no commit is whole;
		# so is a file outside git, where an edit keeps only the new_string lines that old_string lacks.
		hmode=whole
		hnogit=
		if [ -n "$in_git" ]; then
			hrel=$(git rev-parse --show-prefix) || die "git failed"
			hrel=$hrel$hbase
			cp "$t/new" "$t/set" || die "can't write a temp file"
			if git ls-files --error-unmatch -- "$hbase" >/dev/null 2>&1; then
				if git rev-parse --verify -q 'HEAD^{commit}' >/dev/null 2>&1; then hmode=added; fi
			elif git check-ignore -q -- "$hbase" 2>/dev/null; then
				exit 0
			fi
		else
			case $hdirp in
			"$hcwdp") hrel=$hbase ;;
			"$hcwdp"/*) hrel=${hdirp#"$hcwdp"/}/$hbase ;;
			*) hrel=${hdirp#/}/$hbase ;;
			esac
			cp "$t/new" "$t/set" || die "can't write a temp file"
			hnogit=1
		fi
		if [ "$hmode" = added ]; then
			gitd HEAD -- "$hbase" >"$t/raw" || die "git diff failed"
		else
			cp "$hbase" "$t/raw" || die "can't read $hfp"
		fi
		cat >"$t/hook.awk" <<'EOF'
# Writes a diff of only the wanted lines: the added lines of a -U0 diff (HOOK_MODE=added), else the lines of the file,
# that contain a record of the set (see the jq above). Outside git (HOOK_NOGIT=1) a record whose text is a line of
# old_string is dropped. One hunk per line, so the line numbers are the file's own.
function wanted(text,   i, n) {
	if (everything || (text in whole)) return 1
	for (i = 1; i <= ns; i++) if (index(text, subs[i]) > 0) return 1
	n = length(text)
	for (i = 1; i <= nf; i++) if (n >= length(firsts[i]) && substr(text, n - length(firsts[i]) + 1) == firsts[i]) return 1
	for (i = 1; i <= nl; i++) if (substr(text, 1, length(lasts[i])) == lasts[i]) return 1
	return 0
}
function emit(n, text) {
	if (!hdr) {
		print "diff --git a/" rel " b/" rel
		print "+++ b/" rel
		hdr = 1
	}
	print "@@ -0,0 +" n ",1 @@"
	print "+" text
}
BEGIN {
	rel = ENVIRON["HOOK_REL"]
	diffmode = (ENVIRON["HOOK_MODE"] == "added")
	setf = ENVIRON["HOOK_SET"]
	oldf = ENVIRON["HOOK_OLD"]
	nogit = (ENVIRON["HOOK_NOGIT"] == "1")
}
FILENAME == oldf {
	oldl[$0] = 1
	next
}
FILENAME == setf {
	k = substr($0, 1, 1)
	v = substr($0, 2)
	if (k == "A") everything = 1
	if (v == "" || (nogit && (v in oldl))) next
	if (k == "S") subs[++ns] = v
	else if (k == "F") firsts[++nf] = v
	else if (k == "M") whole[v] = 1
	else if (k == "L") lasts[++nl] = v
	next
}
!diffmode {
	if ($0 != "" && wanted($0)) emit(FNR, $0)
	next
}
{
	if (ro > 0 || rn > 0) {
		c = substr($0, 1, 1)
		if (c == "+") {
			rn--
			if (length($0) > 1 && wanted(substr($0, 2))) emit(ln, substr($0, 2))
			ln++
			next
		}
		if (c == "-") {
			ro--
			next
		}
		if (c == "\\") next
		ro = 0
		rn = 0
	}
	if (substr($0, 1, 4) == "@@ -") {
		np = split(substr($0, 5), parts, " ")
		if (np < 2 || substr(parts[2], 1, 1) != "+") next
		o = parts[1]
		w = substr(parts[2], 2)
		ro = index(o, ",") ? substr(o, index(o, ",") + 1) + 0 : 1
		if (index(w, ",")) {
			rn = substr(w, index(w, ",") + 1) + 0
			ln = substr(w, 1, index(w, ",") - 1) + 0
		} else {
			rn = 1
			ln = w + 0
		}
	}
}
EOF
		HOOK_REL=$hrel HOOK_MODE=$hmode HOOK_SET=$t/set HOOK_OLD=$t/old HOOK_NOGIT=$hnogit awk -f "$t/hook.awk" "$t/old" "$t/set" "$t/raw" >"$t/diff" || die "awk failed"
		# With the patch's lines (see the jq above) the diff is exactly those lines, if each is still on its line in the file
		# (the file may have changed since the edit, or the numbers follow another convention): a line that differs, or a
		# record that is malformed, drops the patch and keeps the diff the matching made.
		if [ -s "$t/patch" ]; then
			cat >"$t/patch.awk" <<'EOF'
# Checks each record `<n>TAB<text>` of the patch against line n of the file, then writes a diff of the non-empty ones.
# Exit 1 when a record is malformed, or its line is missing or differs.
FILENAME == pf {
	i = index($0, "\t")
	if (i < 2 || substr($0, 1, i - 1) !~ /^[0-9]+$/) bad = 1
	else {
		recs++
		num[recs] = substr($0, 1, i - 1) + 0
		if (num[recs] in want) bad = 1
		txt[recs] = substr($0, i + 1)
		want[num[recs]] = recs
	}
	next
}
(FNR in want) {
	if ($0 != txt[want[FNR]]) bad = 1
	seen[FNR] = 1
}
END {
	if (bad || recs == 0) exit 1
	rel = ENVIRON["HOOK_REL"]
	for (r = 1; r <= recs; r++) {
		if (!(num[r] in seen)) exit 1
		if (txt[r] == "") continue
		if (!hdr) {
			print "diff --git a/" rel " b/" rel
			print "+++ b/" rel
			hdr = 1
		}
		print "@@ -0,0 +" num[r] ",1 @@"
		print "+" txt[r]
	}
}
EOF
			# `./`: a bare `name=value` operand is a variable assignment to awk, so a file of that name would never be read (#309).
			# hbase is a basename, so it is always relative.
			if HOOK_REL=$hrel awk -v pf="$t/patch" -f "$t/patch.awk" "$t/patch" "./$hbase" >"$t/pdiff" 2>/dev/null; then
				cp "$t/pdiff" "$t/diff" || die "can't write a temp file"
			fi
		fi
	elif [ "$mode" = staged ]; then
		if git rev-parse --verify -q 'HEAD^{commit}' >/dev/null 2>&1; then
			base=HEAD
		else
			base=$(git hash-object -t tree /dev/null) || die "can't make the empty tree"
		fi
		gitd --cached "$base" -- >"$t/diff" || die "git diff failed"
	elif [ "$mode" = check ]; then
		# The empty tree against the working tree (no second ref): every line of every tracked file counts as added.
		base=$(git hash-object -t tree /dev/null) || die "can't make the empty tree"
		gitd "$base" -- >"$t/diff" || die "git diff failed"
	else
		gitd "$2" -- >"$t/diff" || die "git diff failed"
	fi
	# Nothing added or removed: nothing to lint. check still runs its cases, and hook goes on, since an edit of nothing but
	# blank lines adds no candidate line and still makes a doc bigger.
	[ -s "$t/diff" ] || [ "$mode" = check ] || [ "$mode" = hook ] || exit 0
	cp "$t/diff" "$t/diff2" || die "can't copy the diff"

	# --- the sizes doc-size reads: records `D before after path` (a changed file), `B size path` and `F size path` (the
	# AGENTS.md files of the tree before and after, for the chains), one per line, as lint.awk's last input. Sizes are
	# bytes from git's own blobs (`cat-file --batch-check`), never the working tree's file, except where the change is
	# the working tree (hook, check, a range's single revision): see docs/scripts.md. A tab in a path is fine: it is the
	# last field. A path with a newline is not measured. ---
	: >"$t/docs"
	TAB=$(printf '\t')
	top=
	[ -z "$in_git" ] || top=$(git rev-parse --show-toplevel) || die "can't find the top of the working tree"
	# wt_size <file>: the bytes of a working-tree file; a symlink is its own text, as git stores it; 0 when it isn't there.
	wt_size() {
		if [ -L "$1" ]; then
			wl=$(readlink "$1" 2>/dev/null) || wl=
			printf '%s' "$wl" | wc -c | tr -d ' '
		elif [ -f "$1" ]; then
			wc -c <"$1" | tr -d ' '
		else
			echo 0
		fi
	}
	# docs_tree <tag> <tree-ish>: the AGENTS.md blobs of a commit or tree.
	docs_tree() {
		git -c core.quotePath=false ls-tree -r -l -z --full-tree "$2" 2>/dev/null | tr '\0' '\n' | awk -v tag="$1" '
			{
				i = index($0, "\t")
				if (i == 0) next
				p = substr($0, i + 1)
				if (p != "AGENTS.md" && substr(p, length(p) - 9) != "/AGENTS.md") next
				if (split(substr($0, 1, i - 1), f, " ") != 4 || f[2] != "blob") next
				printf "%s\t%s\t%s\n", tag, f[4], p
			}' >>"$t/docs"
	}
	# docs_wt_agents: F records for the tracked AGENTS.md files, sized from the working tree.
	docs_wt_agents() {
		git ls-files -z --full-name -- ':(top)AGENTS.md' ':(top,glob)**/AGENTS.md' 2>/dev/null | tr '\0' '\n' >"$t/wtl"
		while IFS= read -r wp; do
			[ -n "$wp" ] || continue
			printf 'F\t%s\t%s\n' "$(wt_size "$top/$wp")" "$wp" >>"$t/docs"
		done <"$t/wtl"
	}
	# docs_join: $t/pre (D oldsha newsha path, F sha path) and the sizes of those blobs become records; a D with no blob on
	# the new side is the working tree's, left to the caller in $t/wt.
	docs_join() {
		awk -F'\t' '$1 == "D" { print $2; print $3 } $1 == "F" { print $2 }' "$t/pre" | grep -E '^[0-9a-f]+$' | sort -u >"$t/shas"
		git cat-file --batch-check='%(objectname) %(objectsize)' <"$t/shas" >"$t/sizes" || die "git cat-file failed"
		: >"$t/wt"
		awk -v sizes="$t/sizes" -v out="$t/docs" -v wt="$t/wt" '
			function zero(s) { return s ~ /^0+$/ }
			FILENAME == sizes { if ($2 != "missing") size[$1] = $2 + 0; next }
			{
				k = substr($0, 1, 1)
				r = substr($0, 3)
				i = index(r, "\t")
				if (i == 0) next
				a = substr(r, 1, i - 1)
				r = substr(r, i + 1)
				if (k == "F") {
					printf "F\t%d\t%s\n", size[a] + 0, r >> out
					next
				}
				i = index(r, "\t")
				if (i == 0) next
				b = substr(r, 1, i - 1)
				p = substr(r, i + 1)
				before = zero(a) ? 0 : size[a] + 0
				if (zero(b)) printf "W\t%d\t%s\n", before, p >> wt
				else printf "D\t%d\t%d\t%s\n", before, size[b] + 0, p >> out
			}' "$t/sizes" "$t/pre" || die "awk failed"
		while IFS=$TAB read -r wk wb wp; do
			[ "$wk" = W ] || continue
			printf 'D\t%s\t%s\t%s\n' "$wb" "$(wt_size "$top/$wp")" "$wp" >>"$t/docs"
		done <"$t/wt"
	}
	if [ "$mode" = hook ]; then
		# The file as the edit left it, against HEAD (0 when untracked, in a repo with no commit or outside git). A symlink is
		# only a name for another file: that file is measured when it is edited, and the link's own blob is a few bytes.
		if [ ! -L "$hbase" ]; then
			hb=0
			hs=$(wt_size "$hbase")
			if [ -n "$in_git" ] && git rev-parse --verify -q 'HEAD^{commit}' >/dev/null 2>&1; then
				hb=$(git cat-file -s "HEAD:$hrel" 2>/dev/null) || hb=0
			fi
			printf 'D\t%s\t%s\t%s\n' "$hb" "$hs" "$hrel" >>"$t/docs"
			if [ -n "$in_git" ] && [ "$hbase" = AGENTS.md ]; then
				git rev-parse --verify -q 'HEAD^{commit}' >/dev/null 2>&1 && docs_tree B HEAD
				docs_wt_agents
				# An ancestor's AGENTS.md that git doesn't track yet is still on disk, and Codex reads it.
				hd=${hrel%/*}
				while [ "$hd" != "$hrel" ] && [ -n "$hd" ]; do
					[ -f "$top/$hd/AGENTS.md" ] && printf 'F\t%s\t%s\n' "$(wt_size "$top/$hd/AGENTS.md")" "$hd/AGENTS.md" >>"$t/docs"
					case $hd in
					*/*) hd=${hd%/*} ;;
					*) hd= ;;
					esac
				done
				[ ! -f "$top/AGENTS.md" ] || printf 'F\t%s\t%s\n' "$(wt_size "$top/AGENTS.md")" AGENTS.md >>"$t/docs"
			fi
		fi
	else
		# The raw diff (the same options as the lines') says each changed file's old and new blob.
		case $mode in
		staged) gitd --raw -z --no-abbrev --cached "$base" -- >"$t/raw0" || die "git diff failed" ;;
		check) gitd --raw -z --no-abbrev "$base" -- >"$t/raw0" || die "git diff failed" ;;
		*) gitd --raw -z --no-abbrev "$2" -- >"$t/raw0" || die "git diff failed" ;;
		esac
		tr '\0' '\n' <"$t/raw0" | awk '
			/^:[0-7]+ [0-7]+ [0-9a-f]+ [0-9a-f]+ [A-Z]$/ {
				split($0, f, " ")
				have = (f[2] != ":160000" && f[2] != "160000")
				os = f[3]
				ns = f[4]
				next
			}
			have {
				printf "D\t%s\t%s\t%s\n", os, ns, $0
				have = 0
			}' >"$t/pre" || die "awk failed"
		# AGENTS.md chains need the whole set of them (one changing can push another's chain over), so the trees are listed
		# only when one changed. check lists no tree: it measures every tracked file already, from nothing.
		if [ "$mode" != check ] && grep -Eq "(/|$TAB)AGENTS\\.md\$" "$t/pre" 2>/dev/null; then
			bt=
			hw=
			case $mode in
			staged)
				bt=$base
				git ls-files -s -z --full-name -- ':(top)AGENTS.md' ':(top,glob)**/AGENTS.md' 2>/dev/null | tr '\0' '\n' |
					awk '{ i = index($0, "\t"); if (i > 0 && split(substr($0, 1, i - 1), f, " ") == 3 && f[3] == 0 && f[1] != 160000) printf "F\t%s\t%s\n", f[2], substr($0, i + 1) }' >>"$t/pre"
				;;
			*)
				# The sides of a range, as git diff reads it: `A...B` is the merge base of the two against B, `A..B` is A against B,
				# a single revision is against the working tree. An empty end is HEAD. One that can't be read: no chains.
				case $2 in
				*...*)
					ra=${2%%...*}
					rb=${2#*...}
					[ -n "$ra" ] || ra=HEAD
					[ -n "$rb" ] || rb=HEAD
					bt=$(git merge-base "$ra" "$rb" 2>/dev/null) || bt=
					hw=$rb
					;;
				*..*)
					ra=${2%%..*}
					rb=${2#*..}
					[ -n "$ra" ] || ra=HEAD
					[ -n "$rb" ] || rb=HEAD
					bt=$ra
					hw=$rb
					;;
				*) bt=$2 ;;
				esac
				if [ -n "$bt" ] && git rev-parse --verify -q "$bt^{tree}" >/dev/null 2>&1; then
					if [ -z "$hw" ]; then
						docs_wt_agents
					elif git rev-parse --verify -q "$hw^{tree}" >/dev/null 2>&1; then
						docs_tree F "$hw"
					else
						bt=
					fi
				else
					bt=
				fi
				;;
			esac
			[ -z "$bt" ] || docs_tree B "$bt"
		fi
		docs_join
	fi
fi

# --- the config layers, one stream: <layer>\t<line number>\t<text> ---
LINT_L1=$here/lint-rules
LINT_L2=
LINT_L3=
: >"$t/cfg"
addlayer() {
	awk -v n="$1" '{ sub(/\r$/, ""); print n "\t" FNR "\t" $0 }' "$2" >>"$t/cfg" || die "can't read $2"
}
[ -f "$LINT_L1" ] && [ -r "$LINT_L1" ] || die "can't read $LINT_L1"
addlayer 1 "$LINT_L1"
ch=${CLAUDE_HOME:-${HOME:-}/.claude}
if [ -n "${CLAUDE_HOME:-}${HOME:-}" ] && [ -e "$ch/claude-ship/lint" ]; then
	[ -f "$ch/claude-ship/lint" ] && [ -r "$ch/claude-ship/lint" ] || die "can't read $ch/claude-ship/lint"
	LINT_L2=$ch/claude-ship/lint
	addlayer 2 "$LINT_L2"
fi
# --remote: the project's file as GitHub serves it for the default branch (no ?ref), read the way hooks/p3-issue.sh reads
# its label map. Local refs are state the agent controls (`git remote set-head`, `update-ref`), so a branch could point
# the local read at itself. Sets remote_got when GitHub answered (a 200 whose body is in $t/proj, or a 404: no project
# layer); otherwise returns 1 with remote_why and the caller falls back to the local refs. A hygiene lint must not
# block commits offline, and the pre-push gate is still the boundary.
remote_got=
remote_why=
remote_none=
remote_layer() {
	[ -r "$here/gate-common.sh" ] || {
		remote_why="$here/gate-common.sh is missing"
		return 1
	}
	# shellcheck source=gate-common.sh
	. "$here/gate-common.sh"
	# The origin URL as configured, else with insteadOf applied, read as the pre-push check reads a destination.
	rslug=
	for ru in "$(git config --get remote.origin.url 2>/dev/null)" "$(git remote get-url origin 2>/dev/null)"; do
		[ -n "$ru" ] || continue
		rs=$(printf '%s\n' "$ru" | github_slugs)
		case $rs in
		'') ;;
		'?'*) remote_why="can't read the GitHub repo in the remote URL ${rs#?}" ;;
		*)
			rslug=$rs
			break
			;;
		esac
	done
	# No GitHub origin to read (no origin, or one on another host): remote_none, so the caller prints no note. The fallback
	# is the same local ref order either way, so staying quiet gives up no protection; the note is for a GitHub origin
	# that couldn't be read. This comes before the gh check so a repo with no GitHub origin never hears about gh.
	if [ -z "$rslug" ]; then
		[ -n "$remote_why" ] || remote_none=1
		return 1
	fi
	command -v gh >/dev/null 2>&1 || {
		remote_why="gh is not installed"
		return 1
	}
	case $rslug in
	*[!A-Za-z0-9._/-]*)
		remote_why="can't use the repository name $rslug"
		return 1
		;;
	esac
	# The status is the response's own status line (-i), not a match on error text. A 200 counts only if gh exited 0 too:
	# a connection dropped mid-body leaves the 200 headers and part of the file on stdout and exits 1.
	rok=
	if command -v timeout >/dev/null 2>&1; then
		resp=$(timeout 20 gh api -i "repos/$rslug/contents/.github/claude-ship/lint" -H 'Accept: application/vnd.github.raw' 2>/dev/null </dev/null) && rok=ok
	else
		resp=$(gh api -i "repos/$rslug/contents/.github/claude-ship/lint" -H 'Accept: application/vnd.github.raw' 2>/dev/null </dev/null) && rok=ok
	fi
	resp=$(printf '%s\n' "$resp" | tr -d '\r')
	rstatus=$(printf '%s\n' "$resp" | sed -n '1s/^HTTP\/[0-9.]* \([0-9][0-9]*\).*/\1/p')
	case $rok$rstatus in
	ok200)
		printf '%s\n' "$resp" | sed '1,/^$/d' >"$t/proj" || die "can't save the project file"
		LINT_L3=github:$rslug:.github/claude-ship/lint
		addlayer 3 "$t/proj"
		remote_got=1
		return 0
		;;
	404)
		remote_got=1
		return 0
		;;
	esac
	remote_why=$(printf '%s\n' "$resp" | sed -n '1p;s/.*"message": *"\([^"]*\)".*/\1/p' | paste -sd' ' -)
	[ "$rstatus" = 200 ] && remote_why="$remote_why (the response was cut short)"
	[ -n "$remote_why" ] || remote_why="no response from gh"
	return 1
}

# The project's file comes from the default branch, found without the network: origin/HEAD, then origin/main, then
# origin/master, then HEAD (a repo with no remote, or none fetched). Not the checkout, so the branch can't change it.
# `check` is the one exception: it tests a candidate rule, so it reads the checkout's own file (no remote, no refs).
checkout_top=
if [ "$mode" = check ]; then
	checkout_top=$(git rev-parse --show-toplevel) || die "can't find the top of the working tree"
	if [ -e "$checkout_top/.github/claude-ship/lint" ]; then
		[ -f "$checkout_top/.github/claude-ship/lint" ] && [ -r "$checkout_top/.github/claude-ship/lint" ] || die "can't read .github/claude-ship/lint"
		LINT_L3=.github/claude-ship/lint
		addlayer 3 "$checkout_top/.github/claude-ship/lint"
	fi
elif [ -n "$in_git" ]; then
	[ -z "$remote" ] || remote_layer || :
	if [ -z "$remote_got" ]; then
		ref=
		sym=$(git symbolic-ref -q refs/remotes/origin/HEAD 2>/dev/null) || sym=
		for r in $sym refs/remotes/origin/main refs/remotes/origin/master HEAD; do
			if git rev-parse --verify -q "$r^{commit}" >/dev/null 2>&1; then
				ref=$r
				break
			fi
		done
		shown=${ref#refs/remotes/}
		[ -z "$remote" ] || [ -n "$remote_none" ] || echo "lint: project rules read from ${shown:-no ref}, not GitHub: $remote_why" >&2
		if [ -n "$ref" ]; then
			listed=$(git ls-tree --full-tree --name-only "$ref" -- .github/claude-ship/lint) || die "can't read $ref"
			if [ -n "$listed" ]; then
				git show "$ref:.github/claude-ship/lint" >"$t/proj" || die "can't read .github/claude-ship/lint on $ref"
				LINT_L3=${ref#refs/remotes/}:.github/claude-ship/lint
				addlayer 3 "$t/proj"
			fi
		fi
	fi
fi
export LINT_L1 LINT_L2 LINT_L3

cat >"$t/lint.awk" <<'EOF'
# One pass over the config stream, then (diff mode) twice over the diff: pass 1 notes which files add a conflict
# opener, pass 2 reports. Written with no GNU extensions: no IGNORECASE, gensub, \b or length(array).
# check mode runs it twice: LINT_MODE=cases reads lint-tests twice in place of the diff (see caseline), and
# LINT_MODE=check reads the working-tree diff like diff mode and counts the hits per rule.

function bad(src, why) {
	nbad++
	if (m != "cases") printf "lint: %s: ignored: %s\n", src, why > "/dev/stderr"
}

function trim(s) {
	sub(/^[ \t]+/, "", s)
	sub(/[ \t]+$/, "", s)
	return s
}

# glob2re: a shell case pattern as an anchored ERE. * spans /, ? is one character, [...] a class ([!a] negates).
function esc(c) {
	if (c != "" && index("\\.+*?(){}|^$[]", c) > 0) return "\\" c
	return c
}
function glob2re(g,   i, n, c, out, j, d, neg, k) {
	n = length(g)
	out = "^"
	for (i = 1; i <= n; i++) {
		c = substr(g, i, 1)
		if (c == "*") out = out ".*"
		else if (c == "?") out = out "."
		else if (c == "[") {
			j = i + 1
			neg = ""
			if (substr(g, j, 1) == "!" || substr(g, j, 1) == "^") {
				neg = "^"
				j++
			}
			d = j
			if (substr(g, d, 1) == "]") d++
			# A [:class:] (also [.x.] and [=x=]) inside the brackets has its own ]: skip past it.
			while (d <= n && substr(g, d, 1) != "]") {
				c = substr(g, d, 2)
				if (c == "[:" || c == "[." || c == "[=") {
					k = index(substr(g, d + 2), substr(c, 2, 1) "]")
					if (k > 0) {
						d += k + 3
						continue
					}
				}
				d++
			}
			if (d > n) out = out "\\["
			else {
				out = out "[" neg substr(g, j, d - j) "]"
				i = d
			}
		} else if (c == "\\") {
			# The next character is literal, even * and ?; a trailing backslash is a literal backslash.
			i++
			if (i > n) out = out "\\\\"
			else out = out esc(substr(g, i, 1))
		} else out = out esc(c)
	}
	return out "$"
}

# Tokens of the config line s, from position pos.
function skipws() {
	while (substr(s, pos, 1) == " " || substr(s, pos, 1) == "\t") pos++
}
function word(   st) {
	skipws()
	st = pos
	while (pos <= length(s) && substr(s, pos, 1) != " " && substr(s, pos, 1) != "\t") pos++
	return substr(s, st, pos - st)
}
# quoted: the single-quoted string at pos (two quotes in a row are one quote). Sets qok; the closing quote must be
# followed by a space or the end of the line.
function quoted(   out, c) {
	qok = 0
	pos++
	out = ""
	while (pos <= length(s)) {
		c = substr(s, pos, 1)
		if (c == Q) {
			if (substr(s, pos + 1, 1) == Q) {
				out = out Q
				pos += 2
				continue
			}
			pos++
			c = substr(s, pos, 1)
			qok = (c == "" || c == " " || c == "\t")
			return out
		}
		out = out c
		pos++
	}
	return out
}

function newentry(rule, level, globlist, src,   n, k, g, parts) {
	# globlist: space-separated words for a settings line, one comma-separated word for a ban. A leading ! negates.
	ne++
	erule[ne] = rule
	elevel[ne] = level
	esrc[ne] = src
	gn[ne] = 0
	n = split(globlist, parts, SEP)
	for (k = 1; k <= n; k++) {
		g = parts[k]
		if (g == "") continue
		gn[ne]++
		gneg[ne, gn[ne]] = (substr(g, 1, 1) == "!")
		if (gneg[ne, gn[ne]]) g = substr(g, 2)
		gre[ne, gn[ne]] = glob2re(g)
	}
	if (!(rule in rseen) && rule != "*") {
		rseen[rule] = 1
		rorder[++nr] = rule
	}
	return ne
}

function cfgline(   i, j, idx, ln, txt, kw, rule, level, g, gl, src, e, cm, re, unl, hasunl, msg) {
	i = index($0, "\t")
	idx = substr($0, 1, i - 1)
	j = index(substr($0, i + 1), "\t")
	ln = substr($0, i + 1, j - 1)
	txt = trim(substr($0, i + j + 1))
	if (txt == "" || substr(txt, 1, 1) == "#") return
	src = ENVIRON["LINT_L" idx] ":" ln
	s = txt
	pos = 1
	kw = word()
	if (kw == "skip") {
		gl = ""
		while ((g = word()) != "") gl = gl SEP g
		if (gl == "") return bad(src, "skip needs a glob")
		nsplit = split(substr(gl, 2), gp, SEP)
		for (i = 1; i <= nsplit; i++) {
			nsk++
			skre[nsk] = glob2re(gp[i])
			sksrc[nsk] = src
		}
		return
	}
	if (kw == "ban") {
		rule = word()
		level = word()
		gl = word()
		if (rule !~ /^[A-Za-z0-9_.-]+$/) return bad(src, "ban needs a rule id (letters, digits, _ . -)")
		if (level != "off" && level != "warn" && level != "error") return bad(src, "unknown level \"" level "\" (off, warn or error)")
		if (gl == "") return bad(src, "ban needs a glob")
		gsub(",", SEP, gl)
		skipws()
		cm = 0
		if (substr(s, pos, 1) != Q) {
			if (word() != "comment") return bad(src, "expected comment or a quoted pattern after the globs")
			cm = 1
			skipws()
		}
		if (substr(s, pos, 1) != Q) return bad(src, "the pattern must be in single quotes")
		re = quoted()
		if (!qok) return bad(src, "unterminated pattern")
		if (re == "") return bad(src, "empty pattern")
		hasunl = 0
		unl = ""
		skipws()
		if (substr(s, pos, 7) == "unless " || substr(s, pos, 7) == "unless\t") {
			pos += 7
			skipws()
			if (substr(s, pos, 1) != Q) return bad(src, "unless needs a quoted pattern")
			unl = quoted()
			if (!qok) return bad(src, "unterminated unless pattern")
			if (unl == "") return bad(src, "empty unless pattern")
			hasunl = 1
		}
		if (word() != "--") return bad(src, "no \" -- \" before the message")
		msg = trim(substr(s, pos))
		if (msg == "") return bad(src, "no message after \" -- \"")
		e = newentry(rule, level, gl, src)
		eban[e] = 1
		ecomment[e] = cm
		epat[e] = re
		ehasunl[e] = hasunl
		eunl[e] = unl
		emsg[e] = msg
		nrex++
		rex[nrex] = re
		rexe[nrex] = e
		if (hasunl) {
			nrex++
			rex[nrex] = unl
			rexe[nrex] = e
		}
		return
	}
	# A settings line: <rule|*> <off|warn|error> [glob | !glob ...]
	rule = kw
	level = word()
	if (rule !~ /^([A-Za-z0-9_.-]+|\*)$/) return bad(src, "unknown directive \"" rule "\"")
	if (level == "") return bad(src, "no level (off, warn or error)")
	if (level != "off" && level != "warn" && level != "error") return bad(src, "unknown level \"" level "\" (off, warn or error)")
	gl = ""
	while ((g = word()) != "") gl = gl SEP g
	newentry(rule, level, substr(gl, 2), src)
}

# Every regex of a ban is checked with grep -E before awk sees it: an invalid one would kill the whole run. All at
# once first (the usual case), then one by one to find the bad ones.
function finish_cfg(   i, cmd, e) {
	cfg_done = 1
	if (nrex == 0) return
	cmd = "grep -Eq -f - /dev/null 2>/dev/null; [ $? -le 1 ]"
	for (i = 1; i <= nrex; i++) print rex[i] | cmd
	if (close(cmd) == 0) return
	for (i = 1; i <= nrex; i++) {
		e = rexe[i]
		if (edead[e]) continue
		print rex[i] | cmd
		if (close(cmd) != 0) {
			edead[e] = 1
			bad(esrc[e], "invalid regular expression")
		}
	}
}

# The entry's level for the path: "" if the entry doesn't apply, off if the path matches one of its !globs, else its level.
function entry_level(e, p,   k, npos, hit) {
	if (edead[e]) return ""
	npos = 0
	hit = 0
	for (k = 1; k <= gn[e]; k++) {
		if (gneg[e, k]) {
			if (p ~ gre[e, k]) return "off"
		} else {
			npos++
			if (p ~ gre[e, k]) hit = 1
		}
	}
	if (npos == 0 || hit) return elevel[e]
	return ""
}
# The ban's scope: its globs include the path and none of its !globs does.
function in_scope(e, p,   k, npos, hit) {
	if (edead[e]) return 0
	npos = 0
	hit = 0
	for (k = 1; k <= gn[e]; k++) {
		if (gneg[e, k]) {
			if (p ~ gre[e, k]) return 0
		} else {
			npos++
			if (p ~ gre[e, k]) hit = 1
		}
	}
	return npos == 0 || hit
}
# effective: the last entry for the rule (or for *) that applies to the path wins. Sets eff_level and eff_src.
function effective(rule, p,   e, l) {
	eff_level = "off"
	eff_src = ""
	for (e = 1; e <= ne; e++) {
		if (erule[e] != rule && erule[e] != "*") continue
		l = entry_level(e, p)
		if (l == "") continue
		eff_level = l
		eff_src = esrc[e]
	}
}
function skipped_by(p,   i) {
	for (i = 1; i <= nsk; i++) if (p ~ skre[i]) return i
	return 0
}

# --- the diff ---
function unquote(p,   out, i, c, o) {
	# git's C-style quoting of a path: "..." with \\ \" \t \n and \ddd
	p = substr(p, 2, length(p) - 2)
	out = ""
	for (i = 1; i <= length(p); i++) {
		c = substr(p, i, 1)
		if (c != "\\") {
			out = out c
			continue
		}
		i++
		c = substr(p, i, 1)
		if (c == "t") out = out "\t"
		else if (c == "n") out = out "\n"
		else if (c ~ /[0-7]/) {
			o = substr(p, i, 3)
			i += length(o) - 1
			out = out sprintf("%c", oct(o))
		} else out = out c
	}
	return out
}
function oct(o,   k, v) {
	v = 0
	for (k = 1; k <= length(o); k++) v = v * 8 + substr(o, k, 1)
	return v
}

function setpath(p) {
	sub(/\t$/, "", p)
	if (substr(p, 1, 1) == "\"") p = unquote(p)
	if (p == "/dev/null") p = ""
	else if (substr(p, 1, 2) == "b/") p = substr(p, 3)
	path = p
	begin_file()
}

# The comment syntax by extension: # for most scripting languages, // (and block comments) for the C family, -- for SQL.
function leader_of(p,   k, base, ext, nparts, parts) {
	nparts = split(p, parts, "/")
	base = parts[nparts]
	if (base == "Makefile" || base == "makefile" || base == "GNUmakefile" || base == "Dockerfile") return "#"
	k = match(base, /\.[^.]*$/)
	if (k <= 1) return ""
	ext = tolower(substr(base, k + 1))
	return (ext in lead) ? lead[ext] : ""
}
# comment_of: the comment text of a line, and has_comment. A line that starts with the leader (or, for the C family,
# with /*, * or */), or has the leader after whitespace. This is approximate: a leader inside a string counts.
function comment_of(line,   t, c, L, k, off, rest, p) {
	has_comment = 0
	if (leader == "") return ""
	t = line
	sub(/^[ \t]+/, "", t)
	if (leader == "//") {
		c = ""
		k = 0
		if (substr(t, 1, 2) == "/*" || substr(t, 1, 2) == "*/") {
			c = substr(t, 3)
			k = 1
		} else if (substr(t, 1, 1) == "*") {
			c = substr(t, 2)
			k = 1
		}
		if (k) {
			sub(/[ \t]*\*\/[ \t]*$/, "", c)
			has_comment = 1
			return trim(c)
		}
	}
	L = length(leader)
	if (substr(t, 1, L) == leader) {
		has_comment = 1
		return trim(substr(t, L + 1))
	}
	off = 0
	rest = line
	while ((k = index(rest, leader)) > 0) {
		p = off + k
		if (p > 1 && (substr(line, p - 1, 1) == " " || substr(line, p - 1, 1) == "\t")) {
			has_comment = 1
			return trim(substr(line, p + L))
		}
		off = p
		rest = substr(line, p + 1)
	}
	return ""
}

# begin_file: per-file settings, computed once when its +++ line is read (pass 2).
function begin_file(   i, e) {
	skipped = 0
	na = 0
	split("", lvl)
	if (pass != 2 || path == "") return
	if (skipped_by(path)) {
		skipped = 1
		return
	}
	leader = leader_of(path)
	effective("conflict-marker", path)
	lvl_cm = eff_level
	effective("invisible-char", path)
	lvl_iv = eff_level
	for (e = 1; e <= ne; e++) {
		if (!eban[e] || !in_scope(e, path)) continue
		if (!(erule[e] in lvl)) {
			effective(erule[e], path)
			lvl[erule[e]] = eff_level
		}
		if (lvl[erule[e]] == "off") continue
		na++
		act[na] = e
	}
}

function clip(text) {
	sub(/^[ \t]+/, "", text)
	gsub(/[\001-\010\013-\037\177]/, "?", text)
	gsub(/\t/, " ", text)
	return substr(text, 1, 120)
}
# safe_path: a path for output. A path can hold any byte but NUL and git quotes it, so unquote() hands back raw escape
# sequences and newlines; those become ? (a tab stays).
function safe_path(p) {
	gsub(/[\001-\010\012-\037\177]/, "?", p)
	return p
}
function hit(rule, level, msg, text,   sp) {
	if (only != "" && rule != only) return
	if (rule in here) return
	here[rule] = 1
	# cases mode only notes that the rule reported on the case (its key is ck).
	if (m == "cases") {
		chit[ck, rule] = 1
		return
	}
	if (m == "check") {
		if (!nscan) print "scan:"
		nscan++
		scount[rule]++
	}
	sp = safe_path(path)
	# hook mode splits the hits by level into two files, which the shell turns into the hook's JSON.
	if (m == "hook") printf "%s:%d: %s (%s): %s\n    %s\n", sp, ln, rule, level, msg, clip(text) > ((level == "error") ? ENVIRON["LINT_OUT_E"] : ENVIRON["LINT_OUT_W"])
	else printf "%s:%d: %s (%s): %s\n    %s\n", sp, ln, rule, level, msg, clip(text)
	if (level == "error") nerr++
	else nwarn++
}

# is_open: an opener, with or without the label git appends (<<<<<<< HEAD). The closer and the base marker still need
# their space: a bare >>>>>>> or ||||||| is more likely text than a marker.
function is_open(text) {
	return substr(text, 1, 7) == "<<<<<<<" && (length(text) == 7 || substr(text, 8, 1) == " ")
}

# openkey: what has_open is keyed by. Each case is a file of its own (its key ck tells them apart); a real diff's key
# is the path.
function openkey() {
	return (m == "cases") ? path SUBSEP ck : path
}

function added(text,   a, k, idx, target, e, rest) {
	sub(/\r$/, "", text)
	if (path == "") return
	if (pass == 1) {
		if (is_open(text)) has_open[openkey()] = 1
		return
	}
	if (skipped) return
	if (m == "cases") cran[ck] = 1
	split("", here)
	if (lvl_cm != "off") {
		a = substr(text, 1, 8)
		if (is_open(text) || a == ">>>>>>> " || a == "||||||| ") hit("conflict-marker", lvl_cm, "resolve the merge conflict and delete the marker line", text)
		else if (text ~ /^=======[ \t]*$/ && (openkey() in has_open)) hit("conflict-marker", lvl_cm, "resolve the merge conflict and delete the marker line", text)
	}
	if (lvl_iv != "off") {
		for (k = 1; k <= ninv; k++) {
			idx = index(text, inv[k])
			if (idx == 0) continue
			# A byte order mark at the very start of a file is ordinary.
			if (inv[k] == bom && ln == 1 && idx == 1) {
				rest = substr(text, 4)
				if (index(rest, bom) == 0) continue
			}
			hit("invisible-char", lvl_iv, "remove the invisible character (zero-width, bidi control or byte order mark); if it is intended, write it as an escape sequence", text)
			break
		}
	}
	if (na == 0) return
	ctext_done = 0
	for (k = 1; k <= na; k++) {
		e = act[k]
		if (ecomment[e]) {
			if (!ctext_done) {
				ctext = comment_of(text)
				ctext_done = 1
			}
			if (!has_comment) continue
			target = ctext
		} else target = text
		if (target !~ epat[e]) continue
		if (ehasunl[e] && target ~ eunl[e]) continue
		hit(erule[e], lvl[erule[e]], emsg[e], text)
	}
}

function difline(   c, h, parts, np, o, w) {
	if (rem_old > 0 || rem_new > 0) {
		c = substr($0, 1, 1)
		if (c == "+") {
			rem_new--
			added(substr($0, 2))
			ln++
			return
		}
		if (c == "-") {
			rem_old--
			return
		}
		if (c == "\\") return
		rem_old = 0
		rem_new = 0
	}
	if (substr($0, 1, 4) == "+++ ") {
		setpath(substr($0, 5))
		return
	}
	if (substr($0, 1, 11) == "diff --git ") {
		path = ""
		skipped = 0
		na = 0
		return
	}
	if (substr($0, 1, 4) == "@@ -") {
		h = substr($0, 5)
		np = split(h, parts, " ")
		if (np < 2) return
		o = parts[1]
		w = parts[2]
		if (substr(w, 1, 1) != "+") return
		w = substr(w, 2)
		if (index(o, ",")) rem_old = substr(o, index(o, ",") + 1) + 0
		else rem_old = 1
		if (index(w, ",")) {
			rem_new = substr(w, index(w, ",") + 1) + 0
			ln = substr(w, 1, index(w, ",") - 1) + 0
		} else {
			rem_new = 1
			ln = w + 0
		}
	}
}

# --- doc-size: the third coded rule, and the one that measures a whole file ---
# The shell writes the sizes as the last input (see the block that makes $t/docs): `D<TAB>before<TAB>after<TAB>path` for a
# changed file, `B<TAB>size<TAB>path` and `F<TAB>size<TAB>path` for the AGENTS.md files of the tree before and after the
# change. A file is reported once, with line 1, when the change makes it bigger and it is then 24576 bytes or more
# (error level: an error from 32768). An AGENTS.md is measured as a chain, the sum of the AGENTS.md files from the root
# down to its folder, which is what Codex reads: B and F let one file's change be seen in a deeper, unchanged chain.
function is_agents(p) {
	return p == "AGENTS.md" || substr(p, length(p) - 9) == "/AGENTS.md"
}
function docrec(   k, r, i, a, b, p) {
	k = substr($0, 1, 1)
	r = substr($0, 3)
	i = index(r, "\t")
	if (i == 0) return
	a = substr(r, 1, i - 1) + 0
	r = substr(r, i + 1)
	if (k == "D") {
		i = index(r, "\t")
		if (i == 0) return
		b = substr(r, 1, i - 1) + 0
		p = substr(r, i + 1)
		if (!(p in dseen)) {
			dseen[p] = 1
			dpath[++nd] = p
		}
		db[p] = a
		da[p] = b
	} else if (k == "B" || k == "F") {
		p = r
		if (k == "B") lb[p] = a
		else lf[p] = a
	} else return
	if (is_agents(p) && !(p in agseen)) {
		agseen[p] = 1
		agpath[++nag] = p
	}
}
function ag_before(p) {
	if (p in db) return db[p]
	return (p in lb) ? lb[p] : 0
}
function ag_after(p) {
	if (p in da) return da[p]
	return (p in lf) ? lf[p] : 0
}
# doc_check: report path p, which was b bytes and is now a, when that is growth to 24576 or more. mem is the chain's
# members ("" when the file stands alone).
function doc_check(p, b, a, mem,   lim, lv, msg, what) {
	if (a <= b || a < 24576) return
	if (skipped_by(p)) return
	effective("doc-size", p)
	if (eff_level == "off") return
	lim = 24576
	lv = "warn"
	if (a >= 32768) {
		lim = 32768
		if (eff_level == "error") lv = "error"
	}
	what = (mem == "") ? "this doc" : "the AGENTS.md chain " mem
	if (lim == 24576) msg = sprintf("%s grew from %d to %d bytes, at or past the %d-byte (24 KiB) mark: a doc that big loads whole into every session", what, b, a, lim)
	else msg = sprintf("%s grew from %d to %d bytes, at or past the %d-byte (32 KiB) limit", what, b, a, lim)
	if (is_agents(p) && lim == 24576) msg = msg ", and Codex stops reading AGENTS.md files at 32 KiB in total"
	else if (is_agents(p)) msg = msg ", where Codex stops reading AGENTS.md files (in total)"
	msg = msg ". Move text to a nested AGENTS.md or to a doc that is read on demand"
	path = p
	ln = 1
	split("", here)
	hit("doc-size", lv, msg, sprintf("%d bytes (was %d)", a, b))
}
function docs_report(   i, j, p, n, dir, q, cb, ca, mem, nm, parts, acc) {
	for (i = 1; i <= nd; i++) {
		p = dpath[i]
		if (!is_agents(p)) doc_check(p, db[p], da[p], "")
	}
	for (i = 1; i <= nag; i++) {
		p = agpath[i]
		if (ag_after(p) == 0) continue
		dir = (p == "AGENTS.md") ? "" : substr(p, 1, length(p) - 10)
		cb = 0
		ca = 0
		mem = ""
		nm = 0
		n = (dir == "") ? 0 : split(dir, parts, "/")
		acc = ""
		for (j = 0; j <= n; j++) {
			if (j == 0) q = "AGENTS.md"
			else {
				if (j > 1) acc = acc "/"
				acc = acc parts[j]
				q = acc "/AGENTS.md"
			}
			cb += ag_before(q)
			ca += ag_after(q)
			if (ag_after(q) > 0) {
				if (nm > 0) mem = mem " + "
				mem = mem q
				nm++
			}
		}
		doc_check(p, cb, ca, (nm > 1) ? "(" mem ")" : "")
	}
}

# --- cases (check mode) ---
# caseline: $0 is one line of lint-tests, `hit|miss <rule> <path> <text>`: blank and `#` lines are skipped, the fields
# are separated by single spaces and the text is the rest of the line, literal. A well-formed case becomes the
# synthetic -U0 diff of a file with that one added line, run through difline() as git's own output would be. The hunk
# is at line 1, since each case is a file of its own (a leading byte order mark is ordinary there), and the cases are
# told apart by ck, their count so far in this pass (hit() and cran[] are keyed by it, not by the line in lint-tests).
# A malformed line is recorded in pass 2.
function caseline(   line, t, kind, rule, cpth, text, rest, i, why) {
	line = $0
	sub(/\r$/, "", line)
	t = line
	sub(/^[ \t]+/, "", t)
	if (t == "" || substr(t, 1, 1) == "#") return
	why = ""
	rule = ""
	cpth = ""
	text = ""
	rest = ""
	i = index(line, " ")
	kind = (i > 0) ? substr(line, 1, i - 1) : line
	if (i > 0) rest = substr(line, i + 1)
	if (kind != "hit" && kind != "miss") why = "the line must start with hit or miss"
	else if (i == 0) why = "no rule, path or text"
	if (why == "") {
		i = index(rest, " ")
		if (i == 0) why = "no path or text after the rule"
		else {
			rule = substr(rest, 1, i - 1)
			rest = substr(rest, i + 1)
			if (rule !~ /^[A-Za-z0-9_.-]+$/) why = "the rule id is missing (letters, digits, _ . -)"
		}
	}
	if (why == "") {
		i = index(rest, " ")
		if (i == 0) why = "no text after the path"
		else {
			cpth = substr(rest, 1, i - 1)
			text = substr(rest, i + 1)
			if (cpth == "") why = "the path is missing"
		}
	}
	if (only != "" && why == "" && rule != only) return
	ck++
	if (pass == 2) {
		cn++
		cnum[cn] = FNR
		ccid[cn] = ck
		clinetxt[cn] = line
		ckind[cn] = kind
		crule[cn] = rule
		cwhy[cn] = why
	}
	if (why != "") return
	$0 = "+++ b/" cpth
	difline()
	$0 = "@@ -0,0 +1 @@"
	difline()
	$0 = "+" text
	difline()
}

# report_cases: a `case FAIL <line>: <the case>` and the reason for each failure, then the totals. Returns the failures.
function report_cases(   k, why, np, nf, shown) {
	for (k = 1; k <= cn; k++) {
		why = cwhy[k]
		if (why != "") why = "malformed: " why
		else if (crule[k] == "doc-size") why = "doc-size measures a whole file, which a one-line case can't show"
		else if (!(crule[k] in rseen)) why = "the config defines no rule " crule[k]
		else if (!cran[ccid[k]]) why = "unrunnable: the path is skipped by a skip line or can't be linted"
		else if (ckind[k] == "hit" && !chit[ccid[k], crule[k]]) why = "the rule did not report on it"
		else if (ckind[k] == "miss" && chit[ccid[k], crule[k]]) why = "the rule reported on it"
		if (why == "") {
			np++
			continue
		}
		nf++
		shown = clinetxt[k]
		gsub(/[\001-\037\177]/, "?", shown)
		printf "case FAIL %d: %s\n    %s\n", cnum[k], shown, why
	}
	if (cn > 0) printf "cases: %d passed, %d failed\n", np, nf
	return nf + 0
}

# report_scan: the per-rule counts of the working-tree scan.
function report_scan(   i, r) {
	if (nscan == 0) print "scan: no hits"
	for (i = 1; i <= nr; i++) {
		r = rorder[i]
		if (scount[r] > 0) printf "scan %s: %d hit(s)\n", r, scount[r]
	}
}

# --- rules mode ---
function report_rules(   p, i, r, src) {
	p = ENVIRON["LINT_PATH"]
	sub(/^\.\//, "", p)
	print p
	i = skipped_by(p)
	if (i) {
		print "  skipped by " sksrc[i] " (a skip line: the path is never linted)"
		return
	}
	for (i = 1; i <= nr; i++) {
		r = rorder[i]
		effective(r, p)
		src = (eff_src == "") ? "(no line applies)" : eff_src
		printf "  %-20s %-5s %s\n", r, eff_level, src
	}
}

BEGIN {
	Q = "\047"
	SEP = "\034"
	cfgf = ENVIRON["LINT_CFG"]
	d1 = ENVIRON["LINT_D1"]
	docf = ENVIRON["LINT_DOCS"]
	m = ENVIRON["LINT_MODE"]
	only = ENVIRON["LINT_ONLY"]
	bom = "\357\273\277"
	ninv = split("\342\200\213 \342\200\214 \342\200\215 \342\200\216 \342\200\217 \342\200\252 \342\200\253 \342\200\254 \342\200\255 \342\200\256 \342\201\240 \342\201\241 \342\201\242 \342\201\243 \342\201\244 \342\201\246 \342\201\247 \342\201\250 \342\201\251 \357\273\277", inv, " ")
	n = split("sh bash py rb pl r yaml yml toml conf", hashx, " ")
	for (i = 1; i <= n; i++) lead[hashx[i]] = "#"
	n = split("js jsx ts tsx mjs cjs go rs c h cc cpp hpp java kt swift cs scala dart php", slashx, " ")
	for (i = 1; i <= n; i++) lead[slashx[i]] = "//"
	n = split("sql lua hs", dashx, " ")
	for (i = 1; i <= n; i++) lead[dashx[i]] = "--"
}

{
	if (FILENAME == cfgf) {
		cfgline()
		next
	}
	if (!cfg_done) finish_cfg()
	if (FILENAME == docf) {
		docrec()
		next
	}
	p2 = (FILENAME == d1) ? 1 : 2
	if (p2 != pass) {
		pass = p2
		ck = 0
		rem_old = 0
		rem_new = 0
		path = ""
		skipped = 0
		na = 0
	}
	if (m == "cases") caseline()
	else difline()
}

END {
	if (!cfg_done) finish_cfg()
	if (m != "rules" && m != "cases") docs_report()
	if (m == "rules") report_rules()
	else if (m == "cases") nerr = report_cases()
	else if (m == "check") {
		report_scan()
		# The scan's hits never fail the check; a malformed config line, or an unknown --only rule, does.
		nerr = nbad
		if (only != "" && !(only in rseen)) {
			printf "lint: --only names no rule the config defines: %s\n", only > "/dev/stderr"
			nerr++
		}
	} else if (nerr + nwarn > 0 && m != "hook") printf "lint: %d error(s), %d warning(s)\n", nerr, nwarn
	print nerr + 0 > ENVIRON["LINT_STATUS"]
	close(ENVIRON["LINT_STATUS"])
}
EOF

LINT_CFG=$t/cfg
LINT_D1=$t/diff
LINT_DOCS=$t/docs
LINT_STATUS=$t/status
LINT_MODE=$mode
LINT_ONLY=$only
export LINT_CFG LINT_D1 LINT_DOCS LINT_STATUS LINT_MODE LINT_ONLY
if [ "$mode" = rules ]; then
	LINT_PATH=$2
	export LINT_PATH
	awk -f "$t/lint.awk" "$t/cfg" || die "awk failed"
else
	# check: the cases first (lint-tests of the checkout, read as the diff's two passes), then the scan below.
	cerrs=0
	if [ "$mode" = check ] && [ -e "$checkout_top/.github/claude-ship/lint-tests" ]; then
		[ -f "$checkout_top/.github/claude-ship/lint-tests" ] && [ -r "$checkout_top/.github/claude-ship/lint-tests" ] || die "can't read .github/claude-ship/lint-tests"
		cp "$checkout_top/.github/claude-ship/lint-tests" "$t/cases" || die "can't copy lint-tests"
		cp "$t/cases" "$t/cases2" || die "can't copy lint-tests"
		LINT_MODE=cases LINT_D1=$t/cases LINT_STATUS=$t/cstatus awk -f "$t/lint.awk" "$t/cfg" "$t/cases" "$t/cases2" || die "awk failed"
		[ -f "$t/cstatus" ] || die "awk didn't finish"
		cerrs=$(cat "$t/cstatus")
		case $cerrs in
		'' | *[!0-9]*) die "awk gave a bad status" ;;
		esac
	fi
	awk -f "$t/lint.awk" "$t/cfg" "$t/diff" "$t/diff2" "$t/docs" || die "awk failed"
fi
[ -f "$t/status" ] || die "awk didn't finish"
errs=$(cat "$t/status")
case $errs in
'' | *[!0-9]*) die "awk gave a bad status" ;;
esac
# check: a failed case counts with the scan's own failures (its hits never do).
[ "$mode" != check ] || errs=$((errs + cerrs))
if [ "$mode" = hook ]; then
	# Errors block, with the warnings riding along as context; warnings alone are context; a clean edit prints nothing.
	hreason=$(cat "$t/out_e")
	hwarn=$(cat "$t/out_w")
	if [ -n "$hreason" ]; then
		jq -cn --arg r "$hreason
Fix these now: the pre-commit check refuses a commit that adds them." --arg w "$hwarn" '{decision: "block", reason: $r} + (if $w == "" then {} else {hookSpecificOutput: {hookEventName: "PostToolUse", additionalContext: $w}} end)' || die "jq failed"
	elif [ -n "$hwarn" ]; then
		jq -cn --arg w "$hwarn" '{hookSpecificOutput: {hookEventName: "PostToolUse", additionalContext: $w}}' || die "jq failed"
	fi
	exit 0
fi
[ "$errs" -eq 0 ] || exit 1
exit 0
