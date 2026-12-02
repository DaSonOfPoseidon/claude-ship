# Orchestrated mode: the fallback flow

Step 5 of the loop in `orchestrate.md`, for an implementer that couldn't start `ship-codex`.

## Fallback flow

**Fallback flow (the implementer couldn't start `ship-codex`).** It requested round 1 and stopped. Then:

- Run `~/.claude/skills/ship/codex-wait.sh <pr>` alone in a background command (nothing chained after it),
  with the exit codes as in `manual.md` step 3.4. Since your own checkout isn't on the PR's branch,
  check that the printed status names the PR's head (`gh pr view <pr> --json headRefOid -q .headRefOid`),
  not your HEAD, and to request again after exit 3 run, from the implementer's worktree,
  `cd <worktree> && ~/.claude/skills/ship/codex-round.sh <pr>` and only below 3
  `cd <worktree> && ~/.claude/skills/ship/codex-request.sh <pr> <slug> <head sha>`.
- Triage with `codex-findings.sh` and `manual.md` step 4's table. **Not valid / file an issue / keep pending:** write the
  entries to a JSON file with the Write tool and run `~/.claude/skills/ship/codex-triage.sh <pr> <file> <slug>`
  (format in `manual.md` step 4) from any checkout of the repo; it is yours to run since subagents can't resolve
  threads (#100). When the round also sends fixes, hold these entries and run the file once after the
  implementer's report, with its replied threads added as `resolve` entries.
- **Fix:** send the findings, with thread ids and what each fix should be, to the same implementer
  (`SendMessage` to its id), adding "request the next round" only when `codex-round.sh <pr>` is below 3. If
  its id is gone (after `/clear`), replace it (see `orchestrate-recovery.md › Replacing an implementer`) and give the new one the
  plan file and the findings. The implementer only replies to its threads and doesn't resolve them (#100), so
  after its report add each thread its `replied:` lines list to the round's triage file as a
  `{"thread": "<id>", "outcome": "resolve"}` entry (one `codex-triage.sh` call for the whole round), before
  the next wait or recheck. The script ends with the status recheck, since the implementer's push ran while
  those threads were still open.
  - **P3s of a fix round.** Send them with the fixes whenever the round has a P0-P2 finding (a valid one means a
    commit, so another review comes anyway), and tell the implementer to judge the P0-P2 findings first and
    to touch the P3s only if one of those gets a commit. If its report shows a commit, the P3s are among its
    `replied:` threads: resolve them like the rest. If it shows none, the P3s are untouched: add them to the
    round's triage file as `pending` entries (round 1 or 2; `issue` entries from round 3, the **Not valid / file an
    issue** format) in that same call, and don't request the next round.
- **Nothing to fix:** the script has already rechecked the status (`gh workflow run codex-review.yml`).

Then wait again. Rounds are capped at 3 as in the ship skill.
