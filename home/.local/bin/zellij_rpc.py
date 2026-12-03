#!/usr/bin/env python3
"""Talk to one running Zellij server over its Unix socket.

A server answers one CLI-style action per connection with `Log`/`LogError`
lines, an optional `Exit`, then `UnblockInputThread`, and responses carry no
request id, so a caller sends one action and reads until that unblock. A frame
is a 4-byte little-endian length plus a protobuf message
(`zellij-utils/src/ipc.rs`).

Pinned to one Zellij build, the same commit the binaries are built from. A
contract bump renames the socket directory (`contract_version_N`), which raises
`Unavailable` instead of sending an action the server would misread.
"""

import glob
import os
import socket
import sqlite3
import struct
import tempfile

PIN = "793aa6145de71ea46a4ce2b5344a065ae29cb1b0"
CONTRACT_VERSION = 1
DEFAULT_TIMEOUT = 20
MAX_FRAME = 64 * 1024 * 1024

# ClientToServerMsg.action, ServerToClientMsg.{unblock_input_thread, exit, log,
# log_error}, and the Action variants this module sends.
_ACTION = 9
_UNBLOCK, _EXIT, _LOG, _LOG_ERROR = 2, 3, 5, 6
_DUMP_SCREEN, _LIST_CLIENTS, _LIST_PANES, _LIST_TABS = 15, 86, 98, 104


class Unavailable(Exception):
    """The session has no socket this client can talk to; use the CLI instead."""


class ServerError(Exception):
    """The server refused the action or dropped the connection."""


def _varint(value):
    value &= 0xFFFFFFFFFFFFFFFF
    out = bytearray()
    while True:
        byte = value & 0x7F
        value >>= 7
        if value:
            out.append(byte | 0x80)
        else:
            out.append(byte)
            return bytes(out)


def _tag(field, wire):
    return _varint(field << 3 | wire)


def _number(field, value):
    return _tag(field, 0) + _varint(int(value))


def _blob(field, payload):
    if isinstance(payload, str):
        payload = payload.encode()
    return _tag(field, 2) + _varint(len(payload)) + payload


def _read_varint(buf, pos):
    result = shift = 0
    while True:
        if pos >= len(buf):
            raise ServerError("truncated protobuf varint")
        byte = buf[pos]
        pos += 1
        result |= (byte & 0x7F) << shift
        if not byte & 0x80:
            return result, pos
        shift += 7


def _fields(buf):
    pos = 0
    while pos < len(buf):
        key, pos = _read_varint(buf, pos)
        field, wire = key >> 3, key & 7
        if wire == 0:
            value, pos = _read_varint(buf, pos)
        elif wire == 2:
            size, pos = _read_varint(buf, pos)
            if pos + size > len(buf):
                raise ServerError("truncated protobuf field %d" % field)
            value, pos = buf[pos:pos + size], pos + size
        elif wire == 1:
            value, pos = buf[pos:pos + 8], pos + 8
        elif wire == 5:
            value, pos = buf[pos:pos + 4], pos + 4
        else:
            raise ServerError("unsupported protobuf wire type %d" % wire)
        yield field, wire, value


def _cache_roots():
    roots = []
    for base in (os.environ.get("XDG_CACHE_HOME"),
                 os.path.join(os.path.expanduser("~"), ".cache")):
        if base:
            roots.append(os.path.join(base, "zellij"))
    # ProjectDirs names the macOS cache directory after the bundle.
    roots += glob.glob(os.path.join(os.path.expanduser("~"), "Library", "Caches", "*zellij*"))
    return roots


def _session_id(session):
    """The socket file name for a session: its id, or the name before ids."""
    contract = "contract_version_%d" % CONTRACT_VERSION
    candidates = []
    for root in _cache_roots():
        candidates.append(os.path.join(root, contract, "session_index.sqlite"))
        # Overriding ZELLIJ_SOCKET_DIR hashes the index file name.
        candidates += sorted(glob.glob(os.path.join(root, "**", "session_index*.sqlite"),
                                       recursive=True))
    seen = set()
    for path in candidates:
        if path in seen or not os.path.isfile(path):
            continue
        seen.add(path)
        try:
            db = sqlite3.connect("file:%s?mode=ro" % path, uri=True, timeout=1)
        except sqlite3.Error:
            continue
        try:
            row = db.execute("select id from sessions where name = ?", (session,)).fetchone()
        except sqlite3.Error:
            continue
        finally:
            db.close()
        if row:
            return row[0] or session
    return session


