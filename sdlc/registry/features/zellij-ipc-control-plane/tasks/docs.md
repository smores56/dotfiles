+++
id = "task:docs"
title = "Docs on IPC"
status = "todo"
feature = "feature:zellij-ipc-control-plane"
blocked_by = ["task:zellij-rpc-and-pane-list", "task:write-path"]
+++
`doc_open`, `doc_reveal`, `doc_reload`, `doc_focus`, `doc_close` over IPC.
`doc_update` stays a host file write, `run_collect` a host CLI.
