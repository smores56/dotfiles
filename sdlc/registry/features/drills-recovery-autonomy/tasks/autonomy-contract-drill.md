+++
id = "task:autonomy-contract-drill"
title = "Autonomy contract: a path-routed app lands alone, a named service does not"
status = "todo"
feature = "feature:drills-recovery-autonomy"
+++
Verify: a throwaway tenant app is reachable at `/apps/<name>` with `git diff --stat -- tofu hosts lib` empty; a `svc:` request has no path without an owner PR; the contract is asserted by a doc test.

Part of #1013.
