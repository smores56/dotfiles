+++
id = "task:cutover"
title = "Cutover to ipc default"
status = "todo"
feature = "feature:zellij-ipc-control-plane"
blocked_by = ["task:read-path", "task:write-path", "task:docs"]
+++
Default to the socket path, keep the subprocess one for a release, then delete
it. Record final p50 numbers on the feature.
