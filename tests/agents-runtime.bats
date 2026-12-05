#!/usr/bin/env bats
# The auto-created agents session and the two global hotkey targets.
load helpers

@test "the agents scripts parse" {
    for script in agents-orchestrator agents-attach; do
        run sh -n "$dotfiles_root/home/.local/bin/$script"
        assert_success
    done
    for script in agents-session agents-watch; do
        run python3 -c 'import pathlib,sys; compile(pathlib.Path(sys.argv[1]).read_text(), sys.argv[1], "exec")'         "$dotfiles_root/home/.local/bin/$script"
        assert_success
    done
}

@test "a fresh session starts the stable orchestrator" {
    run grep -q '"attach", "--create", "agents"' "$dotfiles_root/home/.local/bin/agents-session"
    assert_success
    run grep -q 'D8ji69XbVZJDpber7Mt5G1' "$dotfiles_root/home/.local/bin/agents-orchestrator"
    assert_success
    run grep -q 'ExecStart=%h/.local/bin/agents-session' "$dotfiles_root/desktop/.config/systemd/user/agents-session.service"
    assert_success
}

@test "the Umbriel hotkey reaches the orchestrator" {
    run grep -qF '"Mod+A" = { action = "spawn agents-attach", repeat = false }' \
        "$dotfiles_root/desktop/.config/umbriel/config.toml.tera"
    assert_success
}

@test "the macOS hotkey reaches the orchestrator" {
    run grep -q 'cmd-ctrl-a.*agents-attach' "$dotfiles_root/work/.config/aerospace/aerospace.toml.tera"
    assert_success
}

@test "the agents event plugin is loaded with its permissions" {
    run grep -q 'orchestrator.setup' "$dotfiles_root/home/.config/maki/init.lua"
    assert_success
    run grep -q '^run = true' "$dotfiles_root/home/.config/maki/plugin.toml"
    assert_success
    run grep -q 'maki.session.notify' "$dotfiles_root/home/.config/maki/lua/orchestrator.lua"
    assert_success
}

@test "the attach entry point opens the agents session natively" {
    run grep -qF 'exec "$zellij" terminal agents' \
        "$dotfiles_root/home/.local/bin/agents-attach"
    assert_success
    run grep -qF 'exec "$zellij" terminal -c agents -- "$HOME/.local/bin/agents-orchestrator"' \
        "$dotfiles_root/home/.local/bin/agents-attach"
    assert_success
}

@test "a scratch tab's pane is never reported" {
    # A pane that opens only to run `switch-session` and exits is scratch noise:
    # nothing about the workspace changed, so a watcher must not wake the
    # orchestrator for it -- but a real pane in the same batch still is.
    # zellij-terminal switches over the CLI now and opens no such pane, so this
    # guards the rule itself, which is name-based and still matches a pane any
    # other tool (or an older helper left running) opens.
    fake=$BATS_TEST_TMPDIR/bin
    mkdir -p "$fake"
    cat >"$fake/zellij" <<'FAKE'
#!/bin/sh
case "$*" in
    *" events "*)
        cat "$FAKE_EVENTS"
        ;;
    *list-panes*)
        printf '[]\n'
        ;;
esac
FAKE
    chmod +x "$fake/zellij"
    cat >"$BATS_TEST_TMPDIR/events" <<'EVENTS'
{"event":"tab_created","tab":{"tab_id":9,"name":"zellij-terminal-switch"}}
{"event":"pane_opened","pane":{"id":12,"tab_id":9,"title":"zellij-terminal-switch"}}
{"event":"tab_closed","tab":{"tab_id":9,"name":"zellij-terminal-switch"}}
{"event":"pane_closed","pane":{"id":12,"tab_id":9}}
{"event":"pane_opened","pane":{"id":14,"tab_id":2,"title":"zellij-terminal-switch"}}
{"event":"pane_opened","pane":{"id":15,"tab_id":2,"title":"/usr/bin/zellij action switch-session main"}}
{"event":"pane_opened","pane":{"id":13,"tab_id":2,"title":"worker"}}
EVENTS

    FAKE_EVENTS="$BATS_TEST_TMPDIR/events" PATH="$fake:$PATH" \
        run "$dotfiles_root/home/.local/bin/agents-watch" --stream --no-summary
    assert_success
    assert_output --partial "terminal_13"
    refute_output --partial "terminal_12"
    refute_output --partial "tab 9"
    # A floating scratch pane lives in the tab it switches away from: the pane
    # events are noise, but the tab and its later events are not.
    refute_output --partial "terminal_14"
    # The close arrives after tab_closed, so the tab id is no longer the
    # evidence: the pane the open was dropped for is.
    refute_output --partial "terminal_12"
    refute_output --partial "terminal_15"
    refute_output --partial "tab 2"
}

@test "a scratch pane's close is silent even without its tab" {
    # A scratch pane closes from inside the tab it switches away from
    # (--close-on-exit), so the pane's own id is the only identity the open and
    # the close share. Nothing creates one any more; the rule still has to hold
    # for a pane that names itself this.
    fake=$BATS_TEST_TMPDIR/bin
    mkdir -p "$fake"
    cat >"$fake/zellij" <<'FAKE'
#!/bin/sh
case "$*" in
    *" events "*)
        cat "$FAKE_EVENTS"
        ;;
    *list-panes*)
        printf '[]\n'
        ;;
esac
FAKE
    chmod +x "$fake/zellij"
    cat >"$BATS_TEST_TMPDIR/events" <<'EVENTS'
{"event":"pane_opened","pane":{"id":20,"tab_id":2,"title":"zellij-terminal-switch"}}
{"event":"pane_closed","pane":{"id":20,"tab_id":2}}
{"event":"pane_closed","pane":{"id":21,"tab_id":2,"title":"worker"}}
EVENTS

    FAKE_EVENTS="$BATS_TEST_TMPDIR/events" PATH="$fake:$PATH" \
        run "$dotfiles_root/home/.local/bin/agents-watch" --stream --no-summary
    assert_success
    refute_output --partial "terminal_20"
    assert_output --partial "terminal_21"
}
