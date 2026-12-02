#!/usr/bin/env python3
"""File-based SDLC registry: markdown with TOML frontmatter, derived as a graph.

The prose files are the system of record; the graph is a pure value that a
renderer or a gate consumes without touching the registry. Reachability runs
against a throwaway SQLite database, so "which tasks block this one" and "is
this graph cyclic" are recursive CTEs instead of hand-rolled traversals.
"""

import hashlib
import os
import sqlite3
import tempfile
import tomllib
from contextlib import contextmanager
from dataclasses import dataclass, replace

FENCE = "+++"
ERROR = "error"
WARNING = "warning"
BLOCKED_BY = "blocked_by"
BELONGS_TO = "belongs_to"
PINS = "pins"
INVARIANT_STATUS = "n/a"

SCHEMA = """
CREATE TABLE nodes (id TEXT PRIMARY KEY, kind TEXT NOT NULL, status TEXT NOT NULL);
CREATE TABLE edges (src TEXT NOT NULL, dst TEXT NOT NULL, kind TEXT NOT NULL);
"""

# Transitive closure over blocked-by edges; the anchor is the edge set, so
# (start, node) pairs are the dependencies only, never a node's own identity.
CLOSURE = """
WITH RECURSIVE closure(start, node) AS (
    SELECT src, dst FROM edges WHERE kind = 'blocked_by'
    UNION
    SELECT closure.start, edges.dst
      FROM closure JOIN edges ON edges.src = closure.node
     WHERE edges.kind = 'blocked_by'
)
SELECT start, node FROM closure
"""
# The closure is the only traversal the cycle check needs: two nodes sit in the
# same cycle exactly when each reaches the other, so the SCCs fall out of these
# rows without enumerating a single path.


@dataclass(frozen=True)
class Node:
    id: str
    kind: str
    title: str
    status: str
    path: str


@dataclass(frozen=True)
class Edge:
    src: str
    dst: str
    kind: str
    expect: str | None
    # What the pinned body hashed to when the graph was loaded; a renderer
    # compares it with `expect` instead of reading the registry itself.
    actual: str | None = None


@dataclass(frozen=True)
class Graph:
    root: str
    nodes: dict[str, Node]
    edges: tuple[Edge, ...]


@dataclass(frozen=True)
class Finding:
    code: str
    level: str
    message: str
    path: str


@dataclass(frozen=True)
class Scan:
    """What parsing produced, including the files it had to reject."""

    nodes: dict[str, Node]
    edges: tuple[Edge, ...]
    findings: tuple[Finding, ...]


class FrontmatterError(Exception):
    pass


def split_frontmatter(text):
    """Return (frontmatter table, body); raise FrontmatterError when unfenced."""
    lines = text.splitlines()
    if not lines or lines[0].strip() != FENCE:
        raise FrontmatterError("missing the %s fence on line 1" % FENCE)
    end = next((index for index in range(1, len(lines)) if lines[index].strip() == FENCE), None)
    if end is None:
        raise FrontmatterError("unterminated %s fence" % FENCE)
    try:
        data = tomllib.loads("\n".join(lines[1:end]))
    except tomllib.TOMLDecodeError as exc:
        raise FrontmatterError(str(exc))
    return data, "\n".join(lines[end + 1:]).strip("\n")


def _names(directory):
    """Entry names in a directory, empty when it is missing or is not a directory."""
    try:
        return sorted(name for name in os.listdir(directory) if not name.startswith("."))
    except (FileNotFoundError, NotADirectoryError):
        return []


def sources(root):
    """Every file the layout claims, as (kind, absolute path), in a stable order."""
    found = []
    features = os.path.join(root, "features")
    for slug in _names(features):
        found.append(("feature", os.path.join(features, slug, "feature.md")))
        tasks = os.path.join(features, slug, "tasks")
        found.extend(("task", os.path.join(tasks, name)) for name in _names(tasks) if name.endswith(".md"))
    invariants = os.path.join(root, "invariants")
    found.extend(
        ("invariant", os.path.join(invariants, name))
        for name in _names(invariants)
        if name.endswith(".md")
    )
    return [(kind, path) for kind, path in found if os.path.isfile(path)]


def _text(value):
    return isinstance(value, str) and bool(value.strip())


def _strings(value):
    """A usable list of id references; anything else yields nothing."""
    return [item for item in value if _text(item)] if isinstance(value, list) else []


