#!/usr/bin/env bats
# agents-collect turns a finished worker's pane exit into exactly one
# `agents-run collect` for its task, skips a task that already has a verdict, and
# keeps watching after a collect fails.
load helpers

assert_log() { run grep -qF -- "$1" "$LOG"; assert_success; }
refute_log() { run grep -qF -- "$1" "$LOG"; assert_failure; }

setup() {
    collector=$dotfiles_root/home/.local/bin/agents-collect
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

# task_dir <run> <task>: the directory agents-run start created.
task_dir() { mkdir -p "$RUNS/$1/tasks/$2"; }

# brief <name>: a park brief, recognized by its existence at that name.
brief() { printf '{"lane": "%s"}\n' "$1" > "$PARKED/$1.json"; }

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
