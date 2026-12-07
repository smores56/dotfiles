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
- Dispatch: `agents-dispatch` opens each worker as a stacked pane in the
  orchestrator's tab, named after the slug and running `agents-worker <id>`;
  the tab comes from the orchestrator's session record, so a dispatch from a
  mail or scratch tab cannot leave an unwatched lane (no record means no tab
  to target, and the pane follows the caller);
  `~/.local/state/agents/workers/<id>.json` records `{run, task, tab, name,
  pane}`. The `agents-orchestrator` launcher generates the one id into
  `~/.local/state/maki/orchestrator.id` and resumes it thereafter;
  `agents-focus-orchestrator` (desktop `Mod+A`, macOS `Cmd+Ctrl+A`, in-session
  `Ctrl Alt a`) focuses or launches it and stacks the other panes under it.
- Completion: a lane finishes by sending its report with `send_message`; the
  worker never closes its own pane and there is no close-on-exit. Lanes are
  one-shot: when a lane sits idle or done for five watch ticks, the grace that
  lets the orchestrator message a lane between turns, the watch writes
  `workers/<id>/closed`, queues one inbox message naming the lane, whether it
  reported, and `agents-session <id>`, then closes the pane. It watches, reports
  on, and closes only panes in the orchestrator's tab: a pane the human opened
  elsewhere is never a lane, whatever a stale record says. It never closes a
  lane with a parked brief or a `closed` marker, the orchestrator's own pane, or
  a lane waiting on the human; a paused factory closes nothing. Without the
  orchestrator's tab in `list-panes` it logs once and watches nothing. The
  marker is written before the pane-close RPC, so the next tick consumes it and
  reports no vanished pane.
  One lane stays one long-lived session.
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

## Factory policy

Decided 2026-12-07. These are the operating rules the orchestrator follows; the
machinery that enforces each one is named beside it, and a rule with no
enforcement is instructions only.

- **Supply.** Approved registry work comes first, including the approved
  homelab-platform features. When nothing is approved, the orchestrator may take
  maintenance it can name from evidence — dead code, missing or flaky tests, doc
  drift, stale pins, log noise, `ai-sdlc-state` upkeep — and nothing that widens
  product or host scope. Enforced by the orchestrator; nothing in the state tree
  distinguishes a maintenance brief.
- **Homelab WIP.** At most three unmerged homelab-platform PRs. Past that, lanes
  work the stack (red checks, rebases, splits, review threads) instead of opening
  more, so the review queue stays finite. Not enforced by any check today.
- **Stack authority.** A lane may rewrite any PR in the stack, not only its own.
  Rewrites use `--force-with-lease` and record the pre-rewrite head SHA in the
  report; a branch the human pushed within the hour is reported before it is
  touched, and nothing is ever merged by the factory.
- **Pick order.** The approved feature that unblocks the most other work first,
  then the oldest approved one, so leaves stop outrunning their parents.
- **Digest.** The digest is a dead-man's switch, not a board snapshot: it speaks
  when no lane has been Working for 15 minutes while approved work exists, at
  most every 30 minutes, and says once that the factory is parked when the queue
  is empty. Silence therefore means busy or parked, never stalled. Today
  `housekeeping.lua` still speaks the whole board; changing it is issue #1461.
- **Ready means.** Before calling a PR ready for the human: the repo gate exits 0
  in the worktree, the final diff passed an adversarial review, and every claim
  in the PR body names a command that ran, with its exit code. Anything not
  verified is listed as unverified.
- **Close and scope.** The watch closes a lane that rests past the grace, only
  panes in the orchestrator's tab count as lanes, and a pane the human opened
  elsewhere is never watched or closed (`worker_watch.lua`, `housekeeping.lua`).

## Rollback

Agent sessions: remove the presence setup and the inbox drainer from `init.lua`
first, then delete `lua/presence.lua` and `lua/inbox.lua`; a drainer left
running against a module that is gone warns on every 2s tick. Stop and remove
`agents-collect.service` while you are there: it would keep collecting runs
whose dispatch mappings nothing writes any more. Records, queued messages, and
mappings under `~/.local/state/agents` are inert once both are out of
`init.lua`; delete them afterwards, not before.
