#!/usr/bin/env bats
# The machine's one Zellij session: the retired second session stays retired,
# the orchestrator keeps its stable conversation, and the agents tab is one
# stack headed by the orchestrator that a keybind returns to.
load helpers

tab_helper=$dotfiles_root/home/.local/bin/agents-tab

# A stand-in zellij: records every call and answers the read actions from the
# fixture directory, so the helper's routing is observable. A creation rewrites
# the tables from the fixture's *.after files, the way a server does once the
# tab or pane exists.
fake_zellij() {
    mkdir -p "$BATS_TEST_TMPDIR/bin" "$FAKE_DIR"
    cat >"$BATS_TEST_TMPDIR/bin/zellij" <<'FAKE'
#!/bin/sh
printf '%s\n' "$*" >>"$FAKE_LOG"
case $4 in
    list-tabs) cat "$FAKE_DIR/tabs.json" ;;
    list-panes) cat "$FAKE_DIR/panes.json" ;;
    list-clients) cat "$FAKE_DIR/clients" ;;
    new-tab | new-pane)
        for table in tabs panes; do
            if [ -f "$FAKE_DIR/$table.after" ]; then mv "$FAKE_DIR/$table.after" "$FAKE_DIR/$table.json"; fi
        done
        printf '%s\n' "${FAKE_NEW_PANE:-terminal_4}"
        ;;
esac
exit 0
FAKE
    chmod +x "$BATS_TEST_TMPDIR/bin/zellij"
    : >"$FAKE_LOG"
    printf '[]\n' >"$FAKE_DIR/tabs.json"
    printf '[]\n' >"$FAKE_DIR/panes.json"
    printf 'CLIENT_ID  ZELLIJ_PANE_ID RUNNING_COMMAND\n' >"$FAKE_DIR/clients"
}

# run_agents_tab [args...]: the helper against the fake zellij, with its own
# state dir so the machine's orchestrator files never leak into the fixture.
run_agents_tab() {
    run env \
        XDG_STATE_HOME="$BATS_TEST_TMPDIR/state" \
        ZELLIJ_BIN="$BATS_TEST_TMPDIR/bin/zellij" \
        FAKE_LOG="$FAKE_LOG" \
        FAKE_DIR="$FAKE_DIR" \
        FAKE_NEW_PANE="${FAKE_NEW_PANE-}" \
        "$tab_helper" "$@"
}

# orchestrator_records <zellij-session> <pane>: the fixed id and its presence.
orchestrator_records() {
    mkdir -p "$XDG_STATE_HOME/agents-mcp" "$XDG_STATE_HOME/agents/sessions"
    printf '%s\n' D8ji69XbVZJDpber7Mt5G1 >"$XDG_STATE_HOME/agents-mcp/orchestrator.session"
    python3 - "$XDG_STATE_HOME/agents/sessions/D8ji69XbVZJDpber7Mt5G1.json" "$1" "$2" <<'PY'
import json, sys
path, session, pane = sys.argv[1:]
json.dump({"id": "D8ji69XbVZJDpber7Mt5G1", "title": "orchestrator", "cwd": "/tmp",
           "status": "idle", "attention": None, "focused": True, "resumable": True,
           "zellij_session": session, "pane": pane, "updated_at": 0},
          open(path, "w"))
PY
}

setup() {
    export FAKE_LOG=$BATS_TEST_TMPDIR/log
    export FAKE_DIR=$BATS_TEST_TMPDIR/zellij
    export XDG_STATE_HOME=$BATS_TEST_TMPDIR/state
}

@test "the retired second-session files are gone" {
    # agents-session is the launcher now, not the retired second session; the
    # units that ran a second session stay gone.
    for path in \
        home/.local/bin/agents-attach \
        home/.local/bin/agents-watch \
        desktop/.config/systemd/user/agents-session.service \
        desktop/.config/systemd/user/agents-events@.service; do
        run test -e "$dotfiles_root/$path"
        assert_failure
    done
}

