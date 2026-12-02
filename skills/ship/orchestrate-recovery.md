# Orchestrated mode: recovery

For a unit whose implementer has to be replaced, or ended without a report, and for picking an in-flight PR up again. Pointed to from `orchestrate.md` (step 4, Resuming).

## Replacing an implementer

A new `ship-implementer` on an existing branch can't check it out while an earlier implementer's worktree still
has it. Worktrees share branches, so that worktree's commits are already on the local branch, pushed or not.
So before starting the new one, every time (an escalation, or a lost agent id after `/clear`):
1. Find the worktree that has the branch: `git worktree list`.
2. First, if the implementer's report had a `pitfalls:` line (an escalation or a handoff report can), start the
   `ship-lint-author` it asks for (`orchestrate-report.md › Pitfalls`) and wait for it, or wait for the one already running (`ListAgents`): its
   `source` is a file in this worktree, and it would read a path that no longer exists. Then remove the worktree with
   `git worktree remove <path>`, never `--force`. Stop the old implementer's background shells first (`TaskStop`, or ask
   it to: `ListAgents` doesn't list them), since a shell still running in the worktree holds it. Git refuses while the worktree has modified
   or untracked files; then stop and ask, since that's unfinished work. Ignored files (build output) are
   deleted with it.
3. Start the new implementer with the plan file's path. It picks up the local branch.

## A unit with no report

An implementer that ended without a report (`orchestrate-report.md › No report`) or an id lost to `/clear` leaves a unit in an unknown state:
commits that were never pushed, a PR, or nothing. Run `~/.claude/skills/ship/unit-state.sh <branch>` (the branch
is the plan file's `- **Branch:**` field) and take the first row of this table that matches what it printed:

| It printed | Do |
|---|---|
| exit 1 (git or gh failed) or exit 2 (the plan's branch isn't a valid name) | tell the user what it printed, and don't guess a state |
| `dirty: yes` or `dirty: unknown` | stop and ask: the worktree holds unfinished work (the same stop as **Replacing an implementer**, step 2) |
| `state: pr-closed <pr>` or `state: diverged`, or a `diverged: yes` line | stop and ask: closed unmerged, or local and origin disagree, and only the user picks which to keep |
| `state: merged <pr>` with an `unpushed:` line | stop and ask: commits made after the last push never reached the merged PR, and removing the worktree or the plan would lose them |
| `state: merged <pr>` | the unit is done: go to step 6 of `orchestrate.md` for its follow-ups (a `worktree:` line is removed as **Replacing an implementer** step 2 says) |
| `state: pr-open <pr>` with an `unpushed:` line | the PR lacks those commits: do what the `local`/`pushed` row below says, but tell the new implementer "continue from `pushed`: PR <pr> is already open", so it pushes and runs the Codex rounds instead of opening a PR |
| `state: pr-open <pr>` | `orchestrate-recovery.md › Resuming a PR`: pick the PR up at its state (no live agent on it, so replace the implementer if `worktree:` is missing) |
| `state: local <n>` or `state: pushed` | **Replacing an implementer** steps 1 and 2 (the `worktree:` line is its path), then a new `ship-implementer` with the plan file's path, the usual "open the PR and run the Codex rounds", and "continue from `<state line>`: the branch has commits; run the checks, push and open the PR, don't redo them" |
| `state: none` | no work to continue: remove a `worktree:` it names the same way, then start the unit as in step 3 of `orchestrate.md` |

## Sweeping worktrees

Merge sub-step 4 of step 6 in `orchestrate.md`, and `orchestrate.md › Resuming` step 1.

Once `ListAgents` shows no live implementer (a lock says nothing about that, see `orchestrate.md › Resuming` step 1), run
`~/.claude/skills/ship/worktree-sweep.sh`: it removes the worktrees and local branches of merged PRs
that hold nothing more (earlier units' too, e.g. after a lost agent id), deletes the leftover branches
with no worktree (merged PRs', and agents' `worktree-agent-*` ones whose commits are on the default branch),
and prints a `kept:` line for each worktree or branch that still holds something, and a
`deleted-ignored:` line for the git-ignored files a removed worktree took with it, and a `p3:` line for each pending P3 it filed (or failed to file, which keeps the branch) before it deleted a merged branch. Pass those lines to
the user in step 7's one-line report (`orchestrate.md`). Exit 1 (git or gh failed): tell the user what it printed, and go on.

## Resuming a PR

Step 2 of `orchestrate.md › Resuming`: pick an in-flight PR up at its state. The `ListAgents` check there comes first.

- no review requested yet, or a review pending: start a `ship-codex` agent directly (it does both: it
  requests only if no request for the head is out, then waits), with `pr`, `slug`, `sha` (the PR's head,
  `gh pr view <pr> --json headRefOid -q .headRefOid`), `worktree` (from `git worktree list`; if no
  worktree has the branch, replace the implementer first, see **Replacing an implementer**) and the triage
  file in both spellings (`$HOME/.claude/state/claude-ship/triage-<owner>+<repo>-<pr>.json`, and the same with
  `~` for `home`, as `agents/ship-codex.md` describes). `ship-codex` can't `cd`, so it runs from your checkout, and
  that is fine: every script it runs gets the repo and the PR as arguments, and `worktree` is informational only
  (claude-ship #140). A request already out for the head, even in round 3, is waited for, not refused. Its report's `fix:` lines go to the
  implementer, as in the fallback flow (`orchestrate-fallback.md`)
- findings open: the head's latest review completed and left unresolved Codex threads. Tell it from a pending
  review yourself, before starting the agent: `gh pr view <pr> --json headRefOid,reviews` shows a review by
  `chatgpt-codex-connector` whose `commit.oid` is the head, and no `@codex review` comment on the PR
  (`gh pr view <pr> --json comments`) is newer than that review's `submittedAt`. A newer request means the
  review is pending, so use the first bullet. `ship-codex` does not check this in triage-only mode. Then start the same
  `ship-codex` with `mode: triage-only`. It requests and waits for nothing, takes the round from
  `codex-round.sh` as it is, lists the findings and applies the rule-decided outcomes. Normal mode here would
  post a new request (an answered request doesn't block one) and triage the findings a round too late, or
  return `round-cap` without reading them
- green: done
