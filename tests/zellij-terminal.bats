#!/usr/bin/env bats
# zellij-terminal attaches when the session exists, so the desktop app reuses
# the window, and passes --create only when it does not.
load helpers

setup() {
    helper=$dotfiles_root/home/.local/bin/zellij-terminal
    fake=$BATS_TEST_TMPDIR/bin
    mkdir -p "$fake"
    export CALLS=$BATS_TEST_TMPDIR/calls
    : >"$CALLS"
    # One line per call, so a split or reordered argument shows up.
    cat >"$fake/zellij" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$CALLS"
case " $* " in
    *" list-sessions "*) [ -n "${FAKE_SESSIONS:-}" ] && printf '%s\n' "$FAKE_SESSIONS" ;;
esac
exit 0
EOF
    chmod +x "$fake/zellij"
    export PATH=$fake:$PATH
    unset ZELLIJ_BIN
}

@test "an existing session is attached without --create" {
    export FAKE_SESSIONS='box [Created 1m ago]'
    run "$helper" box
    assert_success
    run cat "$CALLS"
    assert_line --index 1 'terminal box'
    refute_line 'terminal -c box'
}

@test "a missing session is created instead of attach failing" {
    export FAKE_SESSIONS=''
    run "$helper" box
    assert_success
    run cat "$CALLS"
    assert_line --index 1 'terminal -c box'
}

@test "a dead session is created instead of resurrected" {
    export FAKE_SESSIONS='box [Created 1m ago] (EXITED - attach to resurrect)'
    run "$helper" box
    assert_success
    run cat "$CALLS"
    assert_line --index 1 'terminal -c box'
}

@test "arguments after the session keep the terminal contract" {
    export FAKE_SESSIONS='box [Created 1m ago]'
    run "$helper" box -e echo hi
    assert_success
    run cat "$CALLS"
    assert_line --index 1 'terminal box -e echo hi'
}

@test "a session starts in the home directory whatever the caller's cwd" {
    # The CLI hands its own cwd to a new session, which bypasses default_cwd;
    # a GUI launcher such as AeroSpace runs the helper from /.
    export FAKE_SESSIONS=''
    export HOME=$BATS_TEST_TMPDIR/home
    mkdir -p "$HOME"
    cat >"$fake/zellij" <<'SH'
#!/bin/sh
case " $* " in *" terminal "*) pwd >>"$CALLS" ;; esac
exit 0
SH
    cd /
    run "$helper" box
    assert_success
    run cat "$CALLS"
    assert_output "$HOME"
}
