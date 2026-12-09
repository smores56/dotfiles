#!/usr/bin/env bats
# agents-dispatch opens one stacked pane per worker in the orchestrator's tab
# through zellij itself and records the run the inbox collector takes over when
# the pane exits. A dispatch from another tab must not create an unwatched lane.
load helpers

assert_log() { run grep -qF -- "$1" "$LOG"; assert_success; }
refute_log() { run grep -qF -- "$1" "$LOG"; assert_failure; }
assert_brief_once() {
    count=$(grep -oF -- "$1" "$LOG" | wc -l)
    [ "$count" -eq 1 ] || { echo "expected exactly one brief occurrence, got $count: $1"; return 1; }
}

setup() {
    # A worker inherits MAKI_ORCHESTRATOR_SESSION from the caller, which would
    # silently select the progress-report branch in every case here. Clear it
    # so this suite tests the default, and the progress case sets it itself.
    unset MAKI_ORCHESTRATOR_SESSION
    dispatch=$dotfiles_root/common/.local/bin/agents-dispatch
    fake=$BATS_TEST_TMPDIR/bin
    repo=$BATS_TEST_TMPDIR/repo
    mkdir -p "$fake" "$repo"
    # The launcher resolves the repo, and macOS has /var under /private.
    repo=$(cd "$repo" && pwd -P)
    export LOG=$BATS_TEST_TMPDIR/log
    : > "$LOG"
    export XDG_STATE_HOME=$BATS_TEST_TMPDIR/state
    export PANES=$BATS_TEST_TMPDIR/panes
    export TABS=$BATS_TEST_TMPDIR/tabs
    # Two tabs, each with its own focused pane: 1 is active, 2 is not. The
    # inactive pane comes first so a naive first-match focus pick fails.
    printf '[{"tab_id": 1, "name": "main", "active": true}, {"tab_id": 2, "name": "other", "active": false}]\n' > "$TABS"
    printf '[{"id": 6, "is_plugin": false, "tab_id": 2, "exited": false, "is_held": false, "is_focused": true, "title": "other"}, {"id": 5, "is_plugin": false, "tab_id": 1, "exited": false, "is_held": false, "is_focused": true, "title": "maki"}]\n' > "$PANES"

    cat > "$fake/zellij" <<'FAKE'
#!/bin/sh
line=zellij
for arg in "$@"; do line="$line $arg"; done
printf '%s\n' "$line" >> "$LOG"
case " $* " in
    *" list-sessions "*) printf '%s\n' "${FAKE_SESSIONS:-main}" ;;
    *" list-tabs "*) cat "$TABS" ;;
    *" list-panes "*) cat "$PANES" ;;
    *" go-to-tab-by-id "*)
        target=
        prev=
        for arg in "$@"; do
            [ "$prev" = "go-to-tab-by-id" ] && target=$arg
            prev=$arg
        done
        python3 - "$TABS" "$target" <<'PY'
import json, sys
path, target = sys.argv[1], int(sys.argv[2])
tabs = json.load(open(path))
for tab in tabs:
    tab["active"] = tab["tab_id"] == target
json.dump(tabs, open(path, "w"))
PY
        ;;
    *" close-pane "*)
        printf 'close-pane-pane-id=[%s]\n' "${ZELLIJ_PANE_ID:-}" >> "$LOG"
        ;;
    *" new-pane "*)
        printf 'new-pane-pane-id=%s\n' "${ZELLIJ_PANE_ID:-}" >> "$LOG"
        [ "${FAKE_PANE_FAIL:-}" = "" ] || exit 1
        # The created pane is 9 on the active tab; the poll reads it back.
        if [ "${FAKE_NO_PANE:-}" = "" ]; then
            name=
            tab=1
            prev=
            for arg in "$@"; do
                [ "$prev" = "--name" ] && name=$arg
                [ "$prev" = "--tab-id" ] && tab=$arg
                prev=$arg
            done
            python3 - "$PANES" "$name" "$tab" <<'PY'
import json, sys
path, name, tab = sys.argv[1], sys.argv[2], int(sys.argv[3])
panes = json.load(open(path))
panes.append({"id": 9, "is_plugin": False, "tab_id": tab, "exited": False,
              "is_held": False, "is_focused": False, "title": name})
