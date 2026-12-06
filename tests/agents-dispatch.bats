#!/usr/bin/env bats
# agents-dispatch opens one stacked pane per worker in the caller's tab through
# zellij itself, pins the launcher as its resurrect command, and records the run
# the inbox collector takes over when the pane exits.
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
    # The pane the fake opens is 9, in the caller's tab, 12; pane 5 holds focus.
    printf '[{"id": 5, "is_plugin": false, "tab_id": 12, "exited": false, "is_held": false, "is_focused": true, "title": "maki"}, {"id": 9, "is_plugin": false, "tab_id": 12, "exited": false, "is_held": false, "is_focused": false, "title": "agents-worker"}]\n' > "$PANES"

    cat > "$fake/zellij" <<'FAKE'
#!/bin/sh
line=zellij
for arg in "$@"; do line="$line $arg"; done
printf '%s\n' "$line" >> "$LOG"
case " $* " in
    *" list-panes "*) cat "$PANES" ;;
    *" new-pane "*)
        [ "${FAKE_PANE_FAIL:-}" = "" ] || exit 1
        printf '%s\n' "${FAKE_PANE:-terminal_9}"
        ;;
esac
exit 0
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
    chmod +x "$fake/zellij" "$fake/git" "$fake/agents-run"
    export FAKE_DIR=$BATS_TEST_TMPDIR/task
    mkdir -p "$FAKE_DIR"
}

# panes_named <name>...: the pane table the dispatcher reads names from. The
# fake new-pane always creates pane 9 in tab 12; existing panes start at 20.
panes_named() {
    python3 - "$PANES" "$@" <<'PY'
import json, sys
path, names = sys.argv[1], sys.argv[2:]
panes = [{"id": 5, "is_plugin": False, "tab_id": 12, "exited": False, "is_held": False, "is_focused": True, "title": "maki"}, {"id": 9, "is_plugin": False, "tab_id": 12, "exited": False, "is_held": False, "is_focused": False, "title": "agents-worker"}]
panes += [{"id": n, "is_plugin": False, "tab_id": 12, "exited": False, "is_held": False, "is_focused": False, "title": name}
          for n, name in enumerate(names, 20)]
json.dump(panes, open(path, "w"))
PY
}

@test "the dispatcher parses" {
    run python3 -c 'import py_compile,sys; py_compile.compile(sys.argv[1], doraise=True)' "$dispatch"
    assert_success
}

@test "an investigation opens a stacked pane with the brief and no run" {
    run env PATH="$fake:$PATH" "$dispatch" --repo "$repo" \
        --goal "check why the build is slow" --accept "a short answer"
    assert_success
    id=$(printf '%s\n' "$output" | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')
    assert_log "zellij --session $(hostname -s) action new-pane --stacked --name check-why-the-build --cwd $repo -- agents-worker $id"
    assert_log "action focus-pane-id terminal_5"
    run python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["run"] is None and d["task"] is None and d["tab"] == 12 and d["name"] == "check-why-the-build" and d["pane"] == "terminal_9"' \
        "$XDG_STATE_HOME/agents/workers/$id.json"
    assert_success
    refute_log 'git -C'
    refute_log 'agents-run start'
}

@test "the brief asks for progress reports when an orchestrator session is set" {
    run env PATH="$fake:$PATH" MAKI_ORCHESTRATOR_SESSION=orch123 "$dispatch" --repo "$repo" \
        --goal "check why the build is slow" --accept "a short answer"
    assert_success
    assert_log "Progress: send_message session orch123 at each milestone"
}

@test "the brief omits progress reports without an orchestrator session" {
    run env PATH="$fake:$PATH" "$dispatch" --repo "$repo" \
        --goal "check why the build is slow" --accept "a short answer"
    assert_success
    refute_log "Progress:"
}

@test "a feature gets a worktree, a run, and a pinned resurrect command" {
    run env PATH="$fake:$PATH" "$dispatch" --repo "$repo" \
        --goal "fix the flaky test" --accept "the suite passes" --gate "mise run check"
    assert_success
    id=$(printf '%s\n' "$output" | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')
    assert_log "git -C $repo worktree add $repo/.worktrees/fix-the-flaky-test -b smores/fix-the-flaky-test HEAD"
    assert_log "agents-run start --run fix-the-flaky-test --task "
    assert_log "--repo $repo --worktree $repo/.worktrees/fix-the-flaky-test --gate mise run check --goal fix the flaky test --interactive"
    assert_log "zellij --session $(hostname -s) action new-pane --stacked --name fix-the-flaky-test --cwd $repo/.worktrees/fix-the-flaky-test --"
    assert_log "agents-worker "
    assert_log "fix the flaky test"
    assert_log "action set-resurrect-command --pane-id terminal_9 --cwd $repo/.worktrees/fix-the-flaky-test -- agents-worker"
    assert_log "action focus-pane-id terminal_5"
    run python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["run"]=="fix-the-flaky-test" and d["task"]=="'$id'" and d["tab"]==12 and d["pane"]=="terminal_9"' \
        "$XDG_STATE_HOME/agents/workers/$id.json"
    assert_success
}

@test "a slug another pane already uses gets a numbered name" {
    panes_named check-why-the-build
    run env PATH="$fake:$PATH" "$dispatch" --repo "$repo" \
        --goal "check why the build is slow" --accept "a short answer" --slug check-why-the-build
    assert_success
    assert_log "action new-pane --stacked --name check-why-the-build-2 --cwd $repo --"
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

@test "a pane that never shows up rolls the worktree back" {
    printf '[]\n' > "$PANES"
    run env PATH="$fake:$PATH" "$dispatch" --repo "$repo" \
        --goal "fix the flaky test" --accept "the suite passes" --gate "mise run check"
    assert_failure 2
    assert_log "git -C $repo worktree remove --force $repo/.worktrees/fix-the-flaky-test"
    run bash -c 'ls "$1"/agents/workers/*.json' _ "$XDG_STATE_HOME"
    assert_failure
}
