#!/usr/bin/env bats
# The one owner of the Zellij environment defaults: every wrapper imports it,
# and the main session, the session precedence, the state root, and the clean
# environment are pinned here with the Python standard library only.
load helpers

bin=$dotfiles_root/common/.local/bin

@test "agents_zellij exposes the T1 surface" {
    run env -u ZELLIJ_BIN PYTHONPATH="$bin" python3 - <<'PY'
import agents_zellij

assert agents_zellij.ZELLIJ_BIN == "zellij"
for name in ("session", "state_root", "agents_state", "clean_env"):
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

@test "session precedence is flag, then AGENTS_SESSION, then main" {
    run env PYTHONPATH="$bin" python3 - <<'PY'
import os

import agents_zellij

os.environ["AGENTS_SESSION"] = "from-env"
assert agents_zellij.session("explicit") == "explicit"
assert agents_zellij.session() == "from-env"
del os.environ["AGENTS_SESSION"]
assert agents_zellij.session() == "main"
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
        run grep -Eq '^def (session|state_root|agents_state|clean_env)\(' "$bin/$wrapper"
        assert_failure
        run grep -q 'XDG_STATE_HOME' "$bin/$wrapper"
        assert_failure
        run grep -Eq 'socket\.gethostname|os\.uname\(\)\.nodename' "$bin/$wrapper"
        assert_failure
        run grep -q '^import agents_zellij' "$bin/$wrapper"
        assert_success
    done
}

