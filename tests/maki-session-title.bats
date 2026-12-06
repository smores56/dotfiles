#!/usr/bin/env bats
# The non-orchestrator auto-titler names the session from its transcript and
# renames its own pane to the same string; pure Lua, so it runs outside maki.
load helpers

@test "session title path" {
    run lua "$dotfiles_root/tests/lua/session_title_spec.lua"
    assert_success
    assert_output --partial ", 0 failed"
}
