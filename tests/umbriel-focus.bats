#!/usr/bin/env bats
# umbriel-focus walks tabs inside a group and falls through to the next/previous
# row at the group edge, so tabbed and stacked columns navigate the same way.
load helpers

setup() {
    helper=$dotfiles_root/desktop-linux/.local/bin/umbriel-focus
    fake=$BATS_TEST_TMPDIR/bin
    mkdir -p "$fake"
    export CALLS=$BATS_TEST_TMPDIR/calls
    : >"$CALLS"
    export JQ_BIN=/usr/bin/jq

    cat >"$fake/umbriel" <<'EOF'
#!/bin/sh
printf 'umbriel %s\n' "$*" >>"$CALLS"
case $1 in
    windows) [ -n "${FAKE_WINDOWS:-}" ] && printf '%s\n' "$FAKE_WINDOWS" ;;
esac
exit 0
EOF
    chmod +x "$fake/umbriel"
    export PATH=$fake:/usr/bin:/bin
}

@test "inside a tab group, down focuses the next tab" {
    export FAKE_WINDOWS='[
        {"id":"tab2","workspace":"w","column":1,"tabbed":true,"tab_index":1,"active":false},
        {"id":"tab1","workspace":"w","column":1,"tabbed":true,"tab_index":0,"active":true}
    ]'
    run "$helper" down
    assert_success
    run cat "$CALLS"
    assert_line 'umbriel msg window-focus tab2'
    refute_line 'umbriel msg window-focus-down'
}

@test "tabs are ordered by tab_index, not listing order" {
    export FAKE_WINDOWS='[
        {"id":"tab3","workspace":"w","column":1,"tabbed":true,"tab_index":2,"active":false},
        {"id":"tab1","workspace":"w","column":1,"tabbed":true,"tab_index":0,"active":true},
        {"id":"tab2","workspace":"w","column":1,"tabbed":true,"tab_index":1,"active":false}
    ]'
    run "$helper" down
    assert_success
    run cat "$CALLS"
    assert_line 'umbriel msg window-focus tab2'
}

@test "the last tab falls through to the next row" {
    export FAKE_WINDOWS='[
        {"id":"tab1","workspace":"w","column":1,"tabbed":true,"tab_index":0,"active":false},
        {"id":"tab2","workspace":"w","column":1,"tabbed":true,"tab_index":1,"active":true}
    ]'
    run "$helper" down
    assert_success
    run cat "$CALLS"
    assert_line 'umbriel msg window-focus-down'
    refute_line --partial 'window-focus tab'
}

@test "the first tab falls through upward" {
    export FAKE_WINDOWS='[
        {"id":"tab1","workspace":"w","column":1,"tabbed":true,"tab_index":0,"active":true},
        {"id":"tab2","workspace":"w","column":1,"tabbed":true,"tab_index":1,"active":false}
    ]'
    run "$helper" up
    assert_success
    run cat "$CALLS"
    assert_line 'umbriel msg window-focus-up'
    refute_line --partial 'window-focus tab'
}

@test "a plain stacked window uses the compositor's row focus" {
    export FAKE_WINDOWS='[
        {"id":"row2","workspace":"w","column":1,"tabbed":false,"tab_index":-1,"active":true}
    ]'
    run "$helper" down
    assert_success
    run cat "$CALLS"
    assert_line 'umbriel msg window-focus-down'
}

@test "a floating or stacking window falls back to vertical focus" {
    export FAKE_WINDOWS='[
        {"id":"float","workspace":"w","column":-1,"tabbed":false,"tab_index":-1,"active":true}
    ]'
    run "$helper" up
    assert_success
    run cat "$CALLS"
    assert_line 'umbriel msg window-focus-up'
}

@test "no focused window is a no-op" {
    export FAKE_WINDOWS='[
        {"id":"idle","workspace":"w","column":1,"tabbed":false,"tab_index":-1,"active":false,"focused":false}
    ]'
    run "$helper" down
    assert_success
    run cat "$CALLS"
    refute_line --partial 'umbriel msg'
}
