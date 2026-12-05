#!/usr/bin/env bats
# Presence records are pure JSON helpers, so they run outside maki.
load helpers

@test "presence records" {
    run env DOTFILES_ROOT="$dotfiles_root" lua "$dotfiles_root/tests/lua/presence_spec.lua"
    assert_success
    assert_output --partial ", 0 failed"
}
