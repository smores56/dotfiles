+++
id = "feature:zellij-ipc-control-plane"
title = "Zellij control plane over the server socket"
status = "todo"
repos = ["dotfiles", "zellij-build"]
+++
## Problem

Every `agents-mcp` tool execs `zellij action` (33-38 ms measured, three for
`session_info`), and `zellij-terminal`'s switch only reaches a window that has
already typed, because `last_active_client` is written by keystrokes alone.

## Design

See smores56/sdlc#1250 for the approved design and plan. Decisions:
`decision:zellij-control-plane-is-socket-ipc`,
`decision:zellij-switch-fans-out-without-last-active-client`,
`decision:zellij-build-keeps-its-name-and-gains-a-patch-line`.
