+++
id = "task:renderer"
title = "The graph renderer"
status = "in-progress"
feature = "feature:owned-visual-sdlc"
+++
One renderer module reads the parsed graph: mermaid for a readable diagram and
ascii for a terminal, both fed by `sdlc_graph.load`. Rendering never re-reads
the registry, so a render cannot disagree with what `sdlc check` gated.
