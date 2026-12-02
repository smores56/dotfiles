+++
id = "task:graph-check"
title = "The check gate"
status = "todo"
feature = "feature:owned-visual-sdlc"
blocked_by = ["task:renderer"]
+++
Parse the registry into a graph, then report duplicate ids, dangling refs,
orphan tasks, malformed frontmatter, blocked-by cycles, and invariant drift.
Reachability runs in a throwaway SQLite database so the queries are recursive
CTEs rather than loops. `sdlc check` exits non-zero on any error finding.
