#!/usr/bin/env bats
# The worker watch joins presence records to panes and turns a status change
# into one notification; pure Lua, so it runs outside maki.
load helpers

@test "worker watch state and dedupe" {
    run env DOTFILES_ROOT="$dotfiles_root" lua "$dotfiles_root/tests/lua/worker_watch_spec.lua"
    assert_success
    assert_output --partial ", 0 failed"
}