@test "the bootstrap no longer starts the second session" {
    run grep -q -e 'ensure_user_unit agents-session' \
        -e 'ensure_user_unit agents-events' \
        "$dotfiles_root/scripts/bootstrap-task.sh"
    assert_failure
}

@test "the bootstrap stops a retired second session" {
    run grep -q 'remove_old_agents_units_linux' \
        "$dotfiles_root/scripts/bootstrap-task.sh"
    assert_success
    run grep -q 'systemctl --user stop' \
        "$dotfiles_root/scripts/bootstrap-task.sh"
    assert_success
}

@test "the orchestrator keeps its stable conversation" {
    run sh -n "$dotfiles_root/home/.local/bin/agents-orchestrator"
    assert_success
    run grep -q 'D8ji69XbVZJDpber7Mt5G1' \
        "$dotfiles_root/home/.local/bin/agents-orchestrator"
    assert_success
    run grep -q 'orchestrator.setup' "$dotfiles_root/home/.config/maki/init.lua"
    assert_success
}

@test "no hotkey opens a second session" {
    run grep -q 'zellij-terminal agents' \
        "$dotfiles_root/desktop/.config/umbriel/config.toml.tera"
    assert_failure
    run grep -q 'zellij-terminal.*agents' \
        "$dotfiles_root/work/.config/aerospace/aerospace.toml.tera"
    assert_failure
}

@test "the hotkeys open the orchestrator tab" {
    run grep -qF '"Mod+A" = { action = "spawn agents-tab", repeat = false }' \
        "$dotfiles_root/desktop/.config/umbriel/config.toml.tera"
    assert_success
    run grep -q 'cmd-ctrl-a.*agents-tab' \
        "$dotfiles_root/work/.config/aerospace/aerospace.toml.tera"
    assert_success
}

@test "Zellij's own keybind returns to the orchestrator" {
    run python3 - "$dotfiles_root/home/.config/zellij/config.kdl.tera" <<'PY'
import re, sys
text = open(sys.argv[1]).read()
block = re.search(r'bind "Ctrl Alt a" \{(.*?)\n        \}', text, re.S)
assert block, "no Ctrl Alt a bind in the normal keybinds"
body = block.group(1)
# Run is exact argv, so the helper resolves through PATH; a foreground run
# would open a pane instead of returning to the orchestrator's.
assert 'Run "agents-tab"' in body, body
assert "background true" in body, body
PY
    assert_success
}

@test "the tab helper parses" {
    run python3 -c 'import sys; compile(open(sys.argv[1]).read(), sys.argv[1], "exec")' "$tab_helper"
    assert_success
}

@test "the tab helper opens the orchestrator when the tab is absent" {
    run grep -q 'agents-orchestrator' "$tab_helper"
    assert_success
    run grep -qF '"new-tab"' "$tab_helper"
    assert_success
}

@test "the tab helper focuses the recorded orchestrator pane" {
    fake_zellij
    orchestrator_records smorespro terminal_25
    cat >"$FAKE_DIR/tabs.json" <<'JSON'
[{"tab_id": 0, "name": "smorespro", "active": true}, {"tab_id": 3, "name": "agents", "active": false}]
JSON
    cat >"$FAKE_DIR/panes.json" <<'JSON'
[{"id": 0, "is_plugin": true, "tab_id": 3, "tab_name": "agents", "is_focused": false, "exited": false, "is_held": false, "title": "zellij:bars"},
 {"id": 25, "is_plugin": false, "tab_id": 3, "tab_name": "agents", "is_focused": false, "exited": false, "is_held": false, "title": "orchestrator", "terminal_command": "maki -r D8ji69XbVZJDpber7Mt5G1"}]
JSON
    run_agents_tab
    assert_success
    assert_output '{"tab": 3, "orchestrator": "terminal_25"}'
    run grep -q 'action focus-pane-id terminal_25' "$FAKE_LOG"
    assert_success
    run grep -q -e 'new-tab' -e 'new-pane' "$FAKE_LOG"
    assert_failure
}

