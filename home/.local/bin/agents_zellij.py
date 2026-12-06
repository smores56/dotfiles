#!/usr/bin/env python3
"""The Zellij environment every agents wrapper shares.

Standard library only, so the same module serves the scripts next to it and the
MCP server that already inserts this directory on `sys.path`.
"""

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
