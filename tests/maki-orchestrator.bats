#!/usr/bin/env bats
# The orchestrator's title path is pure enough to drive outside maki: the agent
# tab is pinned once to a fixed name and the completion names the session from
# the transcript rather than the first prompt's prefix.
load helpers

@test "orchestrator title path" {
    run lua "$dotfiles_root/tests/lua/orchestrator_spec.lua"
    assert_success
    assert_output --partial ", 0 failed"
}

@test "orchestrator identity gate" {
    run lua "$dotfiles_root/tests/lua/identity_spec.lua"
    assert_success
    assert_output --partial ", 0 failed"
}
