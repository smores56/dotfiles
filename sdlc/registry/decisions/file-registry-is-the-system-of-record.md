+++
id = "decision:file-registry-is-the-system-of-record"
title = "The file registry is the system of record"
status = "accepted"
feature = "feature:owned-visual-sdlc"
evidence = [ { repo = "dotfiles", path = "sdlc/sdlc_graph.py", sha = "1c53698c45d7861765e5980328e725a7da9688f4" } ]
+++
## Context

Issues were the only registry, so the shape of the work was visible only through
`gh`, and mermaid renders client-side, so no terminal could ever show it.

## Decision

Features, tasks, invariants, and decisions are markdown files with TOML
frontmatter under `sdlc/registry/`, parsed by `sdlc_graph` into one graph.
GitHub Issues stay the work ledger for ticketed repos; the file registry is
where the structure lives.

## Consequences

- The gate is hermetic: it reads only the registry.
- Rendering and checking share one parser, so a view cannot disagree with a
  verdict.
- GitHub cannot render the graph; the terminal can.

## Alternatives

- GitHub Issues as the store: rejected; mermaid is client-side only.
- Repo-local ADRs: kept for employer repos, but the personal graph is central.
