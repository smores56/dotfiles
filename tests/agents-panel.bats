#!/usr/bin/env bats
# The panel is a projection, so its rows are pure Lua.
load helpers

@test "panel rows" {
    run env DOTFILES_ROOT="$dotfiles_root" lua "$dotfiles_root/tests/lua/panel_spec.lua"
    assert_success
    assert_output --partial ", 0 failed"
}

# panel_view needs a live maki, so loading it is the whole check here.
@test "panel modules load" {
    run lua -e "assert(loadfile('$dotfiles_root/home/.config/maki/lua/panel.lua')); assert(loadfile('$dotfiles_root/home/.config/maki/lua/panel_view.lua'))"
    assert_success
}
