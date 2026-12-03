#!/usr/bin/env bats
# zellij-terminal summons the one window for a session: focus it on the
# current workspace, move it there, or spawn it; close the other Zellij window.
load helpers

setup() {
    helper=$dotfiles_root/home/.local/bin/zellij-terminal
    fake=$BATS_TEST_TMPDIR/bin
    mkdir -p "$fake" "$BATS_TEST_TMPDIR/home/.local/bin" "$BATS_TEST_TMPDIR/state"
    export LOG=$BATS_TEST_TMPDIR/log
    : > "$LOG"
    export HOME=$BATS_TEST_TMPDIR/home
    export XDG_STATE_HOME=$BATS_TEST_TMPDIR/state
    export FAKE_WINDOWS=$BATS_TEST_TMPDIR/windows.json
    export FAKE_WORKSPACES=$BATS_TEST_TMPDIR/workspaces.json
    export FAKE_WINDOWS_AFTER=$BATS_TEST_TMPDIR/after.json
    export FAKE_SESSIONS=$BATS_TEST_TMPDIR/sessions
    export FAKE_SWITCH_WINDOWS=$BATS_TEST_TMPDIR/switch.json
    export FAKE_SWITCH_CALLS=$BATS_TEST_TMPDIR/switch-calls
    export FAKE_RACE_WINDOWS=$BATS_TEST_TMPDIR/race.json
    export FAKE_CALLS=$BATS_TEST_TMPDIR/calls
    export FAKE_AERO_WINDOWS=$BATS_TEST_TMPDIR/aero-windows
    export FAKE_AERO_FOCUSED=$BATS_TEST_TMPDIR/aero-focused
    printf '[]\n' > "$FAKE_WINDOWS"
    printf '[]\n' > "$FAKE_WORKSPACES"
    : > "$FAKE_WINDOWS_AFTER"
    : > "$FAKE_SESSIONS"
    : > "$FAKE_SWITCH_WINDOWS"
    : > "$FAKE_SWITCH_CALLS"
    : > "$FAKE_RACE_WINDOWS"
    : > "$FAKE_CALLS"
    : > "$FAKE_AERO_WINDOWS"
    : > "$FAKE_AERO_FOCUSED"

    cat > "$fake/zellij" <<'EOF'
#!/bin/sh
# One write per line: the spawn poll runs niri while this fake appends, and
# separate appends interleave into lines no assertion can match.
line=zellij
for arg in "$@"; do line="$line $arg"; done
printf '%s\nzellij env %s %s\n' "$line" "${ZELLIJ_SESSION_NAME:-unset}" \
    "${ZELLIJ_PANE_ID:-unset}" >> "$LOG"
case " $* " in
    *" list-sessions "*) [ -n "${FAKE_SESSIONS:-}" ] && cat "$FAKE_SESSIONS" ;;
    *" list-panes "*) printf 'terminal_0  terminal  zsh\n' ;;
    *" list-clients "*)
        printf 'CLIENT_ID ZELLIJ_PANE_ID RUNNING_COMMAND\n1 terminal_0 zsh\n'
        ;;
    *" switch-session "*)
        [ -z "${FAKE_SWITCH_LATE:-}" ] && [ -s "$FAKE_SWITCH_WINDOWS" ] \
            && cp "$FAKE_SWITCH_WINDOWS" "$FAKE_WINDOWS"
        ;;    *" terminal "*)
        [ -n "${FAKE_SPAWN_DELAY:-}" ] && sleep "$FAKE_SPAWN_DELAY"
        [ -n "${FAKE_WINDOWS_AFTER:-}" ] && cp "$FAKE_WINDOWS_AFTER" "$FAKE_WINDOWS"
        ;;
esac
exit 0
EOF
    cat > "$fake/niri" <<'EOF'
#!/bin/sh
line=niri
for arg in "$@"; do line="$line $arg"; done
printf '%s\n' "$line" >> "$LOG"
if [ "$1" = msg ] && [ "$2" = --json ]; then
    case $3 in
        windows)
            if [ -n "${FAKE_RACE_WINDOWS:-}" ] && [ -s "$FAKE_RACE_WINDOWS" ]; then
                n=$(cat "$FAKE_CALLS" 2>/dev/null || printf 0)
                n=$((n + 1))
                printf '%s\n' "$n" > "$FAKE_CALLS"
                [ "$n" -ge 2 ] && cp "$FAKE_RACE_WINDOWS" "$FAKE_WINDOWS"
            fi
            if [ -n "${FAKE_SWITCH_LATE:-}" ] && [ -s "$FAKE_SWITCH_WINDOWS" ]; then
                n=$(cat "$FAKE_SWITCH_CALLS" 2>/dev/null || printf 0)
                n=$((n + 1))
                printf '%s\n' "$n" > "$FAKE_SWITCH_CALLS"
                [ "$n" -ge "$FAKE_SWITCH_LATE" ] && cp "$FAKE_SWITCH_WINDOWS" "$FAKE_WINDOWS"
            fi
            cat "$FAKE_WINDOWS"
            ;;
        workspaces) cat "$FAKE_WORKSPACES" ;;
    esac
