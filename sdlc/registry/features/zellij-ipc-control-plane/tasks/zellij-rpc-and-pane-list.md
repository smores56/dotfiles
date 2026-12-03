+++
id = "task:zellij-rpc-and-pane-list"
title = "zellij_rpc.py and pane_list over the socket"
status = "todo"
feature = "feature:zellij-ipc-control-plane"
blocked_by = []
+++
Session name to socket path, protobuf framing, one action per connection, reply
decoding, and `AGENTS_ZELLIJ_BACKEND=cli|ipc` with a logged CLI fallback.
`pane_list` moves first; parity against both backends is the test.
