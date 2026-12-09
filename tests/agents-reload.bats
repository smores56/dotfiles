#!/usr/bin/env bats
# agents-reload only writes sentinels: one per named session, or this pane's
# session by default, and a nonzero exit when the state tree cannot take them.
load helpers

setup() {
    export XDG_STATE_HOME="$BATS_TEST_TMPDIR/state"
    export reload="$dotfiles_root/common/.local/bin/agents-reload"
    mkdir -p "$XDG_STATE_HOME/agents/sessions"
}

@test "the session in this pane is the default target" {
    printf '%s\n' '{"id":"abc","pane":"terminal_9"}' \
        >"$XDG_STATE_HOME/agents/sessions/abc.json"
    run env ZELLIJ_PANE_ID=terminal_9 "$reload"
    assert_success
    [ -f "$XDG_STATE_HOME/agents/reload/abc" ]
}

@test "each named session gets its own sentinel" {
    run env -u ZELLIJ_PANE_ID "$reload" one two
    assert_success
    [ -f "$XDG_STATE_HOME/agents/reload/one" ]
    [ -f "$XDG_STATE_HOME/agents/reload/two" ]
}

@test "a state tree that cannot be written exits nonzero" {
    : >"$BATS_TEST_TMPDIR/not-a-dir"
    run env -u ZELLIJ_PANE_ID XDG_STATE_HOME="$BATS_TEST_TMPDIR/not-a-dir" "$reload" one
    assert_failure
    [ ! -e "$BATS_TEST_TMPDIR/not-a-dir/reload/one" ]
}
