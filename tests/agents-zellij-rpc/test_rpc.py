#!/usr/bin/env python3
"""Exercise agents-zellij-rpc and agents_docs against a fake zellij socket.

The fixture is the same pinned wire contract the real server speaks: a Unix
socket answering one encoded Action per connection. `tests/agents-mcp/
fake_zellij` supplies the `hx` and `bat` binaries doc_open checks for on PATH.

State is asserted across separate helper processes: every call below is a new
`agents-zellij-rpc` process, so a `doc_close` that succeeds and a conflict that
fires prove the file-backed state survives between invocations.
"""

import hashlib
import json
import os
import shutil
import socket
import sqlite3
import struct
import subprocess
import sys
import tempfile
import threading
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
BIN = os.path.join(ROOT, "common", ".local", "bin")
RPC = os.environ.get("AGENTS_ZELLIJ_RPC") or os.path.join(BIN, "agents-zellij-rpc")
FAKE = os.path.join(ROOT, "tests", "agents-mcp", "fake_zellij")
MAX_DOC_BYTES = 1024 * 1024

sys.path.insert(0, BIN)
import zellij_rpc  # noqa: E402


def expect(condition, message):
    if not condition:
        raise AssertionError(message)


def field_bytes(buf, want):
    for field, wire, value in zellij_rpc._fields(buf):
        if field == want and wire == 2:
            return value
    return None


def blob_fields(buf, want):
    return [value for field, wire, value in zellij_rpc._fields(buf) if field == want and wire == 2]


def number_field(buf, want):
    for field, wire, value in zellij_rpc._fields(buf):
        if field == want and wire == 0:
            return value
    return None


def socket_log(lines):
    if isinstance(lines, str):
        lines = [lines]
    body = b"".join(zellij_rpc._blob(1, line) for line in lines)
    return zellij_rpc._blob(5, body) + zellij_rpc._blob(2, b"")


def socket_error(lines):
    if isinstance(lines, str):
        lines = [lines]
    body = b"".join(zellij_rpc._blob(1, line) for line in lines)
    return zellij_rpc._blob(6, body)


def recv_exact(conn, size):
    chunks = []
    while size:
        chunk = conn.recv(size)
        if not chunk:
            raise AssertionError("socket closed mid-frame")
        chunks.append(chunk)
        size -= len(chunk)
    return b"".join(chunks)


def socket_serve(server, seen, replies):
    while True:
        try:
            conn, _ = server.accept()
        except OSError:
            return
        with conn:
            body = recv_exact(conn, struct.unpack("<I", recv_exact(conn, 4))[0])
            seen.append(body)
            action = field_bytes(field_bytes(body, 9), 1)
            variant = next(field for field, _, _ in zellij_rpc._fields(action))
            reply = replies[variant]
            if isinstance(reply, list):
                reply = reply.pop(0)
            if callable(reply):
                reply = reply()
            conn.sendall(struct.pack("<I", len(reply)) + reply)


def socket_start(sockdir, ident, replies):
    seen = []
    server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    path = os.path.join(sockdir, ident)
    if os.path.exists(path):
        os.unlink(path)
    server.bind(path)
    server.listen(4)
    threading.Thread(target=socket_serve, args=(server, seen, replies), daemon=True).start()
    return server, seen


def socket_env(tmp, name="main", ident="deadbeefcafe"):
    sockroot = os.path.join(tmp, "runtime")
    cacherroot = os.path.join(tmp, "cache")
    sockdir = os.path.join(sockroot, "zellij", "contract_version_1")
    cachedir = os.path.join(cacherroot, "zellij", "contract_version_1")
    os.makedirs(sockdir)
    os.makedirs(cachedir)
    db = sqlite3.connect(os.path.join(cachedir, "session_index-deadbeef1234.sqlite"))
    db.execute("create table sessions (name text primary key, id text)")
    db.execute("insert into sessions values (?, ?)", (name, ident))
    db.commit()
    db.close()
    return (
        {
            "ZELLIJ_SOCKET_DIR": os.path.join(sockroot, "zellij"),
            "XDG_CACHE_HOME": cacherroot,
        },
        sockdir,
    )


