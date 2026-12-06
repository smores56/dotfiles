#!/usr/bin/env python3
"""The Zellij environment every agents wrapper shares.

Standard library only, so the same module serves the scripts next to it and the
MCP server that already inserts this directory on `sys.path`.
"""

import json
import os
import socket
import subprocess
import sys
from pathlib import Path

ZELLIJ_BIN = os.environ.get("ZELLIJ_BIN") or "zellij"


def host_session():
    """The machine's one Zellij session, named by its hostname.

    macOS exposes the stable `LocalHostName` through `scutil`; the kernel name
    tracks DHCP and would bind a wrapper to a different session.
    """
    if sys.platform == "darwin":
        for argv in (["scutil", "--get", "LocalHostName"], ["/usr/sbin/scutil", "--get", "LocalHostName"]):
            try:
                result = subprocess.run(argv, capture_output=True, text=True)
            except OSError:
                continue
            name = result.stdout.strip()
            if result.returncode == 0 and name:
                return name
    return socket.gethostname().split(".")[0]


def session(override=None):
    """The session an action targets: the flag, then AGENTS_SESSION, then the host."""
    return override or os.environ.get("AGENTS_SESSION") or host_session()


def state_root():
    return Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local" / "state")


def agents_state():
    return state_root() / "agents"


def clean_env():
    """The environment for a targeted action: no stale pane may retarget it."""
    return {name: value for name, value in os.environ.items() if not name.startswith("ZELLIJ_")}


def pane_ref(value):
    """The `(kind, number)` behind either spelling of a pane id."""
    text = str(value)
    if text.startswith("plugin_"):
        return ("plugin", text[len("plugin_"):])
    if text.startswith("terminal_"):
        return ("terminal", text[len("terminal_"):])
    return ("terminal", text)


def pane_id(pane):
    """The `terminal_<id>` or `plugin_<id>` a pane table row names."""
    return ("plugin_" if pane.get("is_plugin") else "terminal_") + str(pane.get("id"))


def is_live(pane):
    """Whether this pane can still report: not a plugin, a corpse, or a corpse held open."""
    return not pane.get("is_plugin") and not pane.get("exited") and not pane.get("is_held")


def find_pane(panes, ref):
    """The pane a bare or prefixed id names, or None."""
    kind, number = pane_ref(ref)
    for pane in panes:
        if pane_ref(pane_id(pane)) == (kind, number):
            return pane
    return None


def find_by_title(items, title, tab_id=None):
    """The first pane titled `title` (or tab named it) in `tab_id`, or None."""
    for item in items:
        if item.get("is_plugin"):
            continue
        if item.get("title", item.get("name")) != title:
            continue
        if tab_id is not None and item.get("tab_id") != tab_id:
            continue
        return item
    return None


def active_tab(tabs):
    """The id of the tab the client is looking at, or None when nothing reports."""
    for tab in tabs:
        if tab.get("active") and tab.get("tab_id") is not None:
            return tab["tab_id"]
    return None


def focused_pane(panes, tab_id):
    """The focused pane of `tab_id`, or None when nothing reports.

    `is_focused` is per tab, so a pane in another tab can carry it too; only the
    named tab's answer is the one a restore should return to.
    """
    for pane in panes:
        if pane.get("tab_id") == tab_id and pane.get("is_focused") and pane.get("id") is not None:
            return pane_id(pane)
    return None


def tab_is_empty(panes, tab_id, closing=None):
    """Whether a tab holds no non-plugin pane other than the one being closed."""
    if tab_id is None:
        return False
    closing_id = None
    if isinstance(closing, dict):
        closing_id = pane_id(closing)
    elif closing is not None:
        kind, number = pane_ref(closing)
        closing_id = kind + "_" + number
    for pane in panes:
        if pane.get("tab_id") != tab_id or pane.get("is_plugin"):
            continue
        if closing_id is not None and pane_id(pane) == closing_id:
            continue
        return False
    return True


def parse_list(text):
    """The list a zellij JSON listing holds, or None when it is unreadable."""
    try:
        value = json.loads(text or "[]")
    except ValueError:
        return None
    return value if isinstance(value, list) else None


def _cli(session, *argv):
    try:
        result = subprocess.run([ZELLIJ_BIN, "--session", session, "action", *argv],
                                capture_output=True, text=True, env=clean_env())
    except OSError:
        return None
    if result.returncode != 0:
        return None
    return parse_list(result.stdout)


def cli_panes(session):
    """Every pane in the session, or None when the CLI cannot answer."""
    return _cli(session, "list-panes", "-j", "-a")


def cli_tabs(session):
    """Every tab in the session, or None when the CLI cannot answer."""
    return _cli(session, "list-tabs", "-j")
