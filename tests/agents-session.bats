#!/usr/bin/env bats
# agents-session focuses a live id, resumes a stored one in its own cwd, and
# otherwise starts it with the brief. agents-worker is the same launcher.
load helpers

assert_log() { run grep -qF -- "$1" "$LOG"; assert_success; }
refute_log() { run grep -qF -- "$1" "$LOG"; assert_failure; }

setup() {
    launcher=$dotfiles_root/common/.local/bin/agents-session
    worker=$dotfiles_root/common/.local/bin/agents-worker
    fake=$BATS_TEST_TMPDIR/bin
    mkdir -p "$fake"
    export LOG=$BATS_TEST_TMPDIR/log
    : > "$LOG"
    export XDG_STATE_HOME=$BATS_TEST_TMPDIR/state
    export PRESENCE=$XDG_STATE_HOME/agents/sessions
    mkdir -p "$PRESENCE"
    export WORKERS=$XDG_STATE_HOME/agents/workers
    mkdir -p "$WORKERS"
    export PARKED=$XDG_STATE_HOME/agents/parked
    mkdir -p "$PARKED"
    export SESSIONS=$BATS_TEST_TMPDIR/sessions
    : > "$SESSIONS"
    export PANES=$BATS_TEST_TMPDIR/panes
    printf '[]\n' > "$PANES"

    cat > "$fake/maki" <<'FAKE'
#!/bin/sh
line=maki
for arg in "$@"; do line="$line $arg"; done
printf '%s\n' "$line" >> "$LOG"
printf 'cwd=%s\n' "$PWD" >> "$LOG"
case " $* " in
    *" session list "*) cat "$SESSIONS" ;;
esac
exit 0
FAKE

    cat > "$fake/zellij" <<'FAKE'
#!/bin/sh
line=zellij
for arg in "$@"; do line="$line $arg"; done
printf '%s\n' "$line" >> "$LOG"
case " $* " in
    *" action list-panes "*) cat "$PANES" ;;
esac
exit 0
FAKE
    chmod +x "$fake/maki" "$fake/zellij"
    export PATH=$fake:$PATH
}

# presence <id> <pane> <zellij-session>: one record of a running maki session.
presence() {
    python3 - "$PRESENCE/$1.json" "$1" "$2" "$3" <<'PY'
import json, sys
path, ident, pane, session = sys.argv[1:]
json.dump({"id": ident, "title": "worker", "cwd": "/tmp", "status": "working",
           "attention": None, "focused": False, "resumable": True,
           "zellij_session": session, "pane": pane, "updated_at": 0},
          open(path, "w"))
PY
}

# panes <terminal id>...: the pane table the fake zellij reports.
panes() {
    python3 - "$PANES" "$@" <<'PY'
import json, sys
path, ids = sys.argv[1], sys.argv[2:]
json.dump([{"id": int(i), "is_plugin": False, "is_focused": False, "exited": False,
            "is_held": False, "title": "worker"} for i in ids], open(path, "w"))
PY
}

# stored <id> <cwd>: one entry of `maki session list --global --json`.
stored() {
    python3 - "$SESSIONS" "$1" "$2" <<'PY'
import json, sys
path, ident, cwd = sys.argv[1:]
json.dump([{"id": ident, "title": "old", "cwd": cwd, "updated_at": 0}], open(path, "w"))
PY
}

# lane <id> <name>: the dispatch mapping that ties a session id to its lane slug.
lane() {
    python3 - "$WORKERS/$1.json" "$1" "$2" <<'PY'
import json, sys
path, ident, name = sys.argv[1:]
json.dump({"run": "run1", "task": "task1", "tab": "agents", "name": name,
           "pane": "terminal_9"}, open(path, "w"))
PY
}

# brief <name>: a park brief, recognized by its existence at that name.
brief() { printf '{"lane": "%s"}\n' "$1" > "$PARKED/$1.json"; }

@test "the launcher is a valid python script" {
    run python3 -c 'import sys; compile(open(sys.argv[1]).read(), sys.argv[1], "exec")' "$launcher"
    assert_success
}

@test "no id is a usage error" {
    run "$launcher"
    assert_failure 2
    assert_output --partial "usage: agents-session <session-id> [brief|-]"
    refute_log 'maki'
}

@test "a live session is focused, not resumed" {
    presence D8ji69XbVZJDpber7Mt5G1 terminal_25 smorespro
    panes 25
    run "$launcher" D8ji69XbVZJDpber7Mt5G1
    assert_success
    assert_log 'zellij --session smorespro action list-panes -j'
    assert_log 'zellij --session smorespro action focus-pane-id terminal_25'
    refute_log 'maki'
}

@test "a bare pane id in the presence record still focuses" {
    presence D8ji69XbVZJDpber7Mt5G1 25 smorespro
    panes 25
    run "$launcher" D8ji69XbVZJDpber7Mt5G1
    assert_success
    assert_log 'zellij --session smorespro action focus-pane-id terminal_25'
    refute_log 'maki'
}

