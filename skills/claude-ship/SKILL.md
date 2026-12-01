---
name: claude-ship
description: Use when committing, pushing, opening a PR, or handling Codex review findings in a GitHub repo whose CLAUDE_AUTONOMOUS repo variable is true, or when bootstrapping a repo for autonomous commits. Runs the review → push → Codex round loop, capped at 3 rounds. Also covers orchestrated mode (Opus plans, Sonnet implements, one PR at a time): when the orchestrate-hint hook points to it in plan mode, or when the user asks for the PR loop.
---

# Ship: review → push → Codex, at most 3 rounds

The user's process (2026-10-19), built to keep each round cheap and finish in at most 3 rounds. **One round** = the
pre-push gate passes → push → `@codex review` → triage. Codex runs only when asked (automatic review is off), so never
push "just to see": batch every fix into one push.

This file is deployed as `~/.claude/skills/claude-ship/SKILL.md`, because Claude Code skips a skill directory named `ship`
(it reserves the name for a bundled command). Everything it routes to, and the scripts, live in `~/.claude/skills/ship/`,
not beside this file. Open those files with the Read tool, never `cat` (its output is truncated to a file and costs an
extra turn), and only the one your task needs.

## 0. Is the repo opted in?

**Local loop first:** a workspace without git or GitHub has no repo variable. When the hook says local mode is on
(`- mode: local` in `## PR loop` of the workspace's `AGENTS.md` or `CLAUDE.md`), or the user asks for "the local loop",
skip this step and read `orchestrate.md` › Local mode (see the table below).

Otherwise `gh variable get CLAUDE_AUTONOMOUS` (once per session):
- **Missing or not `true`:** don't commit or push without asking the user. Mention that they can opt in
  with `! gh variable set CLAUDE_AUTONOMOUS --body true`. Stop here.
- **`true`:** commit on your own (small, one logical step each, per the repo's conventions) and follow the
  rest of this skill. Only the user changes the variable.

## Which file to read

| Your task | Read, in `~/.claude/skills/ship/` |
|---|---|
| AGENTS.md has no `## Code Review Rules` (bootstrap the repo, once) | `bootstrap.md` |
| Ship one PR in your own context (checks, push, Codex round, triage, done) | `manual.md` |
| The PR loop: the `orchestrate-hint.sh` hook says orchestrated mode is on (plan mode, repo variable `CLAUDE_ORCHESTRATE` is `true`), or the user asks for it. A repo with no `## PR loop` section runs on defaults, which you tell the user once (`orchestrate.md` › Repo settings) | `orchestrate.md` |
| The local loop (a workspace without git or GitHub), when step 0's local-loop condition holds. It needs no opt-in | `orchestrate.md` › Local mode |

The PR loop runs `manual.md`'s steps one PR at a time, with agents exploring and implementing. Without it,
`manual.md` is the whole process.

## Filing what goes wrong

A bug in claude-ship's own tooling, an agent that ignored its instructions, or a process step that went wrong is filed
in `DaSonOfPoseidon/claude-ship` without asking, always with `-R DaSonOfPoseidon/claude-ship`, and the user gets one line.
What counts, and the rest, is in `filing.md`.
