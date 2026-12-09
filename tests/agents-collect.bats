#!/usr/bin/env bats
# agents-collect turns a finished worker's pane exit into exactly one
# `agents-run collect` for its task, skips a task that already has a verdict, and
# keeps watching after a collect fails.
load helpers

assert_log() { run grep -qF -- "$1" "$LOG"; assert_success; }
refute_log() { run grep -qF -- "$1" "$LOG"; assert_failure; }
assert_out() { run grep -qF -- "$1" "$OUT"; assert_success; }
refute_out() { run grep -qF -- "$1" "$OUT"; assert_failure; }

setup() {
    collector=$dotfiles_root/common/.local/bin/agents-collect
    fake=$BATS_TEST_TMPDIR/bin
    mkdir -p "$fake"
    export LOG=$BATS_TEST_TMPDIR/log
    : > "$LOG"
    export OUT=$BATS_TEST_TMPDIR/out
    : > "$OUT"
    export XDG_STATE_HOME=$BATS_TEST_TMPDIR/state
    export WORKERS=$XDG_STATE_HOME/agents/workers
    export RUNS=$XDG_STATE_HOME/agents/runs
    export PARKED=$XDG_STATE_HOME/agents/parked
    export SESSIONS=$XDG_STATE_HOME/agents/sessions
    export SID_MAP=$XDG_STATE_HOME/agents/sid-map.json
    export MAKI_ORCHESTRATOR_SESSION=orch123
    export INBOX=$XDG_STATE_HOME/agents/queue/$MAKI_ORCHESTRATOR_SESSION/inbox
    mkdir -p "$WORKERS" "$PARKED"
    # The pane table decides the sweep, and this mapping's pane is still live:
    # the exit event below is what collects it.
    export PANES=$BATS_TEST_TMPDIR/panes
    printf '[{"id":7,"is_plugin":false,"exited":false,"is_held":false}]\n' > "$PANES"
    export EVENTS=$BATS_TEST_TMPDIR/events
    printf '{"event":"pane_exited","pane_id":"terminal_7","tab_id":0,"exit_status":0}\n' > "$EVENTS"
    export COLLECT_EXIT=0

    cat > "$fake/zellij" <<'FAKE'
#!/bin/sh
printf 'zellij %s\n' "$*" >>"$LOG"
case " $* " in
    *" action list-panes "*) cat "$PANES" ;;
    *" events "*) cat "$EVENTS" ;;
esac
exit 0
FAKE

    cat > "$fake/agents-run" <<'FAKE'
#!/bin/sh
printf 'agents-run %s\n' "$*" >>"$LOG"
[ "$COLLECT_EXIT" = 0 ] || printf 'the gate could not run\n' >&2
exit "$COLLECT_EXIT"
FAKE
    chmod +x "$fake/zellij" "$fake/agents-run"
    export PATH=$fake:$PATH
}

# worker <id> <run> <task> <pane>: one mapping, as agents-dispatch writes it.
worker() {
    python3 - "$WORKERS/$1.json" "$1" "$2" "$3" "$4" <<'PY'
import json, sys
path, ident, run, task, pane = sys.argv[1:]
json.dump({"run": run, "task": task, "tab": "agents", "name": ident, "pane": pane},
          open(path, "w"))
PY
}

# resting <name> <pane> <status>: one lane in the status pane's document.
# The pane is the number housekeeping writes, not the terminal_ id a mapping has.
resting() {
    mkdir -p "$XDG_STATE_HOME/agents"
    python3 - "$XDG_STATE_HOME/agents/status.json" "$1" "$2" "$3" <<'PY'
import json, sys
path, name, pane, status = sys.argv[1:]
json.dump({"updated": 1, "lanes": [{"name": name, "pane": pane, "status": status}]},
          open(path, "w"))
PY
}

# age <path> <seconds>: move a mapping's mtime that many seconds into the past.
age() {
    python3 - "$1" "$2" <<'PY'
import os, sys, time
path, seconds = sys.argv[1], float(sys.argv[2])
stamp = time.time() - seconds
os.utime(path, (stamp, stamp))
PY
}

