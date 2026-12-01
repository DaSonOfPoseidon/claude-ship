# Orchestrated mode: Opus plans, Sonnet implements, one PR at a time

This file covers the GitHub loop. A workspace that opts in to local mode (or whose user asks for it) gets the
same cost model without the PR half: see `local-mode.md`.

You (the main session) plan, triage and decide. Agents explore and implement, and the ship scripts do the
mechanics. Work gets done one PR at a time. This keeps each PR cheap, and keeps your context small enough to
plan well for a long time (claude-ship #66: over OBDCracker's first 5 PRs, the median cost per PR went from
$3.12 to $1.34).

When it runs, and how to plan from an objective: `orchestrate-plan.md`.

## Who does what

Pro and Max usage limits are shared across models. Anthropic doesn't publish how much each model draws on
them, so API prices are the guide: per token, Opus costs about twice Sonnet, and Haiku about a twentieth of
Sonnet (for prompts up to 100k tokens). Your own turns cost the most, because every turn re-reads your whole
context. So delegate anything that doesn't need judgment, and take as few turns as you can.

| Work | Who | Model, effort |
|---|---|---|
| Choose and order the work, write plans, triage Codex, decide on merges | you | the session's (Opus) |
| Answer the plan's questions about the code, and the implementer's orientation questions | `ship-explorer` agent | Haiku, medium |
| A question the explorer marked "unsure" | `general-purpose` agent with `model: sonnet` | Sonnet |
| Implement a **normal** or **high-risk** unit, fix its gate and Codex findings | `ship-implementer` agent | Sonnet, high |
| Implement a unit in **Local mode** (no git, PR, gate or Codex), fix its failed checks and verification | `ship-local-implementer` agent | Sonnet, high |
| Implement a **trivial** unit (docs or config, no logic, ~20 lines) | `ship-implementer` with `model: haiku` | Haiku, high |
| Turn new `docs/pitfalls.md` entries into lint rules on a local branch, in the background (`pitfall-lint.md`) | `ship-lint-author` agent, started from an implementer's `pitfalls:` line | Haiku, high |
| Run a Codex round: request once the pushed head settles (CI runs alongside), wait, wait for CI and read it, list the findings, file the rule-decided issues and resolve the answered threads | `ship-codex` agent, started by the implementer after each push | Haiku, medium |
| Fix a red CI inside the PR: read the failing jobs' log tails, fix, push, up to 2 rounds | the `ship-implementer`, from `ship-codex`'s `ci-failures:` block | Sonnet, high |
| The mechanics under it: wait, list, file issues, CI failures | the ship scripts (`codex-wait.sh`, `codex-findings.sh`, `codex-triage.sh`, `p3-issue.sh`, `p3-pending.sh`, `ci-failures.sh`) | none |

- A trivial unit whose Haiku implementer the gate blocked twice goes to a new Sonnet `ship-implementer`
  (see `orchestrate-recovery.md › Replacing an implementer`).
- For a high-risk unit, spend your effort on the plan (more edge cases, exact TDD order, risk notes); don't
  implement it yourself.
- Never use Fable: it draws on a separate limit or on usage credits.

**Your own context.** Never read whole source files: the explorer's report is your view of the code. Read a
few lines yourself only to settle a gap. Pipe long command output through `tail` or `--jq`. Run waits in the
background (`run_in_background`) and get notified instead of polling.

## Repo settings

Read only `AGENTS.md` › `## PR loop`, if the repo has it. A missing setting takes its default. When
`AGENTS.md` has no such section (the hook says so), tell the user once that the loop runs on these
defaults and offer to add the section from `templates/AGENTS.md`; don't add it unasked, since `merge: yes` is a
per-repo opt-in.

| Setting | Default |
|---|---|
| checks | the check command in CLAUDE.md |
| ready label | `status:ready` |
| skip labels | none; also skip anything needing hardware, research or a design decision |
| priority labels | none: oldest first |
| merge | `no`: stop when a PR is ready and tell the user. `yes`: merge it yourself |
| handoff context | `120000` tokens: when the implementer's context is that long at a fix round, it hands the round to a fresh implementer (`orchestrate-report.md › Handoff`). The implementer reads this one, not you |

## State: GitHub, plus one plan file

Nothing about progress is kept locally. After `/clear` or compaction, work it out again:

