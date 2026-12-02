"""File-registry graph and `sdlc check` tests over throwaway registry roots."""

import os
import shutil
import subprocess
import tempfile
import unittest

from support import run_cli

import sdlc_graph


def invariant_md(slug, body="Claim body.\n"):
    return '+++\nid = "inv:%s"\ntitle = "Claim"\n+++\n%s' % (slug, body)


def feature_md(slug, pins=(), status="in-progress"):
    lines = [
        "+++",
        'id = "feature:%s"' % slug,
        'title = "A feature"',
        'status = "%s"' % status,
    ]
    if pins:
        lines.append(
            "invariants = { %s }"
            % ", ".join('"%s" = "%s"' % (ref, sha) for ref, sha in pins)
        )
    lines.append("+++")
    return "\n".join(lines) + "\nprose\n"


def task_md(slug, feature="feature:owned", blocked_by=(), status="todo"):
    lines = [
        "+++",
        'id = "task:%s"' % slug,
        'title = "A task"',
        'status = "%s"' % status,
    ]
    if feature:
        lines.append('feature = "%s"' % feature)
    if blocked_by:
        lines.append("blocked_by = [%s]" % ", ".join('"%s"' % ref for ref in blocked_by))
    lines.append("+++")
    return "\n".join(lines) + "\nprose\n"


def decision_md(slug, status="accepted", supersedes=(), feature=None):
    lines = [
        "+++",
        'id = "decision:%s"' % slug,
        'title = "A decision"',
        'status = "%s"' % status,
    ]
    if feature:
        lines.append('feature = "%s"' % feature)
    if supersedes:
        lines.append("supersedes = [%s]" % ", ".join('"%s"' % ref for ref in supersedes))
    lines.append("+++")
    return "\n".join(lines) + "\nprose\n"


def detailed_decision_md(
    slug, status="accepted", feature=None, supersedes=(), scope=(), evidence=()
):
    """A decision with every optional key step 4 reads, in the §4.1 order."""
    lines = [
        "+++",
        'id = "decision:%s"' % slug,
        'title = "A decision"',
        'status = "%s"' % status,
    ]
    if feature:
        lines.append('feature = "%s"' % feature)
    if supersedes:
        lines.append("supersedes = [%s]" % ", ".join('"%s"' % ref for ref in supersedes))
    if scope:
        lines.append("scope = [%s]" % ", ".join('"%s"' % glob for glob in scope))
    if evidence:
        lines.append(
            "evidence = [ %s ]"
            % ", ".join('{ path = "%s", sha = "%s" }' % (rel, sha) for rel, sha in evidence)
        )
    lines.append("+++")
    return "\n".join(lines) + "\nprose\n"


def evidence_decision_md(rel, sha, status="accepted", repo=None, slug="pinned"):
    entry = '{ path = "%s", sha = "%s" }' % (rel, sha)
    if repo:
        entry = '{ repo = "%s", %s' % (repo, entry[2:])
    return (
        '+++\nid = "decision:%s"\ntitle = "Pinned"\nstatus = "%s"\n'
        "evidence = [ %s ]\n+++\nprose\n" % (slug, status, entry)
    )