# task_dir <run> <task>: the directory agents-run start created.
task_dir() { mkdir -p "$RUNS/$1/tasks/$2"; }

# brief <name>: a park brief, recognized by its existence at that name.
brief() { printf '{"lane": "%s"}\n' "$1" > "$PARKED/$1.json"; }

# parked_brief <name> <session>: a drain's brief naming the lane's session id.
parked_brief() { printf '{"lane": "%s", "session": "%s"}\n' "$1" "$2" > "$PARKED/$1.json"; }

# lane <slug>: a repo whose origin/main is the base commit, with a worktree cut
# from it on smores/<slug>, so merged detection reads real git history.
lane() {
    repo=$BATS_TEST_TMPDIR/repo
    git init -q -b main "$repo"
    git -C "$repo" config user.email test@example.com
    git -C "$repo" config user.name test
    printf 'base\n' >"$repo/file"
    git -C "$repo" add file
    git -C "$repo" commit -qm base
    git -C "$repo" update-ref refs/remotes/origin/main HEAD
    base=$(git -C "$repo" rev-parse HEAD)
    worktree=$repo/.worktrees/$1
    git -C "$repo" worktree add -q "$worktree" -b "smores/$1" origin/main
}

# contract <run> <task> <base>: the task contract agents-run start would write,
# with a gate that leaves a mark if anything ever runs it.
contract() {
    task_dir "$1" "$2"
    cat >"$RUNS/$1/tasks/$2/task.toml" <<EOF
schema = 1
run = "$1"
task = "$2"
goal = "test"
repo = "$repo"
base = "$3"
worktree = "$worktree"
gate = "touch $BATS_TEST_TMPDIR/gate-ran"
deadline_s = 3600
interactive = true
created = "2024-01-01T00:00:00Z"
EOF
}

# refute_gate: the gate left no mark and agents-run collect was never called.
refute_gate() {
    refute_log 'agents-run collect'
    run test ! -e "$BATS_TEST_TMPDIR/gate-ran"
    assert_success
}

# verdict <run> <task> <value>: the reported verdict.
verdict() {
    run python3 -c 'import json,sys; assert json.load(open(sys.argv[1]))["verdict"] == sys.argv[2]' \
        "$RUNS/$1/tasks/$2/verdict.json" "$3"
    assert_success
}

# inbox_texts: each queued message's prompt text, proving the on-disk shape
# inbox.lua enqueue writes ({"op":"prompt","text":...}).
inbox_texts() {
    python3 - "$INBOX" <<'PY'
import json, pathlib, sys
directory = pathlib.Path(sys.argv[1])
paths = sorted(directory.glob("*.json")) if directory.is_dir() else []
for path in paths:
    document = json.loads(path.read_text())
    assert document["op"] == "prompt", document
    print(document["text"])
PY
}

assert_inbox() {
    inbox_texts >"$BATS_TEST_TMPDIR/inbox"
    run grep -qF -- "$1" "$BATS_TEST_TMPDIR/inbox"
    assert_success
}

inbox_count() { inbox_texts | wc -l | tr -d ' '; }

# watch_inbox: run the daemon until it queues a message, then linger briefly so
# a duplicate would show up, and stop it the way the unit does.
watch_inbox() {
    "$collector" --session host >"$OUT" 2>&1 &
    pid=$!
    i=0
    while [ "$i" -lt 100 ]; do
        [ "$(inbox_count)" -ge 1 ] && break
        sleep 0.1
        i=$((i + 1))
    done
    sleep 0.3
    kill -TERM "$pid" 2>/dev/null
    wait "$pid"
    daemon_status=$?
}

