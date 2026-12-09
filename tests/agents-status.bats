#!/usr/bin/env bats
# agents-status paints one frame from a fixture snapshot with --once: the
# digest lines, a row per lane with resting marked, and the age of `updated`.
# It reads status.json and nothing else, so a missing or corrupt file is a
# one-line diagnosis, not a crash.
load helpers

setup() {
    export XDG_STATE_HOME="$BATS_TEST_TMPDIR/state"
    export COLUMNS=80
    status="$dotfiles_root/common/.local/bin/agents-status"
    mkdir -p "$XDG_STATE_HOME/agents"
}

snapshot() { # snapshot <updated> [<lane-status>]
    cat >"$XDG_STATE_HOME/agents/status.json" <<EOF
{"updated": $1, "session": "host", "cap": 5,
 "lanes": [{"name": "orchestrator", "status": "working", "pane": "terminal_1"},
           {"name": "writer", "status": "${2:-idle}", "pane": "terminal_2"}],
 "resting": ["writer"],
 "queue": {"todo": 1, "approved": 0, "proposed": 2},
 "lines": ["3 tasks: 1 todo, 2 proposed", "gate: green"]}
EOF
}

@test "agents-status parses" {
    run python3 -c 'import pathlib,sys; compile(pathlib.Path(sys.argv[1]).read_text(), sys.argv[1], "exec")' "$status"
    assert_success
}

@test "one frame renders the digest, one row per lane, and the resting mark" {
    snapshot "$(date +%s)"
    run "$status" --once
    assert_success
    assert_output --partial "3 tasks: 1 todo, 2 proposed"
    assert_output --partial "gate: green"
    assert_equal "$(printf '%s\n' "$output" | grep -c '^orchestrator  working$')" "1"
    assert_equal "$(printf '%s\n' "$output" | grep -c '^writer  idle \[resting\]$')" "1"
    assert_output --regexp 'updated [01]s ago'
}

@test "the resting mark survives a narrow frame with lane detail" {
    cat >"$XDG_STATE_HOME/agents/status.json" <<EOF
{"updated": $(date +%s), "session": "host", "cap": 5,
 "lanes": [{"name": "writer", "status": "idle", "pane": "terminal_2",
            "gate": "green", "commit": "abcdef1234567890"}],
 "resting": ["writer"],
 "lines": []}
EOF
    COLUMNS=30 run "$status" --once
    assert_success
    assert_output --regexp '^writer  idle \[resting\]'
}

@test "an unreadable tree says so instead of counting zero" {
    cat >"$XDG_STATE_HOME/agents/status.json" <<EOF
{"updated": $(date +%s), "session": "host", "cap": 5, "lanes": [],
 "resting": [], "lines": [], "tree": {"available": false, "proposed": 0}}
EOF
    run "$status" --once
    assert_success
    assert_output --partial "tree: unavailable"
    refute_output --partial "0 proposed"
}

@test "the tree block lists features and counts" {
    cat >"$XDG_STATE_HOME/agents/status.json" <<EOF
{"updated": $(date +%s), "session": "host", "cap": 5, "lanes": [],
 "resting": [], "lines": [],
 "tree": {"available": true, "proposed": 2, "approved": 1,
          "features": [{"name": "alpha", "status": "active", "approval": "approved"}],
          "tasks": {"open": 3, "total": 5},
          "blocked": [{"name": "wire", "blocked_by": ["task:build"]}]}}
EOF
    run "$status" --once
    assert_success
    assert_output --partial "tree: 2 proposed, 1 approved"
    assert_output --partial "alpha  active  approved"
    assert_output --partial "tasks: 3 open, 5 total"
    assert_output --partial "blocked: wire <- task:build"
}

@test "the pane invokes no gh, git, or zellij" {
    snapshot "$(date +%s)"
    mkdir "$BATS_TEST_TMPDIR/bin"
    for name in gh git zellij; do
        printf '#!/bin/sh\ntouch "%s/%s.called"\n' "$BATS_TEST_TMPDIR" "$name" \
            >"$BATS_TEST_TMPDIR/bin/$name"
        chmod +x "$BATS_TEST_TMPDIR/bin/$name"
    done
    run env PATH="$BATS_TEST_TMPDIR/bin:$PATH" "$status" --once
    assert_success
    for name in gh git zellij; do
        [ ! -e "$BATS_TEST_TMPDIR/$name.called" ]
    done
}

@test "a stale snapshot shows the age of updated" {
    snapshot "$(( $(date +%s) - 90 ))"
    run "$status" --once
    assert_success
    assert_output --regexp 'updated 1m[0-9][0-9]s ago'
}