class RegistryTest(unittest.TestCase):
    """A throwaway registry root, plus the writers that lay one out."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = self.tmp.name

    def write(self, relative, text):
        path = os.path.join(self.root, relative)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as handle:
            handle.write(text)
        return relative

    def add_invariant(self, slug="claims", body="Claim body.\n"):
        relative = self.write("invariants/%s.md" % slug, invariant_md(slug, body))
        return relative, sdlc_graph.invariant_sha(self.root, relative)

    def add_feature(self, slug="owned", pins=(), status="in-progress"):
        return self.write("features/%s/feature.md" % slug, feature_md(slug, pins, status))

    def add_task(self, slug, feature="feature:owned", blocked_by=(), status="todo"):
        return self.write(
            "features/owned/tasks/%s.md" % slug, task_md(slug, feature, blocked_by, status)
        )

    def add_decision(self, slug, status="accepted", supersedes=(), feature=None):
        return self.write(
            "decisions/%s.md" % slug, decision_md(slug, status, supersedes, feature)
        )

    def parse(self):
        graph = sdlc_graph.load(self.root)
        return graph, sdlc_graph.check(graph, self.root)


class LoadTest(RegistryTest):
    def test_parses_nodes_edges_and_pins(self):
        invariant, sha = self.add_invariant()
        self.add_feature(pins=[("inv:claims", sha)])
        self.add_task("renderer")
        self.add_task("graph-check", blocked_by=["task:renderer"])

        graph = sdlc_graph.load(self.root)

        self.assertEqual(
            sorted(graph.nodes),
            ["feature:owned", "inv:claims", "task:graph-check", "task:renderer"],
        )
        pinned = graph.nodes["inv:claims"]
        self.assertEqual(
            (pinned.kind, pinned.status, pinned.path), ("invariant", "n/a", invariant)
        )
        self.assertEqual(graph.nodes["task:renderer"].status, "todo")
        self.assertEqual(graph.nodes["feature:owned"].status, "in-progress")
        self.assertEqual(
            graph.nodes["task:graph-check"].path, "features/owned/tasks/graph-check.md"
        )
        edges = {(edge.src, edge.dst, edge.kind, edge.expect) for edge in graph.edges}
        self.assertEqual(
            edges,
            {
                ("feature:owned", "inv:claims", "pins", sha),
                ("task:renderer", "feature:owned", "belongs_to", None),
                ("task:graph-check", "feature:owned", "belongs_to", None),
                ("task:graph-check", "task:renderer", "blocked_by", None),
            },
        )

    def test_clean_registry_has_no_findings(self):
        _, sha = self.add_invariant()
        self.add_feature(pins=[("inv:claims", sha)])
        self.add_task("renderer")
        _, findings = self.parse()
        self.assertEqual(findings, [])

    def test_sha_is_the_git_blob_address(self):
        # Pinning and checking share this one function, so it has to be git's own
        # address; `printf 'x\n' | git hash-object --stdin` gives this constant.
        self.assertEqual(sdlc_graph.blob_sha(b"x\n"), "587be6b4c3f93f93c489c0111bba5596147a26cb")

    @unittest.skipUnless(shutil.which("git"), "git is not installed")
    def test_invariant_sha_matches_git_hash_object_without_filters(self):
        relative = self.write("invariants/claims.md", invariant_md("claims"))
        expected = subprocess.run(
            ["git", "hash-object", "--no-filters", os.path.join(self.root, relative)],
            capture_output=True,
            text=True,
            check=True,
        ).stdout.strip()
        self.assertEqual(sdlc_graph.invariant_sha(self.root, relative), expected)

    def test_each_pin_carries_the_address_load_computed(self):
        relative, sha = self.add_invariant()
        self.add_feature(pins=[("inv:claims", sha)])
        graph = sdlc_graph.load(self.root)
        pins = [edge for edge in graph.edges if edge.kind == sdlc_graph.PINS]
        self.assertEqual([(edge.expect, edge.actual) for edge in pins], [(sha, sha)])

        self.write(relative, invariant_md("claims", body="Edited.\n"))
        edited = sdlc_graph.load(self.root)
        pins = [edge for edge in edited.edges if edge.kind == sdlc_graph.PINS]
        self.assertNotEqual(pins[0].actual, pins[0].expect)
        self.assertEqual(pins[0].actual, sdlc_graph.invariant_sha(self.root, relative))

    def test_transitive_blockers_follow_the_closure(self):
        self.add_feature()
        self.add_task("a", blocked_by=["task:b"])
        self.add_task("b", blocked_by=["task:c"])
        self.add_task("c")

        graph = sdlc_graph.load(self.root)

        self.assertEqual(
            sdlc_graph.transitive_blockers(graph, "task:a"), ("task:b", "task:c")
        )
        self.assertEqual(sdlc_graph.transitive_blockers(graph, "task:c"), ())


class CheckTest(RegistryTest):
    def test_dangling_ref_is_an_error(self):
        self.add_feature()
        self.add_task("graph-check", blocked_by=["task:missing"])
        _, findings = self.parse()
        self.assertEqual([(item.code, item.level) for item in findings], [("dangling-ref", "error")])
        self.assertIn("task:missing", findings[0].message)
        self.assertEqual(findings[0].path, "features/owned/tasks/graph-check.md")

    def test_pin_to_a_missing_invariant_is_dangling(self):
        self.add_feature(pins=[("inv:missing", "0" * 40)])
        _, findings = self.parse()
        self.assertEqual([(item.code, item.level) for item in findings], [("dangling-ref", "error")])
        self.assertIn("inv:missing", findings[0].message)

    def test_task_without_a_feature_is_a_warning(self):
        self.write("features/owned/tasks/lone.md", task_md("lone", feature=None))
        _, findings = self.parse()
        self.assertEqual([(item.code, item.level) for item in findings], [("orphan-task", "warning")])
        self.assertEqual(findings[0].path, "features/owned/tasks/lone.md")

    def test_cycle_is_reported_once_per_cycle(self):
        self.add_feature()
        self.add_task("a", blocked_by=["task:b"])
        self.add_task("b", blocked_by=["task:a"])
        self.add_task("c")
        _, findings = self.parse()
        cycles = [item for item in findings if item.code == "cycle"]
        self.assertEqual(len(cycles), 1)
        self.assertEqual(cycles[0].level, "error")
        self.assertIn("task:a", cycles[0].message)
        self.assertIn("task:b", cycles[0].message)

    def test_self_blocked_task_is_a_cycle(self):
        self.add_feature()
        self.add_task("a", blocked_by=["task:a"])
        _, findings = self.parse()
        self.assertEqual([item.code for item in findings], ["cycle"])
        self.assertIn("task:a", findings[0].message)

    def test_invariant_drift_after_the_body_changes(self):
        relative, sha = self.add_invariant()
        self.add_feature(pins=[("inv:claims", sha)])
        graph = sdlc_graph.load(self.root)
        self.assertEqual(sdlc_graph.check(graph, self.root), [])

        self.write(relative, invariant_md("claims", body="Claim body, edited.\n"))

        findings = sdlc_graph.check(graph, self.root)
        self.assertEqual([item.code for item in findings], ["invariant-drift"])
        self.assertIn(sha, findings[0].message)
        self.assertEqual(findings[0].path, "features/owned/feature.md")

    def test_duplicate_id_names_the_first_file(self):
        self.add_feature()
        self.add_task("one")
        self.write("features/owned/tasks/two.md", task_md("one"))
        _, findings = self.parse()
        self.assertEqual(
            [(item.code, item.path) for item in findings],
            [("duplicate-id", "features/owned/tasks/two.md")],
        )
        self.assertIn("tasks/one.md", findings[0].message)

    def test_bad_toml_is_a_finding_not_a_crash(self):
        self.add_feature()
        self.write("invariants/broken.md", '+++\nid = "inv:broken"\ntitle = \n+++\n')
        graph, findings = self.parse()
        self.assertIn("feature:owned", graph.nodes)
        self.assertEqual([(item.code, item.level) for item in findings], [("bad-frontmatter", "error")])
        self.assertEqual(findings[0].path, "invariants/broken.md")

    def test_unfenced_file_is_a_finding(self):
        self.add_feature()
        self.write("invariants/plain.md", "just prose\n")
        _, findings = self.parse()
        self.assertEqual([item.code for item in findings], ["bad-frontmatter"])
        self.assertIn("fence", findings[0].message)

    def test_belongs_to_a_non_feature_is_an_error(self):
        _, sha = self.add_invariant()
        self.add_feature(pins=[("inv:claims", sha)])
        self.add_task("mislaid", feature="inv:claims")
        _, findings = self.parse()
        self.assertEqual([(item.code, item.level) for item in findings], [("bad-parent", "error")])
        self.assertEqual(findings[0].path, "features/owned/tasks/mislaid.md")
        self.assertIn("task:mislaid", findings[0].message)
        self.assertIn("inv:claims", findings[0].message)

    def test_a_task_may_live_under_one_feature_and_belong_to_another(self):
        self.add_feature()
        self.write("features/other/feature.md", feature_md("other"))
        self.add_task("shared", feature="feature:other")
        _, findings = self.parse()
        self.assertEqual(findings, [])

    def test_mixed_blocked_by_keeps_the_valid_entries_and_fails(self):
        self.add_feature()
        self.add_task("blocker")
        self.write(
            "features/owned/tasks/mixed.md",
            '+++\nid = "task:mixed"\ntitle = "A task"\nstatus = "todo"\n'
            'feature = "feature:owned"\nblocked_by = ["task:blocker", 7, ""]\n+++\nprose\n',
        )
        graph, findings = self.parse()
        self.assertEqual({(item.code, item.level) for item in findings}, {("bad-frontmatter", "error")})
        self.assertIn("blocked_by[1]", " ".join(item.message for item in findings))
        self.assertIn("blocked_by[2]", " ".join(item.message for item in findings))
        self.assertEqual(sdlc_graph.transitive_blockers(graph, "task:mixed"), ("task:blocker",))

    def test_undecodable_file_is_a_finding_not_a_traceback(self):
        self.add_feature()
        path = os.path.join(self.root, "invariants", "binary.md")
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "wb") as handle:
            handle.write(b'+++\nid = "inv:binary"\n\xff\xfe\n+++\n')
        graph, findings = self.parse()
        self.assertIn("feature:owned", graph.nodes)
        self.assertEqual([(item.code, item.level) for item in findings], [("bad-frontmatter", "error")])
        self.assertEqual(findings[0].path, "invariants/binary.md")

    def test_a_three_node_cycle_is_one_finding(self):
        self.add_feature()
        self.add_task("a", blocked_by=["task:b"])
        self.add_task("b", blocked_by=["task:a", "task:d"])
        self.add_task("d", blocked_by=["task:a", "task:d"])
        _, findings = self.parse()
        cycles = [item for item in findings if item.code == "cycle"]
        self.assertEqual(len(cycles), 1)
        self.assertEqual(cycles[0].level, "error")
        self.assertEqual(cycles[0].message, "blocked_by cycle: task:a, task:b, task:d")

    def test_missing_required_key_is_a_finding(self):
        self.add_feature()
        self.write("features/owned/tasks/broken.md", '+++\nid = "task:broken"\n+++\n')
        _, findings = self.parse()
        self.assertEqual({item.code for item in findings}, {"bad-frontmatter"})
        self.assertIn("title", " ".join(item.message for item in findings))


class DecisionTest(RegistryTest):
    def test_decision_keeps_status_and_edges(self):
        self.add_feature()
        self.add_decision(
            "new", status="proposed", feature="feature:owned", supersedes=("decision:old",)
        )
        self.add_decision("old", status="superseded")
        graph, findings = self.parse()
        self.assertEqual(findings, [])
        self.assertEqual(graph.nodes["decision:new"].status, "proposed")
        edges = {(edge.src, edge.dst, edge.kind) for edge in graph.edges}
        self.assertIn(("decision:new", "feature:owned", "decided_by"), edges)
        self.assertIn(("decision:new", "decision:old", "supersedes"), edges)

    def test_bad_status_is_a_finding(self):
        self.add_decision("x", status="maybe")
        _, findings = self.parse()
        self.assertEqual(
            [(item.code, item.level) for item in findings],
            [("bad-decision-status", "error")],
        )

    def test_supersede_must_mark_the_target(self):
        self.add_decision("new", status="proposed", supersedes=("decision:old",))
        self.add_decision("old", status="proposed")
        _, findings = self.parse()
        self.assertEqual([item.code for item in findings], ["supersede-undeclared"])

    def test_supersedes_cycle_is_one_finding(self):
        self.add_decision("a", status="proposed", supersedes=("decision:b",))
        self.add_decision("b", status="proposed", supersedes=("decision:a",))
        _, findings = self.parse()
        cycles = [item for item in findings if item.code == "cycle"]
        self.assertEqual(len(cycles), 1)
        self.assertIn("supersedes cycle", cycles[0].message)


class EvidenceTest(RegistryTest):
    """Evidence pins: registry-internal paths gate hermetically, cross-repo ones do not."""

    def add_evidence_decision(self, rel, sha, status="accepted", repo=None, slug="pinned"):
        entry = '{ path = "%s", sha = "%s" }' % (rel, sha)
        if repo:
            entry = '{ repo = "%s", %s' % (repo, entry[2:])
        return self.write(
            "decisions/%s.md" % slug,
            '+++\nid = "decision:%s"\ntitle = "Pinned"\nstatus = "%s"\n'
            "evidence = [ %s ]\n+++\nprose\n" % (slug, status, entry),
        )

    def test_evidence_drift_on_a_registry_internal_file(self):
        rel = self.write("claims/code.md", "one\n")
        sha = sdlc_graph.content_sha(self.root, None, rel)
        self.add_evidence_decision(rel, sha)
        graph = sdlc_graph.load(self.root)
        self.assertEqual(sdlc_graph.check(graph, self.root), [])

        self.write(rel, "two\n")
        findings = sdlc_graph.check(graph, self.root)
        self.assertEqual([item.code for item in findings], ["evidence-drift"])
        self.assertEqual(findings[0].path, "decisions/pinned.md")

    def test_historical_decisions_are_exempt(self):
        rel = self.write("claims/code.md", "one\n")
        sha = sdlc_graph.blob_sha(b"one\n")
        self.add_evidence_decision(rel, sha, status="superseded")
        self.write(rel, "two\n")
        graph = sdlc_graph.load(self.root)
        self.assertEqual(
            [item for item in sdlc_graph.check(graph, self.root) if item.code == "evidence-drift"],
            [],
        )

    def test_evidence_targets_one_shared_artifact_node(self):
        rel = self.write("claims/code.md", "one\n")
        sha = sdlc_graph.blob_sha(b"one\n")
        self.add_evidence_decision(rel, sha)
        self.add_evidence_decision(rel, sha, slug="also")
        graph = sdlc_graph.load(self.root)
        artifacts = [node for node in graph.nodes.values() if node.kind == "artifact"]
        self.assertEqual([node.id for node in artifacts], ["artifact:registry:claims/code.md"])
        self.assertEqual(artifacts[0].title, "registry:claims/code.md")
        evidence = [edge for edge in graph.edges if edge.kind == sdlc_graph.EVIDENCE]
        self.assertEqual({(edge.expect, edge.actual) for edge in evidence}, {(sha, sha)})
        self.assertEqual(sdlc_graph.check(graph, self.root), [])

    def test_a_malformed_entry_is_bad_evidence(self):
        self.write(
            "decisions/pinned.md",
            '+++\nid = "decision:pinned"\ntitle = "Pinned"\nstatus = "accepted"\n'
            'evidence = [ "claims/code.md", { path = "/abs/code.md", sha = "%s" },'
            ' { path = "../code.md", sha = "%s" }, { path = "claims/code.md" } ]\n+++\nprose\n'
            % ("0" * 40, "0" * 40),
        )
        graph, findings = self.parse()
        self.assertEqual({(item.code, item.level) for item in findings}, {("bad-evidence", "error")})
        self.assertEqual(len(findings), 4)
        self.assertEqual(
            [edge for edge in graph.edges if edge.kind == sdlc_graph.EVIDENCE],
            [],
        )

    def test_a_pinned_file_that_is_gone_is_missing_not_dangling(self):
        self.add_evidence_decision("claims/gone.md", "0" * 40)
        _, findings = self.parse()
        self.assertEqual(
            [(item.code, item.level) for item in findings], [("evidence-missing", "error")]
        )
        self.assertEqual(findings[0].path, "decisions/pinned.md")

    def test_cross_repo_evidence_is_unverified_without_a_repos_root(self):
        self.add_evidence_decision("sdlc/sdlc_graph.py", "0" * 40, repo="dotfiles")
        graph, findings = self.parse()
        self.assertEqual(
            [(item.code, item.level) for item in findings], [("evidence-unverified", "warning")]
        )
        # A hermetic load never reads a sibling checkout, so nothing is known here.
        evidence = [edge for edge in graph.edges if edge.kind == sdlc_graph.EVIDENCE]
        self.assertEqual([edge.actual for edge in evidence], [None])
        self.assertIsNone(sdlc_graph.content_sha(self.root, "dotfiles", "sdlc/sdlc_graph.py"))

    def test_cross_repo_evidence_resolves_against_a_repos_root(self):
        hosted = os.path.join(self.root, "git", "github.com", "smores56", "dotfiles")
        os.makedirs(hosted)
        with open(os.path.join(hosted, "sdlc_graph.py"), "w") as handle:
            handle.write("one\n")
        self.add_evidence_decision(
            "sdlc_graph.py", sdlc_graph.blob_sha(b"one\n"), repo="dotfiles"
        )
        repos_root = os.path.join(self.root, "git")
        graph = sdlc_graph.load(self.root, repos_root)
        self.assertEqual(sdlc_graph.check(graph, self.root, repos_root), [])

        with open(os.path.join(hosted, "sdlc_graph.py"), "w") as handle:
            handle.write("two\n")
        findings = sdlc_graph.check(sdlc_graph.load(self.root, repos_root), self.root, repos_root)
        self.assertEqual([item.code for item in findings], ["evidence-drift"])

    def test_an_unknown_or_ambiguous_repo_is_a_warning(self):
        self.add_evidence_decision("sdlc_graph.py", "0" * 40, repo="dotfiles")
        repos_root = os.path.join(self.root, "git")
        missing = sdlc_graph.load(self.root, repos_root)
        self.assertEqual(
            [(item.code, item.level) for item in sdlc_graph.check(missing, self.root, repos_root)],
            [("evidence-unavailable", "warning")],
        )

        for owner in ("smores56", "someone"):
            os.makedirs(os.path.join(repos_root, "github.com", owner, "dotfiles"))
        ambiguous = sdlc_graph.load(self.root, repos_root)
        self.assertEqual(
            [(item.code, item.level) for item in sdlc_graph.check(ambiguous, self.root, repos_root)],
            [("evidence-ambiguous", "warning")],
        )

    def test_an_accepted_decision_with_no_evidence_warns(self):
        self.add_decision("loose")
        _, findings = self.parse()
        self.assertEqual(
            [(item.code, item.level) for item in findings],
            [("unevidenced-decision", "warning")],
        )
        self.assertEqual(findings[0].path, "decisions/loose.md")

    def test_a_proposed_decision_may_have_no_evidence_yet(self):
        self.add_decision("draft", status="proposed")
        _, findings = self.parse()
        self.assertEqual(findings, [])


class DriftTest(RegistryTest):
    """The evidence gate: check's findings, but a repo it cannot resolve is an error."""

    def setUp(self):
        super().setUp()
        self.repos_root = os.path.join(self.root, "git")

    def host(self, repo, relative, text):
        path = os.path.join(self.repos_root, "github.com", "smores56", repo, relative)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as handle:
            handle.write(text)

    def drift(self):
        return sdlc_graph.drift(
            sdlc_graph.load(self.root, self.repos_root), self.root, self.repos_root
        )

    def test_a_registry_internal_pin_drifts_in_the_gate_too(self):
        rel = self.write("claims/code.md", "one\n")
        sha = sdlc_graph.content_sha(self.root, None, rel)
        self.write("decisions/pinned.md", evidence_decision_md(rel, sha))
        self.assertEqual(self.drift(), [])

        self.write(rel, "two\n")
        self.assertEqual(
            [(item.code, item.level) for item in self.drift()], [("evidence-drift", "error")]
        )

    def test_a_resolvable_cross_repo_pin_is_clean(self):
        self.host("dotfiles", "sdlc/sdlc_graph.py", "one\n")
        self.write(
            "decisions/pinned.md",
            evidence_decision_md(
                "sdlc/sdlc_graph.py", sdlc_graph.blob_sha(b"one\n"), repo="dotfiles"
            ),
        )
        self.assertEqual(self.drift(), [])

    def test_a_repo_the_gate_cannot_resolve_is_an_error(self):
        self.write(
            "decisions/pinned.md",
            evidence_decision_md("sdlc/sdlc_graph.py", "0" * 40, repo="dotfiles"),
        )
        graph = sdlc_graph.load(self.root, self.repos_root)
        # check keeps it a warning: only drift promises every pin resolves.
        self.assertEqual(
            [
                (item.code, item.level)
                for item in sdlc_graph.check(graph, self.root, self.repos_root)
            ],
            [("evidence-unavailable", "warning")],
        )
        self.assertEqual(
            [(item.code, item.level) for item in self.drift()],
            [("evidence-unavailable", "error")],
        )
        with self.assertRaises(ValueError):
            sdlc_graph.drift(graph, self.root, "")

        for owner in ("someone", "else"):
            os.makedirs(os.path.join(self.repos_root, "github.com", owner, "dotfiles"))
        self.assertEqual(
            [(item.code, item.level) for item in self.drift()],
            [("evidence-ambiguous", "error")],
        )

    def test_history_is_exempt_from_the_gate(self):
        self.write(
            "decisions/pinned.md",
            evidence_decision_md(
                "sdlc/sdlc_graph.py", "0" * 40, status="deprecated", repo="dotfiles"
            ),
        )
        self.assertEqual(self.drift(), [])


