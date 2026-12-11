#!/usr/bin/env bats
# The machine's one Zellij session: the retired second session stays retired,
# the orchestrator keeps its stable conversation as an ordinary session, and
# the tab helper only returns to it, because the inbox is the dashboard.
load helpers

tab_helper=$dotfiles_root/common/.local/bin/agents-tab

# A stand-in zellij: records every call and answers the read actions from the
# fixture directory, so the helper's routing is observable.
fake_zellij() {
    mkdir -p "$BATS_TEST_TMPDIR/bin" "$FAKE_DIR"
    cat >"$BATS_TEST_TMPDIR/bin/zellij" <<'FAKE'
#!/bin/sh
printf '%s\n' "$*" >>"$FAKE_LOG"
case $4 in
    list-tabs) cat "$FAKE_DIR/tabs.json" ;;
    list-panes) cat "$FAKE_DIR/panes.json" ;;
    new-pane)
        if [ -n "${FAKE_NEW_PANE:-}" ]; then
            python3 - "$FAKE_DIR/panes.json" "$FAKE_NEW_PANE" "$FAKE_NEW_TAB" <<'PY'
import json, sys
path, pane, tab = sys.argv[1:]
panes = json.load(open(path))
panes.append({"id": int(pane), "is_plugin": False, "tab_id": int(tab),
              "is_focused": True, "exited": False, "is_held": False,
              "title": "orchestrator"})
json.dump(panes, open(path, "w"))
PY
        fi
        ;;
esac
exit 0
FAKE
    chmod +x "$BATS_TEST_TMPDIR/bin/zellij"
    : >"$FAKE_LOG"
    printf '[]\n' >"$FAKE_DIR/tabs.json"
    printf '[]\n' >"$FAKE_DIR/panes.json"
}

# run_agents_tab [args...]: the helper against the fake zellij, with its own
# state dir so the machine's orchestrator files never leak into the fixture.
run_agents_tab() {
    run env \
        XDG_STATE_HOME="$BATS_TEST_TMPDIR/state" \
        ZELLIJ_BIN="$BATS_TEST_TMPDIR/bin/zellij" \
        FAKE_LOG="$FAKE_LOG" \
        FAKE_DIR="$FAKE_DIR" \
        "$tab_helper" "$@"
}

# orchestrator_records <zellij-session> <pane>: a recorded id and its presence.
orchestrator_records() {
    mkdir -p "$XDG_STATE_HOME/maki" "$XDG_STATE_HOME/agents/sessions"
    printf '%s\n' D8ji69XbVZJDpber7Mt5G1 >"$XDG_STATE_HOME/maki/orchestrator.id"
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
        common/.local/bin/agents-attach \
        common/.local/bin/agents-watch \
        desktop-linux/.config/systemd/user/agents-session.service \
        desktop-linux/.config/systemd/user/agents-events@.service; do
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
    launcher=$dotfiles_root/common/.local/bin/agents-orchestrator
    run grep -q 'orchestrator_id(create=True)' "$launcher"
    assert_success
    run grep -q 'orchestrator.setup' "$dotfiles_root/common/.config/maki/init.lua"
    assert_success
    # No machine-specific id may be baked into the launcher or the tab helper.
    run grep -Eq 'D8ji69XbVZJDpber7Mt5G1' "$launcher" "$dotfiles_root/common/.local/bin/agents-tab"
    assert_failure
}

# fake_maki <session-list-json>: a stand-in that logs its argv and answers the
# launcher's liveness probe, so the resume and fresh-start paths are observable
# without a real maki.
fake_maki() {
    mkdir -p "$BATS_TEST_TMPDIR/bin"
    cat >"$BATS_TEST_TMPDIR/bin/maki" <<FAKE
#!/bin/sh
printf '%s\n' "\$*" >>"\$MAKI_LOG"
case " \$* " in
    *" session list "*) printf '%s\n' '$1' ;;
esac
exit 0
FAKE
    chmod +x "$BATS_TEST_TMPDIR/bin/maki"
    export MAKI_LOG=$BATS_TEST_TMPDIR/maki.log
    : >"$MAKI_LOG"
}

run_orchestrator() {
    run env PATH="$BATS_TEST_TMPDIR/bin:$PATH" \
        XDG_STATE_HOME="$BATS_TEST_TMPDIR/state" \
        "$dotfiles_root/common/.local/bin/agents-orchestrator"
}

