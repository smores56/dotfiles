+++
id = "decision:runs-under-agents-state"
title = "Delegation runs live under the agents state dir"
status = "accepted"
feature = "feature:owned-visual-sdlc"
evidence = [ { repo = "dotfiles", path = "home/.local/bin/agents-run", sha = "c3dcfa721f53a930b244fac7087bce5232e83306" } ]
+++
## Context

A run directory needs a home. `~/.local/state/maki` is maki's own: auth,
sessions, and a `maki migrate`/`update` path that rewrites it. The agents-*
family already keeps its own state under `~/.local/state/agents` (watch cursor)
and `~/.local/state/agents-mcp` (orchestrator pane).

## Decision

Runs live at `~/.local/state/agents/runs/<run>/tasks/<task>/`, next to the
watch cursor, with `task.toml`, `brief.md`, `log`, `inbox/`, `result.json` (the
child's observed facts), and `verdict.json` (the parent's).

## Consequences

- maki's state manager cannot rewrite a run.
- `doc_open` cannot display these files: they are under `.local` and outside the
  MCP's writable root. Run artifacts are machine-only by design.

## Alternatives

- `~/.local/state/maki/runs`: collisions with maki's own lifecycle.
- `/tmp`: lost on reboot, and the evidence must outlive the pane.
