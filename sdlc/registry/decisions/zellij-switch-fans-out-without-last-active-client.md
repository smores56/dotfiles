+++
id = "decision:zellij-switch-fans-out-without-last-active-client"
title = "A CLI-client switch with no last active client fans out to the session's attached clients"
status = "accepted"
feature = "feature:zellij-ipc-control-plane"
evidence = [ { repo = "zellij-build", path = "patches/0001-switch-session-to-attached-clients.patch", sha = "c0aeed10fc9049de6ddafb4a5d2526fce460bbb5" } ]
scope = ["zellij-build:patches/", "dotfiles:home/.local/bin/zellij-terminal"]
+++
## Context

The server resolves every CLI-client action to
`get_last_active_client().or(cli_client_id)` (`route.rs:3243-3262`), and
`last_active_client` is written only by a `ClientToServerMsg::Key`
(`route.rs:3088-3090`). A window that has not received a keystroke since it
attached therefore addresses `switch-session` to the ephemeral CLI client, whose
`individual_messages_client` drops it (`cli_client.rs:805`); `zellij-terminal`
falls back to close+spawn. Its 1x1 floating pane does not change this: the pane
never touches `last_active_client`, and `--session` already pins the target.

A plugin cannot fix it either: a plugin `SwitchSession` is addressed to
`acting_client`, and a host-triggered pipe carries the CLI client id. No API
names a client and no broadcast switch exists.

## Decision

Patch the pinned build: when an action from a CLI client has no
`last_active_client`, fan `SwitchSession` / `SwitchSessionAndCloseCurrent` out to
the session's attached clients instead of the ephemeral id. Publish the patched
build as its own release line (`zellij-<sha7>-p<n>`) so the pristine assets and
their checksums never change,. The helper then
switches over IPC and the floating pane is deleted.

## Consequences

- The switch is unconditional: no keystroke, no focus, no input-mode caveat.
- `zellij-build` is no longer purely "prebuilt from a SHA"; it carries a patch
  and owes a rebase whenever `zellij.sha` moves.
- Consumers move to the patched tag in `lib/pins.env` and the dotfiles pin, and
  a stock upstream client does not get the fan-out.
- Multi-client sessions get a fan-out switch; accepted because this setup keeps
  one window per session.

## Alternatives considered

- `--client-id` on actions (~50-70 lines, 4 files): more surface, diverges the
  CLI, and the helper silently no-ops against a stock client. This is upstream
  issue #5624.
- Keybind plus synthetic input (`wtype`): works for the fresh case on niri only,
  fragile under focus and modes, nothing equivalent under aerospace.
- Do nothing: keeps a ~1.0 s fallback and a full window recreation.
