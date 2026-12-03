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

@test "the niri hotkey reaches the orchestrator" {
    run grep -q 'Mod+A.*zellij-terminal.*agents' "$dotfiles_root/desktop/.config/niri/config.kdl"
    assert_success
}

@test "the macOS hotkey reaches the orchestrator" {
    run grep -q 'cmd-ctrl-a.*zellij-terminal.*agents' "$dotfiles_root/desktop/.config/aerospace/aerospace.toml"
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

@test "the legacy attach entry point reaches the terminal helper" {
    run grep -qxF 'exec "$HOME/.local/bin/zellij-terminal" agents' \
        "$dotfiles_root/home/.local/bin/agents-attach"
    assert_success
}
