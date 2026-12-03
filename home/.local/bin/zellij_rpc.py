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
(_DUMP_SCREEN, _NEW_FLOATING_PANE, _NEW_TILED_PANE, _NEW_STACKED_PANE, _NEW_TAB,
 _GO_TO_TAB_NAME, _LIST_CLIENTS, _STACK_PANES, _LIST_PANES, _WRITE_CHARS_PANE,
 _WRITE_PANE, _GO_TO_TAB_BY_ID, _CLOSE_TAB_BY_ID, _LIST_TABS, _CLOSE_PANE,
 _RENAME_PANE, _FOCUS_PANE, _TILED_SWAP, _TILED_SWAP_BY_TAB) = (
    15, 33, 34, 36, 42, 48, 86, 88, 98, 99, 100, 101, 102, 104, 125, 126, 135,
    152, 154)

_DIRECTIONS = {"left": 1, "right": 2, "up": 3, "down": 4}
# KeyWithModifier::serialize_non_kitty(): xterm encoding, no application
# cursor keys, for the bare keys the doc tools type ("Esc" is the CLI's spelling).
_KEYS = {"Enter": b"\r", "Esc": b"\x1b"}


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
    """The CLI's own reply loop: the first frame with a status ends the wait.

    `new-tab` with a command reports its tab id and then its pane id, and the
    CLI prints only the first, so a second log line here would be a diff.
    """
    while True:
        try:
            size = struct.unpack("<I", _recv_exact(sock, 4))[0]
            if size > MAX_FRAME:
                raise ServerError("refusing a %d-byte frame" % size)
            body = _recv_exact(sock, size)
        except EOFError:
            raise ServerError("the server closed the connection without a reply")
        for field, _, value in _fields(body):
            if field == _LOG:
                return "".join(_lines(value)), "", 0
            if field == _LOG_ERROR:
                return "", "".join(_lines(value)), 2
            if field == _EXIT:
                return "", "", _exit_code(value)
            if field == _UNBLOCK:
                return "", "", 0


def _origin_pane():
    """The pane this client acts from: the CLI sends $ZELLIJ_PANE_ID as terminal_id."""
    value = os.environ.get("ZELLIJ_PANE_ID", "")
    return int(value) if value.isdigit() else None


def run(session, action, timeout=DEFAULT_TIMEOUT):
    """Send one encoded `Action` and return (stdout, stderr, exit code)."""
    message = _blob(1, action)
    origin = _origin_pane()
    if origin is not None:
        message += _number(2, origin)
    message = _blob(_ACTION, message + _number(4, 1))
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
    payload = _number(4, 1)
    if scrollback:
        payload += _number(2, 1)
    payload += _blob(3, _pane(kind, pane))
    return _text(session, _blob(_DUMP_SCREEN, payload))


def _pane(kind, pane):
    """A PaneId: a oneof of a bare uint32, carried as a submessage of its action."""
    return _number(1 if kind == "terminal" else 2, int(pane))


def _target_dir(cwd):
    """The CLI resolves --cwd against its own directory and always sends one."""
    return os.path.join(os.getcwd(), cwd) if cwd else os.getcwd()


def _run_command(command, args=(), cwd=None, direction=None, close_on_exit=False):
    """RunCommandAction; hold_on_close is the CLI's default, -c turns it off."""
    payload = _blob(1, command)
    for arg in args:
        payload += _blob(2, arg)
    payload += _blob(3, _target_dir(cwd))
    if direction:
        payload += _number(4, _DIRECTIONS[direction])
    if not close_on_exit:
        payload += _number(5, 1)
    return payload