| What | Where |
|---|---|
| plans | `$(git rev-parse --path-format=absolute --git-common-dir)/claude-ship/`: `loop.md` (a master plan from an objective) and `plan-<slug>.md` per unit, where `<slug>` is the branch with `%` written `%25`, then `+` written `%2B`, then `/` written `+` (examples and the old rule: `orchestrate-plan.md › Plan file names`). Whatever opens a plan file checks that its `- **Branch:**` field is the unit's branch. Shared by every worktree, outside the repo's files |
| queue | the master plan's units without a merged PR on their branch; else the open issues with the ready label minus the skip labels, by the priority labels in the order listed, then oldest first, unless the master plan orders them |
| in flight | your open PRs whose head branch is a planned unit's (`gh pr list --author @me --json number,headRefName,isCrossRepository`, ignoring cross-repository PRs: a fork's PR can have the same branch name), plus a unit with commits but no PR yet, which only `~/.claude/skills/ship/unit-state.sh <branch>` shows (see `orchestrate-recovery.md › A unit with no report`) |
| done | merged PRs on those branches (not a fork's) |

The loop is built to keep going across automatic compaction, not only across `/clear`. After a summary, re-derive
the state as **Resuming** says before acting, including `ListAgents` for a live implementer or `ship-codex` agent,
and don't start a duplicate.

Delete a unit's plan file after its PR merges, and `loop.md` after the last unit.

## The loop, per unit

1. **Pick** the next unit (or ready issue). Check that its issue is still open and still ready.
2. **Plan** it, if it has no plan file yet (`orchestrate-plan.md › Planning`).
3. **Implement:** start a `ship-implementer` with the plan file's path, the default branch, and "open the PR
   and run the Codex rounds", plus `model: haiku` for a trivial unit. Keep its agent id for this PR. The
   implementer starts a `ship-codex` agent after each push, which requests the review as soon as the pushed commit is
   the PR's head (it doesn't wait for CI), waits for it, then waits for CI to settle and reads it and the findings
   (a red CI goes to the implementer with the failing jobs' log tails, next to the round's findings), and applies
   the rule-decided outcomes (`manual.md` step 4's table: in round 1 or 2 a P3 is kept pending
   unless the round also has a P0-P2 finding, and then it goes to the implementer with the other fixes; in round 3 a P2
   or P3 is filed as an issue). The implementer reads each finding it is sent in full and judges it, the P0-P2 ones first: it
   fixes the valid ones, answers the invalid ones with evidence, fixes or answers the round's P3s too if it
   committed anything (if not, `ship-codex` keeps them pending), pushes, and starts the next round, up to 3 rounds. You are not
   in that loop: you wait for its final report.

