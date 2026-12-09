#!/usr/bin/env bats
# The delegation contract's first step: a run/task directory the orchestrator
# can hand to a fresh child, with the machine contract recorded once.
load helpers

setup() {
    repo="$BATS_TEST_TMPDIR/repo"
    git init -q -b main "$repo"
    git -C "$repo" config user.email test@example.com
    git -C "$repo" config user.name test
    printf 'x\n' >"$repo/README.md"
    git -C "$repo" add README.md
    git -C "$repo" commit -qm init
    worktree="$repo/.worktrees/thing"
    git -C "$repo" worktree add -q "$worktree" -b thing
    # git and the script both resolve symlinks; compare the same names.
    repo=$(CDPATH='' cd -- "$repo" && pwd -P)
    worktree=$(CDPATH='' cd -- "$worktree" && pwd -P)
    export XDG_STATE_HOME="$BATS_TEST_TMPDIR/state"
    run_dir="$XDG_STATE_HOME/agents/runs/run1"
    agent="$dotfiles_root/common/.local/bin/agents-run"
}

# start <handover body> [<agents-run start args>...]
start() {
    local body=$1
    shift
    printf '%s\n' "$body" >"$BATS_TEST_TMPDIR/brief"
    run "$agent" start "$@" <"$BATS_TEST_TMPDIR/brief"
}

@test "agents-run parses" {
    run python3 -c 'import pathlib,sys; compile(pathlib.Path(sys.argv[1]).read_text(), sys.argv[1], "exec")' "$dotfiles_root/common/.local/bin/agents-run"
    assert_success
}

@test "start records the contract and renders the brief" {
    start 'Edit README.md only.' --run run1 --task thing --repo "$repo" \
        --worktree "$worktree" --gate 'true' --goal 'make the thing'
    assert_success

    assert [ -f "$run_dir/tasks/thing/task.toml" ]
    assert [ -f "$run_dir/tasks/thing/brief.md" ]
    assert [ -f "$run_dir/tasks/thing/inbox/.keep" ]
    assert_equal "$(cat "$run_dir/tasks/thing/status")" pending

    run grep -q '^gate = "true"$' "$run_dir/tasks/thing/task.toml"
    assert_success
    run grep -q "^base = \"$(git -C "$worktree" rev-parse HEAD)\"$" "$run_dir/tasks/thing/task.toml"
    assert_success
    run grep -q "^worktree = \"$worktree\"$" "$run_dir/tasks/thing/task.toml"
    assert_success

    run grep -q 'make the thing' "$run_dir/tasks/thing/brief.md"
    assert_success
    run grep -q 'Edit README.md only.' "$run_dir/tasks/thing/brief.md"
    assert_success
    run grep -q '`true`' "$run_dir/tasks/thing/brief.md"
    assert_success
    run grep -q "$run_dir/tasks/thing/inbox/orchestrator.json" "$run_dir/tasks/thing/brief.md"
    assert_success
}

@test "start prints the pane_spawn arguments for the child" {
    start 'Edit README.md only.' --run run1 --task thing --repo "$repo" \
        --worktree "$worktree" --gate 'true' --goal 'make the thing'
    assert_success

    # One JSON object the orchestrator can hand to the MCP tool unchanged.
    spawn=$output
    run python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["command"]; assert d["args"]; assert d["cwd"] == sys.argv[1]' "$worktree" <<<"$spawn"
    assert_success
    run grep -q 'agents-run' <<<"$spawn"
    assert_success
    run grep -q 'exec' <<<"$spawn"
    assert_success
}

@test "start refuses a second task on the same worktree" {
    start 'Edit README.md only.' --run run1 --task thing --repo "$repo" \
        --worktree "$worktree" --gate 'true' --goal 'make the thing'
    assert_success

    start 'Do it again.' --run run1 --task other --repo "$repo" \
        --worktree "$worktree" --gate 'true' --goal 'the same thing'
    assert_failure
    assert_output --partial "thing"
    assert_output --partial "worktree"
}