json.dump(panes, open(path, "w"))
PY
        fi
        if [ "${FAKE_PANE_BAD:-}" = "" ]; then
            printf 'terminal_9\n'
        else
            printf 'no-pane-id\n'
        fi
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
# Mirror the real start's one refusal this suite is about: a reused task id.
run=
task=
prev=
for arg in "$@"; do
    [ "$prev" = "--run" ] && run=$arg
    [ "$prev" = "--task" ] && task=$arg
    prev=$arg
done
case " $* " in
    *" start "*)
        dir="$XDG_STATE_HOME/agents/runs/$run/tasks/$task"
        if [ -f "$dir/task.toml" ]; then
            printf 'agents-run: task %s/%s already exists; an attempt needs its own --task id\n' \
                "$run" "$task" >&2
            exit 2
        fi
        mkdir -p "$dir"
        : > "$dir/task.toml"
        ;;
esac
printf '{"command":"%s/agents-run","args":["exec","--task-dir","%s/task"],"cwd":"%s","brief":"%s/task/brief.md"}\n' \
    "$FAKE_DIR" "$FAKE_DIR" "$PWD" "$FAKE_DIR"
FAKE
    chmod +x "$fake/zellij" "$fake/git" "$fake/agents-run"
    export FAKE_DIR=$BATS_TEST_TMPDIR/task
    mkdir -p "$FAKE_DIR"
}

# panes_named <name>...: add named terminals on the active tab to the pane
# table the dispatcher reads names from.
panes_named() {
    python3 - "$PANES" "$@" <<'PY'
import json, sys
path, names = sys.argv[1], sys.argv[2:]
panes = json.load(open(path))
panes += [{"id": n, "is_plugin": False, "tab_id": 1, "exited": False,
           "is_held": False, "is_focused": False, "title": name}
          for n, name in enumerate(names, 20)]
json.dump(panes, open(path, "w"))
PY
}

# drop_pane <title>: make the pane table look like that session's pane exited.
drop_pane() {
    python3 - "$PANES" "$1" <<'PY'
import json, sys
path, title = sys.argv[1], sys.argv[2]
panes = [pane for pane in json.load(open(path)) if pane.get("title") != title]
json.dump(panes, open(path, "w"))
PY
}

@test "the dispatcher parses" {
    run python3 -c 'import py_compile,sys; py_compile.compile(sys.argv[1], doraise=True)' "$dispatch"
    assert_success
}

@test "a paused factory refuses before creating a worktree or pane" {
    mkdir -p "$XDG_STATE_HOME/agents"
    : > "$XDG_STATE_HOME/agents/paused.json"
    run env PATH="$fake:$PATH" "$dispatch" --repo "$repo" \
        --goal "fix the flaky test" --accept "the suite passes" --gate "mise run check"
    assert_failure 2
    assert_output --partial "$XDG_STATE_HOME/agents/paused.json"
    assert_output --partial "factory is paused"
    refute_log 'git -C'
    refute_log 'agents-run start'
    refute_log 'action new-pane'
}

@test "an unknown session fails before creating a worktree or starting a run" {
    run env PATH="$fake:$PATH" FAKE_SESSIONS=$'live-one\nlive-two' "$dispatch" --repo "$repo" \
        --goal "fix the flaky test" --accept "the suite passes" --gate "mise run check" \
        --session not-a-session
    assert_failure 2
    assert_output --partial '"not-a-session"'
    assert_output --partial "live-one"
    assert_output --partial "live-two"
    refute_log 'git -C'
    refute_log 'agents-run start'
    refute_log 'action new-pane'
}

