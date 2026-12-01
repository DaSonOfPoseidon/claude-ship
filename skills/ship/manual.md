# The ship skill, one PR in your own context

Read by `SKILL.md` when you ship one PR yourself: steps 2 to 5 (checks and the gate, the Codex round, triage, done). Steps 0 and 1 stay in `SKILL.md` and `bootstrap.md`.

## 2. Before every push (local, no review tokens)

1. Run the repo's checks (CLAUDE.md lists them). Never push red.
2. Self-review the diff against `docs/pitfalls.md` and AGENTS.md › Code Review Rules.
3. **Class sweep:** for every fix, grep the branch's files (and the callers) for the same class of bug and
   fix all of them now. Codex flags one instance per round, so leftover siblings cost a round each.
4. Commit, then `git push`. The PreToolUse gate (`~/.claude/hooks/review-gate.sh`) reviews it:
   - Blocked: fix every blocking finding test-first, sweep, then push again (a re-push of the same commit
     re-blocks without a new review). If a finding is wrong, explain why and ask the user to waive it with
     `! ~/.claude/hooks/review-gate.sh --waive "<why>"`. Never work around the gate. After the user waives,
     ask for the reason if it isn't clear, and add an entry for the finding to `docs/false-positives.md` in the
     next push (one narrow pattern, why it's fine, where it came up).
   - When a blocking finding is a new class of bug (no entry in `docs/pitfalls.md` covers it), add one in
     the same push: the class, what to check, and where it bit (PR or issue). The `pitfall-lint.sh` hook then asks for a
     background `ship-lint-author` for the new entry; follow `pitfall-lint.md`, without stopping this task.
   - **P3s** (the gate's confirmed ones, and Codex's of rounds 1 and 2, step 4) are not filed as issues while the PR is
     open: the code isn't live yet. They are kept pending for the branch. Before each commit for the PR (a fix for a gate
     block, a Codex fix round), run `~/.claude/hooks/p3-pending.sh list` and fix the ones that are relevant and easy in
     that commit too. Don't make a commit just for them. Whatever is still pending when the PR is done is filed once, at
     step 5.

## 3. Request the Codex round

1. Open the PR if there isn't one (Conventional Commit title, `Fixes #N` in the body, the repo's template).
2. `round=$(~/.claude/skills/ship/codex-round.sh <pr>)`. If it's already 3 (or the cap the user has allowed, below), don't request another; go to 5.
   If it fails, stop and fix the cause: a failed count isn't round 0.
3. `~/.claude/skills/ship/codex-request.sh <pr>` from the checkout that pushed (Bash timeout 300000). It
   waits until GitHub shows HEAD as the PR's head, then posts `@codex review`; posted earlier, Codex
   reviews the previous commit and the round is wasted. This is round `round+1`, unless it posted nothing because that head's request was already out: then it is round `round`.
   Handle its failures by cause, in this order:
   - **Exit 4:** the cap (3 rounds, unless the user has allowed more) is already used, and it posted nothing. Don't
     request again, and don't look for a head mismatch: go to step 5 and ask the user before any further round. If
     they want one, they run `! ~/.claude/skills/ship/codex-allow.sh <pr> <owner/repo>` (it allows exactly one more
     round, and the gate denies you that command), and you then run `codex-request.sh` again. No environment
     variable raises the cap.
   - **Any other failure:** don't post the comment by hand. Find out why the PR's head isn't HEAD. From any other
     checkout, name the commit instead: `codex-request.sh <pr> <owner/repo> <sha>` (the full SHA that was pushed)
     waits for that head, not for the checkout's HEAD.
   It is safe to repeat: when a request for that head is already out (after
   its push, unanswered, and `codex-status.sh` still says it is waiting for Codex) it posts nothing and exits
   0. In orchestrated mode a
   `ship-codex` agent runs steps 2 to 4 for the implementer (`orchestrate.md`).