class EmptyRegistryTest(RegistryTest):
    def test_missing_root_is_an_error_not_a_traceback(self):
        missing = os.path.join(self.root, "absent")
        graph = sdlc_graph.load(missing)
        self.assertEqual(graph.nodes, {})
        findings = sdlc_graph.check(graph, missing)
        self.assertEqual([(item.code, item.level) for item in findings], [("empty-registry", "error")])
        self.assertIn(missing, findings[0].message)

    def test_root_that_is_a_file_is_an_error_not_a_traceback(self):
        relative = self.write("registry.md", "+++\n+++\n")
        root = os.path.join(self.root, relative)
        graph = sdlc_graph.load(root)
        self.assertEqual(graph.nodes, {})
        findings = sdlc_graph.check(graph, root)
        self.assertEqual([item.code for item in findings], ["empty-registry"])
        self.assertIn("not a directory", findings[0].message)

    def test_root_with_no_nodes_is_an_error(self):
        os.makedirs(os.path.join(self.root, "features"))
        graph = sdlc_graph.load(self.root)
        findings = sdlc_graph.check(graph, self.root)
        self.assertEqual([item.code for item in findings], ["empty-registry"])
        self.assertIn("no nodes", findings[0].message)


class CheckCliTest(RegistryTest):
    def run_check(self):
        return run_cli(("check", "--dir", self.root), dict(os.environ))

    def test_exit_zero_and_counts_when_clean(self):
        _, sha = self.add_invariant()
        self.add_feature(pins=[("inv:claims", sha)])
        self.add_task("renderer")
        proc = self.run_check()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(proc.stdout.strip(), "ok: 3 nodes, 2 edges")

    def test_warnings_alone_still_exit_zero(self):
        self.write("features/owned/tasks/lone.md", task_md("lone", feature=None))
        proc = self.run_check()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("warning  orphan-task", proc.stdout)
        self.assertIn("ok: 1 nodes", proc.stdout)

    def test_a_missing_dir_exits_one_with_empty_registry(self):
        missing = os.path.join(self.root, "absent")
        proc = run_cli(("check", "--dir", missing), dict(os.environ))
        self.assertEqual(proc.returncode, 1)
        self.assertIn("error  empty-registry", proc.stdout)
        self.assertIn("empty-registry", proc.stdout)

    def test_errors_exit_one_with_one_line_per_finding(self):
        self.add_feature()
        self.add_task("graph-check", blocked_by=["task:missing"])
        proc = self.run_check()
        self.assertEqual(proc.returncode, 1)
        self.assertEqual(
            proc.stdout.strip(),
            "error  dangling-ref  features/owned/tasks/graph-check.md: "
            "task:graph-check blocked_by task:missing, which is not in the registry",
        )
        self.assertIn("not in the registry", proc.stdout)
        self.assertIn("1 error(s)", proc.stderr)


