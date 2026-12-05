#!/usr/bin/env bats
# The worker inbox is pure Lua so it runs outside maki.
load helpers

@test "inbox delivery" {
    run env DOTFILES_ROOT="$dotfiles_root" lua "$dotfiles_root/tests/lua/inbox_spec.lua"
    assert_success
    assert_output --partial ", 0 failed"
}
