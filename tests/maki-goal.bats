#!/usr/bin/env bats
# Goal mode's arm, gate, idle, pass, and cap rules are pure Lua, so the loop
# runs outside maki.
load helpers

@test "goal loop" {
    run env DOTFILES_ROOT="$dotfiles_root" lua "$dotfiles_root/tests/lua/goal_spec.lua"
    assert_success
    assert_output --partial ", 0 failed"
}
