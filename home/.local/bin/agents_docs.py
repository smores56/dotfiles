#!/usr/bin/env python3
"""agents_docs: the doc_* handlers, ported out of agents-mcp.

Standard library only. Speaks the same pinned zellij RPC socket contract as
`zellij_rpc.py`, so a Lua tool can shell out to this process instead of routing
through the MCP server, which only changes on a maki start.

The two pieces of state the MCP kept in memory now live in files under
`~/.local/state/agents/tool-state/`, so they survive a maki `/reload` made by a
fresh process:

  docs/<sha256(target)>    {"target": ..., "pane": ...}
  writes/<sha256(target)>  {"content": <last content doc_update wrote>}
  lock                     fcntl lock serializing the writes above
  tmp/                     scratch for callers

CLI: agents_docs.py --request <path>

Reads one JSON object `{"op": <doc op>, "session": ..., "root": ..., ...}` and
prints `{"ok":true,"result":{...}}` or `{"ok":false,"error":"..."}`, exiting
0 or 2. Doc ops are doc_open, doc_reveal, doc_update, doc_reload, doc_focus,
and doc_close.
"""

import argparse
import contextlib
import fcntl
import hashlib
import json
import os
import shlex
import shutil
import sys
import tempfile
import time

sys_dir = os.path.dirname(os.path.abspath(__file__))
if sys_dir not in sys.path:
    sys.path.insert(0, sys_dir)

import agents_zellij
import zellij_rpc

MAX_DOC_BYTES = 1024 * 1024
DENY_PARTS = {".git", ".claude", ".maki", ".vscode", ".ssh", ".gnupg", ".config", ".local"}
DENY_NAMES = {".mcp.json", ".claude.json", ".env", "AGENTS.md", "CLAUDE.md"}
DEFAULT_ROOT = os.path.expanduser("~/Repos")
DOCS_TAB = "docs"
RENDER_BEFORE = 15
RENDER_AFTER = 25
# crossterm reads a lone ESC and the byte after it from one buffer as Alt+<char>,
# so a ':' written in the same burst never opens helix's command line.
ESCAPE_SETTLE = 0.05
SPAWN_BUDGET = 100
_SPAWNED = 0


class DocError(Exception):
    pass


def resolve_session(value=None):
    """The session a request targets: the request, AGENTS_SESSION, zellij, main."""
    return (
        value
        or os.environ.get("AGENTS_SESSION")
        or os.environ.get("ZELLIJ_SESSION_NAME")
        or agents_zellij.HOST_SESSION
    )


def resolve_root(value=None):
    """The doc root: the request, AGENTS_DOC_ROOT, then the MCP unit's ~/Repos."""
    return os.path.realpath(value or os.environ.get("AGENTS_DOC_ROOT") or DEFAULT_ROOT)


def as_bool(value):
    if isinstance(value, bool):
        return value
    if isinstance(value, str):
        return value.strip().lower() in ("1", "true", "yes", "on")
    return bool(value)


def as_int(value, name, default=None):
    if value is None:
        return default
    try:
        return int(value)
    except (TypeError, ValueError):
        raise DocError("%s must be an integer" % name)


def zellij_call(session, call):
    """Run one socket action, turning a transport failure into a DocError."""
    try:
        return call()
    except zellij_rpc.Unavailable as exc:
        raise DocError("zellij session %r is unavailable: %s" % (session, exc))
    except zellij_rpc.ServerError as exc:
        raise DocError(str(exc))


def zellij_json(session, call):
    text = zellij_call(session, call)
    if not text.strip():
        # A reflow right after a close can return an empty reply before the log.
        time.sleep(0.1)
        text = zellij_call(session, call)
    try:
        return json.loads(text)
    except ValueError as exc:
        raise DocError("zellij returned invalid JSON: %s" % exc)


def zellij_list_panes(session):
    return zellij_json(session, lambda: zellij_rpc.list_panes(session))


def zellij_list_tabs(session):
    return zellij_json(session, lambda: zellij_rpc.list_tabs(session))


def attention_of(pane):
    return pane.get("attention") or {}


def pane_command_name(pane):
    text = str(pane.get("pane_command") or "")
    try:
        parts = shlex.split(text)
    except ValueError:
        parts = text.split()
    return os.path.basename(parts[0]) if parts else ""


