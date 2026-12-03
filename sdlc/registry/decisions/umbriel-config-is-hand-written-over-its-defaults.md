+++
id = "decision:umbriel-config-is-hand-written-over-its-defaults"
title = "The Umbriel config is hand-written from upstream defaults and the user's niri chords, never generated from KDL"
status = "proposed"
scope = ["dotfiles:desktop/.config/umbriel/", "dotfiles:mise.desktop.toml"]
+++
## Context

The session config is a 192-line KDL file with custom chords, named workspaces, colours and window rules. Umbriel's TOML schema differs, several actions have no equivalent, and upstream refuses configuration migration readers.

## Decision

A person writes `config.toml` once, starting from upstream's example and translating each bind with a real Umbriel action. Chords that cannot be expressed (screenshots, `switch-layout prev`, `center-visible-columns`) are dropped and take Umbriel's defaults; no generator, alias table, or runtime shim is introduced. `spawn` already runs through `/bin/sh`, so niri's ordered two-IPC workaround collapses to `column-move-to-workspace`.

## Consequences

- The result is a normal Umbriel config a person can read and edit.
- The mapping is a one-time cost and cannot drift silently, because the KDL is deleted.
- Lost chords are explicit in the feature's non-goals rather than emulated badly.

## Alternatives considered

- Generate TOML from the KDL: a one-off translator with no life after this change.
- Keep the KDL as the source: Umbriel cannot read it, so it would be a dead second copy.
- Adopt Umbriel defaults wholesale: loses the mod grammar shared with AeroSpace on the Mac.
