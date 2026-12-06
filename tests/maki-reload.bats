#!/usr/bin/env bats
# The reload sentinel gate is pure Lua, so it runs outside maki: idle sessions
# only, ack before dispatch, and a failed dispatch re-arms the request.
load helpers

@test "reload sentinel gate" {
    run env DOTFILES_ROOT="$dotfiles_root" lua "$dotfiles_root/tests/lua/reload_spec.lua"
    assert_success
    assert_output --partial ", 0 failed"
}