# watch [<log line>]: run the daemon until it logs <log line>, or for one full
# retry cycle when the test expects nothing, then stop it the way the unit does.
# Its stderr and status land in $OUT and $daemon_status.
watch() {
    "$collector" --session host >"$OUT" 2>&1 &
    pid=$!
    i=0
    while [ "$i" -lt 100 ]; do
        if [ -n "${1-}" ]; then
            grep -qF -- "$1" "$LOG" && break
        elif [ "$i" -ge 25 ]; then
            break
        fi
        sleep 0.1
        i=$((i + 1))
    done
    kill -TERM "$pid" 2>/dev/null
    wait "$pid"
    daemon_status=$?
}

@test "agents-collect parses" {
    run python3 -c 'import pathlib,sys; compile(pathlib.Path(sys.argv[1]).read_text(), sys.argv[1], "exec")' "$collector"
    assert_success
}

@test "a pane exit collects its task once" {
    worker w1 run1 task1 terminal_7
    task_dir run1 task1
    watch 'agents-run collect --task-dir'
    assert_equal "$daemon_status" 0
    run grep -c "^agents-run collect --task-dir $RUNS/run1/tasks/task1$" "$LOG"
    assert_output 1
    assert_log 'zellij --session host events --type pane_exited pane_closed --no-initial-state'
}

@test "a pane close collects its task once" {
    worker w1 run1 task1 terminal_7
    task_dir run1 task1
    printf '{"event":"pane_closed","pane_id":"terminal_7","tab_id":0}\n' > "$EVENTS"
    watch 'agents-run collect --task-dir'
    assert_equal "$daemon_status" 0
    run grep -c "^agents-run collect --task-dir $RUNS/run1/tasks/task1$" "$LOG"
    assert_output 1
}

@test "a task that already has a verdict is not collected again" {
    worker w1 run1 task1 terminal_7
    task_dir run1 task1
    printf '{"verdict": "green"}\n' > "$RUNS/run1/tasks/task1/verdict.json"
    watch
    assert_equal "$daemon_status" 0
    refute_log 'agents-run collect'
}

@test "a failing collect is retried with backoff" {
    export COLLECT_EXIT=1
    export AGENTS_COLLECT_RETRY_S=0.1
    worker w1 run1 task1 terminal_7
    task_dir run1 task1
    "$collector" --session host >"$OUT" 2>&1 &
    pid=$!
    i=0
    while [ "$i" -lt 100 ]; do
        [ "$(grep -c '^agents-run collect' "$LOG" 2>/dev/null || echo 0)" -ge 2 ] && break
        sleep 0.1
        i=$((i + 1))
    done
    kill -TERM "$pid" 2>/dev/null
    wait "$pid"
    assert_equal "$?" 0
    [[ $(cat "$OUT") == *'agents-collect: collect run1/task1 exited 1: the gate could not run'* ]]
    run grep -c '^agents-run collect' "$LOG"
    [ "$output" -ge 2 ]
}

@test "an exit of another pane collects nothing" {
    worker w1 run1 task1 terminal_8
    task_dir run1 task1
    # The mapping's own pane is live, so only a wrong match could collect it.
    printf '[{"id":8,"is_plugin":false,"exited":false,"is_held":false}]\n' > "$PANES"
    watch
    assert_equal "$daemon_status" 0
    refute_log 'agents-run collect'
}

@test "a pane missing from the pane table is collected without an event" {
    worker w1 run1 task1 terminal_7
    task_dir run1 task1
    printf '[]\n' > "$PANES"
    : > "$EVENTS"
    watch 'agents-run collect --task-dir'
    assert_equal "$daemon_status" 0
    run grep -c "^agents-run collect --task-dir $RUNS/run1/tasks/task1$" "$LOG"
    assert_output 1
}

@test "a park brief skips only the lane it names" {
    worker w1 run1 task1 terminal_7
    worker w2 run2 task2 terminal_8
    task_dir run1 task1
    task_dir run2 task2
    brief w1
    # Both panes are gone, so both lanes are due; the brief alone must skip w1.
    printf '[]\n' > "$PANES"
    : > "$EVENTS"
    watch 'agents-run collect --task-dir'
    assert_equal "$daemon_status" 0
    refute_log "agents-run collect --task-dir $RUNS/run1/tasks/task1"
    run grep -c "^agents-run collect --task-dir $RUNS/run2/tasks/task2$" "$LOG"
    assert_output 1
}

