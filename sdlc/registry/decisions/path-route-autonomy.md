+++
id = "decision:path-route-autonomy"
title = "Autonomy stops at platform paths and named services"
status = "proposed"
feature = "feature:drills-recovery-autonomy"
scope = ["homelab-platform:tofu/**"]
+++
## Context

The autonomy boundary is asserted in the drills design but tested nowhere: it
is unclear which changes an agent may land alone and which need an owner.

## Decision

An agent may merge an additive tenant app definition with no `tofu/`, `hosts/`,
or `lib/` change. Anything that touches a platform path, or names a `svc:`
service, goes through an owner PR. The drill proves both halves by hand and
records the contract in the tenant docs.

## Consequences

- The rule names paths, not intent, so a reviewer can check it mechanically.
- A new platform path is out of bounds until this record is superseded.

## Alternatives

- Ad hoc review: rejected; the boundary is exactly what drifts.
- Allow everything additive: rejected; tenant apps can still change platform
  behaviour through shared modules.

## Evidence

None yet: the drill that proves the contract has not run.
