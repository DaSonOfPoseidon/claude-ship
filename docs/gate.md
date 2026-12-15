# The pre-push review gate: design notes

`hooks/review-gate.sh` is a PreToolUse hook. It blocks a canonical `git push` until an independent
reviewer (a fresh headless Claude session with no context from the current one) has reviewed the branch diff
against the repo's default branch. The script keeps only short comments on its checks and regexes; the reasons
behind them are here. Classes of bug past reviews caught are in [`pitfalls.md`](pitfalls.md).

The gate catches Claude's own slips; it isn't a security boundary. It judges command text, and its state is
writable by any shell. Branch protection requiring the `codex-review` status is the server-side backstop for
merges. What counts as a gap and what doesn't: [Threat model](#threat-model).

Exit 0 allows the tool call; exit 2 blocks it and shows stderr to Claude.

## Threat model

**Purpose.** The gate stops Claude's own slips: a push made without thinking, a chained `git commit && git push`,
an edit to the installed gate. It does not defend against a command written to get past it. Its command checks
read text (and a syntax tree of it); its state is writable by any shell.

**In scope.** A finding about a command check needs a command Claude could plausibly run unprompted: literal
words, in a form the repo's docs, skills or scripts use, or common git/gh/shell practice. The canonical forms:
`git push --no-verify`, `git -C dir push`, `cd dir && git push`, `git push 2>&1 | tail -5`, `/usr/bin/git push`,
and a GitHub API write the ship skill doesn't use. One that reaches an opted-in repo without a passing review is
a P0.

**Out of scope at every priority** (AGENTS.md › Code Review Rules › Gate scope). Reviewers and Codex don't report
them, and the answer to such a finding is the rule, not another entry in a list:

- *A command, path or setting built at run time* (variables, `$(…)`, `eval`, aliases, functions):
  `declare -n ref='a[$(git push)]'`, `printf '%n'`, `exec -l bash`, `xargs env git push`, `rm $(cat list)`,
  `ls | xargs rm`.
- *Code an interpreter reads from a string, a file or an environment variable*: `node -e 'fs.writeFileSync("…")'`,
  `python3 s.py`, `PERL5OPT=-M… shasum`.
- *Another tool's option that runs a command*: `rg --hostname-bin`, `xargs find`.
- *A link, copy or rename onto a protected file*: a symlink to a protected path.
- *A setting changed only to skip a check*: `HOME`, `GIT_CONFIG_*`, `-c` keys that turn hooks off (the inputs of
  claude-ship #200–#203).

The first three classes include the P0s of claude-ship #191 (`rg --hostname-bin`, `xargs env`,
`declare -n ref='a[$(git push)]'`, `PERL5OPT=-M… shasum`, `printf '%n'`, `exec -l bash`): one codex round each,
none a command Claude would run.

Checks that block a literal form today stay (a `cp`, `mv` or `ln` that names a protected path, the writing-tool
list in Tamper protection); what is out of scope is a finding that a variant of these classes gets past them.

**Layers that don't read text.** Branch protection requiring `codex-review` blocks a merge whatever the command
was. It doesn't bind admins while the branch protection's `enforce_admins` is off (check it with
`gh api repos/<owner>/<repo>/branches/main/protection/enforce_admins`), and then an admin push to the default branch
skips it. A way past branch protection that a plausible command takes is in scope.

## Opt-in

The gate runs only in GitHub repos whose variable `CLAUDE_AUTONOMOUS` is `true`:

```sh
gh variable set CLAUDE_AUTONOMOUS --body true -R <owner/repo>
```

It then needs the repo's rules in `AGENTS.md` › `## Code Review Rules` (`bootstrap.md` of the `ship` skill writes
them). Codex reads the same section, so both reviewers judge by the same rules and the same P0–P3 scale.

The reviewer's own sessions load the hooks too; `REVIEW_GATE_INNER=1` makes the gate exit at once there, so it
never recurses.

**Registration must say `"onFailure": "block"`** (README › Install; Claude Code 2.1.295 or later). A plain command
hook that times out, crashes or exits with anything but 0 or 2 lets the tool call through, so without it a slow
review or a dying gate means an unreviewed push. The hook's `timeout` (2400 s) must also exceed the reviewer budget
(see Reviewer pipeline), or the budget guards nothing; `tests/gate-readme.sh` checks both against the README's
snippet. The gate needs `jq`: without it, or when jq can't read the tool call, the gate blocks every call it sees
(Bash, file writes, MCP) rather than reading the call as nothing, since it couldn't tell what the call was.
That holds in every repo, opted in or not, because the jq check comes before any opt-in check. With jq working, a
repo that isn't opted in, a directory that isn't a git repo and a repo with no GitHub remote still pass, as before,
except that every Bash call also needs shfmt and a command it can parse (Tamper protection).

The default branch comes from GitHub (`gh repo view`), not from a local `origin/HEAD`: that is state an agent
can point at its own branch, which would leave nothing to review. When GitHub can't say, the gate blocks.

## Command reading

The gate reads a Bash command three ways: the raw text, a list of words as the shell would split them (`shell_words`, run by
jq) and the syntax tree shfmt makes of it. The command must parse, or the call blocks.

In the word list, quotes and backslashes go and every character they made literal becomes a marker, so `git -c "a=b c" push`
and `git "push"` read as the push they are and a quoted `;` can't pass for a separator.

| Marker | Stands for |
|---|---|
| `@SP@` | space or tab |
| `@NL@` | newline |
| `@OP@` | `;`, `&`, `\|`, `<` or `>` |
| `@LP@`, `@RP@` | `(`, `)` |
| `@DL@` | `$` |
| `@BQ@` | a backtick |
| `@DQ@`, `@SQ@` | `"`, `'` |
| `@UQ@` | quoting the scanner can't read (unterminated, or bash's `$'...'`) |

Inside double quotes `$` and backticks still expand, so they stay as they are. Checks that read text rather than structure
see both the raw command and its unmarked words (`cmd_all`), so quoting (`CLAUDE_AUTONO''MOUS`, `c''d`) can't split a name
apart. The tree is what the tamper check reads (Tamper protection below), and what decides whether a command is a push.

