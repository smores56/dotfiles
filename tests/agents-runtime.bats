#!/usr/bin/env bats
# The machine's one Zellij session: the retired second session stays retired,
# and the orchestrator keeps its stable conversation.
load helpers

# A stand-in zellij: records every call and answers the read actions from
# $FAKE_TABS / $FAKE_CLIENTS / $FAKE_PANES, so the helper's routing is observable.
fake_zellij() {
    mkdir -p "$BATS_TEST_TMPDIR/bin"
    printf '%s\n' '#!/bin/sh' \
        'printf "%s\n" "$*" >>"$FAKE_ZELLIJ_LOG"' \
        'case $4 in' \
        '    list-tabs) printf "%s" "$FAKE_TABS" ;;' \
        '    list-clients) printf "%s" "$FAKE_CLIENTS" ;;' \
        '    list-panes) printf "%s" "$FAKE_PANES" ;;' \
        'esac' >"$BATS_TEST_TMPDIR/bin/zellij"
    chmod +x "$BATS_TEST_TMPDIR/bin/zellij"
    : >"$BATS_TEST_TMPDIR/log"
}

# run_agents_tab <tabs> <clients> [<panes>]: run the helper against the fake
# zellij, with its own state dir so the machine's orchestrator files never leak
# into the fixture.
run_agents_tab() {
    run env \
        XDG_STATE_HOME="$BATS_TEST_TMPDIR/state" \
        ZELLIJ_BIN="$BATS_TEST_TMPDIR/bin/zellij" \
        FAKE_ZELLIJ_LOG="$BATS_TEST_TMPDIR/log" \
        FAKE_TABS="$1" \
        FAKE_CLIENTS="$2" \
        FAKE_PANES="${3-}" \
        "$dotfiles_root/home/.local/bin/agents-tab"
}

@test "the retired second-session files are gone" {
    for path in \
        home/.local/bin/agents-session \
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

@test "the tab helper creates the orchestrator tab in the host session" {
    run sh -n "$dotfiles_root/home/.local/bin/agents-tab"
    assert_success
    run grep -q 'new-tab --name agents' \
        "$dotfiles_root/home/.local/bin/agents-tab"
    assert_success
    run grep -q 'agents-orchestrator' \
        "$dotfiles_root/home/.local/bin/agents-tab"
    assert_success
}

@test "the tab helper focuses an existing orchestrator tab" {
    fake_zellij
    run_agents_tab 'TAB_ID  POSITION  NAME
0  0  /v/h/smores
1  1  agents
' 'CLIENT_ID  ZELLIJ_PANE_ID RUNNING_COMMAND
7  terminal_0  maki
'
    assert_success
    run grep -q 'go-to-tab-by-id 1' "$BATS_TEST_TMPDIR/log"
    assert_success
    run grep -q -e 'new-tab' -e 'new-pane' "$BATS_TEST_TMPDIR/log"
    assert_failure
}

@test "the tab helper opens the tab when a client is attached" {
    fake_zellij
    run_agents_tab 'TAB_ID  POSITION  NAME
0  0  /v/h/smores
' 'CLIENT_ID  ZELLIJ_PANE_ID RUNNING_COMMAND
7  terminal_0  maki
'
    assert_success
    run grep -q 'new-tab --name agents -- .*agents-orchestrator' "$BATS_TEST_TMPDIR/log"
    assert_success
    run grep -q 'new-pane' "$BATS_TEST_TMPDIR/log"
    assert_failure
}

@test "the tab helper opens a pane when the session has no client" {
    fake_zellij
    run_agents_tab 'TAB_ID  POSITION  NAME
0  0  /v/h/smores
' 'CLIENT_ID  ZELLIJ_PANE_ID RUNNING_COMMAND
'
    assert_success
    run grep -q 'new-pane -- .*agents-orchestrator' "$BATS_TEST_TMPDIR/log"
    assert_success
    run grep -q 'new-tab' "$BATS_TEST_TMPDIR/log"
    assert_failure
}

@test "the tab helper focuses a running orchestrator instead of stacking one" {
    fake_zellij
    mkdir -p "$BATS_TEST_TMPDIR/state/agents-mcp"
    printf '%s\n' D8ji69XbVZJDpber7Mt5G1 \
        >"$BATS_TEST_TMPDIR/state/agents-mcp/orchestrator.session"
    run_agents_tab 'TAB_ID  POSITION  NAME
0  0  /v/h/smores
' 'CLIENT_ID  ZELLIJ_PANE_ID RUNNING_COMMAND
' 'TAB_ID  TAB_POS  TAB_NAME  PANE_ID  TYPE  TITLE  COMMAND  CWD  FOCUSED  FLOATING  EXITED  X  Y  ROWS  COLS
0  0  tab  terminal_25  terminal  maki -r D8ji69XbVZJDpber7Mt5G1  /home/smores  true  false  false  0  1  43  149
'
    assert_success
    run grep -q 'focus-pane-id terminal_25' "$BATS_TEST_TMPDIR/log"
    assert_success
    run grep -q -e 'new-tab' -e 'new-pane' "$BATS_TEST_TMPDIR/log"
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
