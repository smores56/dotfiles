#!/usr/bin/env bats
# The plan state machine and its plugin wiring are pure Lua so they can run
# outside maki.
load helpers

@test "todo state machine" {
    run lua "$dotfiles_root/tests/lua/maki_todo_spec.lua"
    assert_success
    assert_output --partial ", 0 failed"
}

@test "the encoded plan is valid JSON" {
    run env MAKI_TODO_ENCODE_OUT="$BATS_TMPDIR/plan.json" lua "$dotfiles_root/tests/lua/maki_todo_spec.lua"
    assert_success
    run python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$BATS_TMPDIR/plan.json"
    assert_success
}

@test "todo plugin wiring" {
    run lua "$dotfiles_root/tests/lua/maki_todo_plugin_spec.lua"
    assert_success
    assert_output --partial ", 0 failed"
}
