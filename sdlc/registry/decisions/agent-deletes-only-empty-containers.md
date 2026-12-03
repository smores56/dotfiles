+++
id = "decision:agent-deletes-only-empty-containers"
title = "The agent may rewrite folder and calendar structure but deletes only empty containers and never system or default ones"
status = "proposed"
scope = ["homelab-platform:apps/agent_media/"]
+++
## Context

The agent gets full structural control of the mail folders and calendars it
manages. IMAP `DELETE` on a non-empty mailbox can take the messages with it, and
deleting a calendar takes its events. Those are the two irreversible actions in
an otherwise reversible tool.

## Decision

The agent may create, rename and move any non-system folder and any calendar.
It may delete a folder or calendar only when it is empty, and never a protected
container: `INBOX`, `Sent`, `Drafts`, `Trash`, `Junk`, `Archive`, or a default
calendar. A refused delete is reported with the reason, not retried blind.

## Consequences

- No single tool call destroys mail or events; emptying is an explicit move
  first.
- The boundary is a container-level guard, not a per-message policy; the agent
  can still move messages as a filter action.
- Protected names are a fixed list in the tool, so a human rename of a system
  folder does not silently widen the guard.

## Alternatives considered

- Full delete with a holding folder: more capable, more moving parts.
- Delete only containers the agent created: needs a durable ownership record
  that can drift.
- Outright delete: irreversible and unbounded.
