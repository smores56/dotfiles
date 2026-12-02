+++
id = "decision:one-graph-feeds-render-and-gate"
title = "One parsed graph feeds both the renderer and the gate"
status = "accepted"
feature = "feature:owned-visual-sdlc"
invariants = { "inv:content-addressed-claims" = "7e3cdcd9d4f369830fad0785d122dfbce8cecd1b" }
evidence = [
  { repo = "dotfiles", path = "sdlc/sdlc_issues.py", sha = "89051a56c22821f5c969942e3afb9e4e22067623" },
  { repo = "dotfiles", path = "sdlc/sdlc_render.py", sha = "a1cc92e0de504b9e4d404099169f38a0b1d5b8b3" },
]
+++
## Context

A renderer with its own traversal drifts from the gate that judges the same
data, and the drift is invisible until a view lies about a check.

## Decision

`sdlc graph` and `sdlc check` load the same `Graph` from `sdlc_graph`; the
renderer is a pure function of it, and the gate's findings come from the same
nodes and edges. Cycles and transitive blockers are recursive CTEs over a
derived SQLite mirror, not hand-rolled traversals.

## Consequences

- A renderer bug cannot pass a check, and a check bug cannot be hidden by a
  view that disagrees.
- The graph is pure data after `load`, so fixtures test both sides.

## Alternatives

- Separate traversals per command: rejected; that is the drift being removed.