@test "start refuses to reuse a task id in a run" {
    # The id names the attempt: overwriting task.toml, brief.md and status would
    # erase the blocked or failed attempt whose answer the new one carries.
    start 'Edit README.md only.' --run run1 --task thing --repo "$repo" \
        --worktree "$worktree" --gate 'true' --goal 'make the thing'
    assert_success

    second="$repo/.worktrees/other"
    git -C "$repo" worktree add -q "$second" -b other
    second=$(CDPATH='' cd -- "$second" && pwd -P)
    start 'The answer is 42.' --run run1 --task thing --repo "$repo" \
        --worktree "$second" --gate 'true' --goal 'the same thing, answered'
    assert_failure
    assert_output --partial "already exists"

    run grep -q 'Edit README.md only.' "$run_dir/tasks/thing/brief.md"
    assert_success
}

@test "start refuses a worktree that is not a git work tree" {
    plain="$BATS_TEST_TMPDIR/plain"
    mkdir -p "$plain"
    start 'Edit README.md only.' --run run1 --task thing --repo "$repo" \
        --worktree "$plain" --gate 'true' --goal 'make the thing'
    assert_failure
    assert_output --partial "not a git work tree"
}

@test "start refuses ids that would escape the run directory" {
    start 'Edit README.md only.' --run ../run1 --task thing --repo "$repo" \
        --worktree "$worktree" --gate 'true' --goal 'make the thing'
    assert_failure
    start 'Edit README.md only.' --run run1 --task 'a/b' --repo "$repo" \
        --worktree "$worktree" --gate 'true' --goal 'make the thing'
    assert_failure
}

# start_thing records the default task the exec tests run against.
start_thing() {
    start 'Edit README.md only.' --run run1 --task thing --repo "$repo" \
        --worktree "$worktree" --gate 'true' --goal 'make the thing'
}

# no_gate_contract <run> <task> [<worktree> <base>]: a read-only task's contract.
# agents-run start requires a gate, so a task dispatched without one is written
# the way the dispatcher will write it: no `gate` key, and maybe no worktree.
no_gate_contract() {
    local run=$1 task=$2 dir=$XDG_STATE_HOME/agents/runs/$1/tasks/$2
    mkdir -p "$dir/inbox"
    {
        printf 'schema = 1\n'
        printf 'run = "%s"\n' "$run"
        printf 'task = "%s"\n' "$task"
        printf 'goal = "inspect"\n'
        printf 'repo = "%s"\n' "$repo"
        if [ -n "${3-}" ]; then
            printf 'base = "%s"\n' "$4"
            printf 'worktree = "%s"\n' "$3"
        fi
        printf 'deadline_s = 3600\n'
        printf 'interactive = true\n'
        printf 'created = "2024-01-01T00:00:00Z"\n'
    } >"$dir/task.toml"
    printf 'pending\n' >"$dir/status"
}

@test "exec pipes the brief and records facts, never a verdict" {
    start_thing
    assert_success
    export CAPTURED="$BATS_TEST_TMPDIR/captured"
    cat >"$BATS_TEST_TMPDIR/child" <<'CHILD'
#!/bin/sh
cat >"$CAPTURED"
printf 'progress line\n' >&2
printf '%s\n' '{"result":"did the thing","num_turns":2,"total_cost_usd":0.01,"session_id":"S1"}'
CHILD
    chmod +x "$BATS_TEST_TMPDIR/child"

    run "$agent" exec --task-dir "$run_dir/tasks/thing" --child "$BATS_TEST_TMPDIR/child"
    assert_success

    # The child read the brief, not an argv copy of it.
    run grep -q 'make the thing' "$CAPTURED"
    assert_success
    run grep -q 'progress line' "$run_dir/tasks/thing/log"
    assert_success
    assert_equal "$(cat "$run_dir/tasks/thing/status")" exited

    run python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["exit_code"] == 0; assert d["summary"] == "did the thing"; assert d["budget"]["turns"] == 2; assert d["session"] == "S1"; assert "status" not in d; assert "gate" not in d' "$run_dir/tasks/thing/result.json"
    assert_success
}

@test "exec keeps a failing child red instead of green" {
    start_thing
    assert_success
    printf '#!/bin/sh\nexit 3\n' >"$BATS_TEST_TMPDIR/child"
    chmod +x "$BATS_TEST_TMPDIR/child"

    run "$agent" exec --task-dir "$run_dir/tasks/thing" --child "$BATS_TEST_TMPDIR/child"
    assert_failure 3
    run python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["exit_code"] == 3' "$run_dir/tasks/thing/result.json"
    assert_success
    run grep -q green "$run_dir/tasks/thing/result.json"
    assert_failure
}