fi
exit 0
EOF
    cat > "$fake/aerospace" <<'EOF'
#!/bin/sh
printf 'aerospace' >> "$LOG"
for arg in "$@"; do printf ' %s' "$arg" >> "$LOG"; done
printf '\n' >> "$LOG"
case $1 in
    list-windows)
        case " $* " in
            *" --monitor "* | *" --all "* | *" --workspace "* | *" --focused "*) ;;
            *)
                printf 'aerospace: a window filter is required\n' >&2
                exit 1
                ;;
        esac
        cat "$FAKE_AERO_WINDOWS"
        ;;
    list-workspaces) cat "$FAKE_AERO_FOCUSED" ;;
esac
exit 0
EOF
    cat > "$fake/uname" <<'EOF'
#!/bin/sh
printf '%s\n' "${FAKE_UNAME:-Linux}"
EOF
    chmod +x "$fake/zellij" "$fake/niri" "$fake/aerospace" "$fake/uname"
    export PATH=$fake:$PATH
    unset ZELLIJ_BIN ZELLIJ ZELLIJ_SESSION_NAME ZELLIJ_SESSION_ID ZELLIJ_PANE_ID
    unset FAKE_UNAME FAKE_SPAWN_DELAY FAKE_SWITCH_LATE
}

niri_workspace() {
    printf '[{"id":1,"idx":1,"is_focused":true}]\n' > "$FAKE_WORKSPACES"
}

assert_log() { run grep -qxF "$1" "$LOG"; assert_success; }
refute_log() { run grep -qF "$1" "$LOG"; assert_failure; }

@test "the helper is a valid POSIX script" {
    run sh -n "$helper"
    assert_success
}

@test "no window spawns the target session" {
    printf '[]\n' > "$FAKE_WINDOWS"
    cat > "$FAKE_WINDOWS_AFTER" <<'EOF'
[{"id":9,"app_id":"dev.zellij.Zellij","workspace_id":1,"title":"main | zsh"}]
EOF
    niri_workspace
    export FAKE_SPAWN_DELAY=0.3
    run "$helper" main
    assert_success
    assert_log 'zellij terminal -c main'
    assert_log 'niri msg action focus-window --id 9'
    refute_log 'close-window'
}

@test "a window on the current workspace is focused, not moved" {
    cat > "$FAKE_WINDOWS" <<'EOF'
[{"id":3,"app_id":"dev.zellij.Zellij","workspace_id":1,"title":"main | maki"}]
EOF
    niri_workspace
    run "$helper" main
    assert_success
    assert_log 'niri msg action focus-window --id 3'
    refute_log 'move-window-to-workspace'
    refute_log 'zellij terminal'
    refute_log 'close-window'
}

@test "a window on another workspace moves to the focused workspace" {
    cat > "$FAKE_WINDOWS" <<'EOF'
[{"id":3,"app_id":"dev.zellij.Zellij","workspace_id":2,"title":"main | maki"}]
EOF
    niri_workspace
    run "$helper" main
    assert_success
    assert_log 'niri msg action move-window-to-workspace --window-id 3 1'
    assert_log 'niri msg action focus-window --id 3'
}

@test "the other session's window is closed after the target is focused" {
    cat > "$FAKE_WINDOWS" <<'EOF'
[{"id":3,"app_id":"dev.zellij.Zellij","workspace_id":1,"title":"main | maki"},
 {"id":7,"app_id":"dev.zellij.Zellij","workspace_id":1,"title":"agents | zsh"}]
EOF
    niri_workspace
    run "$helper" main
    assert_success
    assert_log 'niri msg action focus-window --id 3'
    assert_log 'niri msg action close-window --id 7'
    refute_log 'close-window --id 3'
}

@test "an unknown Zellij session window is left alone" {
    cat > "$FAKE_WINDOWS" <<'EOF'
[{"id":3,"app_id":"dev.zellij.Zellij","workspace_id":1,"title":"main | maki"},
 {"id":9,"app_id":"dev.zellij.Zellij","workspace_id":1,"title":"remote | ssh"}]
EOF
    niri_workspace
    run "$helper" main
    assert_success
    refute_log 'close-window --id 9'
}

