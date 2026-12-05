# maki config

## Plan state (`todo_write`)

The bundled whole-list `todo_write` is disabled in `init.lua`. `lua/todo.lua`
registers the same tool name with incremental ops and stores one plan per
session and task.

- State: `~/.local/state/maki/sessions/data/<session>/<plugin>/todo/plan.json`.
  Subagent tasks use `plan-<task>-<hash>.json` beside it. Deleting the session
  deletes the directory; archived sessions keep it until deletion.
- Inspect: `jq . ~/.local/state/maki/sessions/data/<session>/*/todo/plan.json`.
- Keys: `Ctrl+T` toggles the panel; `Alt+E` toggles item details. `Ctrl+T`
  shadows maki's plan-mode toggle, which this config disables. `Ctrl+G` is
  maki's scroll-to-top and `Ctrl+E` is the text input's move-end, so neither is
  used.
- The panel opens on a turn and hides at the end. A manual `Ctrl+T` wins until
  changed. The current step is pinned first; completed rows are folded.
- A corrupt or unreadable file is renamed to
  `plan.json.corrupt-<ts>-<n>` / `plan.json.unreadable-<ts>-<n>` and the turn
  starts with an empty plan.

Run the state-machine and wiring specs with `mise run test maki-todo`.

## Rollback

Remove the `require("todo")` line first, then set `todo_write = { enabled = true }`
in `init.lua`. Do not leave both registered: the local plugin owns the
`todo_write` name once the builtin is off, and loading both is a name conflict.
