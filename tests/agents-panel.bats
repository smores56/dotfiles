#!/usr/bin/env bats
# The panel is a projection, so its rows are pure Lua.
load helpers

@test "panel rows" {
    run env DOTFILES_ROOT="$dotfiles_root" lua "$dotfiles_root/tests/lua/panel_spec.lua"
    assert_success
    assert_output --partial ", 0 failed"
}
