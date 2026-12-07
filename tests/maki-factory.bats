#!/usr/bin/env bats
# The pause marker is pure Lua, so atomic idempotent writes and the existence
# check run outside maki.
load helpers

@test "factory pause marker" {
    run env DOTFILES_ROOT="$dotfiles_root" lua "$dotfiles_root/tests/lua/factory_spec.lua"
    assert_success
    assert_output --partial ", 0 failed"
}
