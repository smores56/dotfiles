# maki config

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
  session drains it on turn end and a 2s tick and deletes each file once
  delivery returns, which is the only acknowledgement. Delivery is
  at-least-once: a crash between delivery and the delete repeats that message
  on the next drain. The old `delivered/` archives are inert; drop them once
  with `rm -rf ~/.local/state/agents/queue/*/delivered`.
- Resume: `agents-session <id> [brief|-]` focuses a live id, resumes a stored
  id in its recorded cwd, and otherwise starts it with the brief (`-` reads
  stdin). `agents-worker` stays a straight alias. Never start a second session
  for an id that already has one.
- Dispatch: `agents-dispatch` opens each worker in its own tab named after the
  slug, running `agents-worker <id>`; `~/.local/state/agents/workers/<id>.json`
  records `{run, task, tab, name, pane}`. No pane stacking, and no tab per
  orchestrator: it is an ordinary session whose id `agents-orchestrator`
  generates once into `~/.local/state/maki/orchestrator.id` and resumes
  thereafter. `agents-tab` (bound to `Ctrl Alt a`) focuses the orchestrator when
  its pane is live and opens it in a new tab otherwise.
- Completion: a lane finishes by sending its report with `send_message` and
  stays open; nothing on the worker side closes it and there is no
  close-on-exit. The orchestrator's worker watch tick closes the pane only when
  the lane is idle or done, `workers/<id>/reported` is strictly newer than the
  rest transition, and neither `paused.json` nor the lane's parked brief
  exists; a missing report leaves the lane open. The close writes
  `workers/<id>/closed` before the pane-close RPC, so the next tick consumes it
  instead of reporting a vanished pane. One lane stays one long-lived session.
- Pause: the orchestrator's `factory_pause` tool atomically writes
  `~/.local/state/agents/paused.json`, and `factory_resume` removes it. Both are
  registered only in `init.lua`'s orchestrator branch, so a worker cannot hold
  them and stop the factory; there is no `agents-pause` binary. Existence alone
  is authoritative (the body is diagnostic), a second pause leaves the bytes
  untouched, and nothing clears the marker on reload or reboot, so the pause
  survives both until resume. While it exists, `agents-dispatch` refuses new
  lanes naming the marker, and housekeeping sends no digest. The human drives
  both tools by talking to the orchestrator; Ctrl+C on the orchestrator is the
  escape hatch if the session is wedged.
- Drain: pausing with drain waits for each live lane's `TurnEnd`, bounded at 10
  minutes, then commits that lane's uncommitted work as
  `wip(<slug>): parked at EOD` on the lane branch without running the gate,
  writes a parked brief, and only then closes the lane's confirmed pane;
  processes whose cwd is in the worktree are reaped. The orchestrator's and the
  human's panes are never touched. A lane whose pane is already gone gets no
  brief: it is reaped and reported so collect can still reach a verdict.
- Parked brief: `~/.local/state/agents/parked/<slug>.json` names the lane's
  worktree, branch, HEAD, the files the wip commit touched, and the next step.
  `agents-collect` skips a lane that has a brief, and `agents-session` retires
  the brief when the human reopens that lane.
- Resume: `factory_resume` removes the marker, lists the parked briefs, and
  spawns them oldest-first up to `MAKI_LANE_CAP` (5), reusing each lane's
  `.worktrees/<slug>` and branch with the brief's next step as the goal; the
  rest stay parked and listed.
- No resurrect: `agents-dispatch` writes no Zellij resurrect command, and the
  Zellij config keeps `session_serialization false` (pinned by a statics test),
  so nothing revives a lane behind the marker.
- Collect: `agents-collect` subscribes to this host session's `pane_exited`
  events, matches the pane against the dispatch mappings, and runs
  `agents-run collect` once per task, skipping a task that already has a
  verdict. When a close marker makes the verdict `closed`, it also deletes
  `workers/<id>.json`, the lane's `sid-map.json` entry and its presence record,
  so the next dispatch starts clean.
  `desktop/.config/systemd/user/agents-collect.service` keeps it running;
  without it a finished run's verdict is only collected by running
  `agents-run collect` by hand.
- Sessions that predate a dispatch belong to the human: the orchestrator closes
  only panes it spawned, and a close never deletes a transcript.

Run the inbox and runtime specs with `mise run test agents-inbox` and
`mise run test agents-runtime`.

## Tool surface

The zellij and doc tools (`session_info`, `pane_*`, `attention_list`, `tab_*`,
`run_collect`, and `doc_*`) live in `lua/agents_tools.lua`, and `init.lua`
registers them for every session. They are Lua tools, so `/reload` applies an
edited name, description, schema, or handler to the running process; no MCP
server sits between maki and the tool.

The same capabilities remain in `agents-mcp` for Claude Code. The checked-in
parity fixture (`tests/lua/fixtures/agents_read_tools.lua`, generated by
`tests/agents-mcp/read_tools_fixture.py`) pins the Lua names, descriptions, and
schemas to that server's `TOOLS` table.

State that must survive `/reload` lives under
`~/.local/state/agents/tool-state/`: `spawned/<pane-id>` marks panes this
surface spawned for the close and rename ownership guard, while the doc helper
keeps `docs/`, `writes/`, and `tmp/`. The spawn budget is per process and resets
on `/reload`; it is a safety valve, not a contract.

Before the first maki start after the migration, the old `agents__*` tools may
still be registered beside the Lua ones; the `tool.*.input` layer in `init.lua`
denies them and names the replacement. A restart, not `/reload`, drops that
registration: `/reload` re-runs Lua but cannot remove a server maki already
started. The maki MCP config is gone, so no maki config names the agents server.

## Rollback

Agent sessions: remove the presence setup and the inbox drainer from `init.lua`
first, then delete `lua/presence.lua` and `lua/inbox.lua`; a drainer left
running against a module that is gone warns on every 2s tick. Stop and remove
`agents-collect.service` while you are there: it would keep collecting runs
whose dispatch mappings nothing writes any more. Records, queued messages, and
mappings under `~/.local/state/agents` are inert once both are out of
`init.lua`; delete them afterwards, not before.