def _node(kind, data, path):
    """Build a node from one frontmatter table, plus every problem in that table.

    Only a missing id, title, status, or wrong-shaped table keeps the node from
    existing. A bad entry inside `blocked_by` is reported by index while the
    entries that do name an id still become edges.
    """
    fatal = []
    if not _text(data.get("id")):
        fatal.append("id must be a non-empty string")
    if not _text(data.get("title")):
        fatal.append("title must be a non-empty string")
    if kind in ("feature", "task") and not _text(data.get("status")):
        fatal.append("status must be a non-empty string")
    if kind == "task" and "feature" in data and not _text(data.get("feature")):
        fatal.append("feature must be a non-empty string")
    if kind == "task" and "blocked_by" in data and not isinstance(data.get("blocked_by"), list):
        fatal.append("blocked_by must be a list of ids")
    if kind == "feature" and "invariants" in data and not isinstance(data.get("invariants"), dict):
        fatal.append("invariants must be a table of id = sha")
    problems = list(fatal)
    if kind == "task" and isinstance(data.get("blocked_by"), list):
        problems.extend(
            "blocked_by[%d] must be a non-empty string" % index
            for index, entry in enumerate(data["blocked_by"])
            if not _text(entry)
        )
    if fatal:
        return None, problems
    status = data["status"] if kind in ("feature", "task") else INVARIANT_STATUS
    return Node(data["id"], kind, data["title"], status, path), problems


def _edges(node, data):
    """The edges one node declares: task blockers and parent, feature pins."""
    edges = []
    if node.kind == "task":
        if _text(data.get("feature")):
            edges.append(Edge(node.id, data["feature"], BELONGS_TO, None))
        edges.extend(Edge(node.id, ref, BLOCKED_BY, None) for ref in _strings(data.get("blocked_by")))
    if node.kind == "feature":
        for ref, sha in (data.get("invariants") or {}).items():
            edges.append(Edge(node.id, ref, PINS, sha if _text(sha) else None))
    return edges


def scan(root):
    """Parse the registry, collecting structural findings instead of raising."""
    nodes = {}
    edges = []
    findings = []

    def report(code, level, message, path):
        findings.append(Finding(code, level, message, path))

    for kind, source in sources(root):
        path = os.path.relpath(source, root)
        try:
            with open(source, encoding="utf-8") as handle:
                data, _ = split_frontmatter(handle.read())
        except (OSError, UnicodeDecodeError, FrontmatterError) as exc:
            report("bad-frontmatter", ERROR, str(exc), path)
            continue
        node, problems = _node(kind, data, path)
        for problem in problems:
            report("bad-frontmatter", ERROR, problem, path)
        if node is None:
            continue
        if node.id in nodes:
            report(
                "duplicate-id",
                ERROR,
                "%s is already declared by %s" % (node.id, nodes[node.id].path),
                path,
            )
            continue
        nodes[node.id] = node
        edges.extend(_edges(node, data))

    for edge in edges:
        if edge.dst in nodes:
            continue
        owner = nodes.get(edge.src)
        report(
            "dangling-ref",
            ERROR,
            "%s %s %s, which is not in the registry" % (edge.src, edge.kind, edge.dst),
            owner.path if owner else "",
        )

    for edge in edges:
        declared = nodes.get(edge.dst)
        if edge.kind == BELONGS_TO and declared is not None and declared.kind != "feature":
            owner = nodes.get(edge.src)
            report(
                "bad-parent",
                ERROR,
                "%s belongs to %s, which is a %s, not a feature"
                % (edge.src, edge.dst, declared.kind),
                owner.path if owner else "",
            )

    parents = {edge.src for edge in edges if edge.kind == BELONGS_TO}
    for node in nodes.values():
        if node.kind == "task" and node.id not in parents:
            report("orphan-task", WARNING, "%s belongs to no feature" % node.id, node.path)

    return Scan(nodes, tuple(edges), tuple(findings))


def load(root):
    """Parse the registry into a graph. Rejected files are `check`'s findings.

    Each pin carries the content address of the body it pins, so a renderer can
    tell drift from a stale expectation without touching the registry again.
    """
    parsed = scan(root)
    edges = tuple(_with_actual(edge, parsed.nodes, root) for edge in parsed.edges)
    return Graph(root, parsed.nodes, edges)


def _with_actual(edge, nodes, root):
    """The edge itself, except a pin, which gains the pinned body's address."""
    if edge.kind != PINS:
        return edge
    pinned = nodes.get(edge.dst)
    if pinned is None or pinned.kind != "invariant":
        return edge
    try:
        return replace(edge, actual=invariant_sha(root, pinned.path))
    except OSError:
        return edge


