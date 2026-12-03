#!/usr/bin/env python3
"""Talk to one running Zellij server over its Unix socket.

A server answers one CLI-style action per connection with `Log`/`LogError`
lines, an optional `Exit`, then `UnblockInputThread`, and responses carry no
request id, so a caller sends one action and reads until that unblock. A frame
is a 4-byte little-endian length plus a protobuf message
(`zellij-utils/src/ipc.rs`).

Pinned to one Zellij build. A contract bump renames the socket directory
(`contract_version_N`), which raises `Unavailable` instead of sending an action
the server would misread.
"""

import glob
import os
import socket
import sqlite3
import struct

PIN = "793aa6145de71ea46a4ce2b5344a065ae29cb1b0"
CONTRACT_VERSION = 1
DEFAULT_TIMEOUT = 20
MAX_FRAME = 64 * 1024 * 1024

# ClientToServerMsg.action, ServerToClientMsg.{unblock_input_thread, exit, log,
# log_error}, Action.list_panes.
_ACTION = 9
_UNBLOCK, _EXIT, _LOG, _LOG_ERROR = 2, 3, 5, 6
_LIST_PANES = 98


class Unavailable(Exception):
    """The session has no socket this client can talk to; use the CLI instead."""


class ServerError(Exception):
    """The server refused the action or dropped the connection."""


def _varint(value):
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
    roots += glob.glob(os.path.join(os.path.expanduser("~"), "Library", "Caches", "*zellij*"))
    return roots


def _session_id(session):
    contract = "contract_version_%d" % CONTRACT_VERSION
    candidates = []
    for root in _cache_roots():
        candidates.append(os.path.join(root, contract, "session_index.sqlite"))
        candidates += sorted(glob.glob(os.path.join(root, "**", "session_index.sqlite"), recursive=True))
    seen = set()
    for path in candidates:
        if path in seen or not os.path.isfile(path):
            continue
        seen.add(path)
        db = sqlite3.connect("file:%s?mode=ro" % path, uri=True)
        try:
            row = db.execute("select id from sessions where name = ?", (session,)).fetchone()
        except sqlite3.Error:
            continue
        finally:
            db.close()
        if row and row[0]:
            return row[0]
    raise Unavailable("no socket index entry for session %r" % session)


def _socket_dir():
    contract = "contract_version_%d" % CONTRACT_VERSION
    bases = []
    if os.environ.get("ZELLIJ_SOCKET_DIR"):
        bases.append(os.environ["ZELLIJ_SOCKET_DIR"])
    if os.environ.get("XDG_RUNTIME_DIR"):
        bases.append(os.path.join(os.environ["XDG_RUNTIME_DIR"], "zellij"))
    if os.environ.get("TMPDIR"):
        bases.append(os.path.join(os.environ["TMPDIR"], "zellij"))
    bases.append("/tmp/zellij")
    for base in bases:
        path = os.path.join(base, contract)
        if os.path.isdir(path):
            return path
    raise Unavailable("no %s socket directory under %s" % (contract, ", ".join(bases)))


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
    out, err, code = [], [], None
    while True:
        try:
            size = struct.unpack("<I", _recv_exact(sock, 4))[0]
            if size > MAX_FRAME:
                raise ServerError("refusing a %d-byte frame" % size)
            body = _recv_exact(sock, size)
        except EOFError:
            raise ServerError("the server closed the connection: %s" % "".join(err).strip())
        for field, _, value in _fields(body):
            if field == _UNBLOCK:
                return "".join(out), "".join(err), code if code is not None else 0
            if field == _LOG:
                out += _lines(value)
            elif field == _LOG_ERROR:
                err += _lines(value)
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
    finally:
        sock.close()


def list_panes(session):
    """`zellij action list-panes -j` as JSON text."""
    out, err, code = run(session, _blob(_LIST_PANES, _number(6, 1)))
    if code:
        raise ServerError(err.strip() or "zellij exited %d" % code)
    return out