@test "an investigation opens a stacked pane with the brief and no run" {
    run env PATH="$fake:$PATH" "$dispatch" --repo "$repo" \
        --goal "check why the build is slow" --accept "a short answer"
    assert_success
    id=$(printf '%s\n' "$output" | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')
    assert_log "zellij --session main action new-pane --stacked --near-current-pane --name check-why-the-build --cwd $repo -- env MAKI_WORKER=check-why-the-build agents-worker $id"
    assert_log "action focus-pane-id terminal_5"
    refute_log "action focus-pane-id terminal_6"
    assert_log "action rename-pane -p terminal_9"
    run sh -c 'grep -qE "action rename-pane -p terminal_9 $" "$LOG"'
    assert_success
    run python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["run"] is None and d["task"] is None and d["tab"] == 1 and d["name"] == "check-why-the-build" and d["pane"] == "terminal_9"' \
        "$XDG_STATE_HOME/agents/workers/$id.json"
    assert_success
    refute_log 'git -C'
    refute_log 'agents-run start'
}

@test "a dispatch from another tab targets the orchestrator tab" {
    # The caller is looking at tab 2; the orchestrator's record names pane 5 in
    # tab 1. The worker must join tab 1, not the caller's tab.
    printf '[{"tab_id": 1, "name": "agents", "active": false}, {"tab_id": 2, "name": "mail", "active": true}]\n' > "$TABS"
    mkdir -p "$XDG_STATE_HOME/maki" "$XDG_STATE_HOME/agents/sessions"
    printf 'orch\n' > "$XDG_STATE_HOME/maki/orchestrator.id"
    printf '{"pane": "terminal_5", "zellij_session": "%s"}\n' "main" \
        > "$XDG_STATE_HOME/agents/sessions/orch.json"
    run env PATH="$fake:$PATH" "$dispatch" --repo "$repo" \
        --goal "check why the build is slow" --accept "a short answer"
    assert_success
    id=$(printf '%s\n' "$output" | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')
    assert_log "action go-to-tab-by-id 1"
    assert_log "action new-pane --stacked --tab-id 1 --name check-why-the-build --cwd $repo --"
    refute_log "action new-pane --stacked --near-current-pane"
    assert_log "action focus-pane-id terminal_6"
    run python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["tab"] == 1 and d["pane"] == "terminal_9"' \
        "$XDG_STATE_HOME/agents/workers/$id.json"
    assert_success
}

@test "without a recorded orchestrator pane the dispatch follows the caller" {
    # The id exists but no session record names a pane, so there is no tab to
    # target; the dispatcher must not guess one.
    mkdir -p "$XDG_STATE_HOME/maki"
    printf 'orch\n' > "$XDG_STATE_HOME/maki/orchestrator.id"
    run env PATH="$fake:$PATH" "$dispatch" --repo "$repo" \
        --goal "check why the build is slow" --accept "a short answer"
    assert_success
    assert_log "action new-pane --stacked --near-current-pane"
    refute_log "action new-pane --stacked --tab-id"
    refute_log "action go-to-tab-by-id"
}

@test "new-pane inherits the caller's pane id" {
    run env PATH="$fake:$PATH" ZELLIJ_PANE_ID=terminal_42 "$dispatch" --repo "$repo" \
        --goal "check why the build is slow" --accept "a short answer"
    assert_success
    assert_log "new-pane-pane-id=terminal_42"
}

@test "a targeted close strips the caller's pane id" {
    run env PATH="$fake:$PATH" ZELLIJ_PANE_ID=terminal_42 FAKE_NO_PANE=1 "$dispatch" --repo "$repo" \
        --goal "check why the build is slow" --accept "a short answer"
    assert_failure 2
    assert_log "new-pane-pane-id=terminal_42"
    assert_log 'close-pane-pane-id=[]'
}

@test "the brief asks for progress reports when an orchestrator session is set" {
    run env PATH="$fake:$PATH" MAKI_ORCHESTRATOR_SESSION=orch123 "$dispatch" --repo "$repo" \
        --goal "check why the build is slow" --accept "a short answer"
    assert_success
    assert_log "Progress: send_message session orch123 at each milestone"
    assert_log "env MAKI_ORCHESTRATOR_SESSION=orch123 MAKI_WORKER=check-why-the-build agents-worker"
}

@test "the brief stops before unapproved scope" {
    run env PATH="$fake:$PATH" "$dispatch" --repo "$repo" \
        --goal "check why the build is slow" --accept "a short answer"
    assert_success
    caution="Stop and report instead of implementing when the task needs changes to an upstream-installed binary's source (maki, zellij), a change outside the named repo, an unrequested surface, or any scope you are not confident the human approved. Prefer configuration or a Lua/plugin path over patching a shipped binary, and if no such path exists, say so and stop."
    assert_log "Stop and report instead of implementing"
    assert_brief_once "$caution"
}

@test "the brief omits progress reports without an orchestrator session" {
    run env PATH="$fake:$PATH" "$dispatch" --repo "$repo" \
        --goal "check why the build is slow" --accept "a short answer"
    assert_success
    refute_log "Progress:"
    refute_log "env MAKI_ORCHESTRATOR_SESSION="
}

@test "a feature gets a worktree and a run" {
    run env PATH="$fake:$PATH" "$dispatch" --repo "$repo" \
        --goal "fix the flaky test" --accept "the suite passes" --gate "mise run check"
    assert_success
    id=$(printf '%s\n' "$output" | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')
    slug=$(printf '%s\n' "$output" | python3 -c 'import json,sys; print(json.load(sys.stdin)["slug"])')
    assert_equal "$slug" "fix-the-flaky-test"
    assert_regex "$id" '^[1-9A-HJ-NP-Za-km-z]+$'
    assert_log "git -C $repo worktree add $repo/.worktrees/fix-the-flaky-test -b smores/fix-the-flaky-test HEAD"
    assert_log "agents-run start --run fix-the-flaky-test --task "
    assert_log "--repo $repo --worktree $repo/.worktrees/fix-the-flaky-test --gate mise run check --goal fix the flaky test --interactive"
    assert_log "zellij --session main action new-pane --stacked --near-current-pane --name fix-the-flaky-test --cwd $repo/.worktrees/fix-the-flaky-test --"
    assert_log "agents-worker "
    assert_log "fix the flaky test"
    assert_log "action focus-pane-id terminal_5"
    run python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["run"]=="fix-the-flaky-test" and d["task"]==sys.argv[2] and d["tab"]==1 and d["pane"]=="terminal_9"' \
        "$XDG_STATE_HOME/agents/workers/$id.json" "$id"
    assert_success
}

@test "a finished run does not block the slug, but a live run still refuses" {
    # A previous attempt that ended with a verdict, exactly as a collected
    # dispatch leaves it: the run is the slug, the task is the attempt.
    finished=$XDG_STATE_HOME/agents/runs/fix-the-flaky-test/tasks/fix-the-flaky-test
    mkdir -p "$finished"
    printf 'schema = 1\nrun = "fix-the-flaky-test"\ntask = "fix-the-flaky-test"\n' >"$finished/task.toml"
    printf 'green\n' >"$finished/status"
    printf '{"verdict":"green"}\n' >"$finished/verdict.json"

    run env PATH="$fake:$PATH" "$dispatch" --repo "$repo" \
        --goal "fix the flaky test" --accept "the suite passes" --gate "mise run check"
    assert_success
    id=$(printf '%s\n' "$output" | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')
    task=$(sed -n 's/^agents-run start --run fix-the-flaky-test --task \([^ ]*\) .*/\1/p' "$LOG")
    [ "$task" != "fix-the-flaky-test" ]
    assert_regex "$task" '^[1-9A-HJ-NP-Za-km-z]+$'
    [ -f "$XDG_STATE_HOME/agents/runs/fix-the-flaky-test/tasks/$task/task.toml" ]
    # The ended attempt's state is untouched.
    assert_equal "$(cat "$finished/status")" green
    assert_equal "$(cat "$finished/verdict.json")" '{"verdict":"green"}'
    run python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["run"]=="fix-the-flaky-test" and d["task"]==sys.argv[2]' \
        "$XDG_STATE_HOME/agents/workers/$id.json" "$task"
    assert_success

    # The pane this dispatch just opened owns the slug, so a live run refuses.
    run env PATH="$fake:$PATH" "$dispatch" --repo "$repo" \
        --goal "fix the flaky test" --accept "the suite passes" --gate "mise run check"
    assert_failure 2
    assert_output --partial 'already owned by live session'
    [ "$(grep -c 'agents-run start' "$LOG")" -eq 1 ]
}

@test "a live pane already using the slug refuses the dispatch, naming both ids" {
    panes_named check-why-the-build
    run env PATH="$fake:$PATH" "$dispatch" --repo "$repo" \
        --goal "check why the build is slow" --accept "a short answer" --slug check-why-the-build
    assert_failure 2
    assert_output --partial '"check-why-the-build"'
    assert_output --partial '"terminal_20"'
    new=$(printf '%s\n' "$output" | sed -n 's/.*refusing new session "\([^"]*\)".*/\1/p')
    assert_regex "$new" '^[1-9A-HJ-NP-Za-km-z]+$'
    refute_log "action new-pane"
    refute_log "action focus-pane-id"
    run bash -c 'ls "$1"/agents/workers/*.json' _ "$XDG_STATE_HOME"
    assert_failure
}

@test "a pane that cannot be opened rolls the worktree back" {
    run env PATH="$fake:$PATH" FAKE_PANE_FAIL=1 "$dispatch" --repo "$repo" \
        --goal "fix the flaky test" --accept "the suite passes" --gate "mise run check"
    assert_failure 2
    refute_log 'close-pane'
    assert_log "git -C $repo worktree remove --force $repo/.worktrees/fix-the-flaky-test"
    assert_log "git -C $repo branch -D smores/fix-the-flaky-test"
    run bash -c 'ls "$1"/agents/workers/*.json' _ "$XDG_STATE_HOME"
    assert_failure
}

@test "a pane that never shows up is closed and the worktree rolled back" {
    run env PATH="$fake:$PATH" FAKE_NO_PANE=1 "$dispatch" --repo "$repo" \
        --goal "fix the flaky test" --accept "the suite passes" --gate "mise run check"
    assert_failure 2
    assert_log "action close-pane --pane-id terminal_9"
    refute_log "action rename-pane"
    assert_log "action focus-pane-id terminal_5"
    assert_log "git -C $repo worktree remove --force $repo/.worktrees/fix-the-flaky-test"
    assert_log "git -C $repo branch -D smores/fix-the-flaky-test"
    run bash -c 'ls "$1"/agents/workers/*.json' _ "$XDG_STATE_HOME"
    assert_failure
}

@test "a pane id that cannot be read is closed and the worktree rolled back" {
    run env PATH="$fake:$PATH" FAKE_PANE_BAD=1 "$dispatch" --repo "$repo" \
        --goal "fix the flaky test" --accept "the suite passes" --gate "mise run check"
    assert_failure 2
    assert_output --partial "not live"
    refute_output --partial "no-pane-id"
    assert_log "action close-pane --pane-id terminal_9"
    refute_log "action rename-pane"
    assert_log "git -C $repo worktree remove --force $repo/.worktrees/fix-the-flaky-test"
    run bash -c 'ls "$1"/agents/workers/*.json' _ "$XDG_STATE_HOME"
    assert_failure
}

@test "a dispatched session id is base58 and the slug is the readable name" {
    run env PATH="$fake:$PATH" "$dispatch" --repo "$repo" \
        --goal "fix the flaky test" --accept "the suite passes" --gate "mise run check"
    assert_success
    id=$(printf '%s\n' "$output" | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')
    slug=$(printf '%s\n' "$output" | python3 -c 'import json,sys; print(json.load(sys.stdin)["slug"])')
    assert_equal "$slug" "fix-the-flaky-test"
    assert_regex "$id" '^[1-9A-HJ-NP-Za-km-z]+$'
    assert_log "agents-worker $id"
    assert_log "action new-pane --stacked --near-current-pane --name fix-the-flaky-test --cwd $repo/.worktrees/fix-the-flaky-test --"
    run python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); e=d["fix-the-flaky-test"]; assert e["id"]!="fix-the-flaky-test" and e["pane"]=="terminal_9" and isinstance(e["created"],int)' \
        "$XDG_STATE_HOME/agents/sid-map.json"
    assert_success
    run python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["run"]=="fix-the-flaky-test" and d["task"]==sys.argv[2] and d["name"]=="fix-the-flaky-test"' \
        "$XDG_STATE_HOME/agents/workers/$id.json" "$id"
    assert_success
}

@test "a live slug is refused, naming both ids, and creates nothing" {
    run env PATH="$fake:$PATH" "$dispatch" --repo "$repo" \
        --goal "check the build" --accept "a short answer" --slug same-slug \
        --gate "mise run check"
    assert_success
    first=$(printf '%s\n' "$output" | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')
    run env PATH="$fake:$PATH" "$dispatch" --repo "$repo" \
        --goal "check the build" --accept "a short answer" --slug same-slug \
        --gate "mise run check"
    assert_failure 2
    assert_output --partial '"same-slug"'
    assert_output --partial "\"$first\""
    new=$(printf '%s\n' "$output" | sed -n 's/.*refusing new session "\([^"]*\)".*/\1/p')
    assert_regex "$new" '^[1-9A-HJ-NP-Za-km-z]+$'
    [ "$new" != "$first" ]
    [ "$(grep -c 'action new-pane' "$LOG")" -eq 1 ]
    [ "$(grep -c 'worktree add' "$LOG")" -eq 1 ]
    [ "$(grep -c 'agents-run start' "$LOG")" -eq 1 ]
    run python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert list(d)==["same-slug"] and d["same-slug"]["id"]==sys.argv[2]' \
        "$XDG_STATE_HOME/agents/sid-map.json" "$first"
    assert_success
    [ -f "$XDG_STATE_HOME/agents/workers/$first.json" ]
    [ "$(ls "$XDG_STATE_HOME"/agents/workers/*.json | wc -l)" -eq 1 ]
}

@test "a stale slug is pruned and reused" {
    run env PATH="$fake:$PATH" "$dispatch" --repo "$repo" \
        --goal "check the build" --accept "a short answer" --slug same-slug
    assert_success
    first=$(printf '%s\n' "$output" | python3 -c 'import json,sys; print(json.load(sys.stdin)["slug"])')
    assert_equal "$first" "same-slug"
    drop_pane same-slug
    run env PATH="$fake:$PATH" "$dispatch" --repo "$repo" \
        --goal "check the build" --accept "a short answer" --slug same-slug
    assert_success
    second=$(printf '%s\n' "$output" | python3 -c 'import json,sys; print(json.load(sys.stdin)["slug"])')
    assert_equal "$second" "same-slug"
    run python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert set(d)=={"same-slug"} and d["same-slug"]["id"]!="same-slug"' \
        "$XDG_STATE_HOME/agents/sid-map.json"
    assert_success
}

# The loader is explicit because the dispatcher has no .py suffix; importing
# it lets these cases exercise the sid-map helpers directly.
@test "two records written against stale live sets both survive" {
    run python3 - "$dispatch" "$BATS_TEST_TMPDIR/sid-state" <<'PY'
import importlib.machinery, importlib.util, json, sys
from pathlib import Path
path, state = sys.argv[1], Path(sys.argv[2])
sys.path.insert(0, str(Path(path).parent))
loader = importlib.machinery.SourceFileLoader("agents_dispatch", path)
spec = importlib.util.spec_from_loader("agents_dispatch", loader)
module = importlib.util.module_from_spec(spec)
loader.exec_module(module)
module.SID_MAP = state / "sid-map.json"
module.SID_LOCK = state / "sid-map.lock"
# The snapshot predates both panes this process is about to record.
stale = {"terminal_5"}
module.record_sid_map(stale, "design-deploy", "terminal_49", "7YThgUkeM91b67yiVPMThc")
module.record_sid_map(stale, "fix-build", "terminal_50", "6QxPm2vN8rT1sK4dCwZaHo")
entries = json.loads(module.SID_MAP.read_text(encoding="utf-8"))
assert set(entries) == {"design-deploy", "fix-build"}, entries
PY
    assert_success
}

@test "a fresh read prunes a record whose pane is gone" {
    run python3 - "$dispatch" "$BATS_TEST_TMPDIR/sid-state" <<'PY'
import importlib.machinery, importlib.util, inspect, json, sys
from pathlib import Path
path, state = sys.argv[1], Path(sys.argv[2])
sys.path.insert(0, str(Path(path).parent))
loader = importlib.machinery.SourceFileLoader("agents_dispatch", path)
spec = importlib.util.spec_from_loader("agents_dispatch", loader)
module = importlib.util.module_from_spec(spec)
loader.exec_module(module)
module.SID_MAP = state / "sid-map.json"
module.SID_LOCK = state / "sid-map.lock"
module.record_sid_map(None, "dead", "terminal_1", "idDead")
module.record_sid_map(None, "live", "terminal_2", "idLive")
# Only terminal_2 is live, so a snapshot that still names terminal_1 is stale.
module.agents_zellij.cli_panes = lambda session: [
    {"id": 2, "is_plugin": False, "exited": False, "is_held": False,
     "title": "live"},
]
if list(inspect.signature(module.read_sid_map).parameters) == ["live"]:
    # Old shape: the caller's stale set must not keep the dead record alive.
    kept = module.read_sid_map({"terminal_1", "terminal_2"})
else:
    kept = module.read_sid_map("session")
assert set(kept) == {"live"}, kept
entries = json.loads(module.SID_MAP.read_text(encoding="utf-8"))
assert set(entries) == {"live"}, entries
PY
    assert_success
}
