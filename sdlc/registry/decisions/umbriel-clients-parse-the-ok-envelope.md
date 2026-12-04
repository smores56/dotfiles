+++
id = "decision:umbriel-clients-parse-the-ok-envelope"
title = "Desktop scripts and tests parse Umbriel's JSON replies through the top-level ok envelope"
status = "superseded"
scope = ["dotfiles:desktop/.local/bin/wallpapers", "dotfiles:home/.local/bin/zellij-terminal"]
+++
## Context

`wallpapers` and `zellij-terminal` are niri IPC clients: they parse `niri msg --json` replies and send `niri msg action`. Umbriel answers on the same kind of socket but wraps every reply as `{"ok": ...}` and exposes the compositor binary as the client (`umbriel outputs --json`, `umbriel windows --json`, `umbriel msg <action>`).

## Decision

The clients and their test fakes read and emit the `ok` envelope and use Umbriel's field names (`app_id`, `workspace`, `focused`, `index`, `modes[].current`). The selection logic above the IPC layer is unchanged.

## Consequences

- The scripts keep their bucket/pick and state-machine logic; only the query and action calls change.
- A fake that keeps niri's bare-array shape fails the tests instead of silently returning empty data.
- Tests stay hermetic: no compositor is needed to run them.

## Alternatives considered

- Translate in a wrapper: a second protocol layer with no other consumer.
- Keep niri IPC calls: niri is removed from the image, so they would always fail.
