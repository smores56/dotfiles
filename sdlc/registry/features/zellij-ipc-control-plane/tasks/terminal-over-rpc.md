+++
id = "task:terminal-over-rpc"
title = "zellij-terminal over IPC"
status = "todo"
feature = "feature:zellij-ipc-control-plane"
blocked_by = ["task:switch-patch-line"]
+++
Switch through `zellij_rpc`, delete the floating pane and its polling, keep
emulator window management and the no-client fallback.