def _socket_dir():
    contract = "contract_version_%d" % CONTRACT_VERSION
    temp = os.environ.get("TMPDIR") or tempfile.gettempdir()
    bases = []
    if os.environ.get("ZELLIJ_SOCKET_DIR"):
        bases.append(os.environ["ZELLIJ_SOCKET_DIR"])
    if os.environ.get("XDG_RUNTIME_DIR"):
        bases.append(os.path.join(os.environ["XDG_RUNTIME_DIR"], "zellij"))
    # The fallback when ProjectDirs has no runtime dir, which is always on macOS.
    if hasattr(os, "getuid"):
        bases.append(os.path.join(temp, "zellij-%d" % os.getuid()))
    bases.append(os.path.join(temp, "zellij"))
    bases.append("/tmp/zellij")
    for base in bases:
        path = os.path.join(base, contract)
        if os.path.isdir(path):
            return path
    raise Unavailable("no %s socket directory under %s; this client is pinned to zellij-%s"
                      % (contract, ", ".join(bases), PIN[:7]))


_PATHS = {}


def socket_path(session):
    path = _PATHS.get(session)
    if path is None:
        path = _PATHS[session] = os.path.join(_socket_dir(), _session_id(session))
    return path


def _recv_exact(sock, size):
    chunks = []
    while size:
        chunk = sock.recv(size)
        if not chunk:
            raise EOFError
        chunks.append(chunk)
        size -= len(chunk)
    return b"".join(chunks)


def _lines(message):
    text = []
    for field, wire, value in _fields(message):
        if field == 1 and wire == 2:
            text.append(value.decode(errors="replace") + "\n")
    return text


def _exit_code(message):
    reason, payload = 0, None
    for field, wire, value in _fields(message):
        if field == 1 and wire == 0:
            reason = value
        elif field == 2 and wire == 2:
            payload = value.decode(errors="replace")
    if reason == 8:
        try:
            return int(payload or 0)
        except ValueError:
            return 2
    return 2 if reason == 7 else 0


def _drain(sock):
    """The CLI's own reply loop: the last frame that sets a status wins."""
    out, err, code, seen = [], [], 0, False
    while True:
        try:
            size = struct.unpack("<I", _recv_exact(sock, 4))[0]
            if size > MAX_FRAME:
                raise ServerError("refusing a %d-byte frame" % size)
            body = _recv_exact(sock, size)
        except EOFError:
            if seen:
                return "".join(out), "".join(err), code
            raise ServerError("the server closed the connection without a reply")
        seen = True
        for field, _, value in _fields(body):
            if field == _UNBLOCK:
                return "".join(out), "".join(err), code
            if field == _LOG:
                out += _lines(value)
                code = 0
            elif field == _LOG_ERROR:
                err += _lines(value)
                code = 2
            elif field == _EXIT:
                code = _exit_code(value)


def run(session, action, timeout=DEFAULT_TIMEOUT):
    """Send one encoded `Action` and return (stdout, stderr, exit code)."""
    message = _blob(_ACTION, _blob(1, action) + _number(4, 1))
    path = socket_path(session)
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    sock.settimeout(timeout)
    try:
        try:
            sock.connect(path)
        except OSError as exc:
            _PATHS.pop(session, None)
            raise Unavailable("cannot connect to %s: %s" % (path, exc))
        sock.sendall(struct.pack("<I", len(message)) + message)
        return _drain(sock)
    except socket.timeout:
        raise ServerError("zellij timed out after %ss: session %r" % (timeout, session))
    except OSError as exc:
        raise ServerError("zellij connection failed: %s" % exc)
    finally:
        sock.close()


def _text(session, action):
    out, err, code = run(session, action)
    if code:
        raise ServerError(err.strip() or "zellij exited %d" % code)
    return out


def list_panes(session, show_all=False):
    """`zellij action list-panes -j [-a]` as JSON text."""
    payload = _number(6, 1)
    if show_all:
        payload += _number(5, 1)
    return _text(session, _blob(_LIST_PANES, payload))


def list_tabs(session):
    """`zellij action list-tabs -j` as JSON text."""
    return _text(session, _blob(_LIST_TABS, _number(6, 1)))


def list_clients(session):
    """`zellij action list-clients` output, header line included."""
    return _text(session, _blob(_LIST_CLIENTS, b""))


def dump_screen(session, pane, kind="terminal", scrollback=True):
    """`zellij action dump-screen -p <pane> [-f]` text."""
    pane_id = _number(1 if kind == "terminal" else 2, int(pane))
    payload = _number(4, 1)
    if scrollback:
        payload += _number(2, 1)
    payload += _blob(3, pane_id)
    return _text(session, _blob(_DUMP_SCREEN, payload))