@test "the tab helper finds the orchestrator by its command when presence lags" {
    fake_zellij
    orchestrator_records smorespro terminal_99
    cat >"$FAKE_DIR/tabs.json" <<'JSON'
[{"tab_id": 3, "name": "agents", "active": true}]
JSON
    cat >"$FAKE_DIR/panes.json" <<'JSON'
[{"id": 25, "is_plugin": false, "tab_id": 3, "tab_name": "agents", "is_focused": true, "exited": false, "is_held": false, "title": "orchestrator", "terminal_command": "maki -r D8ji69XbVZJDpber7Mt5G1"}]
JSON
    run_agents_tab
    assert_success
    run grep -q 'action focus-pane-id terminal_25' "$FAKE_LOG"
    assert_success
    run grep -q -e 'new-tab' -e 'new-pane' "$FAKE_LOG"
    assert_failure
}

@test "the tab helper follows the pane the orchestrator recorded itself" {
    fake_zellij
    mkdir -p "$XDG_STATE_HOME/agents-mcp"
    printf 'terminal_25\n' >"$XDG_STATE_HOME/agents-mcp/orchestrator.pane"
    cat >"$FAKE_DIR/tabs.json" <<'JSON'
[{"tab_id": 3, "name": "agents", "active": false}]
JSON
    cat >"$FAKE_DIR/panes.json" <<'JSON'
[{"id": 25, "is_plugin": false, "tab_id": 3, "tab_name": "agents", "is_focused": false, "exited": false, "is_held": false, "title": "orchestrator"}]
JSON
    run_agents_tab
    assert_success
    run grep -q 'action focus-pane-id terminal_25' "$FAKE_LOG"
    assert_success
    run grep -q -e 'new-tab' -e 'new-pane' "$FAKE_LOG"
    assert_failure
}

@test "the tab helper recognizes the orchestrator by the command it runs" {
    fake_zellij
    cat >"$FAKE_DIR/tabs.json" <<'JSON'
[{"tab_id": 3, "name": "agents", "active": false}]
JSON
    cat >"$FAKE_DIR/panes.json" <<'JSON'
[{"id": 25, "is_plugin": false, "tab_id": 3, "tab_name": "agents", "is_focused": false, "exited": false, "is_held": false, "title": "orchestrator", "terminal_command": "/home/smores/.local/bin/agents-orchestrator"}]
JSON
    run_agents_tab
    assert_success
    run grep -q 'action focus-pane-id terminal_25' "$FAKE_LOG"
    assert_success
    run grep -q -e 'new-tab' -e 'new-pane' "$FAKE_LOG"
    assert_failure
}

@test "the tab helper opens the tab when a client is attached" {
    fake_zellij
    cat >"$FAKE_DIR/tabs.json" <<'JSON'
[{"tab_id": 0, "name": "smorespro", "active": true}]
JSON
    printf 'CLIENT_ID  ZELLIJ_PANE_ID RUNNING_COMMAND\n7  terminal_0  maki\n' >"$FAKE_DIR/clients"
    cat >"$FAKE_DIR/tabs.after" <<'JSON'
[{"tab_id": 0, "name": "smorespro", "active": false}, {"tab_id": 7, "name": "agents", "active": true}]
JSON
    cat >"$FAKE_DIR/panes.after" <<'JSON'
[{"id": 4, "is_plugin": false, "tab_id": 7, "tab_name": "agents", "is_focused": true, "exited": false, "is_held": false, "title": "orchestrator"}]
JSON
    run_agents_tab
    assert_success
    assert_output '{"tab": 7, "orchestrator": "terminal_4"}'
    run grep -q "action new-tab --name agents -- $HOME/.local/bin/agents-orchestrator" "$FAKE_LOG"
    assert_success
    run grep -q 'action focus-pane-id terminal_4' "$FAKE_LOG"
    assert_success
}

