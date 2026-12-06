#!/usr/bin/env bats
# The slug, id, and pane lookup is pure Lua, so it runs outside maki.
load helpers

@test "dispatch slugs resolve to session ids and panes" {
    run env DOTFILES_ROOT="$dotfiles_root" lua "$dotfiles_root/tests/lua/sessions_spec.lua"
    assert_success
    assert_output --partial ", 0 failed"
}
