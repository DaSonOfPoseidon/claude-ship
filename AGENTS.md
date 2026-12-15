# AGENTS.md

Instructions for AI agents (Codex, Claude) working on claude-ship: the pre-push review gate, its prompts and
the `ship` skill that Claude Code uses in every opted-in repo. See `README.md`.

## Code Review Rules

Codex's PR review and the pre-push review gate both follow this section. Rate every finding on this scale:

- **P0**: a push Claude could make in ordinary work that reaches an opted-in repo without a passing review, or
  a change that breaks every push. Never merge.
- **P1**: wrong behaviour on a real path (a finding lost, misread or wrongly blocking), a protection hole a
  plausible command falls through, or a skill step that would lead Claude to do something the user's rules
  forbid.
- **P2**: an edge case that breaks (no PR yet, empty diff, rebases, worktrees, `gh` failures), a doc or
  comment promise the code doesn't keep, or a script whose behaviour differs from its description.
- **P3**: a minor issue a strict reviewer might still flag.
- **Gate scope**: the gate stops Claude's slips, not a command written to get past it. A finding about its
  command checks needs a command Claude could plausibly run unprompted: literal words, in a form the repo's
  docs, skills or scripts use, or common git/gh/shell practice (`--no-verify`, `git -C`, `cd dir && git push`,
  `| tail`). Out of scope at every priority, and not reported:
  - a command, path or setting built at run time (variables, `$(…)`, `eval`, aliases, functions);
  - code an interpreter reads from a string, a file or an environment variable;
  - another tool's option that runs a command;
  - a link, copy or rename onto a protected file;
  - a setting changed only to skip a check (`HOME`, `GIT_CONFIG_*`, `-c` keys that turn hooks off).

  Checks that block a literal form today stay (a `cp`, `mv` or `ln` that names a protected path; `push --no-verify`,
  `commit --no-verify` and `commit -n`, and a `core.hooksPath` write, which would skip the pre-push or pre-commit check); what is out of scope is a finding that a variant of
  these classes gets past them or past the pre-push check (`docs/gate.md` › Pre-push check).

  Branch protection doesn't read command text: a way past it that a plausible command takes is in scope.
  `docs/gate.md` › Threat model has the examples.

  The install is immutable: `install.sh` registers the gate in managed settings and sets `chattr +i` on what it
  deploys, so a command that gets past the text checks still can't rewrite the installed gate. The flag is lifted only
  by the user (`! sudo chattr -i`), and root can always lift it: a finding needs a plausible command that unlocks or
  bypasses it without root and without the `chattr` the gate denies.

How each finding is handled depends on its priority and on which review found it: the outcome table in
`skills/ship/manual.md` › Triage.

Every finding needs a concrete failure scenario (input or state → wrong result). Don't flag style, naming,
or anything CI already checks (shellcheck, actionlint).

### Project invariants

- The gate fails closed: when it can't tell (GitHub unreachable, reviewer error, unreadable output), it blocks.
- Claude's commits pass the hygiene lint (pre-commit stub); only the user skips it (`! git commit --no-verify`). The gate
  denies Claude's own `git commit --no-verify` and `-n` in every repo.
- A branch can't weaken its own review: the rules come from the default branch's `AGENTS.md` when it has them,
  and so do the review checklist (`CONTRIBUTING.md` › Reviews) and `docs/pitfalls.md`.
- Reviewers only read: Read, Grep and Glob are their only tools (`--tools`), with no shell (even
  `git diff --output` writes) and no MCP or plugin tools (`--strict-mcp-config`), whatever the user's settings
  allow. Text from outside (PR threads) goes into a prompt only from Codex, the owner or collaborators (not
  org members), and is marked as data, not instructions.
- The branch can't steer its reviewer: `--safe-mode` keeps its CLAUDE.md, hooks and skills from loading and
  `--restricted` ignores the user and project settings files (`--bare` would need an API key; we run on a Pro
  plan). Managed settings and policy hooks still apply under both. They're the machine owner's, not the
  branch's, so they're outside this guarantee. The gate is now a managed hook (`install.sh` registers it in
  `managed-settings.d`), but it doesn't fire in a reviewer session: Read, Grep and Glob aren't in its matcher, and
  `REVIEW_GATE_INNER` makes it exit first.
