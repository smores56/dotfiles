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
    export FAKE_AERO_WINDOWS=$BATS_TEST_TMPDIR/aero-windows
    export FAKE_AERO_FOCUSED=$BATS_TEST_TMPDIR/aero-focused
    printf '[]\n' > "$FAKE_WINDOWS"
    printf '[]\n' > "$FAKE_WORKSPACES"
    : > "$FAKE_WINDOWS_AFTER"
    : > "$FAKE_SESSIONS"
    : > "$FAKE_SWITCH_WINDOWS"
    : > "$FAKE_AERO_WINDOWS"
    : > "$FAKE_AERO_FOCUSED"

    cat > "$fake/zellij" <<'EOF'
#!/bin/sh
printf 'zellij' >> "$LOG"
for arg in "$@"; do printf ' %s' "$arg" >> "$LOG"; done
printf '\n' >> "$LOG"
case " $* " in
    *" list-sessions "*) [ -n "${FAKE_SESSIONS:-}" ] && cat "$FAKE_SESSIONS" ;;
    *" list-panes "*) printf 'terminal_0  terminal  zsh\n' ;;
    *" new-tab "*)
        [ -n "${FAKE_SWITCH_WINDOWS:-}" ] && [ -s "$FAKE_SWITCH_WINDOWS" ] \
            && cp "$FAKE_SWITCH_WINDOWS" "$FAKE_WINDOWS"
        printf '1\n'
        ;;
    *" terminal "*)
        [ -n "${FAKE_SPAWN_DELAY:-}" ] && sleep "$FAKE_SPAWN_DELAY"
        [ -n "${FAKE_WINDOWS_AFTER:-}" ] && cp "$FAKE_WINDOWS_AFTER" "$FAKE_WINDOWS"
        ;;
esac
exit 0
EOF
    cat > "$fake/niri" <<'EOF'
#!/bin/sh
printf 'niri' >> "$LOG"
for arg in "$@"; do printf ' %s' "$arg" >> "$LOG"; done
printf '\n' >> "$LOG"
if [ "$1" = msg ] && [ "$2" = --json ]; then
    case $3 in
        windows) cat "$FAKE_WINDOWS" ;;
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
    unset FAKE_UNAME FAKE_SPAWN_DELAY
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

@test "a wrong-session window switches from a hidden tab" {
    cat > "$FAKE_WINDOWS" <<'EOF'
[{"id":3,"app_id":"dev.zellij.Zellij","workspace_id":1,"title":"main | maki"}]
EOF
    cat > "$FAKE_SWITCH_WINDOWS" <<'EOF'
[{"id":3,"app_id":"dev.zellij.Zellij","workspace_id":1,"title":"agents | zsh"}]
EOF
    niri_workspace
    run "$helper" agents
    assert_success
    run grep -qF 'action new-tab --no-focus' "$LOG"
    assert_success
    assert_log 'zellij --session main action close-tab-by-id 1'
    refute_log 'zellij terminal'
    assert_log 'niri msg action focus-window --id 3'
}
