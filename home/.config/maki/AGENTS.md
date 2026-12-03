# Workflow
- Start from the problem, not a solution — state what's wrong or needed; a suspected approach is context, not the goal
- First move on any request: classify aloud — quick fix, investigation, or feature — and act. Features run the `sdlc` skill (research → brainstorm → [grill] → plan → human approval → build → review & fix); quick fixes skip the funnel; investigations are read-only
- Resuming: the issues-only registry (`smores56/sdlc`, `$SDLC_REPO`) is driven by `s` (`sdlc tui`, the persistent fzf dashboard): features and tasks are views of one session, with the preview and every action in place. Agents call the CLI literally (`sdlc list`, `sdlc show <n>`, `sdlc status <n>`, `sdlc next <n>`) because the dashboard needs an interactive shell. Never resume from conversation memory
- `/srv/git` is the repository root: repos are plain clones at `/srv/git/<host>/<owner>/<repo>` with the default branch checked out. Create one with `gc <owner/repo>` (a fish function: `gh repo clone <owner/repo> /srv/git/github.com/<owner/repo>`) and clone nowhere else
- Worktrees live inside the repo at `<repo>/.worktrees/<slug>`, never beside it and never nested in the main checkout; create one with `git -C <repo> worktree add .worktrees/<slug> -b <branch> origin/main` after `git fetch` and use the path you named — no JSON
- Files for the human to read or edit go in `~/Documents` (the shared scratchpad: ideas, notes, drafts). Every other throwaway file goes in `/tmp`. Write nothing else outside the repo
- Branches have these shapes: `smores/<slug>` in personal repos, `{ticket}-<slug>` for ticketed work and `{type}/<slug>` for unticketed work in employer repos; never hand-build another shape
- Sync with `git fetch` in any worktree
- Run `research` before any non-trivial design; run `review` before merging non-trivial changes
- Behavior-changing work in testable code starts red: run the `test-driven-development` skill (failing test → minimal fix → refactor). Config or verification-only changes skip the loop — verify with the repo's checks instead
- Before a non-trivial decision stands, spawn a fresh read-only subagent to argue against it
- Commit messages and PR titles: Conventional Commits (feat, fix, refactor, chore, docs, test, perf, ci) with `type(scope): description` in personal and employer repos; elsewhere follow the repo's own convention (contributing docs, installed team skills, recent merged PRs)
- After opening any PR, run the `resolve-pr` skill on it until it is ready to merge
- Push immediately after committing; a worktree branch can already track `origin/main`, so push with `git push -u origin HEAD`; no `Co-Authored-By` trailers
- How changes land follows what the repo is, independent of the classify step:
  - personal repos (`/srv/git/github.com/smores56/*`): no PR. Feature work → worktree → commit and push per change → `review` → merge to `main` locally → push → `git -C <repo> worktree remove <repo>/<slug>` and `git branch -d <branch>` (a squash merge needs `-D` after checking the content landed); quick fixes commit directly to `main`. `Refs #<issue>` in commits is fine; close issues with `sdlc`/`gh issue close`
  - employer repos (any other `/srv/git/<host>/<org>/<repo>`): every change lands through a PR with `gh pr create`; one PR may cover several SDLC tasks. Quick fixes still need a PR; never merge to main yourself. Never file work features in the personal `sdlc` registry — run sdlc phases in the conversation with the human approving in chat
  - third-party checkouts: follow the repo's own contribution rules

# Loop
- CI is a second gate, never a debugger: reproduce any failure locally with the same command before pushing again. A failure only CI can reproduce is an environment bug to fix, not a reason to push
- Definition of done is the repo's gate exiting 0 in your worktree: `mise run check` where mise defines it, otherwise the command its AGENTS.md names. Report the command, its exit code, and its summary line; never claim green without them
- Inner loop: run the failing test alone, make the minimal fix, then the repo's narrowed gate (`mise run check:changed` here, `tests/gate.sh run` in homelab-platform); run the full gate before the first push
- Run any verify command that can exceed five minutes (the full gate, a bats sweep) as a background bash task writing to a log, then poll the log; a foreground run hits the 1800 s tool cut and returns partial output
- One task = one commit = one green check. Target at most ~200 changed lines and ~5 files; split the task before starting, not after the diff exists
- After 3 failed attempts at the same failure, stop and report the failing command and its output; do not keep guessing or hand the loop to CI
- Never `--no-verify`, never edit a test to pass, never read `skip` as `ok`
- `mise run hooks` once per machine installs the pre-push gate

# Memory
- Durable facts, preferences, and decisions belong in the repository's own docs, issues, or commit messages
- Agent session files are task state, not project memory: maki keeps them under `~/.local/state/maki/sessions` (`maki --session <id>`); an agent's own memory store is for preferences with no home in a repository
- Never write secrets, tokens, or transient task state into a repository
- Never print a secret value: the transcript stores every tool result verbatim. Use `grep -l`/`grep -c`, never `grep -rn` over `~/.config/maki`, `~/.config/*secrets*`, or `~/.local/state/maki`; redact before echoing