class ScopeTest(RegistryTest):
    def test_scope_must_be_a_list_of_globs(self):
        self.add_feature()
        self.write(
            "decisions/wide.md",
            '+++\nid = "decision:wide"\ntitle = "A decision"\nstatus = "proposed"\n'
            'scope = "dotfiles:sdlc/**"\n+++\nprose\n',
        )
        graph, findings = self.parse()
        self.assertEqual([(finding.code, finding.level) for finding in findings], [("bad-frontmatter", "error")])
        self.assertIn("scope", findings[0].message)
        self.assertNotIn("decision:wide", graph.nodes)

    def test_a_scope_entry_must_be_a_non_empty_string(self):
        self.add_feature()
        self.write(
            "decisions/wide.md",
            '+++\nid = "decision:wide"\ntitle = "A decision"\nstatus = "proposed"\n'
            'scope = ["dotfiles:sdlc/**", ""]\n+++\nprose\n',
        )
        graph, findings = self.parse()
        self.assertEqual([(finding.code, finding.level) for finding in findings], [("bad-frontmatter", "error")])
        self.assertIn("scope[1]", findings[0].message)
        self.assertNotIn("decision:wide", graph.nodes)

    def test_a_valid_scope_is_a_plain_node(self):
        self.write(
            "decisions/wide.md",
            detailed_decision_md("wide", status="proposed", scope=["dotfiles:sdlc/**"]),
        )
        graph, findings = self.parse()
        self.assertEqual(findings, [])
        self.assertEqual(graph.nodes["decision:wide"].status, "proposed")


