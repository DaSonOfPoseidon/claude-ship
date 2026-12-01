# Bootstrap a repo for the ship skill

Read by `SKILL.md` when the repo's `AGENTS.md` has no `## Code Review Rules`. When it is done, the PR ships through `~/.claude/skills/ship/manual.md`.

## 1. Bootstrap (once, when AGENTS.md has no `## Code Review Rules`)

The gate blocks pushes until this exists. On a branch `chore/review-setup`:
1. Copy `~/.claude/skills/ship/templates/AGENTS.md` to `AGENTS.md` (or add its `## Code Review Rules` section to an existing
   one). Replace the invariants placeholder with the repo's real rules from CLAUDE.md, README and CI.
   Keep them short and repo-specific: what must never break, what input is untrusted, what must stay out
   of the repo.
2. Add a line `@AGENTS.md` to CLAUDE.md (create it if missing) so the rules aren't duplicated.
3. Copy `~/.claude/skills/ship/templates/codex-review.yml` to `.github/workflows/codex-review.yml`. It is a short caller (triggers
   and permissions) of claude-ship's reusable workflow (`DaSonOfPoseidon/claude-ship/.github/workflows/codex-status.yml@v1`),
   which holds the bot filter and concurrency and calls the action, so the repo keeps no copy of either the
   workflow body or the status script. Its check run is named `codex-review / codex-status`; the required
   `codex-review` status is set by the script. Lint it:
   `docker run --rm -v "$PWD:/repo" -w /repo rhysd/actionlint:1.7.7`.
4. Create `docs/pitfalls.md` if it doesn't exist, with the title `# Pitfalls` and this intro: "Classes of
   bug that reviews have caught here. Check every change against them, and add an entry when a review
   finds a new class." AGENTS.md's Known pitfalls section links to it, and the gate shows it to reviewers.
   An entry is `- **Title.** body` or a `## Title` heading with its body below; that is the form the lint hook reads.
   If it already exists with entries, offer the user once, after the bootstrap PR merges, a backfill that turns the entries
   that have a literal signature into lint rules (`pitfall-lint.md` › Backfill); don't start it unasked.
   Also create `docs/false-positives.md` with the title `# False positives` and this intro: "Findings
   reviews raised here that were judged wrong. Each entry is one narrow pattern, why it's fine, and where it
   came up. The gate shows this file to its reviewers. Never add a whole class of bug." The gate shows the
   default branch's copy only, so entries take effect once merged.
5. Create the label `review:p3` (`gh label create review:p3 --color c5def5 --description "Minor finding from an AI review"`).
   If the repo's issue conventions need more labels on auto-filed P3s, write the per-file label map
   `.github/claude-ship/p3-labels` (format in claude-ship's README; give every path an area and a `*` rule
   for priority and status, since the PR loop only picks up labeled issues) and ask the user to set the variables:
   `! gh variable set CLAUDE_P3_LABELS --body "review:p3,<more>"`, and optionally `CLAUDE_P3_TYPE_LABEL`
   (e.g. `bug`) and `CLAUDE_P3_MILESTONE` (`auto`). Optionally, write `.github/claude-ship/lint` for the repo's own
   hygiene rules (the grammar is in claude-ship's README, Hygiene lint). Like the p3-labels map, the lint reads it from
   the default branch, so it takes effect once merged.
6. Show the user the invariants you wrote, then ship the branch with `manual.md`.
7. After the bootstrap PR merges, ask the user before turning on branch protection that requires
   `codex-review` and the CI checks. It's outward-facing, so get an explicit yes first. Not before the
   merge: Codex reports a clean review by editing a comment, which runs the default branch's workflow, so
   the bootstrap PR itself never gets the status and couldn't merge.
8. Remind the user to turn off **Automatic review** for the repo in the Codex settings.