@test "the orchestrator records a generated id on first use" {
    fake_maki '[]'
    run_orchestrator
    assert_success
    id_file=$BATS_TEST_TMPDIR/state/maki/orchestrator.id
    run test -s "$id_file"
    assert_success
    id=$(cat "$id_file")
    run grep -Eq '^[1-9A-HJ-NP-Za-km-z]{21,22}$' <<<"$id"
    assert_success
    run grep -q -- "--session-id $id" "$MAKI_LOG"
    assert_success
}

@test "the orchestrator reuses the recorded id" {
    fake_maki '[]'
    run_orchestrator
    assert_success
    id_file=$BATS_TEST_TMPDIR/state/maki/orchestrator.id
    id=$(cat "$id_file")
    : >"$MAKI_LOG"
    run_orchestrator
    assert_success
    run grep -qx "$id" "$id_file"
    assert_success
    run grep -q -- "--session-id $id" "$MAKI_LOG"
    assert_success
}

@test "the orchestrator migrates a legacy recorded id" {
    mkdir -p "$BATS_TEST_TMPDIR/state/agents-mcp"
    printf '%s\n' D8ji69XbVZJDpber7Mt5G1 >"$BATS_TEST_TMPDIR/state/agents-mcp/orchestrator.session"
    fake_maki '[{"id":"D8ji69XbVZJDpber7Mt5G1","title":"orchestrator","cwd":"/tmp"}]'
    run_orchestrator
    assert_success
    run grep -qx D8ji69XbVZJDpber7Mt5G1 "$BATS_TEST_TMPDIR/state/maki/orchestrator.id"
    assert_success
    run grep -qx -- '-r D8ji69XbVZJDpber7Mt5G1' "$MAKI_LOG"
    assert_success
}

@test "the orchestrator resumes the recorded id when it is live" {
    mkdir -p "$BATS_TEST_TMPDIR/state/maki"
    printf '%s\n' D8ji69XbVZJDpber7Mt5G1 >"$BATS_TEST_TMPDIR/state/maki/orchestrator.id"
    fake_maki '[{"id":"D8ji69XbVZJDpber7Mt5G1","title":"orchestrator","cwd":"/tmp"}]'
    run_orchestrator
    assert_success
    run grep -qx -- '-r D8ji69XbVZJDpber7Mt5G1' "$MAKI_LOG"
    assert_success
    run grep -q -- '--session-id' "$MAKI_LOG"
    assert_failure
}

@test "the orchestrator prompt sends the human to the inbox" {
    run grep -q 'Mod+I' "$dotfiles_root/common/.local/bin/agents-orchestrator"
    assert_success
    run grep -q 'agents-tab\|stack' "$dotfiles_root/common/.local/bin/agents-orchestrator"
    assert_failure
}

@test "the orchestrator prompt pins the human's operative rules" {
    prompt=$dotfiles_root/common/.local/bin/agents-orchestrator
    run grep -q 'five concurrent workers' "$prompt"
    assert_success
    run grep -q 'asks for a spike' "$prompt"
    assert_success
    run grep -q 'feature in the state tree' "$prompt"
    assert_success
    run grep -q 'deletes the feature' "$prompt"
    assert_success
    run grep -q 'maki or zellij Rust source' "$prompt"
    assert_success
    run grep -q 'background' "$prompt"
    assert_success
    run grep -q 'exit code' "$prompt"
    assert_success
    run grep -q 'summary line' "$prompt"
    assert_success
    run grep -q 'cwd is that worktree' "$prompt"
    assert_success
    run grep -q 'Never close this orchestrator pane' "$prompt"
    assert_success
    run grep -q '🍣' "$prompt"
    assert_success
    run grep -q '🪄' "$prompt"
    assert_success
    run grep -q 'wake=true' "$prompt"
    assert_success
    run grep -q 'sender shown' "$prompt"
    assert_success
    run grep -q 'report at each milestone' "$prompt"
    assert_success
}

@test "the orchestrator prompt leaves the shared gate in AGENTS.md" {
    run grep -q 'mise run check:all' "$dotfiles_root/common/.config/maki/AGENTS.md"
    assert_success
    run grep -q 'mise run check' "$dotfiles_root/common/.local/bin/agents-orchestrator"
    assert_failure
}