@test "exec refuses to run a task twice" {
    start_thing
    assert_success
    printf '#!/bin/sh\ntrue\n' >"$BATS_TEST_TMPDIR/child"
    chmod +x "$BATS_TEST_TMPDIR/child"
    run "$agent" exec --task-dir "$run_dir/tasks/thing" --child "$BATS_TEST_TMPDIR/child"
    assert_success

    run "$agent" exec --task-dir "$run_dir/tasks/thing" --child "$BATS_TEST_TMPDIR/child"
    assert_failure
    assert_output --partial "already has a result.json"
}

# commit_child writes a child that commits the empty patch and reports success.
commit_child() {
    cat >"$BATS_TEST_TMPDIR/child" <<'CHILD'
#!/bin/sh
git commit -q --allow-empty -m "chore: work"
printf '%s\n' '{"result":"did it","num_turns":1,"total_cost_usd":0}'
CHILD
    chmod +x "$BATS_TEST_TMPDIR/child"
}

@test "collect says green only over a commit with a passing gate" {
    start_thing
    assert_success
    commit_child
    run "$agent" exec --task-dir "$run_dir/tasks/thing" --child "$BATS_TEST_TMPDIR/child"
    assert_success

    run "$agent" collect --task-dir "$run_dir/tasks/thing"
    assert_success
    run python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["verdict"] == "green", d; assert d["gate"]["exit_code"] == 0; assert d["diff"]["head"] != d["diff"]["base"]; assert d["dirty"] == ""' "$run_dir/tasks/thing/verdict.json"
    assert_success
    assert_equal "$(cat "$run_dir/tasks/thing/status")" green
}

@test "collect judges an interactive contract without result.json" {
    start 'Edit README.md only.' --run run1 --task thing --repo "$repo" \
        --worktree "$worktree" --gate 'true' --goal 'make the thing' --interactive
    assert_success
    git -C "$worktree" commit -q --allow-empty -m "chore: work"

    run "$agent" collect --task-dir "$run_dir/tasks/thing"
    assert_success
    run python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["verdict"] == "green", d; assert d["dirty"] == ""; assert d["diff"]["head"] != d["diff"]["base"]' "$run_dir/tasks/thing/verdict.json"
    assert_success
    assert_equal "$(cat "$run_dir/tasks/thing/status")" green
}

@test "collect refuses green when the child did not commit" {
    start_thing
    assert_success
    cat >"$BATS_TEST_TMPDIR/child" <<'CHILD'
#!/bin/sh
printf 'scratch\n' >scratch.txt
printf '%s\n' '{"result":"did it","num_turns":1,"total_cost_usd":0}'
CHILD
    chmod +x "$BATS_TEST_TMPDIR/child"
    run "$agent" exec --task-dir "$run_dir/tasks/thing" --child "$BATS_TEST_TMPDIR/child"
    assert_success

    run "$agent" collect --task-dir "$run_dir/tasks/thing"
    assert_failure
    report=$output
    run grep -q 'no commit' <<<"$report"
    assert_success
    run grep -q 'uncommitted changes' <<<"$report"
    assert_success
    assert_equal "$(cat "$run_dir/tasks/thing/status")" red
}

@test "collect re-runs the gate itself and records its summary" {
    start 'Edit README.md only.' --run run1 --task thing --repo "$repo" \
        --worktree "$worktree" --gate 'echo 331 ok >&2; false' --goal 'make the thing'
    assert_success
    commit_child
    run "$agent" exec --task-dir "$run_dir/tasks/thing" --child "$BATS_TEST_TMPDIR/child"
    assert_success

    run "$agent" collect --task-dir "$run_dir/tasks/thing"
    assert_failure
    run python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["verdict"] == "red", d; assert d["gate"]["exit_code"] == 1; assert d["gate"]["summary"] == "331 ok"' "$run_dir/tasks/thing/verdict.json"
    assert_success
}

