#!/usr/bin/env bats
# agents-worker resumes by id and otherwise starts with the brief.
load helpers

assert_log() { run grep -qxF "$1" "$LOG"; assert_success; }
refute_log() { run grep -qF "$1" "$LOG"; assert_failure; }

setup() {
    worker=$dotfiles_root/home/.local/bin/agents-worker
    fake=$BATS_TEST_TMPDIR/bin
    mkdir -p "$fake"
    export LOG=$BATS_TEST_TMPDIR/log
    : > "$LOG"
    cat > "$fake/maki" <<'FAKE'
#!/bin/sh
line=maki
for arg in "$@"; do line="$line $arg"; done
printf '%s\n' "$line" >> "$LOG"
case " $* " in
    *" session list "*) [ -n "${FAKE_SESSIONS:-}" ] && cat "$FAKE_SESSIONS" ;;
esac
exit 0
FAKE
    chmod +x "$fake/maki"
}

@test "the launcher is a valid POSIX script" {
    run sh -n "$worker"
    assert_success
}

@test "an existing session is resumed by id" {
    export FAKE_SESSIONS=$BATS_TEST_TMPDIR/sessions
    printf '[{"id":"D8ji69XbVZJDpber7Mt5G1"}]\n' > "$FAKE_SESSIONS"
    PATH="$fake:$PATH" run "$worker" D8ji69XbVZJDpber7Mt5G1 "a stale brief"
    assert_success
    assert_log 'maki -r D8ji69XbVZJDpber7Mt5G1'
    refute_log '--session-id'
}

@test "a new session starts with the brief" {
    export FAKE_SESSIONS=$BATS_TEST_TMPDIR/sessions
    printf '[]\n' > "$FAKE_SESSIONS"
    PATH="$fake:$PATH" run "$worker" 3nH4kP2xQ8mZ7wV1cR6yTd "fix the flaky test"
    assert_success
    assert_log 'maki --session-id 3nH4kP2xQ8mZ7wV1cR6yTd fix the flaky test'
}

@test "a brief on stdin is used when asked for" {
    export FAKE_SESSIONS=$BATS_TEST_TMPDIR/sessions
    printf '[]\n' > "$FAKE_SESSIONS"
    run env PATH="$fake:$PATH" sh -c 'printf "goal: fix it\n" | "$1" 3nH4kP2xQ8mZ7wV1cR6yTd -' _ "$worker"
    assert_success
    assert_log 'maki --session-id 3nH4kP2xQ8mZ7wV1cR6yTd goal: fix it'
}

@test "a new session without a brief is refused" {
    export FAKE_SESSIONS=$BATS_TEST_TMPDIR/sessions
    printf '[]\n' > "$FAKE_SESSIONS"
    PATH="$fake:$PATH" run "$worker" 3nH4kP2xQ8mZ7wV1cR6yTd
    assert_failure 2
    refute_log 'maki --session-id'
}
