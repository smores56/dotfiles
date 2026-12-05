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

## Agent sessions

Every interactive maki registers itself, so the Zellij inbox and the
orchestrator can observe and steer sessions they did not start. Nothing crosses
a process boundary except files: maki 0.7.4 has no cross-process control.

- Inbox: `Mod+I` opens the Zellij app's inbox panel (`zellij-inbox` from the
  desktop, `Ctrl Alt i` inside a session; both toggle it). It lists every
  session on the machine whatever started it, with status and attention, so a
  session needs no tab of its own to be observable. `Alt+Enter` focuses the
  selected session's pane, `Alt+Up`/`Alt+Down` move the selection, and `Alt+X`
  closes a session's pane behind a focused `y/n`.
- Presence: `~/.local/state/agents/sessions/<id>.json`, one record per live
  session: pane, cwd, title, status, attention, focused, resumable.
  Written on the maki `Session*` events and refreshed by a 30s heartbeat.
  Removed only on `SessionEnd` with `delete` or `reset`; a reload or shutdown
  keeps the last record, which is why a reader checks the pane table before
  trusting the pane it names.
- Queue: `~/.local/state/agents/queue/<id>/inbox` (mode 0700). `send_message`
  writes one JSON file per message: `{"op":"prompt","text":...}` or
  `{"op":"focus"}`, with a bare `{"text":...}` meaning prompt. The owning
  session drains it on turn end and a 2s tick and renames each file into
  `delivered/`, which is the only acknowledgement. Delivery is at-least-once: a
  crash mid-delivery repeats that message on the next drain.
- Resume: `agents-session <id> [brief|-]` focuses a live id, resumes a stored
  id in its recorded cwd, and otherwise starts it with the brief (`-` reads
  stdin). `agents-worker` stays a straight alias. Never start a second session
  for an id that already has one.
- Dispatch: `agents-dispatch` opens each worker in its own tab named after the
  slug, running `agents-worker <id>` and pinned as the tab's resurrect command;
  `~/.local/state/agents/workers/<id>.json` records `{run, task, tab, name,
  pane}`. No pane stacking, and no tab per orchestrator: it is an ordinary
  session with the fixed id in `agents-orchestrator`. `agents-tab` (bound to
  `Ctrl Alt a`) focuses the orchestrator when its pane is live and opens it in
  a new tab otherwise.
- Collect: `agents-collect` subscribes to this host session's `pane_exited`
  events, matches the pane against the dispatch mappings, and runs
  `agents-run collect` once per task, skipping a task that already has a
  verdict. `desktop/.config/systemd/user/agents-collect.service` keeps it
  running; without it a finished run's verdict is only collected by running
  `agents-run collect` by hand.
- Sessions that predate a dispatch belong to the human: the orchestrator closes
  only panes it spawned, and a close never deletes a transcript.

Run the inbox and runtime specs with `mise run test agents-inbox` and
`mise run test agents-runtime`.

## Rollback

Remove the `require("todo")` line first, then set `todo_write = { enabled = true }`
in `init.lua`. Do not leave both registered: the local plugin owns the
`todo_write` name once the builtin is off, and loading both is a name conflict.

Agent sessions: remove the presence setup and the inbox drainer from `init.lua`
first, then delete `lua/presence.lua` and `lua/inbox.lua`; a drainer left
running against a module that is gone warns on every 2s tick. Stop and remove
`agents-collect.service` while you are there: it would keep collecting runs
whose dispatch mappings nothing writes any more. Records, queued messages, and
mappings under `~/.local/state/agents` are inert once both are out of
`init.lua`; delete them afterwards, not before.