@test "agents focuses the orchestrator pane" {
    cat > "$FAKE_WINDOWS" <<'EOF'
[{"id":7,"app_id":"dev.zellij.Zellij","workspace_id":1,"title":"agents | zsh"}]
EOF
    niri_workspace
    mkdir -p "$XDG_STATE_HOME/agents-mcp"
    printf '0\n' > "$XDG_STATE_HOME/agents-mcp/orchestrator.pane"
    run "$helper" agents
    assert_success
    assert_log 'zellij --session agents action focus-pane-id terminal_0'
}

@test "a prefixed orchestrator pane id is used as-is" {
    cat > "$FAKE_WINDOWS" <<'EOF'
[{"id":7,"app_id":"dev.zellij.Zellij","workspace_id":1,"title":"agents | zsh"}]
EOF
    niri_workspace
    mkdir -p "$XDG_STATE_HOME/agents-mcp"
    printf 'terminal_0\n' > "$XDG_STATE_HOME/agents-mcp/orchestrator.pane"
    run "$helper" agents
    assert_success
    assert_log 'zellij --session agents action focus-pane-id terminal_0'
}

@test "agents with no session spawns the orchestrator and closes main" {
    cat > "$FAKE_WINDOWS" <<'EOF'
[{"id":3,"app_id":"dev.zellij.Zellij","workspace_id":1,"title":"main | maki"}]
EOF
    cat > "$FAKE_WINDOWS_AFTER" <<'EOF'
[{"id":3,"app_id":"dev.zellij.Zellij","workspace_id":1,"title":"main | maki"},
 {"id":7,"app_id":"dev.zellij.Zellij","workspace_id":1,"title":"agents | zsh"}]
EOF
    niri_workspace
    run "$helper" agents
    assert_success
    assert_log "zellij terminal -c agents -- $HOME/.local/bin/agents-orchestrator"
    assert_log 'niri msg action focus-window --id 7'
    assert_log 'niri msg action close-window --id 3'
}

@test "macOS focuses a window on the current workspace" {
    export FAKE_UNAME=Darwin
    printf '3\tprimary\tmain | maki\n' > "$FAKE_AERO_WINDOWS"
    printf 'primary\n' > "$FAKE_AERO_FOCUSED"
    run "$helper" main
    assert_success
    assert_log 'aerospace focus --window-id 3'
    refute_log 'move-node-to-workspace'
}

@test "macOS moves a window from another workspace" {
    export FAKE_UNAME=Darwin
    printf '3\tsecondary\tmain | maki\n' > "$FAKE_AERO_WINDOWS"
    printf 'primary\n' > "$FAKE_AERO_FOCUSED"
    run "$helper" main
    assert_success
    assert_log 'aerospace move-node-to-workspace --window-id 3 --focus-follows-window primary'
    assert_log 'aerospace focus --window-id 3'
}

@test "explicit terminal commands keep the -e contract" {
    run "$helper" main -e echo hi
    assert_success
    assert_log 'zellij terminal -c main -e echo hi'
}

@test "an existing session is attached without -c" {
    printf '[]\n' > "$FAKE_WINDOWS"
    printf 'main [Created 1m ago]\n' > "$FAKE_SESSIONS"
    cat > "$FAKE_WINDOWS_AFTER" <<'EOF'
[{"id":9,"app_id":"dev.zellij.Zellij","workspace_id":1,"title":"main | zsh"}]
EOF
    niri_workspace
    run "$helper" main
    assert_success
    assert_log 'zellij terminal main'
    refute_log 'zellij terminal -c main'
}

@test "a dead session is created instead of resurrected" {
    printf '[]\n' > "$FAKE_WINDOWS"
    printf 'main [Created 1m ago] (EXITED - attach to resurrect)\n' > "$FAKE_SESSIONS"
    cat > "$FAKE_WINDOWS_AFTER" <<'EOF'
[{"id":9,"app_id":"dev.zellij.Zellij","workspace_id":1,"title":"main | zsh"}]
EOF
    niri_workspace
    run "$helper" main
    assert_success
    assert_log 'zellij terminal -c main'
}

@test "a target window on the current workspace wins over one elsewhere" {
    cat > "$FAKE_WINDOWS" <<'EOF'
[{"id":3,"app_id":"dev.zellij.Zellij","workspace_id":2,"title":"main | one"},
 {"id":8,"app_id":"dev.zellij.Zellij","workspace_id":1,"title":"main | two"}]
EOF
    niri_workspace
    run "$helper" main
    assert_success
    assert_log 'niri msg action focus-window --id 8'
    assert_log 'niri msg action close-window --id 3'
    refute_log 'move-window-to-workspace'
}

@test "the current zellij: <session> window title is recognised" {
    cat > "$FAKE_WINDOWS" <<'EOF'
[{"id":3,"app_id":"dev.zellij.Zellij","workspace_id":1,"title":"zellij: main"},
 {"id":7,"app_id":"dev.zellij.Zellij","workspace_id":1,"title":"zellij: agents"}]
EOF
    niri_workspace
    run "$helper" main
    assert_success
    assert_log 'niri msg action focus-window --id 3'
    assert_log 'niri msg action close-window --id 7'
}

