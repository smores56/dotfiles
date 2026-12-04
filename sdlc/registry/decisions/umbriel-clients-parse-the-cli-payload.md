+++
id = "decision:umbriel-clients-parse-the-cli-payload"
title = "Desktop scripts and tests parse the CLI's bare-payload JSON, not the socket's ok envelope"
status = "proposed"
supersedes = ["decision:umbriel-clients-parse-the-ok-envelope"]
scope = ["dotfiles:desktop/.local/bin/wallpapers", "dotfiles:home/.local/bin/zellij-terminal"]
+++
## Context

`wallpapers` and `zellij-terminal` read `umbriel windows|workspaces|outputs
--json` with jq. The earlier decision assumed those commands print the socket's
`{"ok": ...}` reply. They do not: `umbriel`'s CLI unwraps the reply and prints
the `ok` value alone (`src/cli/ipc_client.cpp`), so `--json` on a query yields
the bare array (`[{...}]`). Only the socket protocol wraps replies, and only
actions print nothing. Parsing `.ok[]` made jq exit 5, so every launch path —
`Mod+T`, the desktop entry, the wallpaper oneshot — aborted before doing
anything.

## Decision

Clients and their test fakes use the bare topology: a query prints its payload
and the clients index it with `.[]`. The fakes emit bare arrays, so a fake that
reintroduces an envelope fails the suite instead of silently returning empty
data.

## Consequences

- The failure mode for a future shape change is the existing explicit error
  paths ("cannot read the focused workspace", "could not parse umbriel
  outputs"), not a silent no-op.
- The superseded decision's fakes were the reason the wrong shape passed its
  tests: the fakes must mirror what the binary prints, not what the socket
  carries.
## Alternatives considered

- Keep the envelope and strip it in a wrapper: the CLI already prints the
  payload, so the wrapper would have to add what the tool deliberately removed.
- Query the socket directly: the CLI is the documented client and the socket
  path is not stable between nightlies.