def blob_sha(data):
    """Git's blob address for `data`: the object header plus the bytes."""
    return hashlib.sha1(b"blob %d\0" % len(data) + data).hexdigest()


def invariant_sha(root, path):
    """An invariant's content address: the git blob sha of its bytes."""
    with open(os.path.join(root, path), "rb") as handle:
        return blob_sha(handle.read())


@contextmanager
def derived(graph):
    """A throwaway SQLite mirror of the graph; the file is removed on exit."""
    handle, db = tempfile.mkstemp(prefix="sdlc-graph-", suffix=".db")
    os.close(handle)
    conn = sqlite3.connect(db)
    try:
        conn.executescript(SCHEMA)
        conn.executemany(
            "INSERT OR IGNORE INTO nodes (id, kind, status) VALUES (?, ?, ?)",
            [(node.id, node.kind, node.status) for node in graph.nodes.values()],
        )
        conn.executemany(
            "INSERT INTO edges (src, dst, kind) VALUES (?, ?, ?)",
            [(edge.src, edge.dst, edge.kind) for edge in graph.edges],
        )
        conn.commit()
        yield conn
    finally:
        conn.close()
        if os.path.exists(db):
            os.unlink(db)


def transitive_blockers(graph, node_id):
    """Every node reachable from `node_id` along blocked-by edges, sorted."""
    with derived(graph) as conn:
        rows = conn.execute(CLOSURE + " WHERE start = ?", (node_id,)).fetchall()
    return tuple(sorted({node for _, node in rows}))


def _cycle_findings(conn, graph):
    """One finding per strongly connected set of blocked-by nodes.

    Mutual reachability is the SCC relation, so the closure rows alone decide
    every cycle and no cycle can hide behind another one's shortest path. A
    node that reaches itself is a component of one, i.e. a self-loop.
    """
    reached = {}
    for start, node in conn.execute(CLOSURE):
        reached.setdefault(start, set()).add(node)
    components = {
        frozenset(
            node
            for node in reached.get(start, set()) | {start}
            if node == start or start in reached.get(node, set())
        )
        for start in reached
    }
    findings = []
    for members in sorted(components, key=sorted):
        only = next(iter(members)) if len(members) == 1 else None
        if only is not None and only not in reached.get(only, set()):
            continue
        ordered = sorted(members)
        owner = graph.nodes.get(ordered[0])
        findings.append(
            Finding(
                "cycle",
                ERROR,
                "%s cycle: %s" % (BLOCKED_BY, ", ".join(ordered)),
                owner.path if owner else "",
            )
        )
    return findings


def _drift_findings(graph, root):
    """Compare each pin against the invariant body it claims to freeze."""
    findings = []
    for edge in graph.edges:
        if edge.kind != PINS:
            continue
        pinned = graph.nodes.get(edge.dst)
        owner = graph.nodes.get(edge.src)
        path = owner.path if owner else ""
        if pinned is None:
            continue
        if pinned.kind != "invariant":
            findings.append(
                Finding(
                    "dangling-ref",
                    ERROR,
                    "%s pins %s, which is a %s, not an invariant"
                    % (edge.src, edge.dst, pinned.kind),
                    path,
                )
            )
            continue
        # Re-read the body: `check` is the gate over what is on disk right now,
        # while a render reports the graph it was handed.
        try:
            actual = invariant_sha(root, pinned.path)
        except OSError:
            continue
        if actual != edge.expect:
            findings.append(
                Finding(
                    "invariant-drift",
                    ERROR,
                    "%s pins %s at %s but the body hashes to %s"
                    % (edge.src, edge.dst, edge.expect or "-", actual),
                    path,
                )
            )
    return findings


def _empty_finding(root):
    """A gate over nothing proves nothing, so an empty registry is an error."""
    if not os.path.isdir(root):
        return Finding("empty-registry", ERROR, "%s is not a directory" % root, root)
    return Finding("empty-registry", ERROR, "no nodes found under %s" % root, root)


def check(graph, root):
    """All findings for a graph. Parsing findings ride along because the Graph is pure data."""
    findings = list(scan(root).findings)
    if not graph.nodes:
        findings.append(_empty_finding(root))
    findings.extend(_drift_findings(graph, root))
    with derived(graph) as conn:
        findings.extend(_cycle_findings(conn, graph))
    return sorted(findings, key=lambda finding: (finding.path, finding.code, finding.message))