@test "collect calls a child with no result.json killed" {
    start_thing
    assert_success

    run "$agent" collect --task-dir "$run_dir/tasks/thing"
    assert_failure
    run python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["verdict"] == "killed", d; assert d["gate"]["exit_code"] == 0' "$run_dir/tasks/thing/verdict.json"
    assert_success
    assert_equal "$(cat "$run_dir/tasks/thing/status")" killed
}

@test "a blocked child keeps its status and collect surfaces the question" {
    start_thing
    assert_success
    export TASK_DIR="$run_dir/tasks/thing"
    cat >"$BATS_TEST_TMPDIR/child" <<'CHILD'
#!/bin/sh
printf '%s\n' '{"question":"which branch?","options":["main","smores/x"]}' >"$TASK_DIR/inbox/orchestrator.json"
printf 'blocked\n' >"$TASK_DIR/status"
printf '%s\n' '{"result":"need a decision","num_turns":1,"total_cost_usd":0}'
CHILD
    chmod +x "$BATS_TEST_TMPDIR/child"

    run "$agent" exec --task-dir "$TASK_DIR" --child "$BATS_TEST_TMPDIR/child"
    assert_success
    assert_equal "$(cat "$TASK_DIR/status")" blocked

    run "$agent" collect --task-dir "$TASK_DIR"
    assert_failure
    report=$output
    run python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["verdict"] == "blocked", d; assert d["question"]["question"] == "which branch?"' "$TASK_DIR/verdict.json"
    assert_success
    run grep -q 'blocked' <<<"$report"
    assert_success
}

@test "collect counts the committed diff" {
    start_thing
    assert_success
    cat >"$BATS_TEST_TMPDIR/child" <<'CHILD'
#!/bin/sh
printf 'done\n' >FOO.txt
git add FOO.txt
git commit -q -m "feat: add FOO"
printf '%s\n' '{"result":"added it","num_turns":2,"total_cost_usd":0}'
CHILD
    chmod +x "$BATS_TEST_TMPDIR/child"
    run "$agent" exec --task-dir "$run_dir/tasks/thing" --child "$BATS_TEST_TMPDIR/child"
    assert_success

    run "$agent" collect --task-dir "$run_dir/tasks/thing"
    assert_success
    run python3 -c 'import json,sys; d=json.load(open(sys.argv[1]))["diff"]; assert (d["files"], d["insertions"], d["deletions"]) == (1, 1, 0), d' "$run_dir/tasks/thing/verdict.json"
    assert_success
}

@test "collect closes a task whose contract has no gate" {
    no_gate_contract run1 thing "$worktree" "$(git -C "$worktree" rev-parse HEAD)"
    git -C "$worktree" commit -q --allow-empty -m "chore: inspect"

    run "$agent" collect --task-dir "$run_dir/tasks/thing"
    assert_success
    run python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["verdict"] == "closed", d; assert d["gate"] == "absent", d; assert d["diff"]["head"] != d["diff"]["base"]' "$run_dir/tasks/thing/verdict.json"
    assert_success
    assert_equal "$(cat "$run_dir/tasks/thing/status")" closed
}

@test "collect closes a no-gate task that has no worktree" {
    no_gate_contract run1 thing

    run "$agent" collect --task-dir "$run_dir/tasks/thing"
    assert_success
    run python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["verdict"] == "closed", d; assert d["gate"] == "absent", d; assert d["diff"] is None, d' "$run_dir/tasks/thing/verdict.json"
    assert_success
    assert_equal "$(cat "$run_dir/tasks/thing/status")" closed
}

@test "collect fails a gated task whose gate produced no result" {
    start_thing
    assert_success
    python3 - "$run_dir/tasks/thing/task.toml" <<'PY'
import sys
path = sys.argv[1]
text = open(path, encoding="utf-8").read().replace('gate = "true"', 'gate = ""')
open(path, "w", encoding="utf-8").write(text)
PY
    commit_child
    run "$agent" exec --task-dir "$run_dir/tasks/thing" --child "$BATS_TEST_TMPDIR/child"
    assert_success

    run "$agent" collect --task-dir "$run_dir/tasks/thing"
    assert_failure
    run python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["verdict"] == "failed", d; assert d["gate"] is None, d; assert any("gate produced no result" in r for r in d["reasons"]), d' "$run_dir/tasks/thing/verdict.json"
    assert_success
    assert_equal "$(cat "$run_dir/tasks/thing/status")" failed
}
