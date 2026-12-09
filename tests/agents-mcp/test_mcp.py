#!/usr/bin/env python3
"""Exercise mcp_server.py against fixtures or the live Zellij session."""

import json
import os
import shutil
import http.client
import socket
import subprocess
import sys
import time
import urllib.error
import urllib.request
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
SERVER = os.environ.get("AGENTS_MCP_SERVER") or os.path.join(HERE, "mcp_server.py")
if not os.path.exists(SERVER):
    SERVER = os.path.abspath(os.path.join(HERE, "..", "..", "common", ".local", "bin", "agents-mcp"))
FAKE = os.path.join(HERE, "fake_zellij")

sys.path.insert(0, os.path.abspath(os.path.join(HERE, "..", "..", "common", ".local", "bin")))
import sqlite3  # noqa: E402
import struct  # noqa: E402
import threading  # noqa: E402
import zellij_rpc  # noqa: E402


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


def socket_serve(server, seen, stamps, replies):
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
            stamps.append((variant, time.monotonic()))
            reply = replies[variant]
            if isinstance(reply, list):
                reply = reply.pop(0)
            conn.sendall(struct.pack("<I", len(reply)) + reply)


def socket_start(sockdir, ident, replies):
    seen = []
    stamps = []
    server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    path = os.path.join(sockdir, ident)
    if os.path.exists(path):
        os.unlink(path)
    server.bind(path)
    server.listen(4)
    threading.Thread(target=socket_serve, args=(server, seen, stamps, replies), daemon=True).start()
    return server, seen, stamps


def socket_env(tmp, name="main", ident="deadbeefcafe"):
    """Point a server at a fake session: the socket dir plus the session index."""
    sockroot = os.path.join(tmp, "runtime")
    cacherroot = os.path.join(tmp, "cache")
    sockdir = os.path.join(sockroot, "zellij", "contract_version_1")
    cachedir = os.path.join(cacherroot, "zellij", "contract_version_1")
    os.makedirs(sockdir)
    os.makedirs(cachedir)
    # An overridden ZELLIJ_SOCKET_DIR hashes the index file name, and the
    # client globs for session_index*.sqlite, so any name under here works.
    db = sqlite3.connect(os.path.join(cachedir, "session_index-deadbeef1234.sqlite"))
    db.execute("create table sessions (name text primary key, id text)")
    db.execute("insert into sessions values (?, ?)", (name, ident))
    db.commit()
    db.close()
    return ({"ZELLIJ_SOCKET_DIR": os.path.join(sockroot, "zellij"),
             "XDG_CACHE_HOME": cacherroot}, sockdir)


def write_fixtures(root):
    tabs = [
        {"position": 0, "name": "control", "active": True, "tab_id": 0,
         "attention": {"status": "NeedsYou", "counts": {"needs_you": 1, "failed": 1, "done": 1, "working": 1, "quiet": 0, "new_output": 0}, "muted": False}},
        {"position": 1, "name": "agents", "active": False, "tab_id": 1,
         "attention": {"status": "Working", "counts": {"needs_you": 0, "failed": 0, "done": 1, "working": 1, "quiet": 0, "new_output": 0}, "muted": False}},
        {"position": 2, "name": "docs", "active": False, "tab_id": 2,
         "attention": {"status": "Idle", "counts": {"needs_you": 0, "failed": 0, "done": 0, "working": 0, "quiet": 0, "new_output": 0}, "muted": False}},
    ]
    panes = [
        {"id": 1, "tab_id": 0, "tab_name": "control", "title": "maki", "pane_command": "maki",
         "is_plugin": False, "is_floating": False, "is_suppressed": False, "exited": False, "exit_status": None,
         "attention": {"status": "NeedsYou", "source": "ProgramStatus", "text": "permission: bash", "seen": False,
                       "detail": {"kind": "permission", "progress": None}},
         "command_state": {"phase": "Running", "cwd": {"path": "/repo", "source": "Osc7"}}},
        {"id": 2, "tab_id": 1, "tab_name": "agents", "title": "shell", "pane_command": "fish",
         "is_plugin": False, "is_floating": False, "is_suppressed": False, "exited": False, "exit_status": None,
         "attention": {"status": "Working", "source": None, "text": "", "seen": False, "detail": {"kind": None}},
         "command_state": {"phase": "Running", "cwd": {"path": "/repo", "source": "Osc7"}}},
        {"id": 3, "tab_id": 1, "tab_name": "agents", "title": "done", "pane_command": "maki",
         "is_plugin": False, "is_floating": False, "is_suppressed": False, "exited": False, "exit_status": None,
         "attention": {"status": "Done", "source": "ProgramStatus", "text": "done", "seen": False, "detail": {"kind": None}},
         "command_state": {"phase": "Running", "cwd": {"path": "/repo", "source": "Osc7"}}},
        {"id": 4, "tab_id": 0, "tab_name": "control", "title": "idle", "pane_command": "fish",
         "is_plugin": False, "is_floating": False, "is_suppressed": False, "exited": False, "exit_status": None,
         "attention": {"status": "Idle", "source": None, "text": "", "seen": False, "detail": {"kind": None}},
         "command_state": {"phase": "Idle", "cwd": {"path": "/repo", "source": "Osc7"}}},
        {"id": 5, "tab_id": 0, "tab_name": "control", "title": "failed", "pane_command": "cargo",
         "is_plugin": False, "is_floating": False, "is_suppressed": False, "exited": True, "exit_status": 1,
         "attention": {"status": "Failed", "source": "CommandPane", "text": "exit 1", "seen": False, "detail": {"kind": None, "exit_code": 1}},
         "command_state": {"phase": "Exited", "cwd": {"path": "/repo", "source": "Osc7"}}},
        {"id": 6, "tab_id": 2, "tab_name": "docs", "title": "doc: README.md", "pane_command": "hx",
         "is_plugin": False, "is_floating": False, "is_suppressed": False, "exited": False, "exit_status": None,
         "attention": {"status": "Idle", "source": None, "text": "", "seen": False, "detail": {"kind": None}},
         "command_state": {"phase": "Running", "cwd": {"path": "/repo", "source": "Osc7"}}},
        {"id": 1, "tab_id": 0, "tab_name": "control", "title": "bars", "pane_command": None,
         "is_plugin": True, "is_floating": False, "is_suppressed": True, "exited": False, "exit_status": None,
         "attention": {"status": "Idle", "source": None, "text": "", "seen": False, "detail": {"kind": None}},
         "command_state": None},
    ]
    os.makedirs(root, exist_ok=True)
    for name, value in (("tabs.json", tabs), ("panes.json", panes)):
        with open(os.path.join(root, name), "w", encoding="utf-8") as handle:
            json.dump(value, handle)
    with open(os.path.join(root, "clients.txt"), "w", encoding="utf-8") as handle:
        handle.write("CLIENT_ID ZELLIJ_PANE_ID RUNNING_COMMAND\n1 terminal_2 fish\n")
    with open(os.path.join(root, "screen.txt"), "w", encoding="utf-8") as handle:
        handle.write("\n".join("line %d" % i for i in range(1, 201)) + "\n")


