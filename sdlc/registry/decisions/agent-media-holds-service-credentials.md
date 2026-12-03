+++
id = "decision:agent-media-holds-service-credentials"
title = "One agent-media sidecar holds the Immich key and mail credential; the offline agent gets MCP tools, not secrets"
status = "proposed"
scope = [
  "homelab-platform:apps/agent_media/",
  "homelab-platform:hosts/server/units/quadlet/agent-media.container",
  "homelab-platform:hosts/server/units/quadlet/agent-local.container",
]
+++
## Context

The personal agent runs with no default route by design, yet Immich, mail and
calendar are private data that must stay on that side. The general agent has
egress, so moving the capability there moves the data and the exposure. A key
seeded into the agent's home is readable by a prompt-injected `exec`.

## Decision

One `agent-media` sidecar joins `agent-local.network`, `immich.network` and
`agent-collect.network`. It is the only holder of the Immich API key and the
Stalwart app password, and it exposes typed MCP tools (`immich_album_*`,
`mail_folder_*`, `mail_sieve_*`, `calendar_*`). The agent container holds no
credential and still has no egress.

## Consequences

- Prompt injection can call a tool but cannot read a secret.
- The sidecar becomes the only egress path out of the personal plane; it never
  joins `agent-general.network`.
- A sidecar outage is a tools outage, not a fallback to direct access.
- Two credentials live in one process; revoking either is independent.

## Alternatives considered

- A CLI in the agent image with the key in its home: the key becomes readable
  inside the agent.
- A host-side systemd service: same shape, credential outside the container
  boundary.
- Giving the local agent egress: contradicts its unit comment and the reason the
  personal plane is offline.
