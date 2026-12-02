+++
id = "decision:decisions-are-nodes"
title = "Decisions are registry nodes, drift is a separate gate"
status = "proposed"
+++
## Context

Decisions lived in feature prose and conversation memory. Nothing recorded that
one decision replaced another, and nothing noticed when the code a decision
described moved.

## Decision

A decision is a `decision:<slug>` node in `sdlc/registry/decisions/` with a
status (proposed, accepted, superseded, deprecated), a `decided_by` feature, an
optional `supersedes` chain, and evidence pins. Supersession is a graph edge,
so the existing closure and SCC checks cover it. `sdlc check` stays hermetic
(registry-internal only); cross-repo evidence is checked by a separate
`sdlc drift` run locally from a pre-push hook, never in CI.

## Consequences

- Status is human-authored and never flipped automatically; staleness is a
  derived evidence state, not a new status.
- Superseded and deprecated decisions are legitimately historical and are
  exempt from the evidence requirement.
- A decision with no evidence is acceptable while proposed and a finding once
  accepted.

## Alternatives

- GitHub Issues as the store: rejected; mermaid renders client-side only, so no
  terminal view is possible.
- ADR files without a graph: rejected; no closure, no cycles, no drift.
