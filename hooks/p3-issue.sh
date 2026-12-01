#!/bin/sh
# Source: github.com/DaSonOfPoseidon/claude-ship (hooks/), deployed into ~/.claude by its install.sh from main.
#
# Files a review finding as an issue, labelled by the finding's file: p3-issue.sh <owner/repo> <finding.json> [<pr>],
# where the JSON has `file`, `title` and `body`. Prints the issue's URL. p3-pending.sh files the pending P3s (the review
# gate's, and Codex's of rounds 1 and 2) with it when their PR is done (the gate itself, on a detached HEAD), and the ship
# skill the Codex findings it defers.
# Without a PR it is run from the checkout whose branch the finding is in (the gate, from the pushing checkout), and the
# milestone comes from that branch. With a PR it
# reads the milestone from GitHub (the PR's, else its commits'), so it works from any checkout of the repository
# (claude-ship #140: ship-codex can't cd).
# Labels, milestone and fallbacks: README (Per-repo opt-in) and docs/scripts.md. Exits 1 if the JSON lacks
# those fields or the issue can't be filed even without labels.
set -u
slug=$1
pr=${3:-}
case $pr in
*[!0-9]*)
	echo "p3-issue: the PR must be a number, not $pr" >&2
	exit 1
	;;
esac
file=$(jq -er .file "$2") && title=$(jq -er .title "$2") && body=$(jq -er .body "$2") || {
	echo "p3-issue: $2 needs string fields file, title and body" >&2
	exit 1
}

# An unedited copy of a file that claude-ship's bootstrap copies verbatim (the table below: the project's path, then the
# template's) is a bug in the template (claude-ship's own repo, or CLAUDE_SHIP_SLUG), not the project's. The copy is the PR
# head's on GitHub with a PR, else the cwd's HEAD (the gate), and counts only if it matches the template byte for byte; the
# template is read from the install or the repo (hooks/ and skills/ sit side by side in both). Anything else, a failed
# read included, files in the project as before. What happens to a match depends on the project's repo, because
# claude-ship's issues are public and a finding's title and body come from a reviewer, so they can quote the project:
# - A public repo's finding is filed in claude-ship, under the template's path (and so its labels), with no milestone
#   (the project's means nothing there), unless claude-ship has an open issue for the same finding already: the callers'
#   dedupe reads only the project's issues, so a fresh clone of the project would otherwise file it anew.
# - A private repo's, or one gh can't say is public, is filed in the project exactly as before, and then a record of it
#   goes to claude-ship (ref_record): the template's path, a hidden marker with the hash of the finding's title and the
#   count of private repos that have seen it, and no URL, repo name or finding text. One record per finding: a later one
#   raises the count.
nomilestone=${P3_ISSUE_NO_MILESTONE:+1}
private_ref=
tpl=
case $file in
.github/workflows/codex-review.yml) tpl=skills/ship/templates/codex-review.yml ;;
esac
ship=${CLAUDE_SHIP_SLUG:-DaSonOfPoseidon/claude-ship}

# unedited: succeeds when the project's copy of $file is byte-identical to the template.
unedited() {
	tpldir=$(cd "$(dirname "$0")/../skills/ship/templates" 2>/dev/null && pwd) && [ -f "$tpldir/${tpl##*/}" ] || return 1
	copy=$(mktemp "${TMPDIR:-/tmp}/p3-issue.XXXXXX") || return 1
	if [ -n "$pr" ]; then
		oid=$(gh pr view "$pr" -R "$slug" --json headRefOid --jq .headRefOid 2>/dev/null)
		case $oid in
		'' | *[!0-9a-f]*) oid= ;;
		esac
		[ -n "$oid" ] && gh api "repos/$slug/contents/$file?ref=$oid" -H 'Accept: application/vnd.github.raw' >"$copy" 2>/dev/null
	else
		git show "HEAD:$file" >"$copy" 2>/dev/null
	fi && cmp -s "$copy" "$tpldir/${tpl##*/}"
	same=$?
	rm -f "$copy"
	return "$same"
}