@test "a lane collects once its park brief is retired" {
    worker w1 run1 task1 terminal_7
    task_dir run1 task1
    brief w1
    watch
    assert_equal "$daemon_status" 0
    refute_log 'agents-run collect'
    rm "$PARKED/w1.json"
    watch 'agents-run collect --task-dir'
    assert_equal "$daemon_status" 0
    run grep -c "^agents-run collect --task-dir $RUNS/run1/tasks/task1$" "$LOG"
    assert_output 1
}

@test "a lane already merged into origin/main is not gated" {
    lane merged
    printf 'work\n' >"$worktree/file"
    git -C "$worktree" commit -qam work
    git -C "$repo" merge -q --ff-only smores/merged
    git -C "$repo" update-ref refs/remotes/origin/main HEAD
    worker w1 run1 task1 terminal_7
    contract run1 task1 "$base"
    watch
    assert_equal "$daemon_status" 0
    refute_gate
    verdict run1 task1 merged
}

@test "a branch deleted after a squash merge is not gated" {
    lane squashed
    printf 'work\n' >"$worktree/file"
    git -C "$worktree" commit -qam work
    git -C "$repo" merge -q --squash smores/squashed
    git -C "$repo" commit -qm 'squash squashed'
    git -C "$worktree" checkout -q --detach
    git -C "$repo" branch -D smores/squashed
    git -C "$repo" update-ref refs/remotes/origin/main HEAD
    worker w1 run1 task1 terminal_7
    contract run1 task1 "$base"
    watch
    assert_equal "$daemon_status" 0
    refute_gate
    verdict run1 task1 merged
}

@test "a deliberately closed pane is not gated" {
    worker w1 run1 task1 terminal_7
    task_dir run1 task1
    mkdir -p "$WORKERS/w1"
    : >"$WORKERS/w1/closed"
    printf '{"event":"pane_closed","pane_id":"terminal_7","tab_id":0}\n' > "$EVENTS"
    watch
    assert_equal "$daemon_status" 0
    refute_gate
    verdict run1 task1 closed
}

@test "a collected close removes the worker record, sid-map entry and presence" {
    worker w1 run1 task1 terminal_7
    worker w2 run2 task2 terminal_8
    task_dir run1 task1
    task_dir run2 task2
    mkdir -p "$WORKERS/w1" "$SESSIONS"
    : >"$WORKERS/w1/closed"
    printf '{"id": "w1", "updated_at": 1}\n' > "$SESSIONS/w1.json"
    python3 - "$SID_MAP" <<'PY'
import json, sys
json.dump({
    "w1": {"id": "w1", "pane": "terminal_7", "created": 1},
    "other": {"id": "w2", "pane": "terminal_8", "created": 1},
}, open(sys.argv[1], "w"))
PY
    printf '{"event":"pane_closed","pane_id":"terminal_7","tab_id":0}\n' > "$EVENTS"
    watch
    assert_equal "$daemon_status" 0
    verdict run1 task1 closed
    run test ! -e "$WORKERS/w1.json"
    assert_success
    run test ! -e "$SESSIONS/w1.json"
    assert_success
    run python3 -c 'import json,sys; m=json.load(open(sys.argv[1])); assert "w1" not in m and m["other"]["id"] == "w2"' "$SID_MAP"
    assert_success
    run test -e "$WORKERS/w2.json"
    assert_success
}