@test "a presence record whose pane is gone resumes the stored id" {
    presence D8ji69XbVZJDpber7Mt5G1 terminal_25 smorespro
    stored D8ji69XbVZJDpber7Mt5G1 "$BATS_TEST_TMPDIR/repo"
    mkdir -p "$BATS_TEST_TMPDIR/repo"
    run "$launcher" D8ji69XbVZJDpber7Mt5G1
    assert_success
    refute_log 'focus-pane-id'
    assert_log 'maki -r D8ji69XbVZJDpber7Mt5G1'
    assert_log "cwd=$(cd "$BATS_TEST_TMPDIR/repo" && pwd -P)"
}

@test "a stored id resumes in the cwd it was recorded with" {
    stored 3nH4kP2xQ8mZ7wV1cR6yTd "$BATS_TEST_TMPDIR/repo"
    mkdir -p "$BATS_TEST_TMPDIR/repo"
    run "$launcher" 3nH4kP2xQ8mZ7wV1cR6yTd "a stale brief"
    assert_success
    assert_log 'maki -r 3nH4kP2xQ8mZ7wV1cR6yTd'
    assert_log "cwd=$(cd "$BATS_TEST_TMPDIR/repo" && pwd -P)"
    refute_log '--session-id'
}

@test "a stored id whose cwd is gone still resumes" {
    stored 3nH4kP2xQ8mZ7wV1cR6yTd "$BATS_TEST_TMPDIR/removed"
    run --separate-stderr "$launcher" 3nH4kP2xQ8mZ7wV1cR6yTd
    assert_success
    run grep -qF "$BATS_TEST_TMPDIR/removed is gone" <<<"$stderr"
    assert_success
    assert_log 'maki -r 3nH4kP2xQ8mZ7wV1cR6yTd'
}

@test "a new id starts with the brief" {
    run "$launcher" 3nH4kP2xQ8mZ7wV1cR6yTd "fix the flaky test"
    assert_success
    assert_log 'maki --session-id 3nH4kP2xQ8mZ7wV1cR6yTd fix the flaky test'
}

@test "a brief on stdin is used when asked for" {
    run sh -c 'printf "goal: fix it\n" | "$1" 3nH4kP2xQ8mZ7wV1cR6yTd -' _ "$launcher"
    assert_success
    assert_log 'maki --session-id 3nH4kP2xQ8mZ7wV1cR6yTd goal: fix it'
}

@test "a new id without a brief is refused" {
    run "$launcher" 3nH4kP2xQ8mZ7wV1cR6yTd
    assert_failure 2
    refute_log 'maki --session-id'
}

@test "agents-worker is the same launcher under its pinned name" {
    stored 3nH4kP2xQ8mZ7wV1cR6yTd "$BATS_TEST_TMPDIR/repo"
    mkdir -p "$BATS_TEST_TMPDIR/repo"
    run "$worker" 3nH4kP2xQ8mZ7wV1cR6yTd
    assert_success
    assert_log 'maki -r 3nH4kP2xQ8mZ7wV1cR6yTd'
}

@test "agents-worker starts a new id with the brief on stdin" {
    run sh -c 'printf "goal: fix it\n" | "$1" 3nH4kP2xQ8mZ7wV1cR6yTd -' _ "$worker"
    assert_success
    assert_log 'maki --session-id 3nH4kP2xQ8mZ7wV1cR6yTd goal: fix it'
}

@test "the alias needs an id too" {
    run --separate-stderr "$worker"
    assert_failure 2
    run grep -qF "usage: " <<<"$stderr"
    assert_success
}

@test "reopening a live lane retires its park brief" {
    presence D8ji69XbVZJDpber7Mt5G1 terminal_25 smorespro
    panes 25
    lane D8ji69XbVZJDpber7Mt5G1 housekeeping-poll
    brief housekeeping-poll
    run "$launcher" D8ji69XbVZJDpber7Mt5G1
    assert_success
    [ ! -e "$PARKED/housekeeping-poll.json" ]
}

@test "resuming a stored lane retires its park brief" {
    stored 3nH4kP2xQ8mZ7wV1cR6yTd "$BATS_TEST_TMPDIR/repo"
    mkdir -p "$BATS_TEST_TMPDIR/repo"
    lane 3nH4kP2xQ8mZ7wV1cR6yTd housekeeping-poll
    brief housekeeping-poll
    run "$launcher" 3nH4kP2xQ8mZ7wV1cR6yTd
    assert_success
    assert_log 'maki -r 3nH4kP2xQ8mZ7wV1cR6yTd'
    [ ! -e "$PARKED/housekeeping-poll.json" ]
}

@test "reopening a lane leaves another lane's park brief alone" {
    presence D8ji69XbVZJDpber7Mt5G1 terminal_25 smorespro
    panes 25
    lane D8ji69XbVZJDpber7Mt5G1 housekeeping-poll
    brief other-lane
    run "$launcher" D8ji69XbVZJDpber7Mt5G1
    assert_success
    [ -e "$PARKED/other-lane.json" ]
}