4. **Read its report.** Its `codex:` line is the last round's outcome, and its `ci:` line is CI's. `clean` with CI
   green, matching no row below but `pitfalls:` and `tooling:` (read those two first: they apply with any outcome, and the
   `background:` row is a stop sign): go to 6. Anything else: read the bullet for its row below in `orchestrate-report.md` (its top says what the
   fork-mode setting means for a `fix` line). A report can match several rows: handle each.

   | The report shows | Read |
   |---|---|
   | no `branch:` line (the agent ended: no report) | `orchestrate-report.md › No report`, then `orchestrate-recovery.md › A unit with no report` |
   | a `background:` line that names ids, or "waiting on its own background work" (a stop sign: don't go to 6 or merge) | `orchestrate-report.md › Background work` |
   | `ci: fail`, no `handoff:` line | `orchestrate-report.md › CI still red` |
   | a `handoff:` line (checked before `ci: fail`) | `orchestrate-report.md › Handoff` |
   | `stopped because:`, or `codex:` `stop`, `stalled`, `timeout`, `ci-timeout`, `round-cap` or `error` | `orchestrate-report.md › Stopped` |
   | `denied:` lines | `orchestrate-report.md › Denied` |
   | a `pitfalls:` line (with any outcome) | `orchestrate-report.md › Pitfalls` |
   | a `tooling:` line, or a bug of your own (with any outcome) | `orchestrate-report.md › Tooling` |
   | `codex: not run (...)` | `orchestrate-report.md › Codex not run`, then the fallback flow in `orchestrate-fallback.md` |
   | `ship-codex` ended without a final outcome | `orchestrate-report.md › No final outcome` |

5. **Fallback flow** (the implementer couldn't start `ship-codex`): `orchestrate-fallback.md`.

6. **Done** when `manual.md` step 5 holds (CI, `codex-review`, any repo PR gate, pitfalls entries). Check
   `codex-review` with `gh pr view <pr> --json statusCheckRollup`, or `~/.claude/skills/ship/codex-status.sh <pr>`, which
   outside GitHub Actions only prints the status and never sets it (on the bootstrap PR it prints `success` but sets nothing).
   - **The pending P3s** (`hooks/p3-pending.sh`; the gate keeps its confirmed P3s, and `ship-codex` Codex's P3s of rounds 1
     and 2, pending for the branch while the PR is open, and the implementer fixes the relevant, easy ones in its own
     commits) are filed once the unit is done, from the
     main checkout, by `~/.claude/hooks/p3-pending.sh file <pr> <owner/repo>`: with `merge: yes` right before the merge
     (sub-step 2 below), with `merge: no` when you tell the user it's ready. Each line it prints (`filed <url>`, `dropped
     <file>:<line> …`, `skipped …`, `failed …`) goes into step 7's one-line report. Exit 1 means a P3 failed to file and stays
     pending: with `merge: yes`, merge anyway (the P3s are minor and nothing else waits on them), tell the user, and run it
     again; `worktree-sweep.sh` also files a merged branch's P3s before it deletes the branch, and keeps the branch when that
     fails. A PR closed without a merge keeps its pending file, which is left alone.
   - With `merge: yes`:
     1. Stop the implementer's background shells (`TaskStop`, or ask it to; `ListAgents` doesn't list them), then
        remove its worktree (as in `orchestrate-recovery.md › Replacing an implementer`, step 2), after waiting for a
        `ship-lint-author` started from its `pitfalls:` line that is still running (`orchestrate-report.md › Pitfalls`: it reads the file there). Git
        won't delete a branch that a worktree still has checked out.
     2. From your own checkout, run `~/.claude/hooks/p3-pending.sh file <pr> <owner/repo>` (above), then
        `gh pr merge <pr> --squash --delete-branch`. Always name the PR: without a
        number, gh merges the PR of the branch you're on, not the unit's.
     3. Move the issues it unblocked to the ready label, delete its plan file, and pull the default branch.
     4. Once `ListAgents` shows no live implementer (a lock says nothing about that, see **Resuming** step 1), run
        `~/.claude/skills/ship/worktree-sweep.sh` and pass what it prints to the user in step 7's one-line report (what each
        line means, and exit 1: `orchestrate-recovery.md › Sweeping worktrees`).
   - With `merge: no`: tell the user it's ready, then go on to the next unit only if it doesn't depend on
     this one.

7. **Tell the user in one line** what merged or is waiting (and the issues you filed or commented on, `orchestrate-report.md › Tooling`), then go to 1. Don't suggest `/clear`: the harness
   compacts the context by itself, and the loop carries on across it (see **State**).

## Stop and ask the user

| Situation | Why |
|---|---|
| The work needs hardware, a car or device session, or a design decision | the user's call |
| A safety or policy change, or a gate finding you or the implementer judge wrong (a waiver) | only the user waives |
| A P0/P1 Codex finding in round 3 or later, or a wish for a round past the cap (the user runs `! ~/.claude/skills/ship/codex-allow.sh <pr> <owner/repo>`) | `manual.md`'s outcome table (step 4); only the user lifts the cap |
| CI fails for a reason outside the PR, CI stays pending for 20 minutes (`ci-timeout`), or Codex stalls twice on one head | not fixable in the PR |
| The implementer reports the plan is wrong, and fixing it changes what the user approved | re-approval |

Otherwise, keep going without asking.

## Resuming ("continue the PR loop")

1. Read `loop.md`, if there is one, and list the in-flight PRs. Once `ListAgents` shows no live implementer, run
   `~/.claude/skills/ship/worktree-sweep.sh` to clear the worktrees and branches of merged PRs (merge sub-step 4
   above). A finished agent's worktree stays locked with its parent session's pid, which is still alive, so a lock
   says nothing about whether the agent runs: only `ListAgents` does.
2. Finish in-flight PRs first, picking each up at its state. A planned unit whose plan file exists but has no open
   PR may still hold commits from an implementer that ended: run `unit-state.sh` on it and act as
   `orchestrate-recovery.md › A unit with no report` says (`state: none` means it hasn't started, so it is the queue's).
   Before starting any `ship-codex` or implementer for a PR, check `ListAgents` for a live `ship-codex` or implementer on
   that PR; if one exists, wait for it or `SendMessage` it instead of starting another (a duplicate `ship-codex` on #149
   spent a round, #147). Then pick the PR up at its state (no review requested yet or pending, findings open, green) as
   `orchestrate-recovery.md › Resuming a PR` says (a missing worktree means replacing the implementer first).
3. Then take the queue.