@test "a parked lane with a matching brief and a dead pane is retired once" {
    worker w1 run1 task1 terminal_7
    worker w2 run2 task2 terminal_8
    task_dir run1 task1
    task_dir run2 task2
    mkdir -p "$WORKERS/w1" "$SESSIONS"
    printf '{"id": "w1", "updated_at": 1}\n' > "$SESSIONS/w1.json"
    python3 - "$SID_MAP" <<'PY'
import json, sys
json.dump({
    "w1": {"id": "w1", "pane": "terminal_7", "created": 1},
    "other": {"id": "w2", "pane": "terminal_8", "created": 1},
}, open(sys.argv[1], "w"))
PY
    parked_brief w1 w1
    printf '[]\n' > "$PANES"
    : > "$EVENTS"
    watch 'retired parked lane w1'
    assert_equal "$daemon_status" 0
    refute_log "agents-run collect --task-dir $RUNS/run1/tasks/task1"
    run grep -c '^agents-collect: retired parked lane w1' "$OUT"
    assert_output 1
    run test ! -e "$WORKERS/w1.json"
    assert_success
    run test ! -e "$SESSIONS/w1.json"
    assert_success
    run python3 -c 'import json,sys; m=json.load(open(sys.argv[1])); assert "w1" not in m and m["other"]["id"] == "w2"' "$SID_MAP"
    assert_success
}

@test "a parked lane whose pane is still live is untouched" {
    worker w1 run1 task1 terminal_7
    task_dir run1 task1
    mkdir -p "$WORKERS/w1" "$SESSIONS"
    printf '{"id": "w1", "updated_at": 1}\n' > "$SESSIONS/w1.json"
    python3 - "$SID_MAP" <<'PY'
import json, sys
json.dump({"w1": {"id": "w1", "pane": "terminal_7", "created": 1}}, open(sys.argv[1], "w"))
PY
    parked_brief w1 w1
    # The pane table still reports the pane, and the exit event must not
    # override it: a drain writes the brief before it closes the pane.
    watch
    assert_equal "$daemon_status" 0
    refute_out 'retired parked lane'
    run test -e "$WORKERS/w1.json"
    assert_success
    run test -e "$SESSIONS/w1.json"
    assert_success
    run python3 -c 'import json,sys; assert json.load(open(sys.argv[1]))["w1"]["id"] == "w1"' "$SID_MAP"
    assert_success
}

@test "a brief naming another session is untouched" {
    worker w1 run1 task1 terminal_7
    task_dir run1 task1
    mkdir -p "$WORKERS/w1" "$SESSIONS"
    printf '{"id": "w1", "updated_at": 1}\n' > "$SESSIONS/w1.json"
    parked_brief w1 other
    printf '[]\n' > "$PANES"
    : > "$EVENTS"
    watch
    assert_equal "$daemon_status" 0
    refute_out 'retired parked lane'
    refute_log 'agents-run collect'
    run test -e "$WORKERS/w1.json"
    assert_success
    run test -e "$SESSIONS/w1.json"
    assert_success
}

@test "a lane with no brief is not retired" {
    worker w1 run1 task1 terminal_7
    task_dir run1 task1
    mkdir -p "$WORKERS/w1" "$SESSIONS"
    printf '{"id": "w1", "updated_at": 1}\n' > "$SESSIONS/w1.json"
    python3 - "$SID_MAP" <<'PY'
import json, sys
json.dump({"w1": {"id": "w1", "pane": "terminal_7", "created": 1}}, open(sys.argv[1], "w"))
PY
    printf '[]\n' > "$PANES"
    : > "$EVENTS"
    watch 'agents-run collect --task-dir'
    assert_equal "$daemon_status" 0
    refute_out 'retired parked lane'
    run test -e "$WORKERS/w1.json"
    assert_success
    run test -e "$SESSIONS/w1.json"
    assert_success
    run python3 -c 'import json,sys; assert json.load(open(sys.argv[1]))["w1"]["id"] == "w1"' "$SID_MAP"
    assert_success
}

@test "an ancient worker record whose pane is gone is retired" {
    export AGENTS_RECORD_TTL_SECONDS=60
    worker w1 run1 task1 terminal_7
    age "$WORKERS/w1.json" 120
    printf '[]\n' > "$PANES"
    : > "$EVENTS"
    watch
    assert_equal "$daemon_status" 0
    refute_log 'agents-run collect'
    assert_out 'retired stale worker w1'
    run test ! -e "$WORKERS/w1.json"
    assert_success
}