class GraphWhatTest(RegistryTest):
    def setUp(self):
        super().setUp()
        self.add_feature()
        self.add_task("renderer")
        self.write("decisions/nodes.md", detailed_decision_md("nodes", status="proposed"))

    def render(self, *extra):
        return run_cli(("graph", "--format", "ascii", "--dir", self.root) + extra, dict(os.environ))

    def test_the_default_renders_work_and_decisions(self):
        proc = self.render()
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("A feature", proc.stdout)
        self.assertIn("decisions (1)", proc.stdout)

    def test_work_hides_the_decisions(self):
        proc = self.render("--what", "work")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("A feature", proc.stdout)
        self.assertNotIn("decision:nodes", proc.stdout)

    def test_decisions_hides_the_work(self):
        proc = self.render("--what", "decisions")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("decision:nodes", proc.stdout)
        # The renderer always draws its empty groups; the filter drops nodes, not headings.
        self.assertNotIn("A feature", proc.stdout)
        self.assertNotIn("A task", proc.stdout)


class WhyTest(RegistryTest):
    def why(self, target, *extra):
        return run_cli(("why", target, "--dir", self.root) + extra, dict(os.environ))

    def test_an_evidence_pin_names_the_decision(self):
        self.write("claims/code.md", "one\n")
        sha = sdlc_graph.blob_sha(b"one\n")
        self.write(
            "decisions/pinned.md",
            detailed_decision_md("pinned", evidence=[("claims/code.md", sha)]),
        )
        proc = self.why("claims/code.md")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("decision:pinned (accepted)", proc.stdout)
        self.assertIn("evidence: current, 1 pinned", proc.stdout)

    def test_stale_evidence_is_reported_as_such(self):
        self.write("claims/code.md", "two\n")
        sha = sdlc_graph.blob_sha(b"one\n")
        self.write(
            "decisions/pinned.md",
            detailed_decision_md("pinned", evidence=[("claims/code.md", sha)]),
        )
        proc = self.why("claims/code.md")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("evidence: stale, 1 pinned", proc.stdout)

    def test_a_scope_glob_names_a_path_it_covers(self):
        self.write(
            "decisions/wide.md",
            detailed_decision_md("wide", status="proposed", scope=["dotfiles:sdlc/**"]),
        )
        proc = self.why("dotfiles:sdlc/deep/nested/file.py")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("decision:wide (proposed)", proc.stdout)
        self.assertIn("evidence: none", proc.stdout)

        outside = self.why("dotfiles:other/file.py")
        self.assertEqual(outside.returncode, 1)
        self.assertIn("no decision governs", outside.stderr)

    def test_a_single_star_stays_inside_one_directory(self):
        self.write(
            "decisions/shallow.md",
            detailed_decision_md("shallow", status="proposed", scope=["dotfiles:sdlc/*"]),
        )
        self.assertEqual(self.why("dotfiles:sdlc/render.py").returncode, 0)
        self.assertEqual(self.why("dotfiles:sdlc/deep/render.py").returncode, 1)

    def test_the_chain_runs_from_the_matched_record_to_the_head(self):
        self.write("claims/code.md", "one\n")
        sha = sdlc_graph.blob_sha(b"one\n")
        self.write(
            "decisions/old.md",
            detailed_decision_md(
                "old", status="superseded", evidence=[("claims/code.md", sha)]
            ),
        )
        self.write(
            "decisions/new.md",
            detailed_decision_md("new", supersedes=("decision:old",)),
        )
        proc = self.why("claims/code.md")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("decision:old (superseded)", proc.stdout)
        self.assertIn("evidence: historical, 1 pinned", proc.stdout)
        self.assertIn("decision:new (accepted) supersedes decision:old (superseded)", proc.stdout)

    def test_no_match_exits_nonzero_and_says_so(self):
        self.add_feature()
        proc = self.why("sdlc/sdlc_graph.py")
        self.assertEqual(proc.returncode, 1)
        self.assertIn("no decision governs sdlc/sdlc_graph.py", proc.stderr)

    def test_a_dangling_supersedes_target_is_left_to_check(self):
        self.write(
            "decisions/lonely.md",
            detailed_decision_md(
                "lonely", status="proposed", supersedes=("decision:absent",), scope=["sdlc/**"]
            ),
        )
        proc = self.why("sdlc/x.py")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertNotIn("supersedes", proc.stdout)
        self.assertIn("dangling-ref", self.parse()[1][0].code)