4. Wait without polling turns: run `~/.claude/skills/ship/codex-wait.sh <pr> [owner/repo]` alone in a background command
   (Bash `run_in_background`), with nothing chained after it: no `;`, `&&` or `|`. Anything chained after it
   delays the notification (a stall sat unnoticed on OBDCracker #208). Check CI separately once it exits.
   You're notified when it exits. It prints the status once it's no longer `pending` for HEAD, and exits 2
   on any error from `codex-status.sh` (fix that, don't retry blindly). Without the repository it asks `gh` for
   the current checkout's; `codex-findings.sh <pr> [owner/repo]` is the same.
   - **Exit 3**: only a new request clears the status. Run step 3 again, once per HEAD. If that one ends in
     exit 3 too, stop and tell the user. A new request ends any earlier review, so old requests never need
     deleting. Exit 3 prints one of three statuses:
     - **"stalled"**: Codex's summary says running but hasn't changed in 15 min. Codex sometimes drops a
       review this way and never finishes it (openai/codex#55890, claude-ship #61). `codex-round.sh`
       doesn't count the stalled request, so the retry doesn't use a round.
     - **"not acknowledged"**: the request is over 5 min old and Codex has shown nothing: no 👀, no summary
       edit, no receipt, no review (claude-ship #133). It never picked the request up, so exit 3 comes after
       5 min instead of 20. `codex-round.sh` doesn't count it either, so the retry doesn't use a round.
     - **"finished more than once"**: a completion came that nobody asked for (an automatic review), so the
       status can't tell which one is the request's. The retry uses a round.
   - **Exit 1, timed out** after 20 min without a result or a stall: tell the user and don't request again.

   Before triage, check that the printed status names HEAD's SHA.

## 4. Triage

`~/.claude/skills/ship/codex-findings.sh <pr>` lists the unresolved threads compactly. Never dump the raw
comments API. For each finding, by priority and round:

| Priority | Rounds 1–2 | Round 3, and any later round the user allows |
|---|---|---|
| P0 / P1 | fix | **stop and ask the user**: fix or defer (a P0 is always fixed) |
| P2 | fix | file an issue |
| P3 and lower | fix if this round also fixes a P0–P2 finding, else keep it pending | file an issue |

Judge the P0–P2 findings (and `P?`, which counts as P1) first. "Another review is coming anyway" means at least
one of them is valid and gets a commit, and only then is a P3 of the same round judged like any other finding
(valid: fix it in that push; not valid: answer it; beyond this PR's scope: keep it pending). When none of them gets a
commit, every P3 of the round is kept pending. A pending P3 is not an issue yet, like the gate's (step 2): the PR's code
isn't live, so it is fixed in a later commit for the PR if it is relevant and easy, and filed when the PR is done (step 5).
In round 3 or later no later commit is coming, so a P3 is filed.

Every finding ends with one outcome (fixed, not valid, deferred to an issue, kept pending, or beyond this PR's scope →
pending in rounds 1–2, issue later), and its
thread is resolved once it has one. A user-approved fix after round 3 gets one more review, with the same
right-hand column.

- **Not valid:** reply on the thread explaining why (with file:line evidence), then resolve it. Also add an
  entry to `docs/false-positives.md` in the same push (with no push left, in the next PR's first commit), unless
  the finding was wrong only about this one diff. The entry is one narrow pattern, why it's fine and where it
  came up; never a whole class of bug.
  When the repo's rules already rule the finding out (AGENTS.md › Gate scope), it is not valid, not an issue:
  reply citing the rule and add no entry, since that would be a whole class.
- **Fix:** test-first, with a sweep for the same class. Reply on the thread with the fixing commit, then
  resolve the thread.
- **File an issue:** reply on the thread with the issue's link, then resolve it. The issue is filed with
  `~/.claude/hooks/p3-issue.sh`, which applies the repo's labels and milestone the same way the gate does for
  its P3s.
- **Keep it pending** (a P3 of round 1 or 2 that isn't fixed in this round): reply on the thread that it is kept pending,
  then resolve it. `codex-triage.sh` takes a `pending` entry and adds the P3 to `~/.claude/hooks/p3-pending.sh`'s list for
  the PR's branch, the list the gate's P3s are on. It is fixed in a later commit for the PR if it is relevant and easy
  (step 2), and filed when the PR is done (step 5).
- When a finding is a new class of bug (no entry in `docs/pitfalls.md` covers it), add one in the same push. The
  `pitfall-lint.sh` hook may then ask for a background `ship-lint-author` (`pitfall-lint.md`).

**Apply the outcomes in one call.** Write the triage to a JSON file in your scratchpad with the Write tool:
`[{"thread": "<id>", "outcome": "not-valid" | "issue" | "pending" | "fixed" | "resolve", "reply": "<text>", "issue":
{"file": "<path>", "title": "<path>: <summary>", "body": "<finding>"}, "pending": {"file": "<path>", "line": <n or null>,
"title": "<path>: <summary>", "body": "<finding>"}}]` (`issue` and `pending` only for their outcome, `line` is `null` when
`codex-findings.sh` printed `?`; `reply` is not needed for `resolve`; thread ids as `codex-findings.sh` prints them). Then run
`~/.claude/skills/ship/codex-triage.sh <pr> <that file> [owner/repo]` from the PR's checkout (or, with the
repository, from any checkout of it: the milestone then comes from the PR on GitHub). For each entry it files the
issue (adding its link to the reply) or adds the pending P3 to the PR branch's list (it reads the PR's branch and head
once first), posts the reply and resolves the thread; a `resolve` entry only resolves
the thread, for one that already has its reply (an implementer replied to it). Include a fixed thread only once
its fix is committed, so the reply can name the commit. It validates the whole file before any call and stops
at the first failure, naming the threads done: check that thread for a half-applied reply before rerunning
without the done ones. If only the final status recheck failed (`failed: recheck (workflow)`), every thread is
done: run just `gh workflow run codex-review.yml -R <slug> -f pr=<pr>` again, not the file.

Then:
- **Something was fixed:** go back to step 2 (the gate reviews only the new commits) and request the next
  round. A P3 is fixed only in a round that fixes something else, so every P3 of that round has an outcome
  before the push: none is left open into the next round.
- **Nothing was fixed** (everything was filed, kept pending or answered, the round's P3s included): the script has already run
  `gh workflow run codex-review.yml` so the status rechecks with the resolved threads. No new round is needed.

## 5. Done

The PR is ready for the user when CI is green, the `codex-review` status passes (read it with
`gh pr view <pr> --json statusCheckRollup`, the `codex-review` entry, or run `~/.claude/skills/ship/codex-status.sh <pr>`,
which outside GitHub Actions only prints the status and never sets it, so it can't block the merge; on the bootstrap PR,
which can't get the status, it prints `success` but sets nothing), and any repo PR gate
passes (OBDCracker: `scripts/pr-gate.sh`), and every new class of bug this PR's reviews found (gate or
Codex) has an entry in `docs/pitfalls.md`. Then file the pending P3s (the gate's and Codex's): `~/.claude/hooks/p3-pending.sh file <pr>`. It
drops a P3 whose code a later commit changed, skips one that is already an issue, files the rest (the repo's labels, the
PR's milestone) and prints a line for each; a failure keeps that P3 pending and makes the exit status 1, so run it again.
Report the rounds used, the issues filed (that script's `filed` lines included), and anything that needed a decision. After round 3, never request another Codex review unless the user asks.

**Process docs** (review rules, contribution steps): when a review finds a gap in a rule, rewrite the whole
rule as one table or state list, then check every combination before pushing. Patching one sentence per
finding moves the gap somewhere else, and each move costs a round (OBDCracker #128 took 3 rounds that way).
