#!/usr/bin/env bats
# The machine's one Zellij session: the retired second session stays retired,
# and the orchestrator keeps its stable conversation.
load helpers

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