@test "the tab helper opens a pane when the session has no client" {
    fake_zellij
    cat >"$FAKE_DIR/tabs.json" <<'JSON'
[{"tab_id": 0, "name": "smorespro", "active": true}]
JSON
    cat >"$FAKE_DIR/panes.after" <<'JSON'
[{"id": 3, "is_plugin": false, "tab_id": 0, "tab_name": "smorespro", "is_focused": false, "exited": false, "is_held": false, "title": "orchestrator"}]
JSON
    export FAKE_NEW_PANE=terminal_3
    run_agents_tab
    assert_success
    assert_output '{"tab": 0, "orchestrator": "terminal_3"}'
    run grep -q "action new-pane -- $HOME/.local/bin/agents-orchestrator" "$FAKE_LOG"
    assert_success
    run grep -q 'new-tab' "$FAKE_LOG"
    assert_failure
}

@test "the tab helper leaves the focus alone when asked to ensure" {
    fake_zellij
    orchestrator_records smorespro terminal_25
    cat >"$FAKE_DIR/tabs.json" <<'JSON'
[{"tab_id": 3, "name": "agents", "active": false}]
JSON
    cat >"$FAKE_DIR/panes.json" <<'JSON'
[{"id": 25, "is_plugin": false, "tab_id": 3, "tab_name": "agents", "is_focused": false, "exited": false, "is_held": false, "title": "orchestrator"}]
JSON
    run_agents_tab --ensure
    assert_success
    assert_output '{"tab": 3, "orchestrator": "terminal_25"}'
    run grep -q 'focus-pane-id' "$FAKE_LOG"
    assert_failure
}

@test "the tab helper is idempotent" {
    fake_zellij
    orchestrator_records smorespro terminal_25
    cat >"$FAKE_DIR/tabs.json" <<'JSON'
[{"tab_id": 3, "name": "agents", "active": false}]
JSON
    cat >"$FAKE_DIR/panes.json" <<'JSON'
[{"id": 25, "is_plugin": false, "tab_id": 3, "tab_name": "agents", "is_focused": false, "exited": false, "is_held": false, "title": "orchestrator"}]
JSON
    run_agents_tab
    assert_success
    run_agents_tab
    assert_success
    run grep -c 'action focus-pane-id terminal_25' "$FAKE_LOG"
    assert_output 2
    run grep -q -e 'new-tab' -e 'new-pane' "$FAKE_LOG"
    assert_failure
}

@test "a recovered orchestrator heads the stack above the panes already there" {
    fake_zellij
    orchestrator_records smorespro terminal_99
    cat >"$FAKE_DIR/tabs.json" <<'JSON'
[{"tab_id": 3, "name": "agents", "active": true}]
JSON
    cat >"$FAKE_DIR/panes.json" <<'JSON'
[{"id": 3, "is_plugin": false, "tab_id": 3, "tab_name": "agents", "is_focused": true, "exited": false, "is_held": false, "title": "old-worker"}]
JSON
    cat >"$FAKE_DIR/panes.after" <<'JSON'
[{"id": 3, "is_plugin": false, "tab_id": 3, "tab_name": "agents", "is_focused": true, "exited": false, "is_held": false, "title": "old-worker"},
 {"id": 5, "is_plugin": false, "tab_id": 3, "tab_name": "agents", "is_focused": false, "exited": false, "is_held": false, "title": "orchestrator"}]
JSON
    export FAKE_NEW_PANE=terminal_5
    run_agents_tab --ensure
    assert_success
    assert_output '{"tab": 3, "orchestrator": "terminal_5"}'
    run grep -q 'action new-pane --tab-id 3 --no-focus -- ' "$FAKE_LOG"
    assert_success
    run grep -q 'action stack-panes -- terminal_5 terminal_3' "$FAKE_LOG"
    assert_success
    run grep -q 'action focus-pane-id terminal_3' "$FAKE_LOG"
    assert_success
}

