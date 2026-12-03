+++
id = "decision:agent-owns-the-active-sieve-script"
title = "The agent owns the active Sieve main script and the human owns human-rules"
status = "proposed"
scope = ["homelab-platform:apps/agent_media/"]
+++
## Context

Stalwart stores several user scripts but runs only the active one. The active
script may `include` the others. The generated `managed` script carries vacation,
mail rules and blocked/safe senders, and enabling vacation makes `managed` active
unless the active script already includes it.

## Decision

The account's active script is `main`, containing only
`include "managed"; include "human-rules"; include "agent-rules";`.
The agent writes `main` and `agent-rules`; it never edits `managed` or
`human-rules`, which the human owns. Setup creates all three names together,
because including a missing script fails compilation.

## Consequences

- The agent's rules run even when vacation is enabled, because `main` includes
  `managed`.
- Human edits go to `human-rules` and cannot be overwritten by the agent.
- A bad `main` upload is refused by `CHECKSCRIPT`/`PUTSCRIPT`, so it cannot stop
  filtering silently.
- The human needs a client or path that targets `human-rules`, not the active
  script.

## Alternatives considered

- Agent owns only `agent-rules`: vacation flips activation to `managed` and the
  agent's rules stop.
- Edit `managed`: it is generated and read-only.
- Thunderbird profile filters: client-side, invisible to other clients, and the
  profile is not on the sidecar's host.