def pane(pid, tab_id, tab_name, title, command, **extra):
    value = {
        "id": pid,
        "tab_id": tab_id,
        "tab_name": tab_name,
        "title": title,
        "pane_command": command,
        "is_plugin": False,
        "is_floating": False,
        "is_suppressed": False,
        "exited": False,
        "exit_status": None,
        "attention": {"status": "Idle", "source": None, "text": "", "seen": False, "detail": {"kind": None}},
        "command_state": {"phase": "Running", "cwd": {"path": "/repo", "source": "Osc7"}},
    }
    value.update(extra)
    return value


def call(env, request):
    fd, path = tempfile.mkstemp(prefix="agents-rpc-request.", suffix=".json")
    with os.fdopen(fd, "w", encoding="utf-8") as handle:
        json.dump(request, handle)
    try:
        proc = subprocess.run([RPC, "--request", path], capture_output=True, text=True, env=env)
    finally:
        os.unlink(path)
    try:
        payload = json.loads(proc.stdout)
    except ValueError:
        raise AssertionError("not a JSON envelope: %r (stderr %r)" % (proc.stdout, proc.stderr))
    expect(proc.stdout.count("\n") == 1, "one envelope line, got %r" % proc.stdout)
    return proc.returncode, payload


def run():
    tmp = tempfile.mkdtemp(prefix="agents-rpc.")
    workroot = os.path.join(tmp, "root")
    state = os.path.join(tmp, "state")
    os.makedirs(workroot)
    os.makedirs(state)
    with open(os.path.join(workroot, "README.md"), "w", encoding="utf-8") as handle:
        handle.write("# readme\n")
    os.makedirs(os.path.join(workroot, "sub"))
    with open(os.path.join(workroot, "sub", "README.md"), "w", encoding="utf-8") as handle:
        handle.write("sub\n")
    with open(os.path.join(workroot, "render.md"), "w", encoding="utf-8") as handle:
        handle.write("render\n")

    overrides, sockdir = socket_env(tmp)
    env = dict(os.environ)
    env["PATH"] = FAKE + os.pathsep + env.get("PATH", "")
    env["FIX"] = workroot  # the fake CLI's args.log target; unused by the socket path
    env["AGENTS_SESSION"] = "main"
    env["XDG_STATE_HOME"] = state
    env.update(overrides)
    env.pop("ZELLIJ_PANE_ID", None)
    env.pop("AGENTS_DOC_ROOT", None)

    fish = pane(1, 0, "main", "shell", "fish")
    helix = pane(6, 3, "docs", "doc: README.md", "hx")
    bars = pane(1, 0, "main", "bars", None, is_plugin=True, is_suppressed=True, command_state=None)
    panes = [fish, helix, bars]
    tabs = [
        {
            "tab_id": 3,
            "position": 0,
            "name": "docs",
            "active": True,
            "attention": {
                "status": "Idle",
                "counts": {"needs_you": 0, "failed": 0, "done": 0, "working": 0, "quiet": 0, "new_output": 0},
            },
        }
    ]
    replies = {
        98: socket_log(json.dumps(panes)),
        104: socket_log(json.dumps(tabs)),
        86: socket_log(["CLIENT_ID ZELLIJ_PANE_ID RUNNING_COMMAND", "1 terminal_1 fish"]),
        15: socket_log(["screen line"]),
        34: socket_log(["terminal_41"]),
        33: socket_log(["terminal_42"]),
        36: socket_log(["terminal_43"]),
        42: socket_log(["7"]),
    }
    for variant in (48, 88, 99, 100, 101, 102, 125, 126, 135):
        replies[variant] = socket_log([])
    server, seen = socket_start(sockdir, "deadbeefcafe", replies)

    def action_bodies(variant):
        bodies = []
        for body in seen:
            action = field_bytes(field_bytes(body, 9), 1)
            if next(field for field, _, _ in zellij_rpc._fields(action)) == variant:
                bodies.append(field_bytes(action, variant))
        return bodies

    def last_action(variant):
        bodies = action_bodies(variant)
        expect(bodies, "no action %d was sent" % variant)
        return bodies[-1]

    def actions_since(since):
        items = []
        for body in seen[since:]:
            action = field_bytes(field_bytes(body, 9), 1)
            variant = next(field for field, _, _ in zellij_rpc._fields(action))
            items.append((variant, field_bytes(action, variant)))
        return items

    try:
        # Read ops pass the zellij text through unchanged.
        code, out = call(env, {"op": "list_panes", "session": "main"})
        expect(code == 0 and out["ok"], out)
        expect(json.loads(out["result"]["output"]) == panes, out)
        code, out = call(env, {"op": "list_tabs", "session": "main"})
        expect(code == 0 and out["ok"], out)
        expect(json.loads(out["result"]["output"]) == tabs, out)
        code, out = call(env, {"op": "list_clients", "session": "main"})
        expect(code == 0 and out["ok"] and "CLIENT_ID" in out["result"]["output"], out)
        code, out = call(env, {"op": "dump_screen", "session": "main", "pane": "terminal_1"})
        expect(code == 0 and out["ok"] and out["result"]["output"].strip() == "screen line", out)
        expect(number_field(field_bytes(last_action(15), 3), 1) == 1, last_action(15))

        # Write ops encode the same actions the CLI does.
        code, out = call(
            env,
            {"op": "new_pane", "session": "main", "command": "hx", "args": ["a.md"],
             "tab": 3, "no_focus": True},
        )
        expect(code == 0 and out["ok"] and out["result"]["output"].strip() == "terminal_41", out)
        tiled = last_action(34)
        expect(number_field(tiled, 9) == 3 and number_field(tiled, 10) == 1, tiled)
        run_command = field_bytes(tiled, 2)
        expect(field_bytes(run_command, 1) == b"hx" and blob_fields(run_command, 2) == [b"a.md"], run_command)

        code, out = call(env, {"op": "new_tab", "session": "main", "name": "work", "no_focus": True})
        expect(code == 0 and out["ok"] and out["result"]["output"].strip() == "7", out)
        expect(field_bytes(last_action(42), 5) == b"work", last_action(42))

        code, out = call(env, {"op": "go_to_tab", "session": "main", "tab": 5})
        expect(code == 0 and out["ok"] and number_field(last_action(101), 1) == 5, out)
        code, out = call(env, {"op": "go_to_tab_name", "session": "main", "name": "agents"})
        expect(code == 0 and out["ok"] and field_bytes(last_action(48), 1) == b"agents", out)
        code, out = call(env, {"op": "close_tab", "session": "main", "tab": 3})
        expect(code == 0 and out["ok"] and number_field(last_action(102), 1) == 3, out)

        code, out = call(env, {"op": "focus_pane", "session": "main", "pane": "terminal_6"})
        expect(code == 0 and out["ok"], out)
        expect(number_field(field_bytes(last_action(135), 1), 1) == 6, last_action(135))

        code, out = call(env, {"op": "close_pane", "session": "main", "pane": "plugin_1"})
        expect(code == 0 and out["ok"], out)
        expect(number_field(field_bytes(last_action(125), 1), 2) == 1, last_action(125))
        expect(not os.path.exists(os.path.join(state, "agents", "workers")),
               "a plugin close created a worker marker")

        # A deliberate close of a dispatched worker leaves the marker the watch
        # consumes; the orchestrator reaches this same op, so the test closes
        # through the helper and then runs the watch against the real state.
        worker = "2GohDAjyiduY9ggfmURFd5"
        workers_dir = os.path.join(state, "agents", "workers")
        os.makedirs(workers_dir, exist_ok=True)
        with open(os.path.join(workers_dir, worker + ".json"), "w", encoding="utf-8") as handle:
            json.dump({"pane": "terminal_7", "tab": "2", "run": "gap"}, handle)
        marker = os.path.join(workers_dir, worker, "closed")
        at_close = []

        def close_observing(path, reply):
            def handle():
                at_close.append((path, os.path.isfile(path)))
                return reply() if callable(reply) else reply
            return handle

        replies[125] = [close_observing(marker, socket_log([]))]
        code, out = call(env, {"op": "close_pane", "session": "main", "pane": "terminal_7"})
        expect(code == 0 and out["ok"], out)
        expect(at_close[-1] == (marker, True), "close_pane wrote the marker before the close")
        expect(os.path.isfile(marker), "close_pane left no marker for the worker")
        expect(open(marker, encoding="utf-8").read().isdigit(), "the marker holds an epoch second")
        lua_env = dict(env)
        lua_env["DOTFILES_ROOT"] = ROOT
        lua_env["CLOSED_WORKER"] = worker
        proc = subprocess.run(
            ["lua", os.path.join(HERE, "close_watch.lua")],
            capture_output=True, text=True, env=lua_env,
        )
        expect(proc.returncode == 0, "worker_watch: %s%s" % (proc.stdout, proc.stderr))
        expect(not os.path.exists(marker), "the watch consumed the marker")

        # A failed close must remove the marker it wrote so a still-open pane is
        # watched again instead of silently skipped.
        failed_worker = "4PbuyNFNYadTZLKCcG53PK"
        failed_marker = os.path.join(workers_dir, failed_worker, "closed")
        with open(os.path.join(workers_dir, failed_worker + ".json"), "w", encoding="utf-8") as handle:
            json.dump({"pane": "terminal_8", "tab": "2", "run": "gap"}, handle)
        replies[125] = [close_observing(failed_marker, socket_error(["close refused"]))]
        code, out = call(env, {"op": "close_pane", "session": "main", "pane": "terminal_8"})
        expect(code == 2 and not out["ok"] and "close refused" in out["error"], out)
        expect(at_close[-1] == (failed_marker, True), "the marker existed before the failed close")
        expect(not os.path.exists(failed_marker), "a failed close left the marker behind")

        # A marker that cannot be written must not turn a successful close into
        # an error.
        blocked_worker = "5Hohi8ZRJRsz12DBeA5Bbh"
        with open(os.path.join(workers_dir, blocked_worker + ".json"), "w", encoding="utf-8") as handle:
            json.dump({"pane": "terminal_9", "tab": "2", "run": "gap"}, handle)
        with open(os.path.join(workers_dir, blocked_worker), "w", encoding="utf-8") as handle:
            handle.write("not a directory")
        replies[125] = [socket_log([])]
        code, out = call(env, {"op": "close_pane", "session": "main", "pane": "terminal_9"})
        expect(code == 0 and out["ok"], "a failed marker write still closed the pane")
        replies[125] = socket_log([])

        code, out = call(env, {"op": "rename_pane", "session": "main", "pane": "6", "name": "doc"})
        expect(code == 0 and out["ok"], out)
        renamed = last_action(126)
        expect(number_field(field_bytes(renamed, 1), 1) == 6 and field_bytes(renamed, 2) == b"doc", renamed)

        code, out = call(env, {"op": "write_chars", "session": "main", "pane": "terminal_6", "chars": ":open x"})
        expect(code == 0 and out["ok"], out)
        expect(field_bytes(last_action(99), 2) == b":open x", last_action(99))
        code, out = call(env, {"op": "send_key", "session": "main", "pane": "terminal_6", "key": "Enter"})
        expect(code == 0 and out["ok"], out)
        expect(field_bytes(last_action(100), 2) == b"\r", last_action(100))

        code, out = call(env, {"op": "stack_panes", "session": "main", "panes": ["terminal_1", "plugin_1"]})
        expect(code == 0 and out["ok"], out)
        stacked = [value for field, _, value in zellij_rpc._fields(last_action(88)) if field == 1]
        expect([number_field(value, 1) for value in stacked] == [1, None], stacked)
        expect([number_field(value, 2) for value in stacked] == [None, 1], stacked)

        # Bad requests are an error envelope and exit 2.
        code, out = call(env, {"op": "nope", "session": "main"})
        expect(code == 2 and not out["ok"] and "unknown op" in out["error"], out)
        code, out = call(env, {"op": "focus_pane", "session": "main", "pane": "pane-2"})
        expect(code == 2 and not out["ok"] and "malformed pane id" in out["error"], out)
        code, out = call(env, {"op": "send_key", "session": "main", "pane": "terminal_1", "key": "F1"})
        expect(code == 2 and not out["ok"] and "unsupported key" in out["error"], out)
        proc = subprocess.run(
            [RPC, "--request", os.path.join(tmp, "missing.json")],
            capture_output=True, text=True, env=env,
        )
        expect(proc.returncode == 2 and not json.loads(proc.stdout)["ok"], proc.stdout)

        # --- doc ops: state is file-backed and survives across processes. ---
        state_dir = os.path.join(state, "agents", "tool-state")
        target = os.path.realpath(os.path.join(workroot, "README.md"))
        key = hashlib.sha256(target.encode("utf-8")).hexdigest()
        doc_record = os.path.join(state_dir, "docs", key)

        code, out = call(
            env, {"op": "doc_open", "session": "main", "root": workroot, "path": "README.md", "focus": False}
        )
        expect(code == 0 and out["ok"], out)
        expect(
            out["result"] == {"session": "main", "path": target, "mode": "helix", "tab": 3,
                              "pane": "6", "focused": False, "reused": True},
            out,
        )
        expect(os.path.isfile(doc_record), "doc_open did not record ownership in %s" % doc_record)

        # A second process reads that record and focuses the same pane.
        code, out = call(env, {"op": "doc_reveal", "session": "main", "root": workroot, "path": "README.md"})
        expect(code == 0 and out["ok"] and out["result"]["pane"] == "6", out)
        expect(number_field(field_bytes(last_action(135), 1), 1) == 6, last_action(135))

        # `:open path:line:col` after an Esc that has settled.
        before = len(seen)
        code, out = call(
            env,
            {"op": "doc_open", "session": "main", "root": workroot, "path": "README.md",
             "line": 10, "col": 5, "focus": False},
        )
        expect(code == 0 and out["ok"] and out["result"].get("reused") is True, out)
        items = actions_since(before)
        chars = [payload for variant, payload in items if variant == 99]
        expect([field_bytes(payload, 2) for payload in chars]
               == [b":open " + target.encode() + b":10:5"], chars)
        keys = [payload for variant, payload in items if variant == 100]
        expect([field_bytes(payload, 2) for payload in keys] == [b"\x1b", b"\r"], keys)

        # doc_update writes atomically and records the content it wrote.
        notes = os.path.realpath(os.path.join(workroot, "notes.md"))
        notes_key = hashlib.sha256(notes.encode("utf-8")).hexdigest()
        code, out = call(
            env, {"op": "doc_update", "session": "main", "root": workroot,
                  "path": "notes.md", "content": "one"}
        )
        expect(code == 0 and out["ok"] and out["result"]["bytes"] == 3, out)
        expect(out["result"]["reloaded"] is None and out["result"]["reload_error"] is None, out)
        expect(open(notes, encoding="utf-8").read() == "one", "doc_update wrote the file")
        expect(os.path.isfile(os.path.join(state_dir, "writes", notes_key)),
               "doc_update did not record the last write")

        # The human edits the file; a later process must still see the conflict.
        with open(notes, "w", encoding="utf-8") as handle:
            handle.write("human")
        code, out = call(
            env, {"op": "doc_update", "session": "main", "root": workroot,
                  "path": "notes.md", "content": "two"}
        )
        expect(code == 2 and not out["ok"] and "conflict" in out["error"], out)
        code, out = call(
            env, {"op": "doc_update", "session": "main", "root": workroot,
                  "path": "notes.md", "content": "two", "force": True}
        )
        expect(code == 0 and out["ok"], out)
        expect(open(notes, encoding="utf-8").read() == "two", "force overwrote")

        # SHA mismatch, refused overwrite, protected path, size cap.
        code, out = call(
            env, {"op": "doc_update", "session": "main", "root": workroot,
                  "path": "README.md", "content": "x", "expected_sha256": "deadbeef"}
        )
        expect(code == 2 and not out["ok"] and "sha256 mismatch" in out["error"], out)
        existing = os.path.join(workroot, "existing.md")
        with open(existing, "w", encoding="utf-8") as handle:
            handle.write("old\n")
        code, out = call(
            env, {"op": "doc_update", "session": "main", "root": workroot,
                  "path": "existing.md", "content": "new"}
        )
        expect(code == 2 and not out["ok"] and "refusing to overwrite existing" in out["error"], out)
        code, out = call(
            env, {"op": "doc_update", "session": "main", "root": workroot,
                  "path": ".claude/settings.json", "content": "{}"}
        )
        expect(code == 2 and not out["ok"] and "protected path" in out["error"], out)
        code, out = call(
            env, {"op": "doc_update", "session": "main", "root": workroot,
                  "path": "big.md", "content": "x" * (MAX_DOC_BYTES + 1)}
        )
        expect(code == 2 and not out["ok"] and "exceeds" in out["error"], out)

        # A write can carry a helix pane; a non-helix pane is a reload error,
        # not a failed write.
        code, out = call(
            env, {"op": "doc_update", "session": "main", "root": workroot,
                  "path": "reload.md", "content": "x", "pane": "terminal_1"}
        )
        expect(code == 0 and out["ok"], out)
        expect("only targets helix" in (out["result"]["reload_error"] or ""), out)
        code, out = call(env, {"op": "doc_reload", "session": "main", "pane": "terminal_1"})
        expect(code == 2 and not out["ok"] and "only targets helix" in out["error"], out)
        code, out = call(env, {"op": "doc_reload", "session": "main", "pane": "terminal_6"})
        expect(code == 0 and out["ok"] and out["result"]["reloaded"] == "terminal_6", out)
        expect(field_bytes(last_action(99), 2) == b":reload", last_action(99))
        expect(field_bytes(last_action(100), 2) == b"\r", last_action(100))
        code, out = call(env, {"op": "doc_focus", "session": "main", "pane": "terminal_6"})
        expect(code == 0 and out["ok"] and out["result"]["focused"] == "terminal_6", out)

        # Docs tab exists, so a new doc stacks a pane.
        sub = os.path.realpath(os.path.join(workroot, "sub", "README.md"))
        code, out = call(
            env, {"op": "doc_open", "session": "main", "root": workroot,
                  "path": "sub/README.md", "focus": False}
        )
        expect(code == 0 and out["ok"] and out["result"]["pane"] == "terminal_43", out)
        stacked = last_action(36)
        expect(field_bytes(field_bytes(stacked, 1), 1) == b"hx", stacked)
        expect(field_bytes(field_bytes(stacked, 1), 2) == sub.encode(), stacked)
        expect(field_bytes(stacked, 2) == b"doc: sub/README.md", stacked)

        # Render mode uses bat and its line window.
        code, out = call(
            env, {"op": "doc_open", "session": "main", "root": workroot,
                  "path": "render.md", "line": 5, "mode": "render", "focus": False}
        )
        expect(code == 0 and out["ok"] and out["result"]["mode"] == "render", out)
        render_run = field_bytes(last_action(36), 1)
        expect(field_bytes(render_run, 1) == b"bat", render_run)
        render_args = blob_fields(render_run, 2)
        expect(b"--line-range" in render_args and b"1:30" in render_args
               and b"--highlight-line" in render_args, render_args)

        # Path and mode guards.
        code, out = call(env, {"op": "doc_open", "session": "main", "root": workroot, "path": "../escape.md"})
        expect(code == 2 and not out["ok"] and "escapes root" in out["error"], out)
        code, out = call(
            env, {"op": "doc_open", "session": "main", "root": workroot,
                  "path": "README.md", "mode": "pdf"}
        )
        expect(code == 2 and not out["ok"] and "mode must be helix or render" in out["error"], out)

        # doc_close in a fresh process succeeds only because doc_open recorded
        # pane 6 on disk; an unrecorded doc pane is refused.
        code, out = call(env, {"op": "doc_close", "session": "main", "root": workroot, "pane": "terminal_6"})
        expect(code == 0 and out["ok"] and out["result"]["closed"] == "terminal_6", out)
        expect(not os.path.exists(doc_record), "doc_close left the recorded ownership behind")
        code, out = call(env, {"op": "doc_close", "session": "main", "root": workroot, "pane": "terminal_6"})
        expect(code == 2 and not out["ok"] and "did not open it" in out["error"], out)
        code, out = call(env, {"op": "doc_close", "session": "main", "root": workroot, "pane": "terminal_1"})
        expect(code == 2 and not out["ok"] and "not a doc pane" in out["error"], out)
    finally:
        server.close()
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    run()
    print("unit: ok")