@test "a missing snapshot is one explanatory line and exit 0" {
    run "$status" --once
    assert_success
    assert_equal "${#lines[@]}" "1"
    assert_output --partial "no status"
    assert_output --partial "status.json"
}

@test "a corrupt snapshot is one explanatory line and exit 0" {
    printf 'not json\n' >"$XDG_STATE_HOME/agents/status.json"
    run "$status" --once
    assert_success
    assert_equal "${#lines[@]}" "1"
    assert_output --partial "unreadable status"
}

@test "long lines truncate to the frame width instead of overflowing" {
    long=$(printf 'x%.0s' {1..60})
    cat >"$XDG_STATE_HOME/agents/status.json" <<EOF
{"updated": $(date +%s), "lines": ["$long"], "lanes": [{"name": "orchestrator", "status": "$long"}]}
EOF
    run env COLUMNS=20 "$status" --once
    assert_success
    assert_equal "$(printf '%s\n' "$output" | awk 'length > 19')" ""
    assert_output --partial "xxxxxxxxxx"
}

@test "a non-tty stdin prints one frame and exits" {
    snapshot "$(date +%s)"
    run "$status" </dev/null
    assert_success
    assert_output --partial "orchestrator  working"
}

@test "the tree section renders features, counts, and blocked tasks" {
    cat >"$XDG_STATE_HOME/agents/status.json" <<EOF
{"updated": $(date +%s),
 "tree": {
   "features": [
     {"name": "edge-namespace", "status": "proposed", "approval": "approved"},
     {"name": "dream-pass", "status": "active"}
   ],
   "proposed": 1, "approved": 1,
   "tasks": {"open": 2, "total": 5},
   "blocked": [{"feature": "dream-pass", "name": "dream-prune",
                "blocked_by": ["task:dream-findings"]}]
 }}
EOF
    run "$status" --once
    assert_success
    assert_output --partial "edge-namespace  proposed  approved"
    assert_output --partial "dream-pass  active"
    assert_output --partial "tree: 1 proposed, 1 approved"
    assert_output --partial "tasks: 2 open, 5 total"
    assert_output --partial "blocked: dream-prune <- task:dream-findings"
}

@test "a lane renders its gate, commit, and report age" {
    cat >"$XDG_STATE_HOME/agents/status.json" <<JSON
{"updated": $(date +%s),
 "lanes": [{"name": "writer", "status": "Idle", "gate": "green",
            "commit": "abcdef1234567890",
            "reported": $(( $(date +%s) - 90 ))}]}
JSON
    run "$status" --once
    assert_success
    assert_output --partial "writer  Idle"
    assert_output --partial "gate green"
    assert_output --partial "abcdef1"
    assert_output --regexp 'reported 1m[0-9][0-9]s ago'
}

@test "a collected lane renders its outcome and an absent gate as absence" {
    cat >"$XDG_STATE_HOME/agents/status.json" <<JSON
{"updated": $(date +%s),
 "lanes": [{"name": "writer", "status": "idle",
            "outcome": "closed", "gate": "absent"}]}
JSON
    run "$status" --once
    assert_success
    assert_output --partial "writer  idle  closed  gate absent"
    refute_output --partial "gate closed"
}

@test "a lane with no outcome renders no outcome field" {
    cat >"$XDG_STATE_HOME/agents/status.json" <<JSON
{"updated": $(date +%s),
 "lanes": [{"name": "writer", "status": "idle"}]}
JSON
    run "$status" --once
    assert_success
    assert_equal "$(printf '%s\n' "$output" | grep -c '^writer  idle$')" "1"
    refute_output --partial "closed"
    refute_output --partial "green"
}

@test "a lane missing a new field drops only that field" {
    cat >"$XDG_STATE_HOME/agents/status.json" <<JSON
{"updated": $(date +%s),
 "lanes": [
   {"name": "one", "status": "Idle", "gate": "running"},
   {"name": "two", "status": "Idle"},
   {"name": "three", "status": "Idle", "gate": 5, "commit": [], "reported": "soon"}
 ]}
JSON
    run "$status" --once
    assert_success
    assert_output --partial "one  Idle  gate running"
    assert_output --partial "two  Idle"
    assert_output --partial "three  Idle"
    refute_output --partial "three  Idle  "
    refute_output --partial "nil"
}

@test "a partial tree drops missing fields without dropping the section" {
    cat >"$XDG_STATE_HOME/agents/status.json" <<JSON
{"updated": $(date +%s),
 "tree": {"features": [{"name": "one"}], "tasks": {}}}
JSON
    run "$status" --once
    assert_success
    assert_output --partial "one"
    refute_output --partial "tree:"
    refute_output --partial "tasks:"
}
