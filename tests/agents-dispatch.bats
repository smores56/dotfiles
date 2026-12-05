#!/usr/bin/env bats
# agents-dispatch opens one pane in the agents tab through agents-pane, pins the
# launcher as its resurrect command, and records the run the panel collects.
load helpers

assert_log() { run grep -qF -- "$1" "$LOG"; assert_success; }
refute_log() { run grep -qF -- "$1" "$LOG"; assert_failure; }

setup() {
    dispatch=$dotfiles_root/home/.local/bin/agents-dispatch
    fake=$BATS_TEST_TMPDIR/bin
    repo=$BATS_TEST_TMPDIR/repo
    mkdir -p "$fake" "$repo"
    export LOG=$BATS_TEST_TMPDIR/log
    : > "$LOG"
    export XDG_STATE_HOME=$BATS_TEST_TMPDIR/state
    export PANES=$BATS_TEST_TMPDIR/panes
    printf '[]\n' > "$PANES"

    cat > "$fake/zellij" <<'FAKE'
#!/bin/sh
line=zellij
for arg in "$@"; do line="$line $arg"; done
printf '%s\n' "$line" >> "$LOG"
case " $* " in
    *" list-panes "*) cat "$PANES" ;;
esac
exit 0
FAKE

    # The pane helper the dispatcher drives: it records its argv and reports the
    # pane it "opened", or fails when a test says so.
    cat > "$fake/agents-pane" <<'FAKE'
#!/bin/sh
line=agents-pane
for arg in "$@"; do line="$line $arg"; done
printf '%s\n' "$line" >> "$LOG"
[ "${FAKE_PANE_FAIL:-}" = "" ] || exit 2
printf '%s\n' "${FAKE_PANE:-{\"tab\":1,\"pane\":\"terminal_9\"}}"
FAKE

    cat > "$fake/git" <<'FAKE'
#!/bin/sh
line=git
for arg in "$@"; do line="$line $arg"; done
printf '%s\n' "$line" >> "$LOG"
case " $* " in
    *" rev-parse --verify origin/main "*) exit 2 ;;
esac
exit 0
FAKE

    cat > "$fake/agents-run" <<'FAKE'
#!/bin/sh
line=agents-run
for arg in "$@"; do line="$line $arg"; done
printf '%s\n' "$line" >> "$LOG"
cat >/dev/null
printf '{"command":"%s/agents-run","args":["exec","--task-dir","%s/task"],"cwd":"%s","brief":"%s/task/brief.md"}\n' \
    "$FAKE_DIR" "$FAKE_DIR" "$PWD" "$FAKE_DIR"
FAKE
    chmod +x "$fake/zellij" "$fake/agents-pane" "$fake/git" "$fake/agents-run"
    export FAKE_DIR=$BATS_TEST_TMPDIR/task
    mkdir -p "$FAKE_DIR"
}

# panes_in_agents <title>...: the pane table the dispatcher reads names from.
panes_in_agents() {
    python3 - "$PANES" "$@" <<'PY'
import json, sys
path, titles = sys.argv[1], sys.argv[2:]
json.dump([{"id": 3, "is_plugin": False, "title": title, "tab_name": "agents"} for title in titles],
          open(path, "w"))
PY
}

@test "the dispatcher parses" {
    run python3 -c 'import py_compile,sys; py_compile.compile(sys.argv[1], doraise=True)' "$dispatch"
    assert_success
}

@test "an investigation opens a pane with the brief and no run" {
    run env PATH="$fake:$PATH" "$dispatch" --repo "$repo" \
        --goal "check why the build is slow" --accept "a short answer"
    assert_success
    id=$(printf '%s\n' "$output" | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')
    assert_log "agents-pane --session $(hostname -s) --name check-why-the-build --cwd $repo -- agents-worker $id"
    run python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["run"] is None and d["tab"] == "agents" and d["name"] == "check-why-the-build" and d["pane"] == "terminal_9"' \
        "$XDG_STATE_HOME/agents/workers/$id.json"
    assert_success
    refute_log 'git -C'
    refute_log 'agents-run start'
}

@test "a feature gets a worktree, a run, and a pinned resurrect command" {
    run env PATH="$fake:$PATH" "$dispatch" --repo "$repo" \
        --goal "fix the flaky test" --accept "the suite passes" --gate "mise run check"
    assert_success
    id=$(printf '%s\n' "$output" | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')
    assert_log "git -C $repo worktree add $repo/.worktrees/fix-the-flaky-test -b smores/fix-the-flaky-test HEAD"
    assert_log "agents-run start --run fix-the-flaky-test --task "
    assert_log "--repo $repo --worktree $repo/.worktrees/fix-the-flaky-test --gate mise run check --goal fix the flaky test"
    assert_log "agents-pane --session $(hostname -s) --name fix-the-flaky-test --cwd $repo/.worktrees/fix-the-flaky-test --"
    assert_log "--child agents-worker"
    assert_log "action set-resurrect-command --pane-id terminal_9 --cwd $repo/.worktrees/fix-the-flaky-test -- agents-worker"
    run python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["run"]=="fix-the-flaky-test" and d["tab"]=="agents" and d["pane"]=="terminal_9"' \
        "$XDG_STATE_HOME/agents/workers/$id.json"
    assert_success
}

@test "a slug another pane already uses gets a numbered name" {
    panes_in_agents check-why-the-build
    run env PATH="$fake:$PATH" "$dispatch" --repo "$repo" \
        --goal "check why the build is slow" --accept "a short answer" --slug check-why-the-build
    assert_success
    assert_log "--name check-why-the-build-2 --cwd $repo --"
}

@test "a pane that cannot be opened rolls the worktree back" {
    run env PATH="$fake:$PATH" FAKE_PANE_FAIL=1 "$dispatch" --repo "$repo" \
        --goal "fix the flaky test" --accept "the suite passes" --gate "mise run check"
    assert_failure 2
    refute_log 'set-resurrect-command'
    assert_log "git -C $repo worktree remove --force $repo/.worktrees/fix-the-flaky-test"
    assert_log "git -C $repo branch -D smores/fix-the-flaky-test"
    run bash -c 'ls "$1"/agents/workers/*.json' _ "$XDG_STATE_HOME"
    assert_failure
}