@test "a wrong-session window is switched in place by one direct CLI call" {
    cat > "$FAKE_WINDOWS" <<'EOF'
[{"id":3,"app_id":"dev.zellij.Zellij","workspace_id":1,"title":"main | maki"}]
EOF
    cat > "$FAKE_SWITCH_WINDOWS" <<'EOF'
[{"id":3,"app_id":"dev.zellij.Zellij","workspace_id":1,"title":"agents | zsh"}]
EOF
    niri_workspace
    run "$helper" agents
    assert_success
    # The switch is the helper's own exec now: no helper pane, no floating pane,
    # and no tab for a session's tab watcher to see.
    assert_log 'zellij --session main action switch-session agents'
    refute_log 'new-pane'
    refute_log '--floating'
    refute_log 'new-tab'
    refute_log 'close-tab-by-id'
    refute_log 'zellij terminal'
    assert_log 'niri msg action focus-window --id 3'
}

@test "a freshly attached client is switched without a keystroke" {
    # The patched server fans a clientless CLI switch out to the session's
    # attached clients, and the window moves a moment later: the helper confirms
    # it from the title instead of falling back to close+spawn. The title only
    # moves on the fourth window listing, so a poll has to find it late.
    cat > "$FAKE_WINDOWS" <<'EOF'
[{"id":3,"app_id":"dev.zellij.Zellij","workspace_id":1,"title":"main | maki"}]
EOF
    cat > "$FAKE_SWITCH_WINDOWS" <<'EOF'
[{"id":3,"app_id":"dev.zellij.Zellij","workspace_id":1,"title":"agents | zsh"}]
EOF
    niri_workspace
    export FAKE_SWITCH_LATE=4
    run "$helper" agents
    assert_success
    assert_log 'zellij --session main action switch-session agents'
    assert_log 'niri msg action focus-window --id 3'
    refute_log 'zellij terminal'
    refute_log 'close-window --id 3'
}

@test "a switch that never lands falls back to close and spawn" {
    cat > "$FAKE_WINDOWS" <<'EOF'
[{"id":3,"app_id":"dev.zellij.Zellij","workspace_id":1,"title":"main | maki"}]
EOF
    cat > "$FAKE_SWITCH_WINDOWS" <<'EOF'
[{"id":3,"app_id":"dev.zellij.Zellij","workspace_id":1,"title":"agents | zsh"}]
EOF
    cat > "$FAKE_WINDOWS_AFTER" <<'EOF'
[{"id":3,"app_id":"dev.zellij.Zellij","workspace_id":1,"title":"main | maki"},
 {"id":7,"app_id":"dev.zellij.Zellij","workspace_id":1,"title":"agents | zsh"}]
EOF
    niri_workspace
    export FAKE_SWITCH_LATE=99
    run "$helper" agents
    assert_success
    assert_log 'zellij --session main action switch-session agents'
    assert_log "zellij terminal -c agents -- $HOME/.local/bin/agents-orchestrator"
    assert_log 'niri msg action focus-window --id 7'
    assert_log 'niri msg action close-window --id 3'
}

@test "no switch runs when the window already sits in the desired session" {
    cat > "$FAKE_WINDOWS" <<'EOF'
[{"id":3,"app_id":"dev.zellij.Zellij","workspace_id":1,"title":"main | maki"}]
EOF
    cat > "$FAKE_RACE_WINDOWS" <<'EOF'
[{"id":3,"app_id":"dev.zellij.Zellij","workspace_id":1,"title":"agents | zsh"}]
EOF
    niri_workspace
    run "$helper" agents
    assert_success
    refute_log 'switch-session'
    refute_log 'new-pane'
    refute_log 'zellij terminal'
}

@test "a stale pane context does not steal the switch" {
    cat > "$FAKE_WINDOWS" <<'EOF'
[{"id":3,"app_id":"dev.zellij.Zellij","workspace_id":1,"title":"main | maki"}]
EOF
    cat > "$FAKE_SWITCH_WINDOWS" <<'EOF'
[{"id":3,"app_id":"dev.zellij.Zellij","workspace_id":1,"title":"agents | zsh"}]
EOF
    niri_workspace
    export ZELLIJ_SESSION_NAME=main ZELLIJ_PANE_ID=terminal_9
    run "$helper" agents
    assert_success
    # An inherited pane context would route the action back to its own session,
    # so the switch must carry the window's session explicitly.
    assert_log 'zellij env unset unset'
    assert_log 'zellij --session main action switch-session agents'
    refute_log 'switch-session main'
}