# open_issue_of <owner/repo> <title> [<marker>]: prints the URL of an open issue of the user's own in the repo that is the
# same finding (the gate's dedupe: review-lib.sh's read_open_p3s and open_dup), or, with a marker, whose body has it (then
# the issue's URL, a tab and its body as a JSON string). It prints nothing when there is none or the list can't be read. In a subshell, so that the library stays out of this script.
open_issue_of() (
	lib=$(dirname "$0")/review-lib.sh
	[ -r "$lib" ] || exit 0
	# shellcheck source=review-lib.sh
	. "$lib"
	# read_open_p3s replaces it with the repo's list, and leaves it empty when the read fails.
	open_issues='[]'
	read_open_p3s "$1" || exit 0
	if [ -n "${3:-}" ]; then
		printf '%s' "$open_issues" | jq -r --arg m "$3" '[.[] | select((.body // "") | contains($m))][0] | select(. != null) | "\(.url)\t\(.body | tojson)"'
	else
		open_dup "$2" "-"
	fi
)

# ref_record <URL of the project's issue>: puts the record of that issue in claude-ship (see above). The record is public,
# so it names no repo and has no URL: the template's path, the marker and the count of private repos that have seen the
# finding, which a later one raises (the project's URL is printed to the caller only). It only warns when a step fails:
# the project's issue exists, so the script still succeeds, and a rerun must not file that twice.
ref_record() {
	rr_norm=$(printf '%s' "$title" | tr '[:upper:]' '[:lower:]' | tr -s '[:space:]' ' ')
	rr_hash=$(printf '%s' "$rr_norm" | { sha256sum 2>/dev/null || shasum -a 256 2>/dev/null; } | cut -d' ' -f1)
	case $rr_hash in
	'' | *[!0-9a-f]*)
		echo "p3-issue: no sha256 tool, so $1 has no record in $ship" >&2
		return 0
		;;
	esac
	rr_marker="<!-- p3-private-ref: $rr_hash -->"
	rr_tab=$(printf '\t')
	if rr_hit=$(open_issue_of "$ship" '' "$rr_marker") && [ -n "$rr_hit" ]; then
		rr_url=${rr_hit%%"$rr_tab"*}
		rr_old=$(printf '%s' "${rr_hit#*"$rr_tab"}" | jq -r . 2>/dev/null | sed -n 's/^.*seen in \([0-9][0-9]*\) private repos.*$/\1/p' | sed 1q)
		rr_new=$((${rr_old:-1} + 1))
		gh issue edit "$rr_url" -R "$ship" --body "$(ref_text "$rr_new")

$rr_marker" >/dev/null 2>&1 ||
			echo "p3-issue: couldn't update $rr_url; $1 is not counted in $ship" >&2
		return 0
	fi
	rr_json=$(mktemp "${TMPDIR:-/tmp}/p3-issue.XXXXXX") || return 0
	jq -n --arg f "$tpl" --arg b "$(ref_text 1)

$rr_marker" \
		'{file: $f, title: "\($f): P3 found on a private repo'"'"'s unedited copy", body: $b}' >"$rr_json"
	# The record's own filing: the template's labels, and no milestone.
	if ! P3_ISSUE_NO_MILESTONE=1 sh "$0" "$ship" "$rr_json" >/dev/null 2>"$rr_json.err"; then
		echo "p3-issue: couldn't file the record of $1 in $ship: $(tr '\n' ' ' <"$rr_json.err")" >&2
	fi
	rm -f "$rr_json" "$rr_json.err"
	return 0
}
# ref_text <count>: the record's first line.
ref_text() {
	printf 'A P3 review finding on an unedited copy of this template, seen in %s private repos. The finding stays in them.' "$1"
}