@test "an ancient worker record whose pane is live survives" {
    export AGENTS_RECORD_TTL_SECONDS=60
    worker w1 run1 task1 terminal_7
    age "$WORKERS/w1.json" 120
    : > "$EVENTS"
    watch
    assert_equal "$daemon_status" 0
    refute_out 'retired stale worker'
    run test -e "$WORKERS/w1.json"
    assert_success
}

@test "a recent worker record whose pane is gone survives" {
    export AGENTS_RECORD_TTL_SECONDS=60
    worker w1 run1 task1 terminal_7
    age "$WORKERS/w1.json" 30
    printf '[]\n' > "$PANES"
    : > "$EVENTS"
    watch
    assert_equal "$daemon_status" 0
    refute_out 'retired stale worker'
    run test -e "$WORKERS/w1.json"
    assert_success
}

@test "retiring an ancient worker clears its sid-map entry and presence" {
    export AGENTS_RECORD_TTL_SECONDS=60
    worker w1 run1 task1 terminal_7
    worker w2 run2 task2 terminal_8
    mkdir -p "$SESSIONS"
    printf '{"id": "w1", "updated_at": 1}\n' > "$SESSIONS/w1.json"
    printf '{"id": "w2", "updated_at": 1}\n' > "$SESSIONS/w2.json"
    python3 - "$SID_MAP" <<'PY'
import json, sys
json.dump({
    "w1": {"id": "w1", "pane": "terminal_7", "created": 1},
    "other": {"id": "w2", "pane": "terminal_8", "created": 1},
}, open(sys.argv[1], "w"))
PY
    age "$WORKERS/w1.json" 120
    printf '[]\n' > "$PANES"
    : > "$EVENTS"
    watch
    assert_equal "$daemon_status" 0
    run test ! -e "$WORKERS/w1.json"
    assert_success
    run test ! -e "$SESSIONS/w1.json"
    assert_success
    run python3 -c 'import json,sys; m=json.load(open(sys.argv[1])); assert "w1" not in m and m["other"]["id"] == "w2"' "$SID_MAP"
    assert_success
    run test -e "$WORKERS/w2.json"
    assert_success
    run test -e "$SESSIONS/w2.json"
    assert_success
}

@test "an unreadable pane table retires nothing" {
    export AGENTS_RECORD_TTL_SECONDS=60
    worker w1 run1 task1 terminal_7
    mkdir -p "$SESSIONS"
    printf '{"id": "w1", "updated_at": 1}\n' > "$SESSIONS/w1.json"
    python3 - "$SID_MAP" <<'PY'
import json, sys
json.dump({"w1": {"id": "w1", "pane": "terminal_7", "created": 1}}, open(sys.argv[1], "w"))
PY
    age "$WORKERS/w1.json" 120
    printf 'not a pane table\n' > "$PANES"
    : > "$EVENTS"
    watch
    assert_equal "$daemon_status" 0
    assert_out 'cannot read the pane table'
    refute_out 'retired stale worker'
    run test -e "$WORKERS/w1.json"
    assert_success
    run test -e "$SESSIONS/w1.json"
    assert_success
    run python3 -c 'import json,sys; assert json.load(open(sys.argv[1]))["w1"]["id"] == "w1"' "$SID_MAP"
    assert_success
}

@test "a settled lane queues one end message naming its verdict" {
    worker w1 run1 task1 terminal_7
    task_dir run1 task1
    mkdir -p "$WORKERS/w1"
    : >"$WORKERS/w1/closed"
    printf '{"event":"pane_closed","pane_id":"terminal_7","tab_id":0}\n' > "$EVENTS"
    watch_inbox
    assert_equal "$daemon_status" 0
    verdict run1 task1 closed
    [ "$(inbox_count)" -eq 1 ]
    assert_inbox 'lane w1 settled with verdict closed'
    assert_inbox '[lane-end]'
}

