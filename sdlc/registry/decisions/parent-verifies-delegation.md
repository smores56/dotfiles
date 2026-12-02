+++
id = "decision:parent-verifies-delegation"
title = "The parent verifies a delegated result"
status = "accepted"
feature = "feature:owned-visual-sdlc"
evidence = [ { repo = "dotfiles", path = "home/.local/bin/agents-run", sha = "c3dcfa721f53a930b244fac7087bce5232e83306" } ]
+++
## Context

An orchestrator that spawns workers could not tell a finished child from a
quiet one, and a child's own report is the weakest evidence available: a no-op
passes the gate on an unchanged tree.

## Decision

The wrapper (`agents-run exec`) records only what it observed: exit code,
maki's JSON result, turns, cost. The parent owns every field that can be wrong.
`agents-run collect` re-runs the gate in the worktree, requires `HEAD` to have
moved past the recorded base, refuses a dirty tree, and computes the diff
itself. `green` exists only as a parent verdict, in `verdict.json`, apart from
the child's facts.

## Consequences

- The gate is paid at least twice per task (child and parent); the parent's run
  is the one that counts.
- A child that never ran the gate can still be green, but only if the worktree
  actually changed and the parent's gate passes on it.
- A blocked child is a verdict (`blocked`), not a silently overwritten status.

## Alternatives

- Trust the child's self-report: rejected; it is a report, not evidence.
- Run the gate in the wrapper: rejected; it mints a second, cheaper grader and
  still gets re-run by the parent.
