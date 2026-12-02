+++
id = "feature:owned-visual-sdlc"
title = "Owned visual SDLC"
status = "in-progress"
repos = ["dotfiles"]
invariants = { "inv:content-addressed-claims" = "7e3cdcd9d4f369830fad0785d122dfbce8cecd1b" }
+++
## Problem

The registry is GitHub Issues, so the shape of the work is only visible through
`gh`. A graph you cannot read in place is a graph nobody checks.

## Design

The registry becomes files: markdown with TOML frontmatter, one feature
directory of tasks, one directory of invariants. `sdlc graph` renders it and
`sdlc check` gates it, both from the same parsed graph.

Decision: `decision:file-registry-is-the-system-of-record`,
`decision:one-graph-feeds-render-and-gate`.