# The pane helper drives the socket directly, so the fixture is a stand-in
# zellij_rpc module beside a copy of the script: the real helper runs, and the
# calls it would make to the server are readable lines.
fake_pane_helper() {
    mkdir -p "$BATS_TEST_TMPDIR/pane"
    cp "$dotfiles_root/home/.local/bin/agents-pane" "$BATS_TEST_TMPDIR/pane/agents-pane"
    cat >"$BATS_TEST_TMPDIR/pane/agents-tab" <<'FAKE'
#!/bin/sh
printf 'agents-tab %s\n' "$*" >>"$FAKE_RPC_LOG"
[ "${FAKE_TAB_FAIL:-}" = "" ] || exit 1
printf '%s\n' "${FAKE_TAB_JSON-{\"tab\": 3, \"orchestrator\": \"terminal_5\"}}"
FAKE
    cat >"$BATS_TEST_TMPDIR/pane/zellij_rpc.py" <<'FAKE'
import os


class Unavailable(Exception):
    pass


class ServerError(Exception):
    pass


def log(line):
    with open(os.environ["FAKE_RPC_LOG"], "a") as handle:
        handle.write(line + "\n")


def list_panes(session, show_all=False):
    log("list-panes %s" % session)
    return os.environ.get("FAKE_RPC_PANES", "[]")


def new_pane(session, command, args=(), cwd=None, tab=None, no_focus=False, name=None):
    log("new-pane %s %s %s cwd=%s tab=%s no_focus=%s name=%s"
        % (session, command, list(args), cwd, tab, no_focus, name))
    return "terminal_9\n"


def stack_panes(session, panes):
    log("stack-panes %s %s" % (session, panes))
    return ""


def focus_pane(session, pane, kind="terminal"):
    log("focus-pane %s %s" % (session, pane))
    return ""
FAKE
    chmod +x "$BATS_TEST_TMPDIR/pane/agents-pane" "$BATS_TEST_TMPDIR/pane/agents-tab"
    export FAKE_RPC_LOG=$BATS_TEST_TMPDIR/rpc
    : >"$FAKE_RPC_LOG"
}

run_agents_pane() {
    run env FAKE_RPC_LOG="$FAKE_RPC_LOG" FAKE_TAB_FAIL="${FAKE_TAB_FAIL-}" \
        FAKE_RPC_PANES="${FAKE_RPC_PANES-}" \
        "$BATS_TEST_TMPDIR/pane/agents-pane" "$@"
}

@test "the pane helper opens its pane without the focus and stacks it under the orchestrator" {
    fake_pane_helper
    export FAKE_RPC_PANES='[{"id": 25, "is_plugin": false, "is_focused": true}]'
    run_agents_pane --session probehost --name worker --cwd /tmp -- sleep 30
    assert_success
    assert_output '{"tab": 3, "pane": "terminal_9"}'
    run grep -qF 'agents-tab --ensure --session probehost' "$FAKE_RPC_LOG"
    assert_success
    run grep -qF "new-pane probehost sleep ['30'] cwd=/tmp tab=3 no_focus=True name=worker" "$FAKE_RPC_LOG"
    assert_success
    # The orchestrator is the first pane of the stack, the spawn below it.
    run grep -qF "stack-panes probehost [('terminal', 5), ('terminal', 9)]" "$FAKE_RPC_LOG"
    assert_success
    # Stacking focuses the last pane, so the pane that had the focus gets it back.
    run grep -qF 'focus-pane probehost 25' "$FAKE_RPC_LOG"
    assert_success
}

@test "the pane helper needs a command" {
    fake_pane_helper
    run_agents_pane --session probehost --name worker --cwd /tmp
    assert_failure 2
    run grep -qF 'new-pane' "$FAKE_RPC_LOG"
    assert_failure
}

@test "the pane helper fails when the tab cannot be ensured" {
    fake_pane_helper
    export FAKE_TAB_FAIL=1
    run_agents_pane --session probehost --name worker --cwd /tmp -- sleep 30
    assert_failure 1
    run grep -qF 'new-pane' "$FAKE_RPC_LOG"
    assert_failure
}

@test "the MCP server follows the host session" {
    run grep -q 'socket.gethostname()' "$dotfiles_root/home/.local/bin/agents-mcp"
    assert_success
    run grep -q -- '--session "$(hostname -s)"' \
        "$dotfiles_root/desktop/.config/systemd/user/agents-mcp.service"
    assert_success
    run grep -q 'session=${AGENTS_SESSION:-$(hostname -s)}' \
        "$dotfiles_root/scripts/install-claude-mcp.sh"
    assert_success
}