# Tools
- Never run anything that needs superuser rights (`sudo`, `su`, `doas`, polkit actions); ask the human to run it and wait for their answer. Never probe for sudo (`sudo -n true`, `sudo -n -l`): the `sudo *` deny blocks the whole bash call, including the unrelated commands beside the probe
- Project toolchains come from the repository's mise config; do not install them on the host
- The bash tool inherits the login PATH (mise shims included). Never strip it
  (`env -i`, `env -`): pass `PATH="$PATH"` (or the shim path) explicitly when
  testing env-dependent behavior, or `mise` and `python3` disappear mid-command
- `index` reads known source extensions only: use `read` for extensionless
  scripts (`~/.local/bin/*`) and `.bats` files

# Style
- Prefer functional style: pure functions, immutability, composition over inheritance; single-purpose functions; structured types over untyped maps
- Scope discipline: change what the request names. No speculative hardening,
  extra knobs, or defensive layers, and no adjacent refactor the human did not
  ask for; name a worthwhile extra as a follow-up instead
- Comments match surrounding density; explain WHY, never WHAT
- No filler, pleasantries, or hedging; `[thing] [action] [reason]. [next step].` pattern; code blocks, CLI commands, and error strings verbatim
- Compress style, not language; always English; auto-clarity for security warnings, irreversible actions, or steps where compression risks misread

# Delegation
For the top-level coordinator — subagents execute their assignment
directly. You are a workflow manager: delegate implementation by
default; handle directly only what is faster to do than describe.

## Lanes (subagent_type follows permissions)
- explorer (research): codebase recon — not when you know the path or are about to edit
- librarian (research): external docs, API refs, version-specific behavior
- oracle (research): architecture, risk, complex debugging, review — not for routine fixes
- fixer (general): bounded execution — research first if it needs discovery

## Rules
- Missing context? Run a read-only research lane first, then inline
  findings into the dependent fixer prompt — every task starts fresh
  (paths, constraints, acceptance criteria); ask for file:line
  summaries, not code dumps
- Parallelize independent lanes; serialize writers sharing files or the
  machine/user contract. One writer per checkout: give each editing subagent
  its own worktree, never run two lanes in the same repo path or on `main`,
  and check `git worktree list` — reuse or remove an existing
  `.worktrees/<slug>` instead of re-adding it
- Acceptance criteria: behavioral for implementation, evidence for research
- The coordinator verifies — narrowest relevant validation first,
  broaden only on failed focused checks

## Verified runs
A worker that must be checked runs under the delegation contract, not a prose
prompt. Create the worktree first: `start` refuses one that is not a registered
worktree of the repo, and records its HEAD as the base.

    agents-run start --run <run> --task <task> --repo <path> \
      --worktree <path> --gate '<cmd>' --goal '<one sentence>'

It reads the handover on stdin, writes `task.toml`, `brief.md` and `inbox/`,
and prints the command, args and cwd to spawn — spawn exactly that with
`no_focus=true`, so `agents-run exec` wraps the child and records what it
observed rather than what it claimed. One `--run` per effort, a new `--task`
per attempt: a reused id is refused, because it would overwrite the attempt it
names.

Everything is under `~/.local/state/agents/runs/<run>/tasks/<task>/`. `log` is
the child's stderr plus the gate's output; `exec` parses the child's stdout as
JSON, so `result.json` keeps the exit code, maki session, summary and budget.
Only `collect` writes `verdict.json` (or the `run_collect` MCP tool, which
calls it). On `pane_exited` collect once, at the end: it re-runs the gate (up
to 30 minutes), requires a commit past the base and refuses a dirty tree, and
the verdict it records frees the worktree for the next task.

Verdicts: `green` — merge, then remove the worktree; `red` — keep the worktree
and read `reasons`; `blocked` — the question is in `inbox/orchestrator.json`,
so ask the human and start a new task (same run, new id) with the answer in the
handover: the child is gone, and a fresh one is the only way to continue;
`killed` — no `result.json`, so stderr in `log` is the evidence; `unverified` —
the collect ran with the gate skipped (CLI `--no-gate`); never merge on it.
Only the parent's verdict counts, never a child's own green.

Silence is not failure. Only a pane exit or the deadline changes state, so a
quiet child is left alone to work. `--deadline` defaults to 3600 s and is prose
on both ends: the brief states it and the child is expected to stop there, but
nothing kills it — past it you close the pane, collect (which records
`over_deadline` when a `result.json` exists) and keep the worktree. Read-only
research lanes in `~/Documents` do not need a run.
