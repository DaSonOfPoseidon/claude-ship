# Orchestrated mode: when it runs, and planning

Read this with `orchestrate.md`, which holds the loop. A plan-mode session reads both.

## When it runs

| Repo variables | Session | What starts the loop |
|---|---|---|
| `CLAUDE_AUTONOMOUS` and `CLAUDE_ORCHESTRATE` both `true` | plan mode, given an objective | automatically: the `orchestrate-hint.sh` hook points to `orchestrate.md` and this file |
| `CLAUDE_AUTONOMOUS` `true`, `CLAUDE_ORCHESTRATE` not `true` | any | only when the user asks for it ("the PR loop", "work the ready issues one PR at a time") |
| `CLAUDE_AUTONOMOUS` not `true` | any | never: the ship skill's step 0 stops before any commit |
| none needed: the workspace's `AGENTS.md` or `CLAUDE.md` has `- mode: local` in its `## PR loop` section | plan mode, given an objective | automatically: the hook points to `local-mode.md`. The marker wins over the variables, so a git repo with it runs the local loop |
| no marker | any | only when the user asks for "the local loop" (any workspace, git or not) |

Only the user sets the variables (`! gh variable set CLAUDE_ORCHESTRATE --body true`). Without the loop,
`manual.md`'s steps run as usual, for one PR at a time in your own context.

## Planning (plan mode, from an objective)

1. Read `AGENTS.md` › Code Review Rules, `docs/pitfalls.md` and the `## PR loop` settings.
2. Explore with one `ship-explorer` call: a numbered list of tight questions (where X is, Y's signature, which
   tests cover Z, quote the lines that decide W). Not the built-in Explore, which runs on your model.
3. Split the objective into units of one PR each, small enough to review in one sitting, in dependency
   order. For each, write a section in the shape of `~/.claude/skills/ship/templates/plan.md`, with its tier. Put the
   file:line facts the implementer needs in each unit's plan (the functions to change, their callers, the covering
   tests and their fixture helpers), so the implementer rarely has to explore.
4. Write this to the plan-mode plan file and ask for approval. Once approved, copy it to `loop.md`, write
   each unit's plan file, and start the loop. Don't ask again per PR.

Without an objective ("work the ready issues"), plan each issue as it comes up: step 2, then one plan file.

## Plan file names

The `<slug>` rule of `orchestrate.md › State` is the rule `local-mode.md` uses for workspace paths, so `feat/api/auth` is `plan-feat+api+auth.md` and `feat/api-auth` is `plan-feat+api-auth.md` (writing `/` as `-` gave `feat/a-b` and `feat-a/b` one file). A plan written under the old rule (`plan-feat-120-x.md`) is still read when the new name doesn't exist and its Branch field matches; rename it when you next touch the unit.
