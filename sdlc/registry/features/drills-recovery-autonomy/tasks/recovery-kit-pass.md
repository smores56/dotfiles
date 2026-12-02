+++
id = "task:recovery-kit-pass"
title = "Recovery kit pass: every row dated and owned, or deleted"
status = "todo"
feature = "feature:drills-recovery-autonomy"
blocked_by = ["task:console-unlock-drill", "task:autonomy-contract-drill", "task:estate-access-drill"]
+++
Verify: every row in `docs/core/recovery-kit.md` has a date and an owner or is deleted; `bats tests/docs.bats` is green.

Part of #1013.
