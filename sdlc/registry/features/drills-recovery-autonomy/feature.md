+++
id = "feature:drills-recovery-autonomy"
title = "Drills: console unlock, estate access, and the path-route autonomy contract"
status = "todo"
repos = ["homelab-platform"]
invariants = { "inv:claims-need-evidence" = "17cafc7f955c40d6d5774b06090785ccd47ea151" }
+++
## Design

### Summary

Three drills that turn the design's claims into evidence, plus a pass that makes the recovery kit honest: the smortress console unlock with `t=2` intact, estate access performed by a second person, and the autonomy contract that says what the agent can land alone.

### Problem

The recovery kit has 20 rows and none is marked verified; the console path is documented (`docs/manual-steps.md`) but never drilled; the estate path exists only as prose; and the autonomy boundary is asserted in this design but tested nowhere. Every one of those is a claim a future reader will trust without evidence.

### Goals

- Every recovery and autonomy claim has an executed drill, a date and a named operator.
- The kit's rows are either verified or deleted.

### Non-goals

Building an encrypted estate archive unless a drill shows the kit rows are insufficient; changing the `t=2` binding; changing Backrest.

### Proposed design

**Console unlock.** With tang unreachable, power-cycle smortress, unlock root with the operator passphrase keyslot, boot to userspace, then reboot with tang reachable and confirm the Clevis binding still opens. Record the journal excerpt in the kit row.

**Estate access.** A named second person, with the operator not in the room, follows the kit row to retrieve one named file from the R2 repository. The row records who, when and which file. If they cannot, the row says what was missing and this feature grows a fix rather than an archive.

**Autonomy contract.** Merge a throwaway tenant app definition with no `tofu/`, `hosts/` or `lib/` change; confirm it is reachable at `/apps/<name>` and that `git diff --stat` shows no platform path. Then attempt a named `svc:` service and confirm there is no autonomous path, only an owner PR. Delete the app. Record the contract in the tenant docs.

Decision: `decision:path-route-autonomy` (proposed until the drill proves it).

**Kit pass.** Every row in `docs/core/recovery-kit.md` gets a date and an owner, or is deleted. Rows that depend on a machine that no longer exists are deleted.

### Alternatives considered

| Option | Why not |
|---|---|
| Build the encrypted estate archive now | it is new code with no restore proof; the drill decides whether it is needed |
| Replace Backrest | the drill measures whether it is sufficient; it stays until then |
| Drill on a spare host | the failure being tested is this host's keyslots and this family's kit |

### Risks and accepted residuals

- The console drill needs physical access and a reboot; do it in a maintenance window.
- The estate drill depends on a second person's availability; schedule it rather than block the feature.
- The autonomy drill creates and deletes a real app; it is the smoke canary's job and nothing else uses that name.

### Validation

- [ ] Three kit rows carry a date and a name.
- [ ] The autonomy contract is asserted by a doc test and reproducible by hand.
- [ ] No kit row remains unverified.

### Open questions

None blocking.

## Plan

Console first (the riskiest claim), then estate, then autonomy, then the kit pass that closes them.