if [ -n "$tpl" ] && [ "$(printf '%s' "$slug" | tr '[:upper:]' '[:lower:]')" != "$(printf '%s' "$ship" | tr '[:upper:]' '[:lower:]')" ] && unedited; then
	if [ "$(gh repo view "$slug" --json isPrivate --jq .isPrivate 2>/dev/null)" = false ]; then
		case $title in
		"$file"*) title=$tpl${title#"$file"} ;;
		esac
		if dup=$(open_issue_of "$ship" "$title") && [ -n "$dup" ]; then
			printf '%s\n' "$dup"
			exit 0
		fi
		body="Filed from an unedited copy in $slug.

$body"
		slug=$ship
		file=$tpl
		pr=
		nomilestone=1
	else
		private_ref=1
	fi
fi

var() {
	gh variable get "$1" -R "$slug" 2>/dev/null
}

# The default branch's remote ref, as GitHub names the branch, fetched; empty if either fails. Only the milestone's
# commit range uses it.
base=
if [ -z "$nomilestone" ] && main=$(gh repo view "$slug" --json defaultBranchRef --jq .defaultBranchRef.name 2>/dev/null) &&
	git check-ref-format "refs/heads/$main" && git fetch -q origin "+refs/heads/$main:refs/remotes/origin/$main" 2>/dev/null; then
	base=refs/remotes/origin/$main
fi

# The label map of <slug>'s default branch, read from GitHub: the cwd's origin can be another repository, and a
# branch can't change how its own findings are filed. A 404 means the repo has no map. Any other outcome without
# the file stops here, before anything is filed, since an issue filed without its labels may never reach the loop
# (claude-ship #215, #179). The status is the response's own status line (-i), not a match on the error text. A 200
# counts only if gh exited 0 too: a connection dropped mid-body leaves the 200 headers and part of the map on stdout
# and exits 1.
ok=
resp=$(gh api -i "repos/$slug/contents/.github/claude-ship/p3-labels" -H 'Accept: application/vnd.github.raw' 2>/dev/null) && ok=ok
resp=$(printf '%s\n' "$resp" | tr -d '\r')
status=$(printf '%s\n' "$resp" | sed -n '1s/^HTTP\/[0-9.]* \([0-9][0-9]*\).*/\1/p')
map=
case $ok$status in
ok200) map=$(printf '%s\n' "$resp" | sed '1,/^$/d') ;;
404) ;;
*)
	# The status line and the error body's message, or that there was no response.
	why=$(printf '%s\n' "$resp" | sed -n '1p;s/.*"message": *"\([^"]*\)".*/\1/p' | paste -sd' ' -)
	[ "$status" = 200 ] && why="$why (the response was cut short)"
	echo "p3-issue: can't read p3-labels for $slug: ${why:-no response}" >&2
	exit 1
	;;
esac

# One label per line. $labels is the base (CLAUDE_P3_LABELS); $maplabels is what the map adds, where a matching rule
# that names an area replaces the area of every earlier rule (the map's header comment, README).
labels=$(var CLAUDE_P3_LABELS) || labels=review:p3
labels=$(printf '%s\n' "$labels" | tr ',' '\n')
maplabels=
if [ -n "$map" ]; then
	set -f
	while read -r glob add; do
		case $glob in
		'' | '#'*) continue ;;
		esac
		# shellcheck disable=SC2254 # the rule's glob is a pattern
		case $file in
		$glob)
			new=$(printf '%s\n' "$add" | tr ',' '\n')
			if printf '%s\n' "$new" | grep -Eiq '^[[:space:]]*area:'; then
				# Drops the earlier areas, and any label this rule adds again so that it takes this rule's
				# place in the order. Case is ignored, as tidy() settles the spelling later.
				maplabels=$(printf '%s\n' "$maplabels" | NEW=$new awk '
					function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); return tolower(s) }
					BEGIN {
						n = split(ENVIRON["NEW"], a, "\n")
						for (i = 1; i <= n; i++) again[trim(a[i])] = 1
					}
					{ t = trim($0); if (t ~ /^area:/ || t in again) next; print }')
			fi
			maplabels=$(printf '%s\n%s\n' "$maplabels" "$new")
			;;
		esac
	done <<EOF
$map
EOF
	set +f
	labels=$(printf '%s\n%s\n' "$labels" "$maplabels")