@test "a retired parked lane queues one end message" {
    worker w1 run1 task1 terminal_7
    task_dir run1 task1
    mkdir -p "$WORKERS/w1" "$SESSIONS"
    printf '{"id": "w1", "updated_at": 1}\n' > "$SESSIONS/w1.json"
    parked_brief w1 w1
    printf '[]\n' > "$PANES"
    : > "$EVENTS"
    watch_inbox
    assert_equal "$daemon_status" 0
    [ "$(inbox_count)" -eq 1 ]
    assert_inbox 'lane w1 retired parked'
    assert_inbox '[lane-end]'
    run test ! -e "$WORKERS/w1.json"
    assert_success
}

@test "a lane that ends with no report queues that it ended" {
    worker w1 run1 task1 terminal_7
    task_dir run1 task1
    watch_inbox
    assert_equal "$daemon_status" 0
    [ "$(inbox_count)" -eq 1 ]
    assert_inbox 'lane w1 ended without a report'
    assert_inbox '[lane-end]'
}

@test "a second pass over the same lane queues no second message" {
    worker w1 run1 task1 terminal_7
    task_dir run1 task1
    printf '%s\n%s\n' \
        '{"event":"pane_exited","pane_id":"terminal_7","tab_id":0,"exit_status":0}' \
        '{"event":"pane_exited","pane_id":"terminal_7","tab_id":0,"exit_status":0}' > "$EVENTS"
    watch_inbox
    assert_equal "$daemon_status" 0
    [ "$(inbox_count)" -eq 1 ]
}

@test "a missing orchestrator session queues nothing and still exits 0" {
    unset MAKI_ORCHESTRATOR_SESSION
    worker w1 run1 task1 terminal_7
    task_dir run1 task1
    mkdir -p "$WORKERS/w1"
    : >"$WORKERS/w1/closed"
    printf '{"event":"pane_closed","pane_id":"terminal_7","tab_id":0}\n' > "$EVENTS"
    watch
    assert_equal "$daemon_status" 0
    verdict run1 task1 closed
    run test ! -d "$XDG_STATE_HOME/agents/queue"
    assert_success
}

@test "a resting lane with a live pane is reported once and not collected" {
    worker w1 run1 task1 terminal_7
    task_dir run1 task1
    export AGENTS_COLLECT_SWEEP_S=0.1
    resting w1 7 Idle
    : >"$EVENTS"
    watch_inbox
    assert_equal "$daemon_status" 0
    [ "$(inbox_count)" -eq 1 ]
    assert_inbox 'lane w1'
    assert_inbox 'terminal_7'
    assert_inbox 'Idle'
    refute_log 'agents-run collect'
}

@test "a resting lane that changes status is reported again" {
    worker w1 run1 task1 terminal_7
    task_dir run1 task1
    export AGENTS_COLLECT_SWEEP_S=0.1
    resting w1 7 Idle
    : >"$EVENTS"
    "$collector" --session host >"$OUT" 2>&1 &
    pid=$!
    i=0
    while [ "$i" -lt 100 ]; do
        [ "$(inbox_count)" -ge 1 ] && break
        sleep 0.1
        i=$((i + 1))
    done
    resting w1 7 NeedsYou
    i=0
    while [ "$i" -lt 100 ]; do
        [ "$(inbox_count)" -ge 2 ] && break
        sleep 0.1
        i=$((i + 1))
    done
    sleep 0.3
    kill -TERM "$pid" 2>/dev/null
    wait "$pid"
    daemon_status=$?
    assert_equal "$daemon_status" 0
    [ "$(inbox_count)" -eq 2 ]
    assert_inbox 'NeedsYou'
    refute_log 'agents-run collect'
}

@test "a lane whose pane is gone is not reported as resting" {
    worker w1 run1 task1 terminal_7
    task_dir run1 task1
    printf '{"verdict": "green"}\n' >"$RUNS/run1/tasks/task1/verdict.json"
    export AGENTS_COLLECT_SWEEP_S=0.1
    resting w1 7 Idle
    printf '[]\n' >"$PANES"
    : >"$EVENTS"
    watch
    assert_equal "$daemon_status" 0
    [ "$(inbox_count)" -eq 0 ]
    refute_log 'agents-run collect'
}
