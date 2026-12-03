+++
id = "decision:zellij-control-plane-is-socket-ipc"
title = "Zellij control moves to a stdlib protobuf client on the server socket, not a WASM plugin"
status = "accepted"
feature = "feature:zellij-ipc-control-plane"
evidence = [ { repo = "dotfiles", path = "home/.local/bin/zellij_rpc.py", sha = "b0878a33c7df757a3279336086c7399ceaac93f8" } ]
scope = ["dotfiles:home/.local/bin/zellij_rpc.py", "dotfiles:home/.local/bin/agents-mcp"]
+++
## Context

Every `agents-mcp` tool execs `zellij --session S action …` (`agents-mcp:54`),
33-38 ms measured per call, three calls for `session_info`. The handoff doc
proposed moving the control plane into a WASM plugin built in a renamed
`zellij-extras`. Six research lanes plus an adversarial pass found the plugin
meets neither goal: `zellij pipe` still execs the binary, plugin API parity is
PARTIAL for most tools, permissions are path-keyed and pre-seed-only with a
clientless pipe that hangs forever, pipe delivery to third-party cdylibs is
broken on this line (#6042), and a plugin cannot switch the user's session at
all (it targets `acting_client`, never a chosen client).

The server socket is a documented-in-code, versioned channel: 4-byte
little-endian length + prost frames (`zellij-utils/src/ipc.rs:570-599`) behind a
`contract_version_N` socket directory. A ~50-line stdlib client with 15 fields
was built and measured against a live session: 1.8-2.7 ms per round trip,
byte-identical `-j` output (formatting is server-side), `is_cli_client: true`
so attribution is exactly the CLI's, no attach, no phantom client.

## Decision

`agents-mcp` talks to the Zellij server over its Unix socket through a
dependency-free `zellij_rpc` module, selected by `AGENTS_ZELLIJ_BACKEND=cli|ipc`.
No WASM plugin ships for this work; the CLI path stays for one release as the
rollback and parity reference. Policy (roots, deny lists, guards, spawn budget)
and the MCP contract stay host-side and unchanged.

## Consequences

- Read tools are one round trip and ~15x cheaper; `session_info` drops from
  three processes to two round trips.
- The project now owns a private wire contract pinned to one Zellij commit.
  A contract bump renames the socket directory and fails loudly; a proto
  renumber inside a version would be silent, so CI asserts
  `CLIENT_SERVER_CONTRACT_VERSION` and hashes the five `.proto` files.
- No permission prompts, no plugin release line, no repo rename, no
  `plugins-v…` tags, no PTY contract smoke test in CI.
- Anything the plugin would have given for free — `events` streaming and a
  session-scoped UI — is not delivered here and becomes a separate decision.

## Alternatives considered

- WASM plugin control plane: rejected on the evidence above; it pays plugin
  cost for the same exec it was meant to remove.
- Rust adapter or Rust IPC client: same pins, plus a build step on macOS and
  bootc images; rejected after the stdlib client was measured working.
- Plugin as UI only: still plausible for a switcher/attention panel, which is
  the one thing the CLI cannot do; deferred, not rejected.
- Cache plus batched `apply(ops[])`, no transport change: leaves ~35 ms per
  mutation and does not fix the switch; retained as the fallback if IPC proves
  fragile.