class DecisionWriteTest(RegistryTest):
    def run_decision(self, *args):
        return run_cli(("decision",) + args + ("--dir", self.root), dict(os.environ))

    def path(self, slug):
        return os.path.join(self.root, "decisions", "%s.md" % slug)

    def read(self, slug):
        with open(self.path(slug)) as handle:
            return handle.read()

    def test_new_writes_the_template_as_proposed(self):
        self.add_feature()
        proc = self.run_decision("new", "my-call", "--title", "My call")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("created", proc.stdout)
        text = self.read("my-call")
        data, _ = sdlc_graph.split_frontmatter(text)
        self.assertEqual(data["id"], "decision:my-call")
        self.assertEqual(data["title"], "My call")
        self.assertEqual(data["status"], "proposed")
        for heading in ("## Context", "## Decision", "## Consequences", "## Alternatives considered"):
            self.assertIn(heading, text)
        # The registry it wrote to is still clean, so `check` agrees with the template.
        self.assertEqual(self.parse()[1], [])

    def test_new_records_the_feature_and_the_status(self):
        self.add_feature()
        proc = self.run_decision(
            "new", "my-call", "--title", "My call", "--feature", "feature:owned",
            "--status", "accepted",
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        data, _ = sdlc_graph.split_frontmatter(self.read("my-call"))
        self.assertEqual(data["feature"], "feature:owned")
        self.assertEqual(data["status"], "accepted")

    def test_new_refuses_to_overwrite(self):
        self.add_feature()
        self.write("decisions/my-call.md", detailed_decision_md("my-call"))
        proc = self.run_decision("new", "my-call", "--title", "Again")
        self.assertEqual(proc.returncode, 1)
        self.assertIn("already exists", proc.stderr)
        self.assertIn("decision:my-call", self.read("my-call"))

    def test_new_refuses_a_slug_that_is_not_a_slug(self):
        self.add_feature()
        proc = self.run_decision("new", "../escape", "--title", "Escape")
        self.assertEqual(proc.returncode, 1)
        self.assertIn("must be lowercase", proc.stderr)
        self.assertFalse(os.path.exists(os.path.join(self.root, "escape.md")))

    def test_accept_rewrites_only_the_status_line(self):
        self.add_feature()
        self.write("claims/code.md", "one\n")
        before = detailed_decision_md(
            "mine",
            status="proposed",
            feature="feature:owned",
            evidence=[("claims/code.md", sdlc_graph.blob_sha(b"one\n"))],
        )
        self.write("decisions/mine.md", before)
        proc = self.run_decision("accept", "decision:mine")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(self.read("mine"), before.replace('status = "proposed"', 'status = "accepted"'))
        self.assertEqual(self.parse()[1], [])

    def test_accept_refuses_a_record_that_does_not_parse(self):
        before = '+++\nid = "decision:mine"\ntitle = "A decision"\nstatus = \n+++\nprose\n'
        self.write("decisions/mine.md", before)
        proc = self.run_decision("accept", "mine")
        self.assertEqual(proc.returncode, 1)
        self.assertIn("does not parse", proc.stderr)
        self.assertEqual(self.read("mine"), before)

    def test_accept_refuses_a_status_line_it_cannot_find(self):
        before = '+++\nid = "decision:mine"\ntitle = "A decision"\n+++\nprose\n'
        self.write("decisions/mine.md", before)
        proc = self.run_decision("accept", "mine")
        self.assertEqual(proc.returncode, 1)
        self.assertIn("status", proc.stderr)
        self.assertEqual(self.read("mine"), before)

    def test_accept_refuses_a_file_that_names_another_id(self):
        before = detailed_decision_md("other", status="proposed")
        self.write("decisions/mine.md", before)
        proc = self.run_decision("accept", "mine")
        self.assertEqual(proc.returncode, 1)
        self.assertIn("decision:other", proc.stderr)
        self.assertEqual(self.read("mine"), before)

    def test_accept_refuses_to_revive_a_retired_record(self):
        before = detailed_decision_md("mine", status="superseded")
        self.write("decisions/mine.md", before)
        proc = self.run_decision("accept", "mine")
        self.assertEqual(proc.returncode, 1)
        self.assertIn("supersede", proc.stderr)
        self.assertEqual(self.read("mine"), before)

    def test_supersede_creates_the_replacement_and_retires_the_old(self):
        self.add_feature()
        self.write("claims/code.md", "one\n")
        sha = sdlc_graph.blob_sha(b"one\n")
        before = detailed_decision_md("old", evidence=[("claims/code.md", sha)])
        self.write("decisions/old.md", before)
        proc = self.run_decision("supersede", "decision:old", "replacement", "--title", "Replacement")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(self.read("old"), before.replace('status = "accepted"', 'status = "superseded"'))
        data, _ = sdlc_graph.split_frontmatter(self.read("replacement"))
        self.assertEqual(data["id"], "decision:replacement")
        self.assertEqual(data["title"], "Replacement")
        self.assertEqual(data["supersedes"], ["decision:old"])
        self.assertEqual(data["status"], "proposed")
        self.assertEqual(self.parse()[1], [])

    def test_supersede_refuses_an_existing_slug_before_touching_anything(self):
        self.write("claims/code.md", "one\n")
        before = detailed_decision_md(
            "old", evidence=[("claims/code.md", sdlc_graph.blob_sha(b"one\n"))]
        )
        self.write("decisions/old.md", before)
        self.write("decisions/taken.md", detailed_decision_md("taken", status="proposed"))
        proc = self.run_decision("supersede", "decision:old", "taken", "--title", "Taken")
        self.assertEqual(proc.returncode, 1)
        self.assertIn("already exists", proc.stderr)
        self.assertEqual(self.read("old"), before)
        self.assertEqual(self.parse()[1], [])

    def test_supersede_refuses_an_unknown_old_id(self):
        self.add_feature()
        proc = self.run_decision("supersede", "decision:absent", "replacement", "--title", "Replacement")
        self.assertEqual(proc.returncode, 1)
        self.assertIn("decision:absent", proc.stderr)
        self.assertFalse(os.path.exists(self.path("replacement")))


if __name__ == "__main__":
    unittest.main()
