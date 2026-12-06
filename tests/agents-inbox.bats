#!/usr/bin/env bats
# The worker inbox is pure Lua so it runs outside maki.
load helpers

@test "inbox delivery" {
    run env DOTFILES_ROOT="$dotfiles_root" lua "$dotfiles_root/tests/lua/inbox_spec.lua"
    assert_success
    assert_output --partial ", 0 failed"
}

@test "send_message allows the orchestrator but refuses a self target" {
    run lua "$dotfiles_root/tests/lua/init_send_message_spec.lua"
    assert_success
    assert_output --partial ", 0 failed"
}