@test "no hotkey opens a second session" {
    run grep -q 'zellij-terminal agents' \
        "$dotfiles_root/desktop-linux/.config/umbriel/config.toml.tera"
    assert_failure
    run grep -q 'zellij-terminal.*agents' \
        "$dotfiles_root/desktop-macos/.config/aerospace/aerospace.toml.tera"
    assert_failure
}

@test "the orchestrator bind runs the focus helper" {
    # The chord came back for the one helper that focuses and stacks, not for
    # the retired tab helper.
    run grep -qF 'bind "Ctrl Alt a"' "$dotfiles_root/common/.config/zellij/config.kdl.tera"
    assert_success
    run grep -qF 'Run "agents-focus-orchestrator"' "$dotfiles_root/common/.config/zellij/config.kdl.tera"
    assert_success
}

@test "the tab helper parses" {
    run python3 -c 'import sys; compile(open(sys.argv[1]).read(), sys.argv[1], "exec")' "$tab_helper"
    assert_success
}

@test "the tab helper opens the orchestrator when it is not live" {
    run grep -q 'agents-orchestrator' "$tab_helper"
    assert_success
    run grep -qF '"new-tab"' "$tab_helper"
    assert_success
    run grep -q -- '--ensure' "$tab_helper"
    assert_failure
}

@test "the tab helper focuses the recorded orchestrator pane" {
    fake_zellij
    orchestrator_records smorespro terminal_25
    cat >"$FAKE_DIR/panes.json" <<'JSON'
[{"id": 0, "is_plugin": true, "tab_id": 3, "tab_name": "agents", "is_focused": false, "exited": false, "is_held": false, "title": "zellij:bars"},
 {"id": 25, "is_plugin": false, "tab_id": 3, "tab_name": "agents", "is_focused": false, "exited": false, "is_held": false, "title": "orchestrator"}]
JSON
    run_agents_tab
    assert_success
    run grep -q 'action focus-pane-id terminal_25' "$FAKE_LOG"
    assert_success
    run grep -q 'new-tab' "$FAKE_LOG"
    assert_failure
}

@test "the tab helper follows the pane the orchestrator recorded itself" {
    fake_zellij
    mkdir -p "$XDG_STATE_HOME/agents-mcp"
    printf 'terminal_25\n' >"$XDG_STATE_HOME/agents-mcp/orchestrator.pane"
    cat >"$FAKE_DIR/panes.json" <<'JSON'
[{"id": 25, "is_plugin": false, "tab_id": 3, "tab_name": "agents", "is_focused": false, "exited": false, "is_held": false, "title": "orchestrator"}]
JSON
    run_agents_tab
    assert_success
    run grep -q 'action focus-pane-id terminal_25' "$FAKE_LOG"
    assert_success
    run grep -q 'new-tab' "$FAKE_LOG"
    assert_failure
}

@test "the tab helper prefers the presence record over the recorded pane file" {
    fake_zellij
    orchestrator_records smorespro 25
    mkdir -p "$XDG_STATE_HOME/agents-mcp"
    printf 'terminal_99\n' >"$XDG_STATE_HOME/agents-mcp/orchestrator.pane"
    cat >"$FAKE_DIR/panes.json" <<'JSON'
[{"id": 25, "is_plugin": false, "tab_id": 3, "tab_name": "agents", "is_focused": false, "exited": false, "is_held": false, "title": "orchestrator"},
 {"id": 99, "is_plugin": false, "tab_id": 4, "tab_name": "workers", "is_focused": false, "exited": false, "is_held": false, "title": "fix-the-flaky-test"}]
JSON
    run_agents_tab
    assert_success
    run grep -q 'action focus-pane-id terminal_25' "$FAKE_LOG"
    assert_success
    run grep -q 'focus-pane-id terminal_99' "$FAKE_LOG"
    assert_failure
}

@test "the tab helper opens a tab when the recorded pane is gone" {
    fake_zellij
    orchestrator_records smorespro terminal_98
    cat >"$FAKE_DIR/panes.json" <<'JSON'
[{"id": 25, "is_plugin": false, "tab_id": 3, "tab_name": "agents", "is_focused": false, "exited": false, "is_held": false, "title": "orchestrator"}]
JSON
    run_agents_tab
    assert_success
    run grep -q "action new-tab --name agents -- $HOME/.local/bin/agents-orchestrator" "$FAKE_LOG"
    assert_success
    run grep -q 'focus-pane-id' "$FAKE_LOG"
    assert_failure
    run grep -q 'go-to-tab-by-id' "$FAKE_LOG"
    assert_failure
    run grep -q 'new-pane' "$FAKE_LOG"
    assert_failure
}