class Client:
    def __init__(self, env, args=None):
        self.proc = subprocess.Popen(
            [sys.executable, SERVER] + (args or []),
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            env=env,
        )
        self.next_id = 1

    def request(self, method, params=None):
        message = {"jsonrpc": "2.0", "id": self.next_id, "method": method}
        if params is not None:
            message["params"] = params
        self.next_id += 1
        self.proc.stdin.write(json.dumps(message) + "\n")
        self.proc.stdin.flush()
        line = self.proc.stdout.readline()
        if not line:
            raise AssertionError("server exited: %s" % self.proc.stderr.read())
        return json.loads(line)

    def notify(self, method):
        self.proc.stdin.write(json.dumps({"jsonrpc": "2.0", "method": method}) + "\n")
        self.proc.stdin.flush()

    def call(self, name, arguments=None):
        response = self.request("tools/call", {"name": name, "arguments": arguments or {}})
        result = response["result"]
        text = result["content"][0]["text"]
        return result, (json.loads(text) if not result.get("isError") else text)

    def close(self):
        self.proc.stdin.close()
        self.proc.wait(timeout=5)


def expect(condition, message):
    if not condition:
        raise AssertionError(message)


def http_unit(root, workroot, env):
    port = 18765
    proc = subprocess.Popen(
        [sys.executable, SERVER, "--http", "--port", str(port), "--session", "main", "--root", workroot],
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=env,
    )
    url = "http://127.0.0.1:%d/mcp" % port

    def post(payload, accept="application/json", headers=None):
        merged = {"Content-Type": "application/json", "Accept": accept}
        if headers:
            merged.update(headers)
        request = urllib.request.Request(
            url, data=json.dumps(payload).encode(), method="POST", headers=merged,
        )
        with urllib.request.urlopen(request, timeout=10) as response:
            return response.status, response.headers, response.read().decode()

    try:
        for _ in range(50):
            try:
                socket.create_connection(("127.0.0.1", port), timeout=0.2).close()
                break
            except OSError:
                time.sleep(0.1)
        else:
            raise AssertionError("http server did not start: %s" % proc.stderr.read())

        status, headers, body = post({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18"}})
        expect(status == 200, body)
        expect(headers.get("Content-Type") == "application/json", headers)
        expect(headers.get("Mcp-Session-Id"), headers)
        expect(json.loads(body)["result"]["serverInfo"]["name"] == "agents-mcp", body)

        status, _, body = post({"jsonrpc": "2.0", "id": 2, "method": "tools/list"})
        expect(status == 200 and any(t["name"] == "session_info" for t in json.loads(body)["result"]["tools"]), body)

        status, _, body = post({"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "session_info", "arguments": {}}})
        payload = json.loads(json.loads(body)["result"]["content"][0]["text"])
        expect(payload["attention_counts"]["needs_you"] == 1, payload)

        status, _, body = post({"jsonrpc": "2.0", "id": 4, "method": "ping"}, accept="text/event-stream")
        expect(status == 200 and body.startswith("event: message\ndata: "), body)
        expect(json.loads(body.split("data: ", 1)[1])["result"] == {}, body)

        status, _, body = post({"jsonrpc": "2.0", "method": "notifications/initialized"})
        expect(status == 202, body)

        try:
            urllib.request.urlopen(urllib.request.Request(url, method="GET"), timeout=5)
            raise AssertionError("GET should be 405")
        except urllib.error.HTTPError as exc:
            expect(exc.code == 405, exc.code)

        try:
            post({"jsonrpc": "2.0", "id": 5, "method": "ping"}, headers={"Mcp-Session-Id": "bogus"})
            raise AssertionError("bogus session should be 404")
        except urllib.error.HTTPError as exc:
            expect(exc.code == 404, exc.code)

        raw = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
        raw.putrequest("POST", "/mcp", skip_host=True)
        raw.putheader("Host", "evil.example")
        raw.putheader("Content-Type", "application/json")
        raw.putheader("Content-Length", "2")
        raw.endheaders(b"{}")
        expect(raw.getresponse().status == 403, "bad Host should be 403")
        raw.close()

        raw = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
        raw.putrequest("POST", "/mcp")
        raw.putheader("Content-Type", "application/json")
        raw.putheader("Content-Length", "-1")
        raw.endheaders()
        expect(raw.getresponse().status == 413, "negative Content-Length should be 413")
        raw.close()

        raw = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
        raw.request("DELETE", "/mcp", headers={"Mcp-Session-Id": "bogus"})
        expect(raw.getresponse().status == 404, "bad DELETE session should be 404")
        raw.close()

        try:
            post({"jsonrpc": "2.0", "id": 5, "method": "ping"}, headers={"Origin": "https://evil.example"})
            raise AssertionError("cross-origin POST should be 403")
        except urllib.error.HTTPError as exc:
            expect(exc.code == 403, exc.code)

        try:
            post({"jsonrpc": "2.0", "id": 6, "method": "ping"}, headers={"Content-Type": "text/plain"})
            raise AssertionError("non-json POST should be 415")
        except urllib.error.HTTPError as exc:
            expect(exc.code == 415, exc.code)
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            proc.kill()


def session(parent, args=None):
    client = Client(parent, args)
    client.request("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "test", "version": "0"}})
    client.notify("notifications/initialized")
    return client


def socket_unit(env):
    """The read and write tools over a fake server socket, and its error path."""
    tmp = tempfile.mkdtemp(prefix="zellij-socket.")
    try:
        overrides, sockdir = socket_env(tmp)
        ident = "deadbeefcafe"

        docroot = os.path.join(tmp, "docsroot")
        os.makedirs(docroot)
        with open(os.path.join(docroot, "README.md"), "w", encoding="utf-8") as handle:
            handle.write("# readme\n")

        ipc = dict(env)
        ipc.update(overrides)

        pane = {"id": 99, "tab_id": 3, "tab_name": "socket", "title": "from the socket",
                "pane_command": "socket-cmd", "is_plugin": False, "is_floating": False,
                "is_suppressed": False, "exited": False, "exit_status": None,
                "attention": {"status": "NeedsYou", "source": None, "text": "socket attention",
                              "seen": False, "detail": {"kind": None}},
                "command_state": {"phase": "Running", "cwd": {"path": "/socket", "source": "Osc7"}}}
        helix = {"id": 6, "tab_id": 3, "tab_name": "socket", "title": "doc: README.md",
                 "pane_command": "hx", "is_plugin": False, "is_floating": False,
                 "is_suppressed": False, "exited": False, "exit_status": None,
                 "attention": {"status": "Idle", "source": None, "text": "",
                               "seen": False, "detail": {"kind": None}},
                 "command_state": {"phase": "Running", "cwd": {"path": "/socket", "source": "Osc7"}}}
        tab = {"tab_id": 3, "position": 0, "name": "socket", "active": True,
               "attention": {"status": "NeedsYou", "counts": {"needs_you": 1, "failed": 0, "done": 0,
                                                             "working": 0, "quiet": 0, "new_output": 0}}}
        replies = {98: socket_log(json.dumps([pane, helix])), 104: socket_log(json.dumps([tab])),
                   86: socket_log(["CLIENT_ID ZELLIJ_PANE_ID RUNNING_COMMAND", "1 terminal_99 fish"]),
                   15: socket_log(["socket screen"])}
        server, seen, stamps = socket_start(sockdir, ident, replies)
        client = session(ipc, ["--root", docroot])
        try:
            _, info = client.call("session_info", {})
            expect([t["name"] for t in info["tabs"]] == ["socket"], info)
            expect(info["clients"] == ["1 terminal_99 fish"], info)
            expect(info["attention_counts"]["needs_you"] == 1, info)
            _, tab_rows = client.call("tab_list", {})
            expect([t["name"] for t in tab_rows["tabs"]] == ["socket"], tab_rows)
            _, attention = client.call("attention_list", {})
            expect([row["title"] for row in attention["attention"]] == ["from the socket"], attention)
            _, read = client.call("pane_read", {"pane": 99, "lines": 5})
            expect(read["text"] == "socket screen", read)
            variants = {next(field for field, _, _ in zellij_rpc._fields(
                field_bytes(field_bytes(body, 9), 1))) for body in seen}
            expect(variants == {98, 104, 86, 15}, variants)

            # The write tools: one action each, encoded the way the CLI encodes it.
            replies.update({
                125: socket_log([]), 126: socket_log([]), 135: socket_log([]), 88: socket_log([]),
                34: socket_log(["terminal_41"]), 33: socket_log(["terminal_42"]), 36: socket_log(["terminal_43"]),
                42: socket_log(["7"]), 48: socket_log([]), 101: socket_log([]), 102: socket_log([]),
                99: socket_log([]), 100: socket_log([]),
            })

            def action_body(variant):
                for body in reversed(seen):
                    action = field_bytes(field_bytes(body, 9), 1)
                    if next(field for field, _, _ in zellij_rpc._fields(action)) == variant:
                        return field_bytes(action, variant)
                raise AssertionError("no action %d was sent" % variant)

            def action_payloads(variant):
                payloads = []
                for body in seen:
                    action = field_bytes(field_bytes(body, 9), 1)
                    if next(field for field, _, _ in zellij_rpc._fields(action)) == variant:
                        payloads.append(field_bytes(action, variant))
                return payloads

            def number(buf, want):
                for field, wire, value in zellij_rpc._fields(buf):
                    if field == want and wire == 0:
                        return value
                return None

            _, spawn = client.call("pane_spawn", {"command": "hx", "args": ["a.md"], "tab": 3, "no_focus": True})
            expect(spawn["pane"] == "terminal_41", spawn)
            tiled = action_body(34)
            expect(number(tiled, 9) == 3 and number(tiled, 10) == 1, tiled)
            run_command = field_bytes(tiled, 2)
            expect(field_bytes(run_command, 1) == b"hx" and field_bytes(run_command, 2) == b"a.md", run_command)
            expect(number(run_command, 5) == 1, run_command)
            expect(field_bytes(run_command, 3), run_command)

            _, floating = client.call("pane_spawn", {"command": "hx", "floating": True, "pinned": True, "close_on_exit": True})
            expect(floating["pane"] == "terminal_42", floating)
            floating_action = action_body(33)
            expect(number(field_bytes(floating_action, 3), 5) == 1, floating_action)
            expect(number(field_bytes(floating_action, 1), 5) is None, floating_action)

            _, stacked = client.call("pane_spawn", {"command": "hx", "stacked": True})
            expect(stacked["pane"] == "terminal_43", stacked)
            expect(bool(field_bytes(action_body(36), 1)), "stacked carries its command")

            result, focused = client.call("pane_focus", {"pane": "terminal_99"})
            expect(focused["focused"] == "terminal_99", focused)
            expect(number(field_bytes(action_body(135), 1), 1) == 99, action_body(135))

            # Closing is not ownership-gated: a foreign pane closes with its
            # attention still guarded, while rename stays owned.
            result, closed = client.call("pane_close", {"pane": "terminal_99", "force": True})
            expect(not result["isError"] and closed["closed"] == "terminal_99", closed)
            expect(number(field_bytes(action_body(125), 1), 1) == 99, action_body(125))
            result, text = client.call("pane_rename", {"pane": "terminal_99", "name": "worker"})
            expect(result["isError"] and "did not spawn" in text, text)


            result, stack = client.call("panes_stack", {"panes": ["terminal_1", "plugin_1"]})
            expect(stack["stacked"] == ["terminal_1", "plugin_1"], stack)
            stacked_panes = [value for field, _, value in zellij_rpc._fields(action_body(88)) if field == 1]
            expect([number(value, 1) for value in stacked_panes] == [1, None], stacked_panes)
            expect([number(value, 2) for value in stacked_panes] == [None, 1], stacked_panes)

            result, text = client.call("panes_stack", {"panes": ["terminal_1", "pane-2"]})
            expect(result["isError"] and "Malformed pane ids: pane-2" in text, text)

            result, by_id = client.call("tab_focus", {"id": 5})
            expect(by_id["focused_tab"] == 5, by_id)
            expect(number(action_body(101), 1) == 5, action_body(101))

            result, by_name = client.call("tab_focus", {"name": "agents"})
            expect(by_name["focused_tab"] == "agents", by_name)
            expect(field_bytes(action_body(48), 1) == b"agents", action_body(48))

            result, text = client.call("tab_close", {"id": 3})
            expect(result["isError"] and "refusing to close" in text, text)
            result, text = client.call("tab_close", {"id": 3, "force": True})
            expect(result["isError"] and "no dispatch owns it" in text, text)

            # The doc tools: helix typing and the pane actions ride the same socket.
            replies[42] = socket_log(["3"])
            target = os.path.realpath(os.path.join(docroot, "README.md"))
            result, opened = client.call("doc_open", {"path": "README.md", "focus": False})
            expect(not result["isError"], opened)
            expect(opened == {"session": "main", "path": target, "mode": "helix", "tab": 3,
                              "pane": "6", "focused": False}, opened)
            initial = field_bytes(field_bytes(action_body(42), 8), 1)
            expect(field_bytes(initial, 1) == b"hx" and field_bytes(initial, 2) == target.encode(), initial)
            expect(field_bytes(action_body(126), 2) == b"doc: README.md", action_body(126))

            before = len(stamps)
            result, opened = client.call("doc_open", {"path": "README.md", "line": 10, "col": 5, "focus": False})
            expect(not result["isError"] and opened.get("reused") is True, opened)
            typing = action_payloads(99)
            expect([field_bytes(payload, 2) for payload in typing] == [b":open " + target.encode() + b":10:5"], typing)
            expect(number(field_bytes(typing[-1], 1), 1) == 6, typing[-1])
            keys = [field_bytes(payload, 2) for payload in action_payloads(100)]
            expect(keys == [b"\x1b", b"\r"], keys)
            # crossterm reads ESC and the next byte from one buffer as Alt+<char>,
            # so the ':' must arrive after the escape has been consumed.
            esc_at = next(at for variant, at in stamps[before:] if variant == 100)
            chars_at = next(at for variant, at in stamps[before:] if variant == 99)
            expect(chars_at - esc_at >= 0.04, "no settle between Esc and ':open'")

            result, revealed = client.call("doc_reveal", {"path": "README.md"})
            expect(not result["isError"] and revealed.get("reused") is True, revealed)

            result, reloaded = client.call("doc_reload", {"pane": "terminal_6"})
            expect(not result["isError"] and reloaded == {"session": "main", "reloaded": "terminal_6"}, reloaded)
            expect(field_bytes(action_payloads(99)[-1], 2) == b":reload", action_payloads(99)[-1])
            keys = [field_bytes(payload, 2) for payload in action_payloads(100)]
            expect(keys == [b"\x1b", b"\r", b"\r"], keys)

            result, focused_doc = client.call("doc_focus", {"pane": "terminal_6"})
            expect(not result["isError"] and focused_doc == {"session": "main", "focused": "terminal_6"}, focused_doc)

            result, closed_doc = client.call("doc_close", {"pane": "terminal_6"})
            expect(not result["isError"] and closed_doc == {"session": "main", "closed": "terminal_6"}, closed_doc)
            expect(number(field_bytes(action_body(125), 1), 1) == 6, action_body(125))

            expect(all(number(field_bytes(body, 9), 4) == 1 for body in seen), "is_cli_client")
        finally:
            client.close()
            server.close()

        # A LogError reply is a failure with the server's own text, not "invalid JSON".
        server, _, _ = socket_start(sockdir, ident, {98: zellij_rpc._blob(6, zellij_rpc._blob(1, "Timeout listing panes")) + zellij_rpc._blob(2, b"")})
        client = session(ipc)
        try:
            result, text = client.call("pane_list", {})
            expect(result.get("isError") and "Timeout listing panes" in text, text)
        finally:
            client.close()
            server.close()

        # Pane id 0 is a pane, not a missing argument.
        zero = dict(pane, id=0)
        zero_helix = dict(helix, id=0)
        replies = {98: socket_log(json.dumps([zero])), 104: socket_log(json.dumps([tab])),
                   86: socket_log(["1 terminal_0 fish"]), 15: socket_log(["zero screen"]),
                   99: socket_log([]), 100: socket_log([]), 125: socket_log([]),
                   126: socket_log([]), 135: socket_log([])}
        server, seen, _ = socket_start(sockdir, ident, replies)
        client = session(ipc)
        try:
            _, read = client.call("pane_read", {"pane": 0, "lines": 3})
            expect(read["text"] == "zero screen", read)
            result, focused = client.call("pane_focus", {"pane": 0})
            expect(not result["isError"] and focused["focused"] == "0", focused)
            result, text = client.call("pane_rename", {"pane": 0, "name": "zero"})
            expect(result["isError"] and "did not spawn" in text, text)
            result, closed = client.call("pane_close", {"pane": 0, "force": True})
            expect(not result["isError"] and closed["closed"] == "0", closed)
        finally:
            client.close()
            server.close()

        replies[98] = socket_log(json.dumps([zero_helix]))
        server, seen, _ = socket_start(sockdir, ident, replies)
        client = session(ipc, ["--root", docroot])
        try:
            result, reloaded = client.call("doc_reload", {"pane": 0})
            expect(not result["isError"] and reloaded["reloaded"] == "0", reloaded)
            result, updated = client.call("doc_update", {"path": "README.md", "content": "zero\n", "pane": 0, "force": True})
            expect(not result["isError"] and updated["reloaded"] == "0", updated)
        finally:
            client.close()
            server.close()

        # An empty reply is retried on the socket rather than a CLI fallback.
        replies = {98: [socket_log([]), socket_log(json.dumps([pane]))]}
        server, _, _ = socket_start(sockdir, ident, replies)
        client = session(ipc)
        try:
            _, rows = client.call("pane_list", {})
            expect([row["title"] for row in rows["panes"]] == ["from the socket"], rows)
        finally:
            client.close()
            server.close()

        # No socket for the session: a ToolError naming the session, not a fallback.
        missing = dict(ipc)
        missing["ZELLIJ_SOCKET_DIR"] = os.path.join(tmp, "empty")
        client = session(missing)
        try:
            result, text = client.call("pane_list", {})
            expect(result.get("isError") and "'main' is unavailable" in text, text)
        finally:
            client.close()
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def close_emptied_tab_unit(env):
    """Closing a tab's last terminal pane closes the tab; another pane keeps it."""
    tmp = tempfile.mkdtemp(prefix="zellij-close.")
    try:
        overrides, sockdir = socket_env(tmp)
        ident = "deadbeefcafe"

        def pane(pid, tab_id):
            return {"id": pid, "tab_id": tab_id, "tab_name": "tab %d" % tab_id,
                    "title": "pane %d" % pid, "pane_command": "fish", "is_plugin": False,
                    "is_floating": False, "is_suppressed": False, "exited": False,
                    "exit_status": None,
                    "attention": {"status": "Idle", "source": None, "text": "",
                                  "seen": False, "detail": {"kind": None}},
                    "command_state": {"phase": "Idle", "cwd": {"path": "/", "source": None}}}

        solo = pane(7, 4)
        neighbor = pane(8, 5)
        closing = pane(9, 5)

        replies = {125: socket_log([]), 102: socket_log([])}
        server, seen, _ = socket_start(sockdir, ident, replies)
        client = session(dict(env, **overrides))
        try:
            def variants():
                return [next(field for field, _, _ in zellij_rpc._fields(
                    field_bytes(field_bytes(body, 9), 1))) for body in seen]

            def last(variant):
                for body in reversed(seen):
                    action = field_bytes(field_bytes(body, 9), 1)
                    if next(field for field, _, _ in zellij_rpc._fields(action)) == variant:
                        return field_bytes(action, variant)
                raise AssertionError("no action %d was sent" % variant)

            # The guard lists the pane, then the post-close list has no terminal
            # pane left in tab 4, so the tab closes with it.
            replies[98] = [socket_log(json.dumps([solo])), socket_log(json.dumps([]))]
            result, closed = client.call("pane_close", {"pane": "terminal_7"})
            expect(not result["isError"] and closed["closed"] == "terminal_7", closed)
            expect(102 in variants(), variants())
            expect(number_field(last(102), 1) == 4, last(102))

            # Tab 5 still holds terminal_8, so closing terminal_9 leaves it.
            seen.clear()
            replies[98] = [socket_log(json.dumps([neighbor, closing])),
                           socket_log(json.dumps([neighbor]))]
            result, closed = client.call("pane_close", {"pane": "terminal_9"})
            expect(not result["isError"] and closed["closed"] == "terminal_9", closed)
            expect(102 not in variants(), variants())

            # terminal_8 can exit between the guard's listing and the close.
            # The post-close listing is authoritative, so tab 5 must still go.
            seen.clear()
            replies[98] = [socket_log(json.dumps([neighbor, closing])),
                           socket_log(json.dumps([]))]
            result, closed = client.call("pane_close", {"pane": "terminal_9"})
            expect(not result["isError"] and closed["closed"] == "terminal_9", closed)
            expect(102 in variants(), variants())
            expect(number_field(last(102), 1) == 5, last(102))
        finally:
            client.close()
            server.close()
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def doc_close_emptied_tab_unit(env):
    """doc_close closes the docs tab once its last document pane is gone."""
    tmp = tempfile.mkdtemp(prefix="zellij-doc-close.")
    try:
        overrides, sockdir = socket_env(tmp)
        ident = "deadbeefcafe"
        docroot = os.path.join(tmp, "docsroot")
        os.makedirs(docroot)
        with open(os.path.join(docroot, "README.md"), "w", encoding="utf-8") as handle:
            handle.write("# readme\n")

        doc = {"id": 6, "tab_id": 6, "tab_name": "docs", "title": "doc: README.md",
               "pane_command": "hx", "is_plugin": False, "is_floating": False,
               "is_suppressed": False, "exited": False, "exit_status": None,
               "attention": {"status": "Idle", "source": None, "text": "",
                             "seen": False, "detail": {"kind": None}},
               "command_state": {"phase": "Running", "cwd": {"path": "/docs", "source": "Osc7"}}}
        docs_tab = {"tab_id": 6, "position": 0, "name": "docs", "active": True,
                    "attention": {"status": "Idle", "counts": {"needs_you": 0, "failed": 0,
                                                              "done": 0, "working": 0,
                                                              "quiet": 0, "new_output": 0}}}
        # doc_open lists the docs panes once, doc_close twice, then the emptied
        # tab's post-close listing.
        replies = {
            98: [socket_log(json.dumps([doc])), socket_log(json.dumps([doc])),
                 socket_log(json.dumps([doc])), socket_log(json.dumps([]))],
            104: socket_log(json.dumps([docs_tab])),
            125: socket_log([]),
            102: socket_log([]),
        }
        server, seen, _ = socket_start(sockdir, ident, replies)
        client = session(dict(env, **overrides), ["--root", docroot])
        try:
            def last(variant):
                for body in reversed(seen):
                    action = field_bytes(field_bytes(body, 9), 1)
                    if next(field for field, _, _ in zellij_rpc._fields(action)) == variant:
                        return field_bytes(action, variant)
                raise AssertionError("no action %d was sent" % variant)

            result, opened = client.call("doc_open", {"path": "README.md", "focus": False})
            expect(not result["isError"] and opened["pane"] == "6", opened)

            result, closed = client.call("doc_close", {"pane": "terminal_6"})
            expect(not result["isError"] and closed == {"session": "main", "closed": "terminal_6"}, closed)
            expect(number_field(field_bytes(last(125), 1), 1) == 6, last(125))
            expect(number_field(last(102), 1) == 6, last(102))
        finally:
            client.close()
            server.close()
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def recv_exact(conn, size):
    buf = b""
    while len(buf) < size:
        chunk = conn.recv(size - len(buf))
        if not chunk:
            raise AssertionError("socket closed mid-frame")
        buf += chunk
    return buf


def unit():
    root = tempfile.mkdtemp(prefix="agents-mcp-fixtures.")
    workroot = tempfile.mkdtemp(prefix="agents-mcp-root.")
    with open(os.path.join(workroot, "README.md"), "w", encoding="utf-8") as handle:
        handle.write("# readme\n")
    write_fixtures(root)
    env = dict(os.environ)
    # The fake CLI stays on PATH for the layout paths; everything else is socket.
    env["PATH"] = FAKE + os.pathsep + env.get("PATH", "")
    env["FIX"] = root
    env["AGENTS_SESSION"] = "main"
    state = tempfile.mkdtemp(prefix="agents-state.")
    env["XDG_STATE_HOME"] = state
    workers = os.path.join(state, "agents", "workers")
    os.makedirs(workers)
    with open(os.path.join(workers, "w1.json"), "w", encoding="utf-8") as handle:
        json.dump({"tab": 1, "pane": "terminal_2"}, handle)
    socktmp = tempfile.mkdtemp(prefix="agents-mcp-socket.")
    overrides, sockdir = socket_env(socktmp)
    env.update(overrides)
    replies = {
        98: socket_log(open(os.path.join(root, "panes.json"), encoding="utf-8").read()),
        104: socket_log(open(os.path.join(root, "tabs.json"), encoding="utf-8").read()),
        86: socket_log(open(os.path.join(root, "clients.txt"), encoding="utf-8").read().splitlines()),
        15: socket_log(open(os.path.join(root, "screen.txt"), encoding="utf-8").read().splitlines()),
        33: socket_log(["terminal_9"]), 34: socket_log(["terminal_9"]),
        36: socket_log(["terminal_9"]), 42: socket_log(["2"]),
    }
    for variant in (48, 88, 99, 100, 101, 102, 125, 126, 135, 152, 154):
        replies[variant] = socket_log([])
    server, seen, stamps = socket_start(sockdir, "deadbeefcafe", replies)

    def last_payload(variant):
        for body in reversed(seen):
            action = field_bytes(field_bytes(body, 9), 1)
            if next(field for field, _, _ in zellij_rpc._fields(action)) == variant:
                return field_bytes(action, variant)
        raise AssertionError("no action %d was sent" % variant)

    client = Client(env, ["--root", workroot])
    try:
        init = client.request("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "test", "version": "0"}})
        expect(init["result"]["serverInfo"]["name"] == "agents-mcp", init)
        client.notify("notifications/initialized")

        tools = client.request("tools/list")["result"]["tools"]
        names = {tool["name"] for tool in tools}
        expect({"session_info", "pane_list", "pane_read", "attention_list"} <= names, names)
        expect("pane_spawn" in names and "doc_open" in names, names)
        import importlib.machinery
        import importlib.util
        import inspect
        loader = importlib.machinery.SourceFileLoader("agents_mcp_under_test", SERVER)
        spec = importlib.util.spec_from_loader(loader.name, loader)
        module = importlib.util.module_from_spec(spec)
        loader.exec_module(module)
        expect({tool["name"] for tool in module.TOOLS} == set(module.HANDLERS), "TOOLS/HANDLERS drift")
        expect(module.WRITE_TOOLS == set(module.HANDLERS) - module.READ_TOOLS, "WRITE_TOOLS drift")
        expect("owned" not in inspect.signature(module.guard_close).parameters,
               inspect.signature(module.guard_close))

        info = client.request("tools/call", {"name": "session_info", "arguments": {}})["result"]
        payload = json.loads(info["content"][0]["text"])
        expect(payload["session"] == "main", payload)
        expect(payload["attention_counts"]["needs_you"] == 1, payload)
        expect(payload["panes"]["terminal"] == 6, payload)
        expect(payload["panes"]["plugin"] == 1, payload)

        _, panes = client.call("pane_list", {})
        expect(len(panes["panes"]) == 6, panes)
        expect(panes["panes"][0]["id"] == 1, panes)

        _, tab0 = client.call("pane_list", {"tab": 0})
        expect({row["id"] for row in tab0["panes"]} == {1, 4, 5}, tab0)

        _, plugins = client.call("pane_list", {"include_plugins": True})
        expect(any(row["is_plugin"] for row in plugins["panes"]), plugins)

        _, read = client.call("pane_read", {"pane": "terminal_1", "lines": 5})
        expect(read["text"].splitlines() == ["line %d" % i for i in range(196, 201)], read)

        _, attention = client.call("attention_list", {})
        statuses = [row["attention"]["status"] for row in attention["attention"]]
        expect(statuses == ["NeedsYou", "Failed", "Working"], statuses)

        _, attention_done = client.call("attention_list", {"include_done": True})
        expect("Done" in [row["attention"]["status"] for row in attention_done["attention"]], attention_done)

        _, error = client.call("pane_read", {})
        expect("pane is required" in error, error)

        _, missing = client.call("nope", {})
        expect("unknown tool" in missing, missing)

        result, text = client.call("pane_spawn", {"command": "maki", "args": ["--session-id", "x", "hi"], "tab": 1, "stacked": True, "no_focus": True, "name": "worker"})
        expect(result["isError"] is False and text["pane"] == "terminal_9", text)
        stacked = last_payload(36)
        expect(number_field(stacked, 4) == 1 and number_field(stacked, 5) == 1, stacked)
        run = field_bytes(stacked, 1)
        expect(field_bytes(run, 1) == b"maki", run)
        expect(blob_fields(run, 2) == [b"--session-id", b"x", b"hi"], run)

        result, text = client.call("pane_spawn", {"command": "hx", "pinned": True})
        expect(result["isError"] and "pinned requires floating" in text, text)

        result, text = client.call("pane_spawn", {"command": "hx", "stacked": True, "floating": True})
        expect(result["isError"] and "stacked conflicts" in text, text)

        result, text = client.call("pane_focus", {"pane": "terminal_2"})
        expect(result["isError"] is False and text["focused"] == "terminal_2", text)

        result, text = client.call("pane_close", {"pane": "terminal_1"})
        expect(result["isError"] and "refusing to close" in text, text)
        result, closed = client.call("pane_close", {"pane": "terminal_1", "force": True})
        expect(not result["isError"] and closed["closed"] == "terminal_1", closed)
        result, text = client.call("pane_close", {"pane": "terminal_5"})
        expect(result["isError"] and "Failed" in text, text)
        result, closed = client.call("pane_close", {"pane": "terminal_5", "force": True})
        expect(not result["isError"] and closed["closed"] == "terminal_5", closed)
        # Force covers unseen attention, not ownership: a quiet foreign pane
        # closes without it, while tab close stays ownership-gated.
        result, closed = client.call("pane_close", {"pane": "terminal_3"})
        expect(not result["isError"] and closed["closed"] == "terminal_3", closed)
        result, closed = client.call("tab_close", {"id": 1})
        expect(not result["isError"] and closed["closed_tab"] == 1, closed)

        result, text = client.call("tab_close", {"id": 0})
        expect(result["isError"] and "refusing to close" in text, text)
        result, text = client.call("tab_close", {"id": 0, "force": True})
        expect(result["isError"] and "no dispatch owns it" in text, text)

        result, text = client.call("tab_focus", {"id": 1})
        expect(result["isError"] is False, text)
        result, text = client.call("tab_focus", {"name": "agents"})
        expect(result["isError"] is False, text)

        result, text = client.call("panes_stack", {"panes": ["terminal_1", "terminal_2"]})
        expect(result["isError"] is False, text)

        result, text = client.call("doc_open", {"path": "README.md", "line": 10, "col": 5, "focus": False})
        expect(result["isError"] is False and text["pane"] == "6" and text.get("reused"), text)
        target = os.path.realpath(os.path.join(workroot, "README.md"))
        spec = field_bytes(last_payload(99), 2)
        expect(spec == b":open " + target.encode() + b":10:5", spec)

        result, text = client.call("doc_open", {"path": "README.md", "line": 5, "mode": "render", "focus": False})
        expect(result["isError"] is False and text["mode"] == "render", text)
        render_run = field_bytes(last_payload(36), 1)
        expect(field_bytes(render_run, 1) == b"bat", render_run)
        render_args = blob_fields(render_run, 2)
        expect(b"--line-range" in render_args and b"1:30" in render_args
               and b"--highlight-line" in render_args, render_args)

        result, text = client.call("doc_reveal", {"path": "README.md"})
        expect(result["isError"] is False and text["pane"] == "6", text)

        result, text = client.call("doc_update", {"path": "notes.md", "content": "one", "pane": "terminal_6"})
        expect(result["isError"] is False and text["bytes"] == 3 and text["reloaded"] == "terminal_6", text)
        with open(os.path.join(workroot, "notes.md"), "w", encoding="utf-8") as handle:
            handle.write("human")
        result, text = client.call("doc_update", {"path": "notes.md", "content": "two"})
        expect(result["isError"] and "conflict" in text, text)
        result, text = client.call("doc_update", {"path": "notes.md", "content": "two", "force": True})
        expect(result["isError"] is False, text)
        expect(open(os.path.join(workroot, "notes.md"), encoding="utf-8").read() == "two", "write")

        result, text = client.call("doc_open", {"path": "../escape.md"})
        expect(result["isError"] and "escapes root" in text, text)

        result, text = client.call("doc_reload", {"pane": "terminal_6"})
        expect(result["isError"] is False and text["reloaded"] == "terminal_6", text)
        result, text = client.call("doc_focus", {"pane": "terminal_6"})
        expect(result["isError"] is False, text)
        result, text = client.call("doc_close", {"pane": "terminal_6"})
        expect(result["isError"] is False, text)

        _, tab_string = client.call("pane_list", {"tab": "0"})
        expect(len(tab_string["panes"]) == 3, tab_string)

        result, text = client.call("pane_read", {"pane": "terminal_1", "lines": "abc"})
        expect(result["isError"] and "must be an integer" in text, text)

        result, text = client.call("pane_read", {"pane": "terminal_999"})
        expect(result["isError"] and "pane not found" in text, text)

        result, text = client.call("pane_close", {"pane": "terminal_1", "force": "false"})
        expect(result["isError"] and "refusing" in text, text)

        result, closed = client.call("pane_close", {"pane": "plugin_1", "force": True})
        expect(not result["isError"] and closed["closed"] == "plugin_1", closed)

        result, text = client.call("doc_reload", {"pane": "terminal_1"})
        expect(result["isError"] and "only targets helix" in text, text)

        result, text = client.call("doc_open", {"path": "README.md", "tab": "freshdocs", "focus": False})
        expect(result["isError"] is False and text["pane"] == "6", text)
        expect(field_bytes(last_payload(42), 5) == b"freshdocs", last_payload(42))

        os.makedirs(os.path.join(workroot, "sub"))
        with open(os.path.join(workroot, "sub", "README.md"), "w", encoding="utf-8") as handle:
            handle.write("sub\n")
        result, text = client.call("doc_open", {"path": "sub/README.md", "focus": False})
        expect(result["isError"] is False and text["pane"] == "terminal_9", text)
        result, text = client.call("doc_reveal", {"path": "sub/README.md"})
        expect(result["isError"] is False and text["pane"] == "terminal_9", text)

        result, text = client.call("doc_update", {"path": "reload.md", "content": "x", "pane": "terminal_1"})
        expect(result["isError"] is False and "only targets helix" in (text["reload_error"] or ""), text)

        result, text = client.call("doc_update", {"path": "big.md", "content": "x" * (1024 * 1024 + 1)})
        expect(result["isError"] and "exceeds" in text, text)

        client.proc.stdin.write(json.dumps({"jsonrpc": "2.0", "method": "notifications/progress"}) + "\n")
        client.proc.stdin.flush()
        response = client.request("ping")
        expect(response.get("result") == {}, response)

        result, text = client.call("doc_update", {"path": ".claude/settings.json", "content": "{}"})
        expect(result["isError"] and "protected path" in text, text)

        outside = tempfile.mkdtemp(prefix="agents-mcp-outside.")
        victim = os.path.join(outside, "victim")
        with open(victim, "w", encoding="utf-8") as handle:
            handle.write("safe\n")
        os.symlink(victim, os.path.join(workroot, "escape-link"))
        result, text = client.call("doc_update", {"path": "escape-link", "content": "owned", "force": True})
        expect(result["isError"] and "escapes root" in text, text)
        expect(open(victim, encoding="utf-8").read() == "safe\n", "outside untouched")

        secret = os.path.join(workroot, "secret.md")
        with open(secret, "w", encoding="utf-8") as handle:
            handle.write("old\n")
        os.chmod(secret, 0o600)
        result, text = client.call("doc_update", {"path": "secret.md", "content": "new\n", "force": True})
        expect(result["isError"] is False, text)
        expect(os.stat(secret).st_mode & 0o777 == 0o600, "mode preserved")

        current_hash = __import__("hashlib").sha256(b"new\n").hexdigest()
        result, text = client.call("doc_update", {"path": "secret.md", "content": "three\n", "expected_sha256": current_hash})
        expect(result["isError"] is False, text)
        result, text = client.call("doc_update", {"path": "ghost.md", "content": "x", "expected_sha256": "deadbeef"})
        expect(result["isError"] and "does not exist" in text, text)

        response = client.request("tools/call", [])
        expect("error" in response, response)

        ro = Client(env, ["--read-only"])
        try:
            names = {tool["name"] for tool in ro.request("tools/list")["result"]["tools"]}
            expect("pane_spawn" not in names and "doc_open" not in names and "session_info" in names, names)
            result, text = ro.call("pane_spawn", {"command": "hx"})
            expect(result["isError"] and "read-only" in text, text)
        finally:
            ro.close()

        bad_env = dict(env)
        bad_env["AGENTS_SESSION"] = "missing"
        bad = Client(bad_env)
        try:
            result, text = bad.call("session_info", {})
            expect(result["isError"] and "'missing' is unavailable" in text, text)
        finally:
            bad.close()
        # A verified run: the task lives under the agents state root, the
        # worktree has a commit past the base, and the gate is the task's own.
        repo = os.path.join(workroot, "repo")
        os.makedirs(repo)
        def git(*args):
            subprocess.run(["git", "-C", repo, *args], check=True, capture_output=True, text=True)
        git("init", "-q", "-b", "main")
        git("config", "user.email", "test@example.com")
        git("config", "user.name", "test")
        with open(os.path.join(repo, "README.md"), "w", encoding="utf-8") as handle:
            handle.write("one\n")
        git("add", "README.md")
        git("commit", "-qm", "init")
        base = subprocess.run(["git", "-C", repo, "rev-parse", "HEAD"], capture_output=True, text=True).stdout.strip()
        with open(os.path.join(repo, "FOO.txt"), "w", encoding="utf-8") as handle:
            handle.write("done\n")
        git("add", "FOO.txt")
        git("commit", "-qm", "feat: add FOO")
        task_dir = os.path.join(state, "agents", "runs", "run1", "tasks", "t")
        os.makedirs(os.path.join(task_dir, "inbox"))
        with open(os.path.join(task_dir, "task.toml"), "w", encoding="utf-8") as handle:
            handle.write(
                'schema = 1\nrun = "run1"\ntask = "t"\ngoal = "add FOO"\n'
                'repo = "%s"\nbase = "%s"\nworktree = "%s"\n'
                'gate = "true"\ndeadline_s = 60\ncreated = "2026-12-02T00:00:00Z"\n'
                % (repo, base, repo)
            )
        with open(os.path.join(task_dir, "result.json"), "w", encoding="utf-8") as handle:
            json.dump({"schema": 1, "run": "run1", "task": "t", "exit_code": 0,
                       "seconds": 1.0, "summary": "did it", "budget": {"turns": 1, "cost_usd": 0}}, handle)
        with open(os.path.join(task_dir, "status"), "w", encoding="utf-8") as handle:
            handle.write("exited\n")

        result, verdict = client.call("run_collect", {"task_dir": task_dir})
        expect(not result.get("isError"), verdict)
        expect(verdict["verdict"]["verdict"] == "green", verdict)
        expect(verdict["verdict"]["diff"]["files"] == 1, verdict)

        result, text = client.call("run_collect", {"task_dir": os.path.join(workroot, "outside")})
        expect(result["isError"] and "under" in text, text)

        socket_unit(env)
        close_emptied_tab_unit(env)
        doc_close_emptied_tab_unit(env)
        http_unit(root, workroot, env)
    finally:
        client.close()
        shutil.rmtree(root, ignore_errors=True)
        shutil.rmtree(workroot, ignore_errors=True)
    print("unit: ok")


def live():
    env = dict(os.environ)
    env["AGENTS_SESSION"] = os.environ.get("AGENTS_SESSION", "main")
    client = Client(env)
    try:
        client.request("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "test", "version": "0"}})
        client.notify("notifications/initialized")
        info = client.request("tools/call", {"name": "session_info", "arguments": {}})["result"]
        print("session_info:", json.dumps(json.loads(info["content"][0]["text"]), indent=2)[:1200])
        _, panes = client.call("pane_list", {})
        for row in panes["panes"][:6]:
            print("pane:", row["id"], row["tab_name"], row["title"], row["command"], row["attention"]["status"])
        _, attention = client.call("attention_list", {})
        print("attention:", [(row["id"], row["attention"]["status"], row["attention"]["text"]) for row in attention["attention"]])
        terminals = [row for row in panes["panes"] if not row["exited"]]
        if terminals:
            target = terminals[0]["id"]
            _, read = client.call("pane_read", {"pane": target, "lines": 8})
            print("pane_read", target, "->")
            print(read["text"][-600:])
    finally:
        client.close()
    print("live: ok")


if __name__ == "__main__":
    if "--live" in sys.argv:
        live()
    else:
        unit()
