#!/usr/bin/env bats
# agents-dispatch opens one tab, pins the launcher as its resurrect command, and
# records the run the panel collects.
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
    export ZELLIJ_TAB=$BATS_TEST_TMPDIR/tab
    : > "$ZELLIJ_TAB"

    cat > "$fake/zellij" <<'FAKE'
#!/bin/sh
line=zellij
for arg in "$@"; do line="$line $arg"; done
printf '%s\n' "$line" >> "$LOG"
case " $* " in
    *" new-tab "*) : ;;
esac
case " $* " in
    *" new-tab "*)
        prev=
        for arg in "$@"; do
            [ "$prev" = "--name" ] && printf '%s\n' "$arg" > "$ZELLIJ_TAB"
            prev=$arg
        done
        ;;
    *" list-panes "*)
        printf '[{"id":7,"is_plugin":false,"tab_name":"%s"}]\n' "$(cat "$ZELLIJ_TAB")"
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

@test "the dispatcher parses" {
    run python3 -c 'import py_compile,sys; py_compile.compile(sys.argv[1], doraise=True)' "$dispatch"
    assert_success
}

@test "an investigation opens a tab with the brief and no run" {
    run env PATH="$fake:$PATH" "$dispatch" --repo "$repo" \
        --goal "check why the build is slow" --accept "a short answer"
    assert_success
    id=$(printf '%s\n' "$output" | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')
    assert_log "zellij --session $(hostname -s) action new-tab --name check-why-the-build --cwd $repo -- agents-worker"
    run test -f "$XDG_STATE_HOME/agents/workers/$id.json"
    assert_success
    run python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["run"] is None and d["tab"] == "check-why-the-build"' \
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
    assert_log "zellij --session $(hostname -s) action new-tab --name fix-the-flaky-test"
    assert_log "--child agents-worker"
    assert_log "action set-resurrect-command --pane-id 7 --cwd $repo/.worktrees/fix-the-flaky-test -- agents-worker"
    run python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["run"]=="fix-the-flaky-test" and d["pane"]=="7"' \
        "$XDG_STATE_HOME/agents/workers/$id.json"
    assert_success
}