@test "the tab helper puts the new orchestrator first in the agents stack and focuses it" {
    fake_zellij
    orchestrator_records smorespro terminal_98
    cat >"$FAKE_DIR/panes.json" <<'JSON'
[{"id": 0, "is_plugin": true, "tab_id": 3, "tab_name": "agents", "is_focused": false, "exited": false, "is_held": false, "title": "zellij:bars"},
 {"id": 25, "is_plugin": false, "tab_id": 3, "tab_name": "agents", "is_focused": true, "exited": false, "is_held": false, "title": "🍣 fix-the-flaky"},
 {"id": 41, "is_plugin": false, "tab_id": 3, "tab_name": "agents", "is_focused": false, "exited": false, "is_held": false, "title": "🍣 other-worker"},
 {"id": 50, "is_plugin": false, "tab_id": 4, "tab_name": "workers", "is_focused": false, "exited": false, "is_held": false, "title": "🍣 elsewhere"}]
JSON
    cat >"$FAKE_DIR/tabs.json" <<'JSON'
[{"tab_id": 2, "name": "workers", "active": false},
 {"tab_id": 3, "name": "agents", "active": false}]
JSON
    export FAKE_NEW_PANE=30 FAKE_NEW_TAB=3
    run_agents_tab
    assert_success
    run grep -q 'action go-to-tab-by-id 3' "$FAKE_LOG"
    assert_success
    run grep -q "action new-pane --stacked --near-current-pane -- $HOME/.local/bin/agents-orchestrator" "$FAKE_LOG"
    assert_success
    run grep -q 'action stack-panes -- terminal_30 terminal_25 terminal_41' "$FAKE_LOG"
    assert_success
    run grep -q 'action focus-pane-id terminal_30' "$FAKE_LOG"
    assert_success
    run grep -q 'terminal_50' "$FAKE_LOG"
    assert_failure
    run grep -q 'new-tab' "$FAKE_LOG"
    assert_failure
}

@test "the tab helper never creates a second tab with an existing name" {
    fake_zellij
    cat >"$FAKE_DIR/tabs.json" <<'JSON'
[{"tab_id": 3, "name": "agents", "active": false}]
JSON
    run_agents_tab
    assert_success
    run grep -q 'new-tab' "$FAKE_LOG"
    assert_failure
    run grep -q "action new-pane --stacked --near-current-pane -- $HOME/.local/bin/agents-orchestrator" "$FAKE_LOG"
    assert_success
}

@test "the tab helper refuses to guess when the tab listing is unreadable" {
    fake_zellij
    printf 'not json\n' >"$FAKE_DIR/tabs.json"
    run_agents_tab
    assert_failure
    run grep -q 'new-tab' "$FAKE_LOG"
    assert_failure
}

@test "the tab helper is idempotent" {
    fake_zellij
    orchestrator_records smorespro terminal_25
    cat >"$FAKE_DIR/panes.json" <<'JSON'
[{"id": 25, "is_plugin": false, "tab_id": 3, "tab_name": "agents", "is_focused": false, "exited": false, "is_held": false, "title": "orchestrator"}]
JSON
    run_agents_tab
    assert_success
    run_agents_tab
    assert_success
    run grep -c 'action focus-pane-id terminal_25' "$FAKE_LOG"
    assert_output 2
    run grep -q 'new-tab' "$FAKE_LOG"
    assert_failure
}

@test "the MCP server follows the main session" {
    run grep -qxF 'HOST_SESSION = "main"' "$dotfiles_root/common/.local/bin/agents_zellij.py"
    assert_success
    # The unit takes the module's default instead of naming a session.
    run grep -q -- '--session' \
        "$dotfiles_root/desktop-linux/.config/systemd/user/agents-mcp.service"
    assert_failure
    run grep -q 'session=${AGENTS_SESSION:-main}' \
        "$dotfiles_root/scripts/install-claude-mcp.sh"
    assert_success
}
