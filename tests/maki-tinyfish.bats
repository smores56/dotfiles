#!/usr/bin/env bats
# TinySearch is one Lua tool: the spec pins the URL, the filters, the kept
# fields, and that the key never appears in output.
load helpers

@test "tinyfish search tool" {
    run lua "$dotfiles_root/tests/lua/tinyfish_spec.lua"
    assert_success
    assert_output --partial ", 0 failed"
}
