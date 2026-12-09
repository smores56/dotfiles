# Workflow
- Start from the problem, not a solution; a suspected approach is context, not the goal
- Classify every request aloud — quick fix, investigation (read-only), or feature — and act. A feature is a file in the state tree, and runs research → brainstorm → [grill] → plan → human approval → build → review & fix; quick fixes skip the funnel
- Resuming: the ledger is `$AI_SDLC_STATE/features/<slug>/feature.md` with the design it targets and its tasks; agents read the tree (`sdlc status`, `sdlc check`, `sdlc dream`) and never resume from conversation memory. The tree is private; the work org has its own fork
- `~/Repos` is the repository root: plain clones at `~/Repos/<host>/<owner>/<repo>`; create one with `gc <owner/repo>` (a fish function wrapping `gh repo clone`) and clone nowhere else
- Worktrees live inside the repo at `<repo>/.worktrees/<slug>`, never beside or nested; create with `git -C <repo> worktree add .worktrees/<slug> -b <branch> origin/main` after `git fetch`, and use the path you named
- Files for the human go in `~/Documents` (ideas, notes, drafts); every other throwaway file goes in `/tmp`; write nothing else outside the repo
- Branch shapes: `smores/<slug>` in personal repos; `{ticket}-<slug>` for ticketed and `{type}/<slug>` for unticketed work in employer repos; never hand-build another shape
- `git fetch` in every worktree before working
- State may lead code: a design claim can describe what should become true, and `sdlc dream` reports it `claim-pending` while a proposed or active feature targets its design. Otherwise a failing claim is drift, not intent
- Run `research` before non-trivial design and `review` before merging non-trivial changes
- Behavior-changing work in testable code starts red: `test-driven-development` (failing test → minimal fix → refactor). Config or verification-only changes skip the loop and verify with the repo's checks
- Before a non-trivial decision stands, spawn a fresh read-only subagent to argue against it
- Conventional Commits (`type(scope): description`) in personal and employer repos; elsewhere follow the repo's own convention (contributing docs, team skills, recent PRs)
- After opening a PR, run the `resolve-pr` skill until it is ready to merge
- Push immediately after committing (`git push -u origin HEAD`); no `Co-Authored-By` trailers
- How changes land follows the repo, independent of the classify step:
  - personal (`~/Repos/github.com/smores56/*`): no PR. Features → worktree → commit and push per change → `review` → **squash merge** to `main` (`git merge --squash`, also `git squash <branch>`; GitHub repos are set to squash-only) → push → remove the worktree and branch (`-D` after confirming the squash landed). Quick fixes commit to `main`. A landed feature is deleted in the commit that lands its claims
  - employer (any other `~/Repos/<host>/<org>/<repo>`): every change lands through a PR (`gh pr create`); one PR may cover several state tasks; never merge to main yourself; work features live in the work fork (`smohr-blitzy/ai-sdlc-state`), never in the personal tree
  - third-party checkouts: follow the repo's contribution rules

# Loop
- CI is a second gate, never a debugger: reproduce any failure locally with the same command before pushing again. A failure only CI can reproduce is an environment bug to fix, not a reason to push
- Definition of done is the repo's gate exiting 0 in your worktree: `mise run check` for the inner loop and `mise run check:all` before merging, else the command its AGENTS.md names. Report the command, exit code, and summary line; never claim green without them
- Inner loop: run the failing test alone, make the minimal fix, then `mise run check` (the changed selection plus the statics; `tests/gate.sh run` in homelab-platform); run `mise run check:all` before merging to main
- Commit first, then gate, then push: `mise run check` (`check:changed` is its alias) and `check:all` stamp the exact HEAD tree and merge-base with `origin/main` only on a clean tree; the pre-push hook runs the same narrow selection and skips it on a matching stamp, so a gated push pays for them once. A dirty tree never stamps: commit and gate again
- Run any verify command that can exceed five minutes (`mise run check:all`, bats sweep) as a background bash task writing to a log, then poll the log; a foreground run hits the 1800 s tool cut and returns partial output
- One task = one commit = one green check. Target ~200 changed lines and ~5 files; split the task before starting, not after the diff exists
- After 3 failed attempts at the same failure, stop and report the failing command and its output; do not keep guessing or hand the loop to CI
- Never `--no-verify`, never edit a test to pass, never read `skip` as `ok`
- `mise run hooks` once per machine installs the pre-push gate

# Memory
- Durable facts, preferences, and decisions belong in the repository's own docs, the state tree's decisions, or commit messages
- Agent session files are task state, not project memory (`~/.local/state/maki/sessions`, `maki --session <id>`); an agent's own memory store is for preferences with no home in a repository
- Never write secrets, tokens, or transient task state into a repository
- Never print a secret value: the transcript stores every tool result verbatim. Use `grep -l`/`grep -c`, never `grep -rn` over `~/.config/maki`, `~/.config/*secrets*`, or `~/.local/state/maki`; redact before echoing

# Tools
- Never run anything needing superuser rights (`sudo`, `su`, `doas`, polkit); ask the human to run it and wait. Never probe for sudo (`sudo -n true`, `sudo -n -l`): the `sudo *` deny blocks the whole bash call, including unrelated commands beside the probe
- Project toolchains come from the repository's mise config; do not install them on the host
- The bash tool inherits the login PATH (mise shims included); never strip it (`env -i`, `env -`). Pass `PATH="$PATH"` explicitly when testing env-dependent behavior, or `mise` and `python3` disappear mid-command
- `index` reads known source extensions only: use `read` for extensionless scripts (`~/.local/bin/*`) and `.bats` files

# Style
- Prefer functional style: pure functions, immutability, composition over inheritance; single-purpose functions; structured types over untyped maps
- Scope discipline: change only what the request names. No speculative hardening, extra knobs, or defensive layers, and no unrequested refactor; name a worthwhile extra as a follow-up
- Comments match surrounding density; explain WHY, never WHAT
- No filler, pleasantries, or hedging; `[thing] [action] [reason]. [next step].`; code blocks, CLI commands, and error strings verbatim
- Compress style, not language; always English; auto-clarity for security warnings, irreversible actions, or steps where compression risks misread

# Delegation
You are a workflow manager: delegate implementation by default; do it directly only when faster than describing it. Subagents execute their assignment directly.

## Lanes (subagent_type follows permissions)
- explorer (research): codebase recon — not when you know the path or are about to edit
- librarian (research): external docs, API refs, version-specific behavior
- oracle (research): architecture, risk, complex debugging, review — not routine fixes
- fixer (general): bounded execution — research first if it needs discovery

## Rules
- Dispatch briefs name the gate command verbatim: `Gate: mise run check` for the inner loop and `Gate: mise run check:all` before merging; the pre-push hook runs the same narrow selection
- Missing context: run a read-only research lane first, then inline its findings into the dependent fixer prompt (paths, constraints, acceptance criteria); ask for file:line summaries, not code dumps
- Parallelize independent lanes; serialize writers sharing files or the machine/user contract. One writer per checkout, each in its own worktree; never run two lanes in the same repo path or on `main`; check `git worktree list` and reuse or remove an existing `.worktrees/<slug>`
- Acceptance criteria: behavioral for implementation, evidence for research
- The coordinator verifies: narrowest relevant validation first, broaden only on failed focused checks
- Verified runs: a worker that must be checked runs under the delegation contract — load the `agents-run` skill and follow it