def new_pane(session, command, args=(), cwd=None, direction=None, floating=False,
             pinned=False, stacked=False, name=None, no_focus=False,
             close_on_exit=False, tab=None):
    """`zellij action new-pane ...` for a command pane; text is the new pane id."""
    run_command = _run_command(command, args, cwd, direction, close_on_exit)
    if floating:
        payload = _blob(1, run_command)
        if name:
            payload += _blob(2, name)
        if pinned:
            payload += _blob(3, _number(5, 1))
        if tab is not None:
            payload += _number(8, tab)
        if no_focus:
            payload += _number(9, 1)
        action = _NEW_FLOATING_PANE
    elif stacked:
        payload = _blob(1, run_command)
        if name:
            payload += _blob(2, name)
        if tab is not None:
            payload += _number(4, tab)
        if no_focus:
            payload += _number(5, 1)
        action = _NEW_STACKED_PANE
    else:
        payload = _blob(2, run_command)
        if name:
            payload += _blob(3, name)
        if tab is not None:
            payload += _number(9, tab)
        if no_focus:
            payload += _number(10, 1)
        if direction:
            payload = _number(1, _DIRECTIONS[direction]) + payload
        action = _NEW_TILED_PANE
    return _text(session, _blob(action, payload))


def new_tab(session, name=None, cwd=None, command=None, args=(), close_on_exit=False,
            no_focus=False):
    """`zellij action new-tab` without a layout; text is the new tab id."""
    payload = b""
    if name:
        payload += _blob(5, name)
    if not no_focus:
        payload += _number(6, 1)
    payload += _blob(7, _target_dir(cwd))
    if command:
        initial = _run_command(command, args, cwd, close_on_exit=close_on_exit)
        payload += _blob(8, _blob(1, initial))
    return _text(session, _blob(_NEW_TAB, payload))


def go_to_tab(session, tab):
    """`zellij action go-to-tab-by-id <id>`."""
    return _text(session, _blob(_GO_TO_TAB_BY_ID, _number(1, tab)))


def go_to_tab_name(session, name):
    """`zellij action go-to-tab-name <name>`."""
    return _text(session, _blob(_GO_TO_TAB_NAME, _blob(1, name)))


def close_tab(session, tab):
    """`zellij action close-tab-by-id <id>`."""
    return _text(session, _blob(_CLOSE_TAB_BY_ID, _number(1, tab)))


def focus_pane(session, pane, kind="terminal"):
    """`zellij action focus-pane-id <pane>`."""
    return _text(session, _blob(_FOCUS_PANE, _blob(1, _pane(kind, pane))))


def close_pane(session, pane, kind="terminal"):
    """`zellij action close-pane -p <pane>`."""
    return _text(session, _blob(_CLOSE_PANE, _blob(1, _pane(kind, pane))))


def rename_pane(session, pane, name, kind="terminal"):
    """`zellij action rename-pane -p <pane> -- <name>`."""
    payload = _blob(1, _pane(kind, pane)) + _blob(2, name)
    return _text(session, _blob(_RENAME_PANE, payload))


def write_chars(session, pane, chars, kind="terminal"):
    """`zellij action write-chars -p <pane> -- <chars>`."""
    payload = _blob(1, _pane(kind, pane)) + _blob(2, chars)
    return _text(session, _blob(_WRITE_CHARS_PANE, payload))


def send_key(session, pane, key, kind="terminal"):
    """`zellij action send-keys -p <pane> <key>` for one bare key."""
    payload = _blob(1, _pane(kind, pane)) + _blob(2, _KEYS[key])
    return _text(session, _blob(_WRITE_PANE, payload))


def stack_panes(session, panes):
    """`zellij action stack-panes -- <pane>...`; panes are (kind, number) pairs."""
    payload = b"".join(_blob(1, _pane(kind, number)) for kind, number in panes)
    return _text(session, _blob(_STACK_PANES, payload))


def apply_tiled_swap_layout(session, name, tab=None):
    """`zellij action apply-tiled-swap-layout <name> [-t <tab>]`."""
    if tab is None:
        return _text(session, _blob(_TILED_SWAP, _blob(1, name)))
    return _text(session, _blob(_TILED_SWAP_BY_TAB, _number(1, tab) + _blob(2, name)))