- What's reviewed is what's pushed: a push may send only HEAD, to origin, or one tag whose commit is on origin's
  default branch (the pre-push check asks the remote; no `--all`, `--tags`, other branches, other tags or other
  destinations), and GitHub MCP writes of code or PRs are blocked. `gh api` may make
  only the writes the ship skill uses, plus issue metadata such as dependency links and milestones (an allowlist, REST and
  GraphQL); any other write, including statuses,
  checks and settings, blocks. A GitHub URL the gate can't read blocks too.
- The gate catches Claude's own slips; it isn't a security boundary (see Gate scope). Its command checks read
  text, and its state is writable by any shell. Branch protection requiring `codex-review` is the server-side
  backstop for merges. While the branch protection's `enforce_admins` is off, an admin push to the default branch
  skips it (check: `gh api repos/<owner>/<repo>/branches/main/protection/enforce_admins`).
- Only the user changes the opt-in variables, waives a review, allows a Codex round past the cap of 3
  (`! ~/.claude/skills/ship/codex-allow.sh <pr> <owner/repo>`; the gate denies Claude that command), prunes the gate's old state
  (`! ~/.claude/hooks/review-gate.sh --prune [--dry-run] [days]`; denied the same way), lifts the immutable flag on the installed files
  (`! sudo chattr -i <path>`), or edits the installed gate, its state, the lint config (`~/.claude/claude-ship/`) or the settings that register it. `install.sh`
  deploys only `origin/main` and removes the hooks and `ship-*` agents main has dropped; it lifts the flag itself while it reinstalls and sets it again.
- Scripts are POSIX `sh` (the gate runs under `/bin/sh`) and use POSIX utilities (`awk`, `sed`, `grep`, `sort`,
  `cut`, `tr`, `head`, `tail`, `cp`, `printf`, …), plus `git`, `gh`, `jq`, and the widely supported extras already
  in use: `grep -o`, `grep -m`, `grep -A` (tests), `sed -E`, `head -N` and `tail -N` (POSIX is `-n N`), `mktemp`,
  `timeout`, `date -u +FORMAT` and `date +%s`, awk writing to `/dev/stderr`, and, in
  `scripts/run-tests.sh` only, `xargs -0 -P` and `getconf _NPROCESSORS_ONLN`. No GNU-only flags (`sed -i`, `date -d`,
  `grep -P`, `readlink -f`, `stat -c`; enforced by `.github/claude-ship/lint`). `chattr` and `lsattr` (Linux's e2fsprogs) are allowed in `install.sh` only,
  which skips them with a warning when they are missing.
- Every reviewer run logs its cost. Keep usage low: Sonnet finds, Haiku verifies and checks docs, and no
  reviewer uses Opus. In orchestrated mode, only the user's own main session runs on Opus; the agents run on
  Sonnet or Haiku.
- Commit subjects and PR titles: one-line Conventional Commits, lower-case imperative, no body or trailers.

### Known pitfalls

Classes of bug past reviews caught here are in [`docs/pitfalls.md`](docs/pitfalls.md).

### Known false positives

Findings past reviews raised here that were judged wrong are in
[`docs/false-positives.md`](docs/false-positives.md); the gate shows them to its reviewers.

Why the gate's checks are shaped as they are: [`docs/gate.md`](docs/gate.md). The same for the other scripts, the
action and the workflow: [`docs/scripts.md`](docs/scripts.md).

## PR loop

- checks: `shellcheck --shell=sh --severity=warning install.sh hooks/*.sh scripts/*.sh skills/ship/*.sh tests/*.sh tests/evals/*.sh && sh scripts/run-tests.sh && docker run --rm -v "$PWD:/repo" -w /repo rhysd/actionlint:1.7.7`
- ready label: `status:ready`
- skip labels: `status:needs-decision`
- priority labels: `priority:high`, `priority:medium`, `priority:low`
- merge: yes
- handoff context: 120000
