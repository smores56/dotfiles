#!/usr/bin/env bats
# The one owner of the Zellij environment defaults: every wrapper imports it,
# and the host session, the session precedence, the state root, and the clean
# environment are pinned here with the Python standard library only.
load helpers

bin=$dotfiles_root/home/.local/bin

@test "agents_zellij exposes the T1 surface" {
    run env -u ZELLIJ_BIN PYTHONPATH="$bin" python3 - <<'PY'
import agents_zellij

assert agents_zellij.ZELLIJ_BIN == "zellij"
for name in ("host_session", "session", "state_root", "agents_state", "clean_env"):
    assert callable(getattr(agents_zellij, name)), name
PY
    assert_success
}

@test "ZELLIJ_BIN honours the environment" {
    run env ZELLIJ_BIN=/opt/zellij PYTHONPATH="$bin" python3 - <<'PY'
import agents_zellij

assert agents_zellij.ZELLIJ_BIN == "/opt/zellij"
PY
    assert_success
}

@test "host_session prefers scutil's LocalHostName on macOS" {
    run env PYTHONPATH="$bin" python3 - <<'PY'
from unittest import mock

import agents_zellij

calls = []

def runner(argv, **_kwargs):
    calls.append(argv)
    if len(calls) == 1:
        return mock.Mock(returncode=1, stdout="")
    return mock.Mock(returncode=0, stdout="stable-host\n")

with mock.patch.object(agents_zellij.sys, "platform", "darwin"), \
     mock.patch.object(agents_zellij.subprocess, "run", side_effect=runner), \
     mock.patch.object(agents_zellij.socket, "gethostname") as gethostname:
    assert agents_zellij.host_session() == "stable-host"
gethostname.assert_not_called()
assert calls == [
    ["scutil", "--get", "LocalHostName"],
    ["/usr/sbin/scutil", "--get", "LocalHostName"],
], calls
PY
    assert_success
}

@test "host_session falls back to gethostname when scutil cannot answer" {
    run env PYTHONPATH="$bin" python3 - <<'PY'
from unittest import mock

import agents_zellij

with mock.patch.object(agents_zellij.sys, "platform", "darwin"), \
     mock.patch.object(agents_zellij.subprocess, "run",
                       return_value=mock.Mock(returncode=1, stdout="")), \
     mock.patch.object(agents_zellij.socket, "gethostname",
                       return_value="fallback.example.com"):
    assert agents_zellij.host_session() == "fallback"
PY
    assert_success
}

@test "host_session skips scutil off macOS" {
    run env PYTHONPATH="$bin" python3 - <<'PY'
from unittest import mock

import agents_zellij

with mock.patch.object(agents_zellij.sys, "platform", "linux"), \
     mock.patch.object(agents_zellij.subprocess, "run") as runner, \
     mock.patch.object(agents_zellij.socket, "gethostname",
                       return_value="linux.example.com"):
    assert agents_zellij.host_session() == "linux"
runner.assert_not_called()
PY
    assert_success
}

@test "session precedence is flag, then AGENTS_SESSION, then the host" {
    run env PYTHONPATH="$bin" python3 - <<'PY'
import os
from unittest import mock

import agents_zellij

os.environ["AGENTS_SESSION"] = "from-env"
with mock.patch.object(agents_zellij, "host_session", return_value="from-host"):
    assert agents_zellij.session("explicit") == "explicit"
    assert agents_zellij.session() == "from-env"
    del os.environ["AGENTS_SESSION"]
    assert agents_zellij.session() == "from-host"
PY
    assert_success
}

@test "state_root and agents_state honour XDG_STATE_HOME" {
    run env XDG_STATE_HOME="$BATS_TEST_TMPDIR/state" PYTHONPATH="$bin" python3 - <<'PY'
import os
import pathlib

import agents_zellij

expected = pathlib.Path(os.environ["XDG_STATE_HOME"])
assert agents_zellij.state_root() == expected
assert agents_zellij.agents_state() == expected / "agents"
PY
    assert_success
}

@test "state_root falls back to ~/.local/state" {
    run env -u XDG_STATE_HOME HOME="$BATS_TEST_TMPDIR/home" PYTHONPATH="$bin" python3 - <<'PY'
import os
import pathlib

import agents_zellij

assert agents_zellij.state_root() == pathlib.Path(os.environ["HOME"]) / ".local" / "state"
PY
    assert_success
}

@test "clean_env removes every ZELLIJ key and keeps the rest" {
    run env PYTHONPATH="$bin" python3 - <<'PY'
import os

import agents_zellij

os.environ["ZELLIJ_PANE_ID"] = "terminal_7"
os.environ["ZELLIJ_SESSION_NAME"] = "other"
os.environ["KEEP_ME"] = "yes"
env = agents_zellij.clean_env()
assert "ZELLIJ_PANE_ID" not in env
assert "ZELLIJ_SESSION_NAME" not in env
assert not any(name.startswith("ZELLIJ_") for name in env)
assert env["KEEP_ME"] == "yes"
PY
    assert_success
}

@test "no wrapper redefines the env helpers" {
    for wrapper in agents-mcp agents-collect agents-session agents-tab agents-run agents-dispatch; do
        run grep -Eq '^def (host_session|session|state_root|agents_state|clean_env)\(' "$bin/$wrapper"
        assert_failure
        run grep -q 'XDG_STATE_HOME' "$bin/$wrapper"
        assert_failure
        run grep -Eq 'socket\.gethostname|os\.uname\(\)\.nodename' "$bin/$wrapper"
        assert_failure
        run grep -q '^import agents_zellij' "$bin/$wrapper"
        assert_success
    done
}

@test "only the module resolves the hostname" {
    run grep -rl 'socket.gethostname' "$bin"/agents-*
    assert_failure
    run grep -c 'socket.gethostname' "$bin/agents_zellij.py"
    assert_output 1
}