fi
listed=
known=$(gh label list -R "$slug" --limit 1000 --json name --jq '.[].name' 2>/dev/null) && listed=1
# Trims and dedupes $labels, and (when the repo's labels could be listed) swaps each for the repo's spelling of
# it, ignoring case, and drops the ones the repo doesn't have. Matches are by string compare, never a pattern.
tidy() {
	labels=$(printf '%s\n' "$labels" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//; /^$/d' | awk '!seen[$0]++')
	if [ -n "$listed" ]; then
		# ENVIRON, not -v, which would read backslashes in a label as escapes.
		labels=$(printf '%s\n' "$labels" | KNOWN=$known SLUG=$slug awk '
			BEGIN {
				n = split(ENVIRON["KNOWN"], k, "\n")
				for (i = 1; i <= n; i++) {
					exact[k[i]] = 1
					if (!(tolower(k[i]) in folded)) folded[tolower(k[i])] = k[i]
				}
			}
			{
				if ($0 in exact) l = $0
				else if (tolower($0) in folded) l = folded[tolower($0)]
				else {
					print "p3-issue: " ENVIRON["SLUG"] " has no label \"" $0 "\"; skipping it" | "cat >&2"
					next
				}
				if (!(tolower(l) in seen)) {
					seen[tolower(l)] = 1
					print l
				}
			}')
	fi
}
# The type fallback goes by the labels that will actually be applied.
tidy
if ! printf '%s\n' "$labels" | grep -Eiq '^(bug|documentation|enhancement|type:.*)$' && type=$(var CLAUDE_P3_TYPE_LABEL); then
	labels=$(printf '%s\n%s\n' "$labels" "$type")
	tidy
fi

# fixed_milestone: reads commit messages on stdin and prints the milestone of the issues they fix (`fixes #N`), but
# only when there is exactly one.
fixed_milestone() {
	found=$(grep -Eio '(fix|fixes|fixed|close|closes|closed|resolve|resolves|resolved)[[:space:]]+#[0-9]+' |
		grep -Eo '[0-9]+$' | sort -u | while read -r n; do
		gh issue view "$n" -R "$slug" --json milestone --jq '.milestone.title // empty' 2>/dev/null
	done | sed '/^$/d' | sort -u)
	[ "$(printf '%s' "$found" | grep -c '')" = 1 ] && printf '%s\n' "$found"
}

milestone=
if [ -z "$nomilestone" ] && [ "$(var CLAUDE_P3_MILESTONE)" = auto ]; then
	if [ -n "$pr" ]; then
		# From GitHub only: the cwd's branch and commits can be any checkout's. A failed lookup is no milestone, as
		# for the branch's (the issue is still filed).
		milestone=$(gh pr view "$pr" -R "$slug" --json milestone --jq '.milestone.title // empty' 2>/dev/null)
		if [ -z "$milestone" ]; then
			msgs=$(gh pr view "$pr" -R "$slug" --json commits \
				--jq '.commits[] | .messageHeadline, .messageBody' 2>/dev/null) && milestone=$(printf '%s\n' "$msgs" | fixed_milestone)
		fi
	else
		branch=$(git symbolic-ref -q --short HEAD)
		if [ -n "$branch" ]; then
			# --head also matches a fork's PR from a branch of the same name: isCrossRepository drops those, and a list
			# with an entry lacking the field gives no milestone (claude-ship #317).
			milestone=$(gh pr list -R "$slug" --head "$branch" --state open --json milestone,isCrossRepository \
				--jq 'if type == "array" and all(.[]; .isCrossRepository | type == "boolean")
					then map(select(.isCrossRepository == false)) | .[0].milestone.title // empty
					else error("not a list of PRs with isCrossRepository") end' 2>/dev/null)
		fi
		if [ -z "$milestone" ] && [ -n "$base" ]; then
			log=$(git log --format=%s "$base..HEAD") && milestone=$(printf '%s\n' "$log" | fixed_milestone)
		fi
	fi
fi

# create <with milestone: 1 or empty> <with labels: 1 or empty>
create() {
	m=$1
	l=$2
	set -- issue create -R "$slug" --title "$title" --body "$body"
	[ -n "$m" ] && set -- "$@" --milestone "$milestone"
	if [ -n "$l" ]; then
		while IFS= read -r label; do
			[ -n "$label" ] && set -- "$@" --label "$label"
		done <<EOF
$labels
EOF
	fi
	gh "$@"
}

# succeed: prints the filed issue's URL ($url) and ends, after the record of a private repo's issue is in claude-ship.
succeed() {
	printf '%s\n' "$url"
	[ -z "$private_ref" ] || ref_record "$(printf '%s\n' "$url" | tail -n 1)"
	exit 0
}

if [ -n "$milestone" ]; then
	url=$(create 1 1 2>&1) && succeed
	echo "p3-issue: couldn't file with milestone \"$milestone\" ($url); retrying without it" >&2
fi
url=$(create '' 1 2>&1) && succeed
if [ -n "$labels" ]; then
	echo "p3-issue: couldn't file with labels $(printf '%s' "$labels" | tr '\n' ',') ($url); retrying without them" >&2
	url=$(create '' '' 2>&1) && succeed
fi
printf '%s\n' "$url"
exit 1
