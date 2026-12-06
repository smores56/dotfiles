#!/usr/bin/env bats
# The housekeeping digest is pure Lua, so lane counting, pane cleanup, queue
# parsing, and delivery gating run outside maki.
load helpers

@test "housekeeping digest" {
    run env DOTFILES_ROOT="$dotfiles_root" lua "$dotfiles_root/tests/lua/housekeeping_spec.lua"
    assert_success
    assert_output --partial ", 0 failed"
}