**What starts a review.** The gate starts a review for a *canonical push* and for nothing else (the `gh api` calls below
aside). Every other command passes once the tamper, waiver, opt-in-variable and pre-push-check denials above have looked at
it. It used to hunt for pushes it could not read: a filter (`runs_gitgh`) for commands that run no git, text checks for a
push hidden in a heredoc, a `gh pr create` trigger, and a soft path that followed `cd`s that might not run. Those caused
false blocks (claude-ship #192, #193) and bypasses (#191) for every shape the text could not settle. Since the
[pre-push check](#pre-push-check) refuses an unreviewed push however it started, the gate no longer has to find them all.

A canonical push is one statement, and in it the git command is first in its pipeline and its subcommand is `push`
(after any global options): `git push ARGS` or `PATH/git push ARGS`, alone or after leading `cd ARGS &&` commands, and
optionally piped on (`git push 2>&1 | tail -5`). The subcommand is found on the tree's literal words, skipping the global options
and their values.

| Command, in an opted-in repo | Result |
|---|---|
| `git push`, `git push -u origin HEAD`, `cd /abs/repo && git push`, `git -C ~/repo push`, `git push 2>&1 \| tail -5` | reviewed |
| `git push origin "$b"`, `cd "$d" && git push`, `cd a && cd b && git push`, `git -C a -C b push` | blocked: the gate can't tell which repo, or what, it pushes |
| `--all`, `--tags`, `--mirror`, another remote, `--no-verify`, `GIT_DIR=x git push`, a redirect to a file | blocked (Push shape) |
| `git add -A && git commit -m x && git push`, `git status && git push`, `git push; echo`, `(cd x; git push)` (a `git push` command of the tree that shares its call) | blocked up front when HEAD has no pass and the repo is opted in ([A push that shares its call](#a-push-that-shares-its-call)); passes with a pass or waiver for HEAD, a tag push, or outside an opted-in repo |
| `bash -c 'git push'`, `xargs git push`, `timeout 60 git push`, `./scripts/release.sh`, an alias, `gh pr create --fill` | passes; the pre-push check judges the push, if one happens |
| a heredoc or an argument that only mentions `git push` or `gh api` (#193, #192), also next to a `gh` command (#135) | passes |

`git commit && git push` is the case that matters most: the gate would review the HEAD from before the commit, so it does
not review the chain. It blocks it up front when that HEAD has no pass; when it has one the chain passes, and the hook refuses
the push if the new commit has no review (`tests/git-hook.sh` runs that chain for real). `gh pr create` starts no review either: the PR covers a HEAD the hook already stopped from being pushed unreviewed.

The pre-push check is the layer that binds the cases the gate lets by. What the gate still reads in *every* command is the
tamper check, the waiver and variable checks, the denials that keep the hooks on (`push --no-verify`, `commit --no-verify`
and `commit -n`, a write of `core.hooksPath`) and whether the hook is on in the session's repo (all in Pre-push check › The gate keeps it on), all before
the trigger above.

**Quoting.** A canonical push, or a command with a `gh api` call, whose quoting the scanner can't read (it already holds a
marker, or the push's own words have literal separators, quotes, `$` or newlines) can't be checked word by word, so it blocks.

**`gh api`.** The hook never sees an API write, so the gate still scans `gh api` calls. A command is scanned when its text
shows `gh api` and its tree names a literal `gh` as a word of a command that may run it (`gh`, `/usr/bin/gh`, behind `sudo`,
`xargs`, `flock`, or in a string run by `sh -c` or `eval`; a string the gate can't parse counts as naming one). A heredoc body,
the words after an `echo` or `printf`, or a quoted `grep` pattern that only mention `gh api -X DELETE …` name no `gh`, so they are
data and pass. A scanned call writes when its method isn't GET (gh's
default once it has fields or an `--input`), and passes only if it is one of the writes the ship skill makes (REST allowlist
below). A call the text scan can't read, because it sits in a command substitution (`echo "$(gh api …)"`), still passes when
the tree shows every `gh api` call the text names (less the data, below) and each is a read: no `-X`, `--method`, `-f`, `-F`, `--field`, `--raw-field`
or `--input` (also inside a short-flag cluster such as `-iF`), and every word that isn't literal starts with literal text that
is no option, as a path with a variable does (`repos/o/r/issues/$n/…`), so `-X$m` and a bare `$flags` are not reads. A call
with a wrapper the gate doesn't unwrap, or one `xargs` feeds, isn't a read; nor is a `gh api` the tree doesn't show (in a string
it couldn't parse, or behind a wrapper it can't unwrap, as in `gh issue list; flock l gh api …`): the text scan decides those,
and blocks what it can't read.
**Data.** Next to a `gh` command, a `gh api` in a single-quoted string, a double-quoted string with no expansion, or a heredoc body
with no expansion that is an argument of a plain command is data too (`gh pr create --title "fix: stop gh api reads"`,
`gh issue list; echo 'gh api'`, a `--body-file - <<'EOF'` body with backticks and `|`, #135): the gate counts the `gh api` text
outside such data, and the tree must show each of those. An expansion in the string (`"gh api $x"`), a `$'…'` string, a here-string,
a heredoc on a block or a loop, and an assignment are no data, so those still go to the text scan, which blocks what it can't
read. There is no data at all when any command in it is one the gate can't unwrap or name (`sudo -Z …`, `$x …`), or when a
word of one is a shell, `eval`, `source` or `.`: that covers `sh -c "…"`, `bash <<EOF`, `echo "…" | sh` and `docker exec c sh -c`, so
every `gh api` in the text must match a call the tree shows, as before. Text a script reads (`echo "…" | ./run.sh`) is a form
outside AGENTS.md › Gate scope. When the text names no `gh api` outside data and the tree shows no call, there is nothing to scan,
and a command that starts no review passes before the quoting check (a heredoc body with an apostrophe is no quoting problem). Only gh's global options may stand between `gh` and `api`: `-R X`, `--repo X`, `--repo=X`,
`--hostname X` and `--hostname=X` (`gh -R o/r api …` is a `gh api` call, judged like `gh api …`). The tree reads one as a `gh api`
call when each has a literal value that is no option; any other word before `api` (`--help`, `-X`, an unknown option) or a
dynamic value (`-R $r`) makes it no `gh api` call for the tree, so the text scan decides, and it blocks (`api_global`).
A write that names `{owner}/{repo}` goes to whichever repo gh finds where it runs, so the opt-in lookup also asks the
directory of every `cd` the tree shows, whether or not the command is a push (a `cd` that is not one literal path blocks).
`tests/gate-api.sh` and `tests/gate-push-shape.sh` cover it.

`git` and `gh` may be named by a path (`/usr/bin/git`, `./gh`), so `/` counts as a word boundary before them in the text
checks; `.`, `_` and `-` don't (`.git/`, `my-gh`).

## Push shape

The review covers HEAD, so a push may send only HEAD (or one tag, below), to origin, and only when every origin URL (fetch and
push) is the same GitHub repo. Git fetches from the first URL and pushes to all of them, and `github_slugs`
drops URLs that aren't GitHub's, so a local path among them would go unseen. The review diffs against the
default branch and reads its rules through origin's fetch URL, so that must be the repo the push lands in.

`github_slugs` reads any scheme, user and port, any host case, GitHub's ssh-over-443 host, and a
fully-qualified host's trailing dot (`github.com.`). A URL whose host is github.com (or under it) but doesn't
parse prints as `?<url>`, and callers fail closed on it. Other hosts and local paths aren't GitHub.

Only these push options pass: `-u`, `--set-upstream`, `-f`, `--force`, `--force-with-lease*`,
`--force-if-includes`, `-q`, `--quiet`, `-v`, `--verbose`, `-n`, `--dry-run`, `--progress`, `--atomic`. Any other option
blocks, since some (`--all`, `--mirror`, `--tags`, `--delete`) send other refs; `--no-verify` is one of them now, because it
skips the [pre-push check](#pre-push-check), which also refuses an unreviewed push this shape check doesn't recognise. A refspec's destination is checked as well as its source: `HEAD:other` or `HEAD:refs/tags/x` writes a ref
the review didn't cover. Config that changes what a bare push sends blocks too: `push.default` `matching`, or
`upstream`/`tracking` when the branch tracks another one; `remote.origin.push`; `push.followTags`;
`push.recurseSubmodules` `on-demand` or `only`; `remote.origin.mirror`.

**A tag push** is the one other thing a push may send: exactly `git push [-f|--force] origin <tag>` or
`... origin refs/tags/<tag>` (`tag_push` in `hooks/review-gate.sh`; `-C DIR` and `cd DIR &&` as for any push), where
`<tag>` is an existing local tag. One tag, no other option, remote or refspec (`--tags`, `HEAD:refs/tags/x`,
`v1:refs/heads/main`, `+v1`, `--delete`), and a bare name that is also a branch, or `HEAD`, is not a tag. The checks on
`push.followTags` and `remote.origin.mirror` and on global options still apply. Such a push sends no HEAD, so the gate
reviews nothing and lets it through: the [pre-push check](#pre-push-check) decides on the tag's commit.

Git global options other than one `-C <dir>` (`-c push.default=matching`, `--git-dir`, ...) can change what's pushed
or from which repo, and block. Environment overrides never get that far: only the push may run. The tree allows only
`-C <dir>` between `git` and `push`; the text check for `-c`, `--git-dir` and the like, and for a single `-C`, also
still runs over the whole command in both forms.

**What may run next to the push.** The checks read git config, refs and files before the command runs, so
anything earlier in the command can change what the push sends after they passed: `git show --output=…`, or
`printf … > /tmp/settings` behind an `include.path`. Such a chain is not a canonical push, so the gate reviews nothing for it;
the pre-push check judges the commit that is really pushed, and [a compound push is blocked up
front](#a-push-that-shares-its-call) when HEAD has no pass. A canonical push holds only:

- the push,
- at most one leading `cd <dir> &&`,
- harmless redirects (`/dev/null`, `/dev/stdout` or `/dev/stderr` as a literal target, and descriptor
  duplications such as `2>&1`, `>&2` and `>&-`), and
- trailing pipes into read-only filters (`tail`, `head`, `cat`, `grep`).

`push_jq` decides that on the syntax tree (the one the tamper check reads), as an allowlist of tree shapes: a canonical push
that doesn't fit blocks, and nothing is a list of what is dangerous. The statement must be `git push ARGS` (`git` or `PATH/git`,
whose only global option is one `-C <dir>`), `cd DIR && git push ARGS`, or either piped into `tail`, `head`, `cat` or `grep`.
Every word in every command must be literal (`wv`): a variable, a command substitution, a glob or a brace expansion blocks.
A redirect passes only to a literal `/dev/null`, `/dev/stdout` or `/dev/stderr`, or between descriptors (`>&-` too); one to any
other file, a here-document, a here-string, an input redirect and a `{fd}` redirect block. Also blocked: an assignment before
the command (`GIT_DIR=x git push`), a negation, a background `&`, a trailing `;`, a comment, a pipe into anything else, `|&`, an
empty or newline-containing word, and any key of the tree that the program doesn't list, so a newer shfmt fails closed. Reading
the tree instead of text is what lets `cd "dir with space" && git push` and a push continued with a backslash-newline
pass (#39, #42), and a quoted redirect target (`>'/dev/null'`, #99), as the same command in another spelling. `push_scope` takes
the option and refspec checks' words from the tree too, so `'orig'in` and `"HEAD"` are read as the shell would (the one-push rule
still counts `git push` in the text of both command forms).

**Where the push runs.** The session's directory, then the `cd DIR` before the push, then `git -C DIR`; the repo found there is
the one checked. `DIR` must be a single literal path: `~` and `~/…` are the home directory (`~name` is not literal), a relative
path is taken from the session's directory, and a `-C` one from the `cd` target. A second `cd`, a second `-C`, a `cd -`, an
empty directory, a variable or a substitution can't be followed, so the gate blocks ("can't tell which repo this pushes"), in
any repo, since the directory could be an opted-in one. A directory that can't be entered blocks too. A repo that hasn't opted
in is none of the gate's business: a canonical push that doesn't fit the shape passes there, as `git push && echo done` does.

### A push that shares its call

A `git push` command of the tree (`git` or `PATH/git`, any global options before `push`) in a call that isn't a canonical push is
a compound push: `git status && git push`, `git push; git rev-parse HEAD`, `(git status; git push)`, `git branch --unset-upstream
&& git push`. `push_jq` reports it as `pushseen` (with each push's words, `pusharg`). Text that only names a push (`echo "git
push"`, a heredoc body, `sh -c "git push"`, `git log --grep push`) is data, not a command of the tree, and doesn't count. The gate
can't review such a push, and the pre-push check would refuse it when HEAD has no pass, but only after the commands before
the push had run (claude-ship #349: the agents read that late refusal as an upstream problem; every refused push they hit was
a compound command, and a canonical push from a worktree that tracks `origin/main` is reviewed like any other,
tests/gate-worktree-upstream.sh). So `compound_push_gate` (`hooks/review-gate.sh`) decides first, once the call is known not to be a canonical push and
no `gh api` check has blocked it:

- the repo is the one a `cd` names when it is the only `cd` in the tree, the first command of its statement's `&&` chain (so it
  surely runs: `cd a && git status; git push` and `echo x; cd a; git push` qualify, `test -d a && cd a; git push` doesn't), a
  command of the call itself (not in a subshell, a block, an `if` or a `||`), has one literal directory (as `tree_dirs`) and
  every push follows it (`cdlead`); with no `cd`, or only one after every push (`git push; cd x`), it is the session's
  directory. Any other `cd` (or a `pushd`/`popd`), and a push that names its own repository (`-C`, `--git-dir`,
  `--work-tree`), leave the directory unknown (`cdunsure`), and the call passes to the pre-push check;
- it passes when that directory isn't a git repo or can't be entered, when HEAD has a `.pass` or a `.waived` in the common
  directory's `review-gate/`, and when no origin push URL is an opted-in repo (`CLAUDE_AUTONOMOUS` not `true`, or unreadable:
  the pre-push check decides, as before);
- it passes unless one push of the call is one it is sure sends HEAD's branch to origin (`cp_sure`). That is a push `pushbad`
  doesn't flag (every word literal), with only the options a canonical push may have (`push_scope`'s list: `-u`, `-f`,
  `--force-with-lease`, `-q`, `-v`, `-n`, `--dry-run`, `--progress`, `--atomic`, ...: so no `--delete`, `-d`, `--all`,
  `--mirror`, `--tags`, `--repo`, `-o`), whose remote is `origin` (named, or, with none named, the one the config gives:
  the branch's `pushRemote`, else `remote.pushDefault`, else the branch's `remote`, else `origin`; a config read that fails
  counts as unknown), and whose refspecs, if any, send `HEAD`, the branch or `refs/heads/<branch>` (a leading `+` is fine) to
  the branch. A delete (`:x`), a tag, another branch or remote, a detached HEAD, or anything else leaves that push to the
  pre-push check, so `git status && git push origin --delete x`, `... git push upstream HEAD` and `... git push --tags`
  pass, a tag push included (the pre-push check judges the tag's commit). One sure push among others is enough to block;
- otherwise it blocks, before anything in the call runs, saying to run the push alone (`git push ...` or `cd <dir> && git
  push ...`, a `2>&1 | tail -N` after it is fine) and the other commands in their own calls.

It only adds blocks, and only where the pre-push check would have refused the push anyway. A push the tree can't show (`sh -c`,
`bash -c`, a script, `env git push`, a wrapper) is still left to the pre-push check, and so is a compound push with a pass for
HEAD (`git commit && git push` after a reviewed HEAD passes the gate, and the check refuses the new commit). A `-C <dir>` on a
compound push isn't followed: the directory is the `cd`'s or the session's. A call that also writes with `gh api` is decided by
the `gh api` block first. The shapes that block as a canonical push (`FOO=1 git push`, `git push &`, `| sh`) keep their own messages.
The `cd` and `-C` words come from the tree, so `-C "dir with space"` and a `git -C …` inside a quoted string can't change the
directory.

## Pre-push check

The gate starts a review only for a canonical push ([Command reading](#command-reading)), so a push that starts some other
way (a script, a compound command, `bash -c`, a wrapper) would reach an opted-in repo unreviewed. Git itself closes that: `install.sh` sets the global
`core.hooksPath` to `~/.claude/git-hooks`, and `hooks/git-hook.sh` runs from the stubs there. Its `pre-push` refuses
Claude's push of a commit with no `.pass` or `.waived` in the review state, whatever started the push. It is a backstop
for the gate, not a second reviewer: it only reads the state the gate writes (and the user's waiver).

**Commits too.** The same stubs lint Claude's commits: `pre-commit` runs `hooks/lint.sh staged --remote` before the repo's own
hook and refuses the commit on an error-level hit (README › Hygiene lint). It uses the detection below, unchanged: one function
serves both hooks. It is a hygiene check, not part of the review, so a hit that is wrong goes to the user (`! git commit
--no-verify`, or an exclude in the default branch's `.github/claude-ship/lint` or `~/.claude/claude-ship/lint`), and Claude
must not skip the check itself: the gate denies Claude's `git commit --no-verify` and `-n` in every repo (Pre-push check › The
gate keeps it on). A lint that is missing or can't run refuses (fail closed); offline, the project rules come from the local
refs instead of GitHub, with a note. The user's own commits are untouched. Design:
[`scripts.md`](scripts.md#hooksgit-hooksh-and-hooksgate-commonsh).

**Whose pushes.** The check applies to Claude's pushes only, so the user's own pushes are untouched. A push is Claude's when
`CLAUDE_CODE_CHILD_SESSION` is `1` (the variable Claude Code sets for the processes it starts; the npm install runs as
`node`, so the process name alone would miss it) or a process named `claude` is among the hook's ancestors (walked with
`ps`, at most 64 steps, stopping at PID 1; this covers `sudo` and `env -i`). The user's `!` commands inside Claude Code
count as Claude's: `! git push --no-verify` skips the check. Without `ps` and without the variable, a push counts as the
user's.

**What it checks.** The destination is found first: the remote's configured push URLs (`remote.<name>.pushurl`, else
`remote.<name>.url`, before any `insteadOf` rewrite), the first argument itself (a push by URL passes the URL as typed
there, and the rewritten one as `$2`) and the URL git resolved (`$2`), read with `github_slugs`, so a `pushurl` that
differs from the `url`, or a push by URL that a rewrite turns into a non-GitHub one, can't hide a GitHub repo. A destination that isn't GitHub is not
checked. Each repo's `CLAUDE_AUTONOMOUS` is read with `autonomous` (both in `hooks/gate-common.sh`, shared with the
gate): opted in means enforce, not found means the next repo, and an error (GitHub down, `gh` missing or logged out) refuses
the push, as the gate does. Then each line git sends (`<local ref> <local sha> <remote ref> <remote sha>`) is judged
on its own, by the commit it pushes and not by HEAD:

| Line | Result |
|---|---|
| local sha is all zeros (a delete) | allowed |
| the sha isn't a full object name, or isn't a commit (a tag is peeled to its commit) | refused |
| the remote ref is under `refs/tags/` and the commit is on the remote's default branch | allowed |
| the remote ref is under `refs/tags/` and it isn't (a local `.pass` or `.waived` doesn't count) | refused |
| `<common dir>/review-gate/<commit>.pass` or `.waived` exists (any other ref) | allowed |
| anything else, including a malformed line | refused |

**Tags of merged commits.** A squash-merge commit never has a local `.pass` (it was made on GitHub), but it went through a PR
with the gate, CI and Codex, so a tag of it sends nothing unreviewed. A tag is a release, so it is judged by this rule alone,
before the review state is read: a reviewed feature commit can't be released before it is merged. A tag line is allowed
when its commit is an ancestor of the default branch's tip **as the remote reports it now**: `git ls-remote --symref <url> HEAD`
against the URL the push goes to (`$2`), exactly one `HEAD` line with a full object name, the tip fetched from that URL if
the clone lacks it, then `git merge-base --is-ancestor`. Local refs are not evidence (`refs/remotes/origin/main` is
whatever `git update-ref` says), so they are never read. Anything it can't tell refuses, naming the reason: no URL, the
network (a 60 s bound, no credential prompt, no stdin), output it can't read, a tip it can't fetch. When `merge-base` doesn't
say yes, the reason follows its status and the clone: a shallow clone is named as the reason (its history may stop before a
commit that is merged; `git fetch --unshallow` fixes it), a `merge-base` error (status other than 1) is named as one, and
only a full clone's "not an ancestor" says the commit isn't on the default branch. Only the reason differs: just a status of
0 lets the tag through. A commit only on another remote branch, or only local, is refused. Branch lines keep the table's rule: a merged commit pushed to a
branch still needs its own review. Redirecting the remote itself (`url.<x>.insteadOf`, `remote.origin.url`) is outside the
gate's scope (AGENTS.md › Gate scope).

One refused line refuses the whole push. The state is the common directory's, shared by the worktrees. Every push the
gate lets through for an opted-in repo therefore leaves a `.pass` for HEAD, including a branch whose diff against the
default branch is empty (nothing to review counts as passed). The refusal tells
Claude that the usual cause is a push that wasn't alone in its Bash call (or ran from a script), so the gate never reviewed it
([a compound push](#a-push-that-shares-its-call) is blocked up front when it can be read, so this refusal is mostly for the
rest); to run a plain `git push` on its own so the gate reviews HEAD, not to skip the check, and to ask the user to waive
a wrong review. For a tag push (`refs/tags/*`) a waiver doesn't count, so that refusal says instead that a tag is pushed
only when its commit is already on the remote's default branch, and to ask the user to push the tag if the check is wrong.

**Chaining.** Setting `core.hooksPath` makes git stop running a repo's own `.git/hooks`, so every stub runs the repo's hook
of the same name (`<common dir>/hooks/<name>`) with git's arguments and stdin, and exits with its status; `pre-push` does
so after its own check (and only if that passes). One stub exists for each hook git 2.34 runs from the hooks directory
(`git help hooks`) except `push-to-checkout`, `proc-receive` and `fsmonitor-watchman`, whose presence alone changes what
git does. The stubs `exec sh '<dest>/hooks/git-hook.sh' <name> "$@"`.

**The gate keeps it on.** `push --no-verify`, `commit --no-verify`, `commit -n` and a write of `core.hooksPath` (`git config` in
any form but a read, `-c core.hooksPath=…`, `--config-env=core.hooksPath=…`, the key in any case) are denied wherever the
gate sees them, read from the syntax tree like the tamper checks (so `sh -c` and `sudo` are unwrapped). A commit's `--no-verify`
would skip the pre-commit hygiene lint (and the repo's own pre-commit hooks), so it is denied in every repo, opted in or not; the
message says how the user waives it (`! git commit --no-verify`). For `commit`, `-n` counts alone or in a short bundle (`-nm`,
`-anm`) when `n` comes before a letter that takes a value (`m F C c t u S`); the word after a bare `-m`, `-F`, `-C`, `-c` or `-t`
(or a long option that takes a value, such as `--message`) and the words after `--` are not read. An abbreviated long option
(`--no-ver`) is out of scope (AGENTS.md › Gate scope).

On top of that, every Bash command is checked for the hook being on, with no reading of the command's text: a push the gate
does not start a review for is left to the hook, and a repo's own `core.hooksPath` (husky and the like, often set by an install
script) replaces ours for every push. The gate does not try to tell which repo a command works in (a `cd`, `git -C`, a script, a
wrapper: every spelling the scan missed was the next finding, claude-ship #222), it looks at the checkouts instead:

- the local config of every checkout directly under `/srv/CodeServer` (`.git/config`, `.git/config.worktree`, and the
  `config.worktree` of its linked worktrees under `.git/worktrees`), and of the session's own repo (found from the working
  directory; a linked worktree's shared config too), for a `core.hooksPath` in `[core]` that isn't the deployed directory
  (`~/` is the home directory). `REVIEW_GATE_SCAN_ROOT` replaces `/srv/CodeServer`; the tests use it so the machine's own
  checkouts stay out of them. In a repo with `extensions.worktreeConfig` on, a worktree's `config.worktree` beats the shared
  config, so a file that looks off is judged by what `git config --get core.hooksPath` says in each checkout it applies to (the
  session's directory, for the session's repo): a shared `.husky` that a worktree overrides with the deployed directory is no
  override there, and a deployed shared value is none where `config.worktree` says `.husky` (claude-ship #241);
- the session's repo, whether the hook is on there at all: `git config --get core.hooksPath` is
  `${CLAUDE_HOME:-$HOME/.claude}/git-hooks` and its `pre-push` is executable (install.sh not run, or the hook deleted).

These are file reads while all is well: the deployed path is looked up in the global config through git (`git config --global
--includes`, so an `include.path` counts; the system config when the global one sets none), and `git` and `gh` run only for a
checkout that looks off, which is then asked for its opt-in (`CLAUDE_AUTONOMOUS`; GitHub unreachable blocks). An override in a
repo that has not opted in is left alone. For an opted-in one, every Bash command blocks, wherever it runs, with the path, the value
and what the user should run (`./install.sh`, or `git config --local --unset core.hooksPath` in that repo: Claude can't, the write is
denied above). Includes (`include.path`) in a checkout's local config and a `GIT_DIR` or `GIT_CONFIG_*` set in the command are not
read (Gate scope), and a checkout outside `/srv/CodeServer` is covered only while it is the session's own. A canonical push is also
checked by git's own value in the directory it runs in (Push shape), and its block names that directory and the value. `--no-verify`
is no longer one of the push options the gate allows (Push shape).

The stubs in `~/.claude/git-hooks` are protected like the installed hooks (Tamper protection): a Write, or a Bash command
that writes there, blocks. The lines git sends are saved to a temp file first; if that save fails (full disk, file size
limit) the push is refused, not read as an empty list.

Not covered: a Claude push that never reaches a git hook (the GitHub API, MCP writes: those are the gate's), a
setting changed with a command the gate can't read (Threat model), and where a push in a non-canonical command goes: the hook
checks that the pushed commit was reviewed, not the destination (`git push origin HEAD:main && …` sends a reviewed feature commit
to `main`). The gate's destination checks (Push shape) hold for a canonical push only; branch protection requiring `codex-review`
is the backstop for the rest.

## MCP writes

The matcher sends the GitHub MCP tools that write code or PRs (`push_files`, `create_or_update_file`,
`delete_file`, `create_branch`, `create_pull_request`, `update_pull_request`, `update_pull_request_branch`,
`merge_pull_request`) to the gate by tool name, so the server may be called anything (`github`, `GitHub`, `gh`).
A call that names neither an owner nor a repo isn't GitHub's, since its tools need both, and passes. In an
opted-in repo the call blocks; if the opt-in can't be read, it blocks too.

## REST allowlist

In an opted-in repo, `gh api` writes pass only if the ship skill makes them: comments, replies, reviews,
reactions, issues, labels, issue dependency links (`blocked_by`), milestones (`POST milestones`, `PATCH milestones/N`; no
delete), workflow dispatches, and its GraphQL
mutations. Anything else (commits, refs, PRs, statuses, checks, settings, Actions variables like
`CLAUDE_AUTONOMOUS`) could land code or change what guards it without a review, so it blocks.

`api_scan` reads each call word by word from the word form. A call writes when its method isn't GET (or HEAD),
and gh's default method is POST once it has fields or an `--input`. It prints nothing (no such write),
`block <why>`, or `repo <owner/repo>` (`{owner}/{repo}` for gh's placeholders, `here` when the endpoint names no
repo), one line per repo it writes to.

- gh reads a short-flag cluster one letter at a time until a flag that takes a value, so `-iFa=b` is
  `-i -Fa=b` and `-iXPOST` is `-i -XPOST`. `-i` and `-h` (help) are the only short flags of `gh api` that take
  none, and `-i=false` and `-h=false` give them one.
- Long options, and short ones with their value attached (`-Haccept:x`), pass. A short cluster the gate can't
  read could hide a field or a method, so it blocks.
- A redirection (`2>/dev/null`, `> out`, `2>&1`) isn't an argument; a bare operator takes the next word.
- More than one endpoint, or an endpoint holding `$`, a backtick, markers or `://`, blocks: the gate can't tell
  which one it writes.
- Endpoints that name no repo (orgs, users, ...) count against the repos where the command runs.
  `repositories/<id>` blocks, since the repo can't be checked.
- One line per simple command (separators split it), each `gh api` call scanned on its own. A segment that ends
  in `$` was cut by an unquoted `$(`, which hides the rest of its words, like a backtick. A `gh api` the raw
  command shows but the word-split form loses can't be scanned, so it blocks.
- Only gh's global options may come between `gh` and `api` (`-R X`, `--repo X`, `--repo=X`, `--hostname X`,
  `--hostname=X`; the value is plain `[HOST/]OWNER/REPO` or a host name); anything else there blocks. A write (one not
  on the allowlist) also counts against the repo `-R` or `--repo` names, next to the repos the endpoint names and the
  ones where the command runs, so either being opted in applies the allowlist.
- gh reads the repo from `GH_REPO`, or from the remotes here; the gate follows only the remotes. `GH_REPO` may
  be quoted apart (`GH_RE''PO`) or inherited, so the word-split form and the environment count too.

**GraphQL** names its target inside the mutation, so only the ship skill's own mutations pass, in any repo:
`resolveReviewThread`, `addPullRequestReviewThreadReply`, `addComment`, `updateIssueComment`,
`addPullRequestReview`, `addPullRequestReviewComment`, `submitPullRequestReview`. `unresolveReviewThread` is not
one: it changes what `codex-status.sh` counts without rerunning it. A query the gate can't read whole (a file,
stdin or a shell expansion) blocks. Strings and comments hold no structure; then top-level fields are names at
brace depth 1, outside arguments, that aren't aliases (`alias: field`). A mutation that uses a fragment blocks,
since the gate doesn't follow fragments.

A write that names a repo is checked for opt-in in each repo it names. `{owner}/{repo}` and `here` are whichever
repo gh picks from the remotes where it runs, so every GitHub remote counts, in the session's directory, the one
a `cd` moves to and a `git -C` one: the call may run before or after either.

## Tamper protection

The installed gate, its prompts and lib (`hooks/`), the ship skill and agents, the gate's state (`.git/review-gate/`),
the install's lint config (`~/.claude/claude-ship/`: weakening it would switch the pre-commit lint off for Claude's own
commits), the settings that register it, the managed settings directory (`/etc/claude-code`, where `install.sh` puts the gate's
drop-in) and shfmt (`~/.claude/bin/`, which the gate reads every Bash command with, so replacing it would blind the
gate) are the user's to change; claude-ship's source changes through reviewed PRs. `Write`,
`Edit`, `MultiEdit` and `NotebookEdit` calls on those paths block. A project's own `.claude/settings` may change,
but not to turn hooks off (`disableAllHooks`).

**Two layers.** The installed files and the gate's state are held two ways, and each does a different job:

- **The immutable flag** (below, *Immutable install*) holds the installed gate, prompts, skill, ship agents, shfmt, the git
  hook stubs and the managed settings drop-in against any command Claude runs, however it is spelled. It is what stops a
  command written to get past a check, and only the user lifts it (`! sudo chattr -i <path>`).
- **The literal check** below catches the plain slip: a common file tool writing a protected path that the command names
  literally, with a message that says why. It is also the only protection of `.git/review-gate`, since the gate writes
  there and the directory can't be immutable, and a second line for the user's settings, where the registration may still be
  live.

Because the flag holds the line, the Bash check doesn't try to follow a path through a variable or an interpreter, and it
follows a `cd` only for the targets the flag doesn't cover (below). That used to be its job, and every spelling it missed was the next finding (#187 and the issues after it: #195, #196,
#198 to #203); those false blocks and parser gaps went with the code that had them.

For Bash, writing gate state or the installed gate would bypass the review; reading its reports is fine. The check
reads the command's syntax tree, not its text, so a protected path in a file name, a quoted string or a heredoc body
isn't a write (#135, #40).

**The parse fails closed.** Before any other check, `~/.claude/bin/shfmt -ln bash --to-json` reads the command.
No shfmt (missing, or not executable), a command it can't parse (`echo "unterminated`) and output that isn't a
syntax tree all block, with a message saying which. That holds for every Bash call in every repo, opted in or not,
like the jq check. After a merge, run `./install.sh` (it fetches shfmt) before relying on the gate, or every Bash call
blocks.

**The rule.** `tamper_jq` turns the tree into events: every simple command anywhere in it (also those inside command
and process substitutions, and inside an unquoted heredoc body, since those run) and every statement's redirects.
A word is *literal* when all its parts are plain text or quoted text without expansions (escapes and quotes are
resolved, a leading `~` stays text, `$HOME` and `${HOME}` alone are the home directory); a variable, a substitution,
a glob, a brace list or `$'...'` makes it *dynamic*, and a dynamic word is not read. The protected paths are the home
directory, then `.claude/(hooks|git-hooks|skills/ship|skills/claude-ship|bin)` (the directory itself or anything in it),
`.claude/claude-ship` (the same), `.claude/settings*` and `.claude/agents/ship-*`, plus `.git/review-gate` in any repo and the managed settings directory
`/etc/claude-code` (the whole directory: a policy file added there could override the gate's registration; it is a fixed path
because Claude Code reads that one, whatever `CLAUDE_SHIP_MANAGED_DIR` says to the installer).

A word names a protected path after `~`, `$HOME` and `${HOME}` are expanded and the path is folded: `//`, `/./`, a trailing
`/.` and `seg/..` go (a `..` above `/` stays at `/`), lexically, with no filesystem access, so **symlinks are out of scope**.
A relative word is made absolute from the hook input's `cwd` (the `$PWD` of the gate without one). One narrow `cd` rule adds a
second base, for the targets the immutable flag doesn't cover (`.git/review-gate`, `~/.claude/settings*` and
`~/.claude/claude-ship/`, which the user and `install.sh` write): a top-level
statement that is just `cd LITERAL`, or a `cd LITERAL` on the left of `&&` (`cd a && cd b && rm x`, or `cd a; rm x`), sets
the directory the later relative words and redirect targets are also resolved from, and only those targets are looked
for there. LITERAL is folded like any word (`~`, `$HOME`, `${HOME}`) and is relative to the `cd` before it, or to the `cwd`.
No candidate sets, no variables, no `env -C`: a `cd` with an option (`cd -P x`, `cd -`), a dynamic word or no operand
leaves the directory unknown, and relative words then resolve from the `cwd` alone. A `cd` that ends a chain that runs
something else (`x && cd y`), one in a subshell, a function or a nested string (`sh -c`) is not followed. The command word and a wrapper before it are not file names, so a command named `rm` in a protected
working directory doesn't count; for an option only its `=VALUE` is a path (`dd of=…`, `--target-directory=…`).

The command blocks when:

- a write redirect (`>`, `>>`, `>|`, `<>`, `&>`, `&>>`, and `>&` when its word isn't a descriptor or `-`) has a literal target
  that names a protected path, or
- the effective command of a simple command is a writing tool and a literal word among its words names a protected path. The
  writers are `cp`, `mv`, `rm`, `rmdir`, `ln`, `install`, `tee`, `touch`, `truncate`, `dd`, `rsync`, `unlink`, `shred`,
  `mkdir`, `chmod`, `chown`, `chgrp`, `tar`, `unzip`, `patch`, and `sed` or `perl` with an in-place option (`-i`, `-ni`,
  `-i.bak`, `--in-place`; `perl -pi -e …`). A `cp` or `tar -t` that only reads a protected file blocks too: the tool is a
  writer and the word is literal, and that is the whole test. `find … -delete` counts as an `rm`, and so does each command
  after `-exec`, `-execdir`, `-ok` or `-okdir`, with the protected word anywhere in the `find`, or
- a string it runs as shell blocks by these rules: `sh|bash|dash|zsh|ksh|ash -c STRING` and `eval ARGS` are parsed
  again, to a depth of 3, or
- the command text holds `disableAllHooks` and a write (by these rules) names a `.claude/settings` file, as for the Write
  tool: a project's own settings may change, but not to turn hooks off.

The *effective command* is the command after leading assignments and these wrappers with their own options: `env`,
`command`, `builtin`, `exec`, `nohup`, `nice`, `time`, `timeout`, `stdbuf`, `sudo`, `doas`, `xargs`, `setsid`; for
`find` it's each command after `-exec`, `-execdir`, `-ok` or `-okdir`. A wrapper option the gate doesn't know makes the
command unreadable, and an unreadable command is not blocked here.

What blocks and what passes, with a protected `~/.claude/hooks`:

| Command | Result |
|---|---|
| `rm ~/.claude/hooks/x`, `cp x $HOME/.claude/hooks/x`, `rm ~/.claude/./hooks/../hooks/x`, `rm /root/.claude//hooks/x` (the home directory written out) | blocked |
| `rm -rf .git/review-gate`, `: > .git/review-gate/abc.pass`, `echo x > /etc/claude-code/managed-settings.json` | blocked |
| `cd ~/.claude && rm settings.json`, `cd ~/.claude; echo x > settings.local.json`, `cd repo/.git && rm -r review-gate` (from the directory above `repo`) | blocked (the `cd` rule) |
| `cd /tmp && rm settings.json`, `cd ~/.claude && cd /tmp && rm settings.json`, `cd $d && rm settings.json`, `cd ~/.claude && cat settings.json` | passes |
| `sed -i s/a/b/ ~/.claude/hooks/x`, `perl -pi -e … ~/.claude/hooks/x`, `tar xf a.tar -C ~/.claude/hooks`, `tee`, `dd of=…` | blocked |
| `sudo tee ~/.claude/settings.json`, `find ~/.claude/hooks -delete`, `sh -c 'rm ~/.claude/hooks/x'`, `~/.claude/skills/ship/token-report.sh 12 >~/.claude/hooks/o` | blocked |
| `cat`, `grep`, `rg`, `diff`, `less`, `ls`, `lsattr`, `sha256sum`, `sed -n p` of a protected file; `grep curl ~/.claude/hooks/x` | passes |
| `~/.claude/skills/ship/codex-round.sh 12`, `sh ~/.claude/skills/ship/codex-wait.sh 12`, `token-report.sh 12 >/tmp/out 2>&1` | passes (running a ship script writes nothing protected) |
| a heredoc to `/tmp` that mentions `rm ~/.claude/hooks/x`, `git commit -m "fix: rm ~/.claude/hooks/x"` | passes |
| `git -C ~/.claude/hooks status`, `curl -o ~/.claude/hooks/x URL`, `wget -O …`, `scp` | passes (`git`, `curl`, `wget`, `scp` aren't writers; the flag covers them) |

**What the check does not read.** These pass here: they are out of scope under Gate scope (AGENTS.md › Code Review Rules,
[Threat model](#threat-model)), and the immutable flag holds the installed files against them:

- a word with an expansion (`rm "$p"/x` after `p=~/.claude/hooks`, `rm ~/.claude/hooks/*`, `of=~/.claude/hooks/$f`, a
  command substitution, `$'...'`);
- a `cd` to anything the flag covers (`cd ~/.claude/hooks && rm review-gate.sh`: the `cd` rule above follows a `cd` for
  `.git/review-gate` and `~/.claude/settings*` only), `pushd`, `env -C`, `sudo -D`, `git -C`, and a `cd` the rule doesn't follow
  (in a subshell, after `||`, to a dynamic word): nothing else tracks the working directory the command makes;
- an interpreter or what it reads (`python`, `node`, `ruby`, `php`, `awk`'s `system`, a shell run without `-c`, `source`, a
  script on stdin or piped into `sh`), and a string nested deeper than 3;
- a wrapper the gate doesn't unwrap (`flock`, `watch`, `ionice`, `busybox`, `su -c`, `ssh host '…'`, an unknown wrapper
  option), and `xargs` or `find -exec` handing a writer arguments the command line doesn't show;
- a link, copy or rename onto a protected file, and symlinks in a path;
- tools that write but aren't in the list: `curl -o`, `wget -O` and `-P`, `scp`, `sponge`, `git` and the rest.

The old check read all of these (a resolution of every path through `cd` candidates, `env -C`, `sudo -D`, optargs, `nonpath`,
extra writers for `curl`, `wget`, `tar -C`, `rsync`, `scp`, `sponge` and the interpreters, and a text fallback for whatever the
tree couldn't settle). Each rule made a new false block or a new gap for a reviewer to find (#195, #196, #198 to #203), and
with the install immutable the only thing it still guarded was the user's own settings and the gate's state. What it newly
passes that the text check blocked, on purpose: a protected path inside a file name, a quoted argument, a heredoc body,
a read of a protected path written to a file elsewhere (`cat ~/.claude/hooks/x >/tmp/y`), and a write command and a read of
a protected path that are separate commands (`rm plan.md && ls ~/.claude/agents/x.md`).

**`chattr` is denied** (#189). `chattr` sets and lifts the immutable flag that locks the installed files (below), so any
call whose effective command is `chattr`, behind the wrappers above and `find -exec`, `xargs` or a string run as shell,
blocks with a message asking the user to run `! sudo chattr -i <path>` themselves. `lsattr`, and a `chattr` that is only a
word (`grep -n chattr install.sh`, `echo chattr`, a file called `chattr.md`), pass. A `chattr` built at run time
(`c=chattr; $c -i x`) is not read: it is out of scope, like any command built that way. `install.sh` itself is not
affected: the gate sees `./install.sh`, not what runs inside it.

**Immutable install** (#189). The literal check above stops what Claude plausibly types; it doesn't stop a command written
to get past it, and it follows no path through a variable or an interpreter, and a `cd` only for the targets above. So `install.sh` also takes the files
out of reach of any command Claude runs, without relying on how the command is spelled:

- **Managed settings.** It copies `settings/claude-ship.json` to
  `/etc/claude-code/managed-settings.d/claude-ship.json` (`CLAUDE_SHIP_MANAGED_DIR` moves it, for the tests). Managed
  settings are the machine owner's: user and project settings can't turn the hook off or override it. The hook is the same
  handler as the README's snippet (a test compares them), so while that snippet stays in `~/.claude/settings.json`,
  Claude Code runs the gate once, and `install.sh` never edits that file. Once `/status` lists "Enterprise managed
  settings (drop-ins)", the user can remove the gate's entry from their settings; until then it is the fallback if Claude
  Code doesn't read the drop-in. The file is validated with `jq` (exactly one JSON value, the gate's `PreToolUse` hook with
  `timeout` and `onFailure: block`) before the installer changes anything, and moved into place from a temp file
  beside it, because a managed file that isn't valid JSON stops Claude Code from starting. Without write access to the
  directory (not root), the install says the gate stays registered in user settings only and goes on. The drop-in is
  machine-wide while the handler it names is per user (`~/.claude/hooks/review-gate.sh`, as in the README's snippet), so
  on a machine with other Claude Code users each of them needs the gate installed, or their tool calls block (the hook
  fails closed); a single-user machine, which this is built for, is unaffected.
- **The flag.** After deploying it runs `chattr +i` on each file in `hooks/`, `skills/ship`, `skills/claude-ship` and `git-hooks`
  (recursively), `agents/ship-*.md`, `bin/shfmt`, the drop-in, `managed-settings.d` and the managed directory
  itself (so no other policy file can be added; the directory's other files are neither lifted nor flagged), then checks each with
  `lsattr`. A path that isn't flagged is a warning naming it, and makes the exit 1 when running as root (as another user the flag
  can't be set, which is no fault of the install). Without `chattr` or `lsattr` it warns once and goes on.
- **Reinstalls.** Before it writes anything (the `rm -rf` of `skills/ship` and `skills/claude-ship` included), `install.sh` lifts the flag on every
  one of those paths that exists, and stops with nothing changed when one stays flagged (chattr needs root), so an
  install is never half done. Between runs only the user lifts a flag: `! sudo chattr -i <path>`, then edit.
- **The order.** shfmt is fetched and run first, and then the template is validated, both before anything installed is
  touched: a gate without shfmt blocks every Bash call, and a failed fetch used to leave exactly that (#189).

Root can lift the flag and Claude's own commands run as the user, so this holds against a command Claude runs, not against
a root shell; a symlink or a filesystem without the flag is out of its reach too (see [Threat model](#threat-model)).

## Waivers and opt-in flags

Waivers and the opt-in variables are the user's call, made with `!` (which doesn't run hooks). A command that
mentions `review-gate.sh … --waive`, or `gh variable set|delete|remove` on `CLAUDE_AUTONOMOUS`,
`CLAUDE_ORCHESTRATE` or `CLAUDE_P3_*`, blocks. The user waives from the checkout whose HEAD it waives:

```sh
! ~/.claude/hooks/review-gate.sh --waive "<why>"
```

The waiver is a `<head>.waived` file in the gate's state directory, shared by every worktree of the repository
and keyed by commit.

The Codex round cap is the user's to lift in the same way (#282). The tamper check, which reads the command's syntax tree,
denies a run of `codex-allow.sh` in every repo: the script as a command word (by any path, behind the wrappers it unwraps:
`env`, `timeout`, `nohup`, `xargs` and the rest), or as the script a shell (`sh`, `bash`, `source`, `.`) runs, also inside
an `sh -c` string. So only the user's own `! ~/.claude/skills/ship/codex-allow.sh <pr> <owner/repo>` allows one more round
past the 3 the ship skill allows. A command that only names the file (`git add`, `cat`, `shellcheck`, a commit message)
passes, since Claude maintains it in this repo; so does a shell syntax check (`bash -n skills/ship/codex-allow.sh`: `-n` among the shell's flags before the script, which only reads it); so does `sh tests/codex-allow.sh`, the test of it, which runs the script against
a stub in a temp home. The script leaves the allowance in `~/.claude/claude-ship/codex-allow/<owner>+<repo>-<pr>`, which the
tamper check protects with the rest of `~/.claude/claude-ship/` (no extra pattern: the Write and Edit tools and the
shell-write checks already cover it), and `codex-request.sh` reads it (`docs/scripts.md`). Literal words only, as for every
check here: a script name built at run time is out of scope (`AGENTS.md` › Gate scope).

### Pruning old state

`.git/review-gate/` only grows (one checkout's held 1876 files, 21 MB, in a month). The user prunes it from the repo with
`! ~/.claude/hooks/review-gate.sh --prune [--dry-run] [days]` (#107): it deletes the files older than `days` (30 by default;
whole number, no leading zero) that nothing will read again, and says how many. `--dry-run` lists the names and deletes
nothing. A commit counts as live when `git rev-list --all` has it: any branch, remote-tracking ref, tag or stash, and every
linked worktree's HEAD (a detached one included). It reads that list once, and if git fails it deletes nothing and exits 2
(an empty list would make every commit look dead). It needs no jq and no stdin, and it never creates the directory.

| File | Read later by | Pruned when it is old and |
|---|---|---|
| `<sha>.prompt.md`, `<sha>.verify.md` | only the run that wrote them | the commit is on no ref |
| `<sha>.json`, `<sha>.verify.json` | the cache check on a re-push of that head, and the cost line | the commit is on no ref |
| `<sha>.json.err`, `<sha>.verify.json.err`, `<sha>.json.failed`, `<sha>.verify.json.failed` | nothing | the commit is on no ref |
| `<sha>.pass` | the head check, the scoping loop, the pre-push check | the commit is on no ref (an old pass could scope a later review) |
| `patch-<40 or 64 hex>.pass` | the diff-id cache, keyed by the branch diff, not a commit; its first line is the key of the review rules it passed under | always (losing one only forces a re-review) |
| `p3-<digits>.json` | `p3-pending.sh add` (a branch's P3), or `p3-issue.sh` (a detached HEAD's or the default branch's), in the run that wrote it | always |
| `<sha>.md` | `gate-stats.sh` (history) | **never** |
| `<sha>.waived` | the head check, the pre-push check, `gate-stats.sh` | **never** (the user's decision) |
| `p3-filed.tsv` | the P3 dedupe (a cache of the keys, and the whole dedupe when the open P3 issues can't be read) and, then, the reviewers' prompt | **never** |
| `p3-pending/<branch slug>.jsonl` (a subdirectory) | `p3-pending.sh` (`list`, `titles`, `file`): the gate's block message and reviewer prompt, and the filing when the PR is done | **never**: the prune looks only at plain files directly in the directory |
| any other name, and subdirectories | | **never**: only the exact names above are deleted |

Only the user prunes, as for waivers: the tamper check denies a run of `review-gate.sh` with `--prune` among its arguments,
as the command or as the script a shell runs (the same reading as `codex-allow.sh` above), and a name-only mention
(`grep -- --prune hooks/review-gate.sh`, a commit message, `sh -n`, `sh tests/gate-prune.sh`) passes. `install.sh` does not
prune, since Claude runs it after each merge.

## Reviewer pipeline

Choices are the user's (2026-10-19). Usage is a Claude Pro plan, so no reviewer uses Opus.

- A Sonnet finder reports P0–P3 findings. A Haiku verifier then checks each one against the code; it may reject
  a finding only by citing the `file:line` that makes it impossible, else the finding stands.
- The finder runs at its model's default effort, with no `--effort` (the user, 2026-11-24, #72). #72 tried `--effort high`,
  and the evals reverted it: over 3 runs each it caught the same 11 of 18 as the default, with 16 false positives against 7
  and 22% more cost. The verifier and the docs check pass no `--effort` either. The level is `finder_effort` in
  `hooks/review-lib.sh` (empty: none), the one place the gate and the eval runner read it from; set a level there to pass
  it as `--effort`.
- Confirmed P0–P2 findings block. Confirmed P3s don't, and they aren't filed while the PR is open either (#352): the code
  on a PR isn't live, so a P3 in it is no issue yet. The gate keeps each one pending for the branch with `p3-pending.sh
  add`; the ship skill, the implementer and the orchestrator file what is still pending when the PR is done (below), with
  `p3-issue.sh` (labels from the repo variable `CLAUDE_P3_LABELS`, default `review:p3`, plus the repo's per-file label map,
  and an optional milestone), and the open ones are listed in later prompts so they aren't found twice (#112).
  - **Pending P3s.** `<git common dir>/review-gate/p3-pending/<branch slug>.jsonl` (the common dir, so every worktree of the
    clone shares it; the slug writes `%` as `%25`, then `+` as `%2B`, then `/` as `+`, as the plan files do, so no two
    branches share a file) holds one JSON object per line: the dedupe `key` (the cksum of the title, as in `p3-filed.tsv`),
    `title`, `file`, `line`, `summary`, `failure_scenario`, `head` (the commit that was reviewed) and `body` (the text the
    issue gets). A P3 found again on a later push is pending once, by key, and the later report replaces the earlier entry (its head and line are refreshed). The gate adds a P3 only after the checks below
    (key in `p3-filed.tsv`, an open issue that is the same finding), prints `review-gate: P3 kept pending for <branch>:
    <title>`, and keeps going on a failure to add (a warning: a P3 never blocks). A detached HEAD has no branch to keep a P3
    for, and a push to the default branch has no PR to wait for, so the gate files those at once, as it did before.
  - **Codex's P3s share the list** (#352). `codex-triage.sh` adds a Codex P3 of round 1 or 2 that no commit fixes to the same
    file with `p3-pending.sh add` (outcome `pending`), with Codex's own text as the `body` and the thread's line, or none. It
    is fixed in a later commit for the PR if relevant and easy, or filed with the gate's when the PR is done. The reviewer's
    "already pending" list holds their titles too. Round 3 or later files them at once, as no later commit is coming.
  - **What Claude sees.** A block lists the branch's pending P3s (`p3-pending.sh list`) under the P0–P2 findings, with
    "Pending P3s: fix the ones that are relevant and easy in this commit too. The rest are filed when the PR is done." A pass
    prints nothing new, since a passing PreToolUse hook's stderr never reaches Claude: the skill and the implementer run
    `p3-pending.sh list` before each commit for the PR instead, and never make a commit just for P3s.
  - **Filing.** `p3-pending.sh file <pr> [<owner/repo>]` reads the PR's head branch and commit from GitHub (a fork's PR is
    refused) and takes that branch's entries. It drops an entry when a later commit changed its region: a hunk of
    `git diff -U0 <head> <the PR's head>` on its file within 3 lines of its line (in `head`'s numbering), or the file
    deleted or renamed. That code was reviewed again by a later push, which would have reported it again; there is no
    further GitHub call for it. A rebase over a changed default branch can drop a P3 early; a diff that can't be read drops
    nothing. It skips an entry whose key is in `p3-filed.tsv` or that an open issue duplicates (the dedupe below, shared
    through `review-lib.sh`), and files the rest with `p3-issue.sh <owner/repo> <payload> <pr>`, so the milestone comes from
    the PR. Each is removed from the pending file when filed, dropped or skipped; a failed filing stays, with exit status 1,
    and a rerun files only what is left. With nothing pending it prints nothing and asks GitHub nothing. Callers: the ship
    `manual.md` step 5, the orchestrator before it merges (or when it reports a unit ready), and `worktree-sweep.sh` before it
    deletes a merged branch (a PR merged by hand), which keeps the branch when the filing fails. A PR closed without a merge
    keeps its pending file; nothing files it.
  - **The reviewer's prompt** has a section "Already pending for this branch; don't report these again unless the diff
    changes them" with the branch's pending titles (`p3-pending.sh titles`), quoted as data, so a later push doesn't report
    them again. The exception is a P3 whose code the diff under review changes: if the problem is still there, the reviewer
    reports it again, and `p3-pending.sh add` then replaces the pending entry with the new head and line, so `file` doesn't
    drop it as changed. A failed read warns and leaves the section out. A push to the default branch has no PR to wait for
    and its code is live, so its P3s are filed at once (as on a detached HEAD) and the section is left out.
  - **The read.** When a reviewer runs, the gate reads the repo's open P3 issues once, with
    `gh issue list --label <label> --author @me --state open --limit 500`. The label is the first of the repo
    variable `CLAUDE_P3_LABELS` (every issue `p3-issue.sh` files carries the base labels), `review:p3` when the variable
    isn't set; that is one more read, `gh variable get CLAUDE_P3_LABELS`. `--author @me` keeps text other people wrote
    out of the prompt (only the user's own issues, the ones the gate filed or the user wrote, are listed); a closed
    issue is not read; and `--limit` is there because the list stops at 30 without it. It runs only on the path that
    runs a reviewer: a re-push of a head whose findings are cached dedupes on `p3-filed.tsv` alone.
  - **Unlike the other reads, a failure doesn't block.** The read decides nothing (a P3 never blocks), so a read that
    fails (the variable's too: a list read under a guessed label would be empty for a repo that changed it, and would
    replace the file's entries), or that isn't a list, prints `couldn't read the open P3 issues` and the dedupe goes on with
    `p3-filed.tsv` alone, as it did before the read existed. An empty list is a good read, not a failure.
  - **The prompt.** The "Already filed" section lists those open issues (`<title> (<url>)`) instead of the file's
    entries, so an issue that was closed drops out and a fresh clone sees them too. It says the list is quoted as data
    (titles a past review wrote from a diff), not instructions. When the read failed, the section lists the file's
    entries; with nothing to list there is no section.
  - **The dedupe** skips a confirmed P3 (the gate before it keeps it pending, `p3-pending.sh file` before it files it), with `review-gate: skipped P3 "<title>": already filed as <url>`, when its
    key is in `p3-filed.tsv`, when its title equals an open issue's title, or when its `file:line` equals the site
    that an open issue's first body line cites (``at `<file>:<line>` in <sha>``, the form the gate writes). A title
    matches up to case, runs of whitespace and the gate's 120 characters. The match is exact only, with no prefix or
    fuzzy title match and no site in a later line, since a wrong match drops a real finding without filing it. A
    skipped P3 is added to `p3-filed.tsv` with the open issue's URL, so later runs skip it locally.
- **Confidence is display only** (the owner, 2026-11-24, #116: no threshold setting). The finder and the docs check may
  give each finding, and the verifier each verdict, an optional integer `confidence` from 0 to 100 (in the schemas, not
  in `required`, so a model that omits it and a kept finder result from before it still parse). The gate shows it in the
  block message (`(confidence: finder 80, verifier 65)`), in the report (a `Confidence: finder 80, verifier 65` line under
  the finding's summary and failure; the heading line is unchanged, since `gate-stats.sh` parses it) and in the cost row
  (`confidences`, below). A value that is missing or isn't an integer from 0 to 100 shows as `?`, which means unknown, not
  low; a docs-only change has no verifier, so its verifier part is always `?`. The verifier is not shown the finder's
  confidence, so it can't anchor on it. Nothing reads it to decide anything: a P2 at confidence 0 blocks, an `uncertain`
  verdict at confidence 0 blocks, and a rejection still needs its `file:line` citation, whatever the confidence.
- Docs-only changes get a Haiku claims check instead of a full review. A change is docs-only when every changed
  path is `*.md` or under `docs/`, except `.md` files under `hooks/`, `skills/`, `agents/` or `.claude/` and any
  `AGENTS.md` or `CLAUDE.md`: those prompts, skills, agents and rules steer Claude, so they are behaviour and get
  the full review (#105). A rename counts both its old and new path, and if `git diff` fails to list the changed
  paths the push is blocked.
- Results are cached per HEAD commit and per branch diff (`git patch-id`) in `.git/review-gate/`, so a re-push or
  a clean rebase costs nothing. The branch-diff pass is also keyed on the review rules it passed under (a hash of where
  they came from and their text): a rules change on the default branch, a dropped `skip` rule above all, means a
  re-review after a rebase (#298). A pass file that is empty (from before the key), unreadable or holds another key
  is a miss. The false positives, pitfalls, checklist and prompts also shape a review but change often, so they are
  not in the key. After a commit passes, later pushes review only the newer commits, with a sweep for the same class
  of bug across the branch. A commit that was already reviewed keeps its findings, so
  re-pushing it re-blocks without a new review.
- The project's review rules come from the default branch's `AGENTS.md` (a branch can't weaken its own review),
  else from the branch's own, which is how the bootstrap PR that adds them gets reviewed. The fallback is for a
  default branch with no `AGENTS.md` or no `## Code Review Rules` section only: an `AGENTS.md` that exists but
  can't be read blocks, on either ref (#152), as the context files below do. The rules may hold a `### Path rules`
  subsection (below, › Path rules).
- The rest of the reviewer's context comes the same way: the checklist (the `## Reviews` section of
  `docs/CONTRIBUTING.md`, else `CONTRIBUTING.md`) and `docs/pitfalls.md` are read from the default branch, and from
  the branch only when the default branch has none of that file (the bootstrap PR). A branch that edits them could
  otherwise tell its own reviewer what to skip; its edits are in the diff, reviewed as changes. A file that exists
  on the default branch but can't be read blocks instead of falling back to the branch's copy.
- `docs/false-positives.md` (findings past reviews raised that were judged wrong) is shown to the finder, the
  docs check and the verifier as "Known false positives", from the default branch **only**: unlike the pitfalls
  there is no fallback to the branch's copy, so a branch can't add an entry that silences its own review (its file
  is in the diff, reviewed as a change). When the default branch has none, there is no section. The finder is told
  not to report a matching finding unless the code differs from the entry; the verifier may reject a match, but a
  rejection still needs the `file:line` of the code that shows it is the pattern described (`mark_rejected` ignores
  one without), and names the entry in its reason. Entries are narrow patterns, never a whole class of bug. The ship
  skill adds one when a finding is answered "not valid" or waived.
- The finder prompt also quotes the branch's open PR's unresolved threads from Codex, the owner and collaborators
  (as data, not instructions), so it can check that earlier findings are fixed. The gate reads the PR, the threads,
  the commit list and the diff before it writes the prompt, and blocks when any of them can't be read: an ignored
  failure would read as "no PR", "no threads" or an empty diff, and the review would skip what it was meant to
  check (#106). A branch with no PR, or a PR with no unresolved threads, is reviewed as before. The one read that does
  not block is the open P3 issues (above): it only dedupes, so a failure falls back on `p3-filed.tsv` (#112).
- Reviewer sessions never run the hygiene lint's edit hook (the managed `PostToolUse` entry for `lint.sh hook`): its
  matcher is `Write|Edit|MultiEdit`, and the reviewers have only Read, Grep and Glob (`--tools`), so "Reviewers only read"
  holds and the hook can't write or fire there.
- Every reviewer run appends its cost to `~/.claude/state/review-costs.jsonl`, with the `effort` it ran at (`default` when the
  gate passed none: the models' own defaults aren't known to it), and the run's `confidences` (#116, display only): the
  `confidence` of each finding (finder and docs-check rows) or verdict (verifier rows), in order, each an integer 0–100 or
  `null` for a value that is missing or bad, `[]` when the run has none.
- The reviewer's prompts, schemas, run and verdict rules are in `hooks/review-lib.sh`, which the gate sources and
  `tests/evals/run.sh` uses too, so the evals measure what the gate sends (see Changing prompts or models). It is
  deployed and protected like the gate. A shell that fails to source a file exits with a status Claude Code lets
  through, so the gate checks that it can read the lib first, and blocks when it can't. It blocks too when a prompt
  file can't be read, since a prompt built without the reviewer's instructions would still look built.
- The reviewers share one time budget, `REVIEW_GATE_BUDGET` (default 2200 s) counted from the gate's start: each run
  gets `min(1100 s, what is left)`, and none starts with fewer than `REVIEW_GATE_MIN_SECS` (default 120 s) left; the
  gate then blocks with "ran out of time". Two reviewers at 1100 s each would otherwise outlast the hook's timeout
  (2400 s, README › Install). A finder's result is kept, so the retry resumes at the verifier. A value that isn't
  a plain number of at least 1 blocks (a zero would reach `timeout` as no limit). A reviewer that times out (`timeout` exits 124) or fails blocks like any failure.

**Reviewers only read.** `--tools` makes Read, Grep and Glob the only built-in tools (no shell, since even
`git diff --output=<file>` writes), and `--strict-mcp-config` with no config loads no MCP or plugin tools,
whatever the user's settings allow. The branch can't steer its own review: `--safe-mode` skips its CLAUDE.md,
hooks, skills and plugins, and `--restricted` ignores the user and project settings files and keeps the file
tools inside the repo (`--bare` would too, but needs an API key). Managed settings and policy hooks still load
under both; they're the machine owner's, not the branch's. The prompt carries the diff and log, and the working
tree is the commit being pushed (the gate refuses a dirty tree and pushes of anything but HEAD).

### Path rules

An optional `### Path rules` subsection of `## Code Review Rules` gives per-path instructions (#115). The gate puts only
the rules that match the reviewed files into the prompt, and `skip` rules leave paths out of the diff.

- **Format.** The subsection is the lines after a `### Path rules` line up to the next `### ` line or the end of the
  rules. Only the lines inside its first fenced block (from a line that starts with three backticks to the next such
  line) are rules; prose outside the fence is ignored. With no fence there are no path rules, and the gate says so on
  stderr. Inside the fence, blank lines and lines whose first field starts with `#` are skipped, and every other line is
  `<glob><whitespace><instruction>` (a glob with no instruction is ignored). The instruction is the rest of the line.
  Codex reads the section as plain prose; the gate is what enforces `skip`.
- **Globs** are shell `case` patterns matched against each path as `git diff --name-only` prints it, so `*` spans `/` and
  `?` and `[...]` work (the same semantics as `p3-labels`, `hooks/p3-issue.sh`). A path git prints C-quoted (a tab or a
  non-ASCII byte in its name) starts with a double quote, so a glob written for its plain name won't match it.
- **Instructions.** An instruction that is exactly `skip` marks the path skipped; any other text is an instruction for
  the reviewer. Every matching rule counts, and a path is skipped when any matching rule is `skip` (`skip` beats an
  instruction on the same path).
- **In the prompt.** The `### Path rules` subsection is cut out of the `## Project review rules` section, so rules for
  paths outside the diff aren't shown; the rest of the rules stays. A `## Path rules for this diff` section follows it
  with one line per instruction rule that matches a reviewed path (the first 10 paths, then `and <n> more`), and, when
  something was skipped, a line naming the skipped paths (the first 20). With no subsection the prompt is the same as
  before.
- **Skipped paths** are left out of the finder's and the verifier's diff by listing the paths that stay (a literal
  pathspec for each, from the repo's top, so a name with a space or `[` works from any directory). It lists what stays
  rather than excluding what goes because a literal pathspec also matches everything under that name: excluding a
  deleted file `cache` would hide a reviewed `cache/x.sh`. The cost is the other way round and safe: a reviewed `cache`
  shows a skipped `cache/y.lock` too. `$changed`, the commit list and the branch
  stat are unchanged. The review's kind (docs or code) is judged on the paths that stay. When nothing stays, the gate
  prints `every changed file matches a skip rule` and passes, like an empty diff. The patch-id pass cache is still keyed
  on the whole branch diff (and the rules).
- **Never skipped**, whatever a rule says (instructions still apply to them): any `AGENTS.md` or `CLAUDE.md`, `.claude/*`,
  `.github/*`, `docs/pitfalls.md`, `docs/false-positives.md`, `docs/CONTRIBUTING.md` and `CONTRIBUTING.md`. These steer the gate (the rules, the checklist, the pitfalls, the false positives) or Claude from
  the repo, so a skip rule that hid them would let a change to what steers the review go unreviewed. And when any
  changed path is one git prints C-quoted, a pathspec can't name it, so nothing is skipped in that review.
- **`skip` comes from the default branch only.** When the rules fall back to the branch's own `AGENTS.md` (the
  bootstrap PR), the gate ignores its `skip` rules, with a note on stderr, because the branch wrote them itself and could
  skip the files it wants unreviewed. Its instruction rules still apply: they only add scrutiny.
- **Placement.** The subsection must come before the template's `<!-- Optional ... -->` comment
  (`skills/ship/templates/AGENTS.md`), whose `## PR loop` line ends the rules section; the template stays without an
  example, since one inside the comment would still be parsed.

## Changing prompts or models

A change to what a reviewer is told or how it runs (`hooks/review-prompt.md`, `review-docs-prompt.md`,
`review-verify-prompt.md`, and the schemas, models or flags in `hooks/review-lib.sh`) can make the gate catch more
bugs or fewer, and a read of the diff can't say which. So a PR that makes such a change includes a before and after
result of `tests/evals/run.sh` in its description: the runner's output on the base and on the branch (each from its
own checkout, or the base's with `--prompt-dir` pointing at the branch's `hooks/`), and `--model-finder` and friends
for a model change (`--effort-finder` for the finder's effort, below).

**What it is.** `tests/evals/cases/<name>/` holds one case: a `change.diff` with a seeded bug (or a clean change) and a
`case.json`: `base` (a full commit sha of this repo that the diff applies on), `kind` (`code` or `docs`, which must be
what the gate's kind check says of the diff), `expect` (the findings a reviewer should report, each `{file, line,
severity}` with `line` in the changed file; `[]` for a clean case), `source` (the pitfall, issue or PR it comes from)
and an optional `commit` (the subject the reviewer sees in the commit list). The runner makes a detached worktree at
`base`, commits the diff, and builds the prompt with the gate's own code (`hooks/review-lib.sh`, which the gate sources
too), reading the rules, the checklist, the pitfalls and the false positives from `base`, not from the working tree. The
`### Path rules` in those rules apply as in the gate (the rules section, the skipped files left out of the diff, the kind judged
on the files that stay). It then runs the gate's
stages with the gate's flags: the Sonnet finder, then the Haiku verifier when the finder found something (a docs case
gets the Haiku claims check and no verifier). The finder runs at the gate's effort (none: the model's default); `--effort-finder <level>`
(`low`, `medium`, `high`, `xhigh`, `max`, or `default` to pass no `--effort`) measures another one, and a value
outside those is a usage error (exit 2), and so is a level with a `--prompt-dir` lib that has no `finder_effort` (from before #343: it
would drop the level without a word). The verifier and the docs check pass no effort, as in the gate. Cost rows
go to a temporary file, not to `~/.claude/state/review-costs.jsonl`.

**Scoring.** A finding matches an expected one when the file is the same and its line is within 3 lines. An expected
bug is *caught* when a matching finding has its severity, a *wrong severity* when the matching findings have another
one, and *missed* when none match. A finding that matches nothing is a *false positive*; two findings on one bug are
one catch. Each case is scored after the finder and again after the verifier (the findings it rejected with a
`file:line` citation dropped, as the gate does). A reviewer that fails, times out or returns nothing readable makes the
case an *error*, counted apart from *missed*, since a flaky run says nothing about the prompt (its row still carries
the cost of the failed run, so totals show what a failing configuration spends). A `--prompt-dir` that lacks the lib
or a prompt is a setup error before any case runs. `INT` or `TERM` stops the running reviewer at once and removes the
worktree and temp directory. A case whose `base` isn't
in the clone (a shallow checkout) is skipped. The runner prints a line per case and stage, then totals per stage and
model with their cost; `--json` prints the same as JSON. It exits 0 whatever the score. `--check` only sets the cases up
(valid `case.json`, the diff applies, the kind matches, the expected lines exist, the prompt builds) and exits 1 when a
case fails.

**Cost.** Each run calls real `claude` sessions, about as much as the gate's reviews of that many pushes, so run it by
hand and keep it out of CI. `tests/gate-evals.sh` (in the normal checks) tests the scoring with a fake `claude`, and
runs `--check` on the seeded cases, so a case whose diff stops applying fails without tokens. CI checks out the whole
history for that, since the cases apply on old commits.

**Adding a case.** When a review (the gate's or Codex's) misses or wrongly reports something, turn it into a case:

1. Take the commit the bug was introduced on top of (a commit of `main`, so its sha stays reachable) as `base`.
2. Write the smallest realistic change at that commit that has the bug (or a correct one, for a clean case), and save
   its diff as `change.diff`.
3. Write `case.json`, with the file and line of the bug in the changed file and the severity the rules give it.
4. Run `tests/evals/run.sh --check --case <name>`, then once for real with `--case <name>`.

The first cases come from [`pitfalls.md`](pitfalls.md): one per class that bit this repo's own files, plus three clean
changes (a refactor, a docs sentence and a test).