def spend_spawn():
    global _SPAWNED
    if _SPAWNED >= SPAWN_BUDGET:
        raise DocError("spawn budget exhausted (%d per server run)" % SPAWN_BUDGET)
    _SPAWNED += 1


def _tool_state():
    return agents_zellij.agents_state() / "tool-state"


def _state_path(*parts):
    path = _tool_state()
    for part in parts:
        path = path / part
    return path


@contextlib.contextmanager
def _locked():
    root = _tool_state()
    root.mkdir(parents=True, exist_ok=True)
    with open(root / "lock", "a+", encoding="utf-8") as handle:
        fcntl.flock(handle, fcntl.LOCK_EX)
        try:
            yield
        finally:
            fcntl.flock(handle, fcntl.LOCK_UN)


def _atomic_write(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=".agents-docs.", dir=str(path.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(text)
        os.replace(tmp, str(path))
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def _target_key(target):
    return hashlib.sha256(target.encode("utf-8")).hexdigest()


def _load_docs():
    """Every recorded doc pane, keyed by its absolute target path."""
    docs = {}
    root = _state_path("docs")
    try:
        names = os.listdir(root)
    except OSError:
        return docs
    for name in names:
        try:
            with open(root / name, encoding="utf-8") as handle:
                data = json.load(handle)
        except (OSError, ValueError):
            continue
        if isinstance(data, dict) and data.get("target") and data.get("pane") is not None:
            docs[str(data["target"])] = str(data["pane"])
    return docs


def _remember_doc(target, pane):
    with _locked():
        _atomic_write(
            _state_path("docs", _target_key(target)),
            json.dumps({"target": target, "pane": str(pane)}),
        )


def _forget_docs(targets):
    with _locked():
        for target in targets:
            try:
                os.unlink(_state_path("docs", _target_key(target)))
            except OSError:
                pass


def _forget_pane_doc(pane_number):
    with _locked():
        for target, pane in _load_docs().items():
            if str(agents_zellij.pane_ref(pane)[1]) == str(pane_number):
                try:
                    os.unlink(_state_path("docs", _target_key(target)))
                except OSError:
                    pass


def _last_written(target):
    try:
        with open(_state_path("writes", _target_key(target)), encoding="utf-8") as handle:
            data = json.load(handle)
    except (OSError, ValueError):
        return None
    return data.get("content") if isinstance(data, dict) else None


def _remember_write(target, content):
    with _locked():
        _atomic_write(
            _state_path("writes", _target_key(target)),
            json.dumps({"content": content}),
        )


def require_pane(session, pane_id):
    panes = zellij_list_panes(session)
    pane = agents_zellij.find_pane(panes, pane_id)
    if pane is None:
        raise DocError("pane not found: %s" % pane_id)
    return pane, panes


def risky_panes(panes, tab=None, pane=None):
    risky = []
    for candidate in panes:
        if candidate.get("is_plugin"):
            continue
        if pane is not None and candidate is not pane:
            continue
        if tab is not None and candidate.get("tab_id") != tab:
            continue
        attention = attention_of(candidate)
        if attention.get("status") in ("NeedsYou", "Failed") and not attention.get("seen"):
            risky.append(candidate)
    return risky


def guard_close(session, pane_id=None, tab=None, force=False):
    pane = None
    if pane_id is not None:
        pane, panes = require_pane(session, pane_id)
        if pane.get("is_plugin"):
            raise DocError("refusing to close a plugin pane: %s" % pane_id)
        risky = risky_panes(panes, pane=pane)
    else:
        panes = zellij_list_panes(session)
        risky = risky_panes(panes, tab=tab)
    if risky and not force:
        detail = ", ".join(
            "%s (%s: %s)"
            % (
                pane.get("id"),
                attention_of(pane).get("status"),
                attention_of(pane).get("text") or "no text",
            )
            for pane in risky
        )
        raise DocError(
            "refusing to close; unseen attention: %s. Pass force=true to close anyway." % detail
        )
    return pane, panes


def close_pane_and_maybe_tab(session, pane, panes):
    """Close a pane, then its tab once no other non-plugin pane shares it."""
    kind, number = agents_zellij.pane_ref(agents_zellij.pane_id(pane))
    zellij_call(session, lambda: zellij_rpc.close_pane(session, number, kind))
    tab_id = pane.get("tab_id")
    if tab_id is None or not agents_zellij.tab_is_empty(panes, tab_id, closing=pane):
        return
    if agents_zellij.tab_is_empty(zellij_list_panes(session), tab_id):
        zellij_call(session, lambda: zellij_rpc.close_tab(session, tab_id))


def resolve_doc_path(path, root):
    if not path:
        raise DocError("path is required")
    base = path if os.path.isabs(path) else os.path.join(root, path)
    target = os.path.realpath(os.path.abspath(base))
    root = os.path.realpath(root)
    if target != root and not target.startswith(root + os.sep):
        raise DocError("path escapes root %s: %s" % (root, path))
    return target


def assert_writable_doc(target, root):
    rel = os.path.relpath(target, os.path.realpath(root))
    parts = rel.split(os.sep)
    if any(part in DENY_PARTS for part in parts) or parts[-1] in DENY_NAMES or parts[-1].startswith(".env."):
        raise DocError("refusing to write protected path: %s" % rel)


def doc_title(prefix, target, root):
    rel = os.path.relpath(target, os.path.realpath(root))
    return "%s: %s" % (prefix, rel)


def doc_spec(path, line, col):
    spec = path
    if line is not None:
        spec += ":%d" % int(line)
        if col is not None:
            spec += ":%d" % int(col)
    return spec


def docs_tab_id(session, name):
    tab = agents_zellij.find_by_title(zellij_list_tabs(session), name)
    return tab.get("tab_id") if tab is not None else None


def find_doc_pane(session, tab_id, title):
    return agents_zellij.find_by_title(zellij_list_panes(session), title, tab_id)


def focus_doc_pane(session, pane_id):
    """Focus a pane the doc tools already have the id of."""
    kind, number = agents_zellij.pane_ref(pane_id)
    zellij_call(session, lambda: zellij_rpc.focus_pane(session, number, kind))


def live_helix_pane(session, target, tab_id, root):
    """The helix pane already showing this doc, if one is alive."""
    known = _load_docs().get(target)
    if known:
        try:
            pane, _ = require_pane(session, known)
        except DocError:
            pane = None
        if pane is not None and pane_command_name(pane) == "hx":
            return pane
        _forget_docs([target])
    if tab_id is None:
        return None
    pane = find_doc_pane(session, tab_id, doc_title("doc", target, root))
    if pane is not None and pane_command_name(pane) == "hx":
        return pane
    return None


def send_open(session, pane_id, spec):
    """`:open path:line:col` is the only path that centers the target line."""
    kind, number = agents_zellij.pane_ref(pane_id)
    zellij_call(session, lambda: zellij_rpc.send_key(session, number, "Esc", kind))
    time.sleep(ESCAPE_SETTLE)
    zellij_call(session, lambda: zellij_rpc.write_chars(session, number, ":open " + spec, kind))
    zellij_call(session, lambda: zellij_rpc.send_key(session, number, "Enter", kind))


def doc_open(session, args, root):
    target = resolve_doc_path(args.get("path"), root)
    if not os.path.exists(target):
        raise DocError("no such file: %s" % target)
    if not os.path.isfile(target):
        raise DocError("not a regular file: %s" % target)
    line = as_int(args.get("line"), "line")
    col = as_int(args.get("col"), "col")
    mode = args.get("mode") or "helix"
    if mode == "helix":
        exe = "hx"
        exe_args = [doc_spec(target, line, col)]
        prefix = "doc"
    elif mode == "render":
        exe = "bat"
        exe_args = ["--style=plain", "--paging=always", "--color=always"]
        if line is not None:
            start = max(1, line - RENDER_BEFORE)
            exe_args += [
                "--line-range",
                "%d:%d" % (start, line + RENDER_AFTER),
                "--highlight-line",
                str(line),
            ]
        exe_args.append(target)
        prefix = "render"
    else:
        raise DocError("mode must be helix or render")
    if shutil.which(exe) is None:
        raise DocError("%s is not on PATH" % exe)

    title = doc_title(prefix, target, root)
    tab_name = args.get("tab") or DOCS_TAB
    tab_id = docs_tab_id(session, tab_name)
    focus = as_bool(args.get("focus", True))
    if mode == "helix" and not args.get("tab"):
        pane = live_helix_pane(session, target, tab_id, root)
        if pane is not None:
            if line is not None:
                send_open(session, pane["id"], doc_spec(target, line, col))
            if focus:
                focus_doc_pane(session, pane["id"])
            _remember_doc(target, pane["id"])
            return {
                "session": session,
                "path": target,
                "mode": mode,
                "tab": pane.get("tab_id", tab_id),
                "pane": str(pane["id"]),
                "focused": bool(focus),
                "reused": True,
            }
    spend_spawn()
    if tab_id is None:
        tab_id = as_int(
            zellij_call(
                session,
                lambda: zellij_rpc.new_tab(
                    session, name=tab_name, command=exe, args=exe_args, no_focus=True
                ),
            ).strip(),
            "tab id",
        )
        pane_id = None
        for _ in range(10):
            panes = zellij_list_panes(session)
            candidates = [
                pane for pane in panes if pane.get("tab_id") == tab_id and not pane.get("is_plugin")
            ]
            if candidates:
                pane_id = candidates[-1]["id"]
                break
            time.sleep(0.1)
        if pane_id is None:
            raise DocError("docs tab created but no pane appeared")
        kind, number = agents_zellij.pane_ref(pane_id)
        try:
            zellij_call(session, lambda: zellij_rpc.rename_pane(session, number, title, kind))
        except DocError:
            pass
    else:
        pane_id = zellij_call(
            session,
            lambda: zellij_rpc.new_pane(
                session, exe, exe_args, stacked=True, name=title, no_focus=True, tab=tab_id
            ),
        ).strip()
    _remember_doc(target, pane_id)
    if focus:
        focus_doc_pane(session, pane_id)
    return {
        "session": session,
        "path": target,
        "mode": mode,
        "tab": tab_id,
        "pane": str(pane_id),
        "focused": bool(focus),
    }


def doc_reveal(session, args, root):
    target = resolve_doc_path(args.get("path"), root)
    tab_name = args.get("tab") or DOCS_TAB
    tab_id = docs_tab_id(session, tab_name)
    line = as_int(args.get("line"), "line")
    if line is None and tab_id is not None:
        known = _load_docs().get(target)
        if known:
            try:
                require_pane(session, known)
                focus_doc_pane(session, known)
                return {
                    "session": session,
                    "path": target,
                    "tab": tab_id,
                    "pane": str(known),
                    "focused": True,
                }
            except DocError:
                _forget_docs([target])
        pane = find_doc_pane(session, tab_id, doc_title("doc", target, root))
        if pane:
            _remember_doc(target, pane["id"])
            focus_doc_pane(session, pane["id"])
            return {
                "session": session,
                "path": target,
                "tab": tab_id,
                "pane": str(pane["id"]),
                "focused": True,
            }
    forwarded = dict(args)
    forwarded["focus"] = True
    forwarded["line"] = line
    forwarded["col"] = as_int(args.get("col"), "col")
    return doc_open(session, forwarded, root)


def reload_helix_pane(session, pane_id):
    pane, _ = require_pane(session, pane_id)
    command = pane_command_name(pane)
    if command != "hx":
        raise DocError(
            "refusing to send keys to %s (%s); doc_reload only targets helix"
            % (pane_id, command or "unknown command")
        )
    kind, number = agents_zellij.pane_ref(pane_id)
    zellij_call(session, lambda: zellij_rpc.write_chars(session, number, ":reload", kind))
    zellij_call(session, lambda: zellij_rpc.send_key(session, number, "Enter", kind))


def doc_update(session, args, root):
    target = resolve_doc_path(args.get("path"), root)
    assert_writable_doc(target, root)
    content = args.get("content")
    if not isinstance(content, str):
        raise DocError("content must be a string")
    payload = content.encode("utf-8")
    if len(payload) > MAX_DOC_BYTES:
        raise DocError("content exceeds %d bytes" % MAX_DOC_BYTES)
    force = as_bool(args.get("force"))
    expected = args.get("expected_sha256")
    if expected is not None and not isinstance(expected, str):
        raise DocError("expected_sha256 must be a string")
    if expected:
        expected = expected.lower()
    exists = os.path.exists(target)
    if expected and not exists:
        raise DocError("expected_sha256 given but %s does not exist" % target)
    mode = None
    if exists:
        if not os.path.isfile(target):
            raise DocError("not a regular file: %s" % target)
        with open(target, "rb") as handle:
            current = handle.read()
        digest = hashlib.sha256(current).hexdigest()
        current_text = current.decode("utf-8", "replace")
        if expected and digest != expected:
            raise DocError("sha256 mismatch: file is %s, expected %s" % (digest, expected))
        if not force and not expected:
            last = _last_written(target)
            if last is not None and current_text != last:
                raise DocError(
                    "conflict: %s changed since the last doc_update; pass force=true" % target
                )
            if last is None and current_text.strip() and current_text != content:
                raise DocError(
                    "refusing to overwrite existing %s; pass force=true or expected_sha256"
                    % target
                )
        mode = os.stat(target).st_mode & 0o777
    parent = os.path.dirname(target) or "."
    os.makedirs(parent, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=".agents-docs.", suffix=".tmp", dir=parent)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(content)
        os.chmod(tmp, mode if mode is not None else 0o644)
        os.replace(tmp, target)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise
    _remember_write(target, content)
    pane_id = args.get("pane")
    reload_error = None
    if pane_id is not None:
        try:
            reload_helix_pane(session, pane_id)
        except DocError as exc:
            reload_error = str(exc)
    return {
        "session": session,
        "path": target,
        "bytes": len(payload),
        "sha256": hashlib.sha256(payload).hexdigest(),
        "reloaded": str(pane_id) if pane_id is not None and not reload_error else None,
        "reload_error": reload_error,
        "note": "pass pane to send :reload; otherwise helix reloads an unmodified buffer when its pane next gains focus",
    }


def doc_reload(session, args, root):
    pane_id = args.get("pane")
    if pane_id is None:
        raise DocError("pane is required")
    reload_helix_pane(session, pane_id)
    return {"session": session, "reloaded": str(pane_id)}


def doc_focus(session, args, root):
    pane_id = args.get("pane")
    if pane_id is None:
        raise DocError("pane is required")
    require_pane(session, pane_id)
    kind, number = agents_zellij.pane_ref(pane_id)
    zellij_call(session, lambda: zellij_rpc.focus_pane(session, number, kind))
    return {"session": session, "focused": str(pane_id)}


def doc_close(session, args, root):
    pane_id = args.get("pane")
    if pane_id is None:
        raise DocError("pane is required")
    pane, _ = require_pane(session, pane_id)
    command = pane_command_name(pane)
    title = str(pane.get("title") or "")
    if command != "hx" and not title.startswith(("doc:", "render:")):
        raise DocError("refusing to close %s; not a doc pane" % pane_id)
    _, doc_number = agents_zellij.pane_ref(pane_id)
    opened = {str(agents_zellij.pane_ref(value)[1]) for value in _load_docs().values()}
    if str(doc_number) not in opened:
        raise DocError(
            "refusing to close %s; this server did not open it as a document" % pane_id
        )
    pane, panes = guard_close(
        session, pane_id=pane_id, force=as_bool(args.get("force"))
    )
    close_pane_and_maybe_tab(session, pane, panes)
    _forget_pane_doc(doc_number)
    return {"session": session, "closed": str(pane_id)}


DOC_OPS = {
    "doc_open": doc_open,
    "doc_reveal": doc_reveal,
    "doc_update": doc_update,
    "doc_reload": doc_reload,
    "doc_focus": doc_focus,
    "doc_close": doc_close,
}


def execute(op, session, args, root):
    handler = DOC_OPS.get(op)
    if handler is None:
        raise DocError("unknown doc op: %s" % op)
    return handler(session, args or {}, root)


def _read_request(path):
    with open(path, encoding="utf-8") as handle:
        request = json.load(handle)
    if not isinstance(request, dict):
        raise DocError("request must be a JSON object")
    return request


def main(argv=None):
    parser = argparse.ArgumentParser(description="Run one doc_* handler over the zellij RPC socket")
    parser.add_argument("--request", required=True, help="path to one JSON request object")
    options = parser.parse_args(argv)
    try:
        request = _read_request(options.request)
        op = request.get("op")
        if op not in DOC_OPS:
            raise DocError("unknown doc op: %s" % op)
        session = resolve_session(request.get("session"))
        root = resolve_root(request.get("root"))
        # The MCP ran under systemd with no caller pane; matching that keeps
        # new-pane placement independent of the pane that shells out to us.
        os.environ.pop("ZELLIJ_PANE_ID", None)
        result = execute(op, session, request, root)
    except (DocError, OSError, ValueError) as exc:
        print(json.dumps({"ok": False, "error": str(exc)}, separators=(",", ":")))
        return 2
    print(json.dumps({"ok": True, "result": result}, separators=(",", ":")))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
