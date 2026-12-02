# Local mode

For a workspace that isn't a GitHub repo (a local project, a data archive) or that opts out of the PR half. You
plan, `ship-explorer` explores (it needs no git), and Sonnet implements, one unit at a time. There is no PR, gate,
Codex, merge, label, issue or `CLAUDE_*` variable, and no commit: the changes stay in the working tree for the
user. A unit is done when its checks pass and, if the plan has a **Verify** field, the user has checked it by hand
(claude-ship #82). Only what the table below names changes. Read these now, they apply as written: `orchestrate.md › Who does what` (with its
**Your own context** paragraph), the explore-then-split steps of Planning in `orchestrate-plan.md`, and
`orchestrate.md › Stop and ask the user`.

| Topic | Local mode |
|---|---|
| Opt-in | `- mode: local` in the workspace's `AGENTS.md` or `CLAUDE.md`, inside `## PR loop` (backticks around `local` are fine), or the user asks for "the local loop". The workspace is the git toplevel if there is one, else the cwd |
| Settings | only `- checks:` from `## PR loop`, else the check command in CLAUDE.md; the ready, skip and priority labels and `merge` are ignored |
| State | `~/.claude/state/claude-ship/local/<slug>/`, where `<slug>` is the workspace's absolute path with `%` written `%25`, then `+` written `%2B`, then `/` written `+`, so no two paths share a directory (`/srv/CodeServer/MBSReporter` is `+srv+CodeServer+MBSReporter`; `/srv/a+b/c` is `+srv+a%2Bb+c`, `/srv/a/b+c` is `+srv+a+b%2Bc`). It holds `loop.md` and one `plan-<unit slug>.md` per unit. Nothing is kept in the workspace |
| `loop.md` | the master plan (the objective, then each unit's section in the shape of `templates/plan.md` with Branch, PR title and Commits left out and Issue(s) `none: from the objective`), then one status line per unit: `- [ ] unit N`, `- [~] unit N (implementing)`, `- [~] unit N (verifying)` or `- [x] unit N`. You edit the lines; the implementer never does |
| Queue and progress | the status lines of `loop.md`, in order, and nothing else: there are no issues or labels. Without `loop.md` there is no queue: plan from the user's objective |
| Planning | as above (one `ship-explorer` call, then split the objective into units small enough to implement and check in one go). Once the plan is approved, write `loop.md` with every unit `- [ ]` and one plan file per unit |
| Implement | start a `ship-local-implementer` with the plan file's path and the workspace directory. Set the unit to `- [~] unit N (implementing)` first. Keep its agent id. Start the next unit's implementer only when this one is `- [x]`: there are no worktrees, so two units would edit the same files |
| Done | read its report. `checks: pass` and no **Verify** field in the plan: set the unit `- [x]`. `checks: pass` and a **Verify** field: set `- [~] unit N (verifying)`, give the user the report's `verify:` steps, and stop until they answer. `checks: fail` or `stopped because:`: handle it as `orchestrate.md › Stop and ask the user` says, or send the failure to the same implementer |
| Verification result | the user says it works: `- [x]`. It fails: set `- [~] unit N (implementing)` and `SendMessage` the failure to the same implementer as a fix round; its next report goes through **Done** again. If its id is gone, start a new `ship-local-implementer` with the same plan file and the failure |
| After a unit | delete its plan file; after the last unit, delete `loop.md` and tell the user the changes are in the working tree, uncommitted. Then one line to the user, as in step 7 of `orchestrate.md` |
| Resuming ("continue the local loop") | read `loop.md`. `- [x]` is done. `- [ ]` is next, once nothing is `~`. `- [~] (implementing)`: check `ListAgents` for a live implementer on that unit and wait for it or `SendMessage` it; if none is live, start a new `ship-local-implementer` with the same plan file and say the working tree may hold partial work to continue from, not redo. `- [~] (verifying)`: give the user the unit's **Verify** steps again and wait |
| Doesn't apply | the gate (no push), `ship-codex` and Codex rounds, PRs, merging, labels and issues, `ship-implementer`, worktrees, `orchestrate-recovery.md` |
