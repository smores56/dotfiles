#!/usr/bin/env bats
# zellij-terminal summons the machine's session window: focus it on the current
# workspace, move it there, or spawn it, and keep exactly one window.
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
# One write per line: the spawn poll reads listings while this fake appends, and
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
    # The CLI unwraps the socket reply, so a query prints its bare payload;
    # the argv is logged verbatim, so an assertion pins the call.
    cat > "$fake/umbriel" <<'EOF'
#!/bin/sh
line=umbriel
for arg in "$@"; do line="$line $arg"; done
printf '%s\n' "$line" >> "$LOG"
case " $* " in
    *" windows --json "*)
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
    *" workspaces --json "*) cat "$FAKE_WORKSPACES" ;;
    *" msg window-focus "* | *" msg window-close "* \
        | *" msg window-move-to-workspace-silent "*) printf '{"ok":null}\n' ;;
    *)
        printf 'umbriel: unsupported call %s\n' "$*" >&2
        exit 1
        ;;
esac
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
    # main is the operator's name for the host session, so the helper resolves
    # it through the machine's hostname: pin one for the suite.
    cat > "$fake/hostname" <<'EOF'
#!/bin/sh
[ "${1-}" = "-s" ] || exit 2
printf '%s\n' testhost
EOF
    cat > "$fake/scutil" <<'EOF'
#!/bin/sh
[ "${1-}" = "--get" ] && [ "${2-}" = "LocalHostName" ] || exit 2
printf '%s\n' testhost
EOF
    chmod +x "$fake/zellij" "$fake/umbriel" "$fake/aerospace" "$fake/uname" \
        "$fake/hostname" "$fake/scutil"
    export PATH=$fake:$PATH
    unset ZELLIJ_BIN ZELLIJ ZELLIJ_SESSION_NAME ZELLIJ_SESSION_ID ZELLIJ_PANE_ID
    unset FAKE_UNAME FAKE_SPAWN_DELAY FAKE_SWITCH_LATE
}

# window ID WORKSPACE TITLE: one Zellij window as umbriel reports it.
window() {
    printf '{"id":"%s","app_id":"dev.zellij.Zellij","workspace":"%s",' "$1" "$2"
    printf '"output":"DP-1","title":"%s","focused":false,"active":true,"floating":false}' "$3"
}

# windows [WINDOW...]: the listing umbriel windows --json prints.
windows() {
    printf '['
    sep=
    for window; do
        printf '%s%s' "$sep" "$window"
        sep=,
    done
    printf ']\n'
}

# The focused workspace: a named one is addressed by name, so its id and output
# matter only for matching the windows that sit on it.
umbriel_workspace() {
    printf '[{"id":"ws-1","name":"primary","named":true,"index":1,' > "$FAKE_WORKSPACES"
    printf '"output":"DP-1","active":true,"focused":true,"previous":false}]\n' >> "$FAKE_WORKSPACES"
}

unnamed_workspace() {
    printf '[{"id":"ws-2","name":null,"named":false,"index":2,' > "$FAKE_WORKSPACES"
    printf '"output":"DP-1","active":true,"focused":true,"previous":false}]\n' >> "$FAKE_WORKSPACES"
}

assert_log() { run grep -qxF "$1" "$LOG"; assert_success; }
refute_log() { run grep -qF "$1" "$LOG"; assert_failure; }

@test "the helper is a valid POSIX script" {
    run sh -n "$helper"
    assert_success
}

@test "no window spawns the host session for main" {
    windows > "$FAKE_WINDOWS"
    windows "$(window win-9 ws-1 'testhost | zsh')" > "$FAKE_WINDOWS_AFTER"
    umbriel_workspace
    export FAKE_SPAWN_DELAY=0.3
    run "$helper" main
    assert_success
    assert_log 'zellij terminal -c testhost'
    assert_log 'umbriel msg window-focus win-9'
    refute_log 'window-close'
}

@test "a window on the current workspace is focused, not moved" {
    windows "$(window win-3 ws-1 'testhost | maki')" > "$FAKE_WINDOWS"
    umbriel_workspace
    run "$helper" main
    assert_success
    assert_log 'umbriel msg window-focus win-3'
    refute_log 'window-move-to-workspace-silent'
    refute_log 'zellij terminal'
    refute_log 'window-close'
}

@test "a window on another workspace moves to the focused workspace" {
    windows "$(window win-3 ws-2 'testhost | maki')" > "$FAKE_WINDOWS"
    umbriel_workspace
    run "$helper" main
    assert_success
    assert_log 'umbriel msg window-focus win-3'
    assert_log 'umbriel msg window-move-to-workspace-silent primary --output DP-1'
    # The move acts on the focused window, so the focus has to come first.
    focus_line=$(grep -nxF 'umbriel msg window-focus win-3' "$LOG" | head -1 | cut -d: -f1)
    move_line=$(grep -nxF 'umbriel msg window-move-to-workspace-silent primary --output DP-1' "$LOG" | cut -d: -f1)
    assert [ "$focus_line" -lt "$move_line" ]
}

# A scratchpad window reports no workspace, so it is never mistaken for one
# already on the focused workspace: it is pulled onto it.
@test "a scratchpad window is pulled onto the focused workspace" {
    windows "$(window win-5 '' 'testhost | maki')" > "$FAKE_WINDOWS"
    umbriel_workspace
    run "$helper" main
    assert_success
    assert_log 'umbriel msg window-focus win-5'
    assert_log 'umbriel msg window-move-to-workspace-silent primary --output DP-1'
}

# An unnamed workspace has no name to select it by: the index and the output it
# sits on are what addresses it.
@test "an unnamed workspace is addressed by index and output" {
    windows "$(window win-3 ws-1 'testhost | maki')" > "$FAKE_WINDOWS"
    unnamed_workspace
    run "$helper" main
    assert_success
    assert_log 'umbriel msg window-move-to-workspace-silent 2 --output DP-1'
    assert_log 'umbriel msg window-focus win-3'
}

@test "an unknown Zellij session window is left alone" {
    windows "$(window win-3 ws-1 'testhost | maki')" \
        "$(window win-9 ws-1 'remote | ssh')" > "$FAKE_WINDOWS"
    umbriel_workspace
    run "$helper" main
    assert_success
    refute_log 'window-close win-9'
}

@test "macOS focuses a window on the current workspace" {
    export FAKE_UNAME=Darwin
    printf '3\tprimary\ttesthost | maki\n' > "$FAKE_AERO_WINDOWS"
    printf 'primary\n' > "$FAKE_AERO_FOCUSED"
    run "$helper" main
    assert_success
    assert_log 'aerospace focus --window-id 3'
    refute_log 'move-node-to-workspace'
}

@test "macOS moves a window from another workspace" {
    export FAKE_UNAME=Darwin
    printf '3\tsecondary\ttesthost | maki\n' > "$FAKE_AERO_WINDOWS"
    printf 'primary\n' > "$FAKE_AERO_FOCUSED"
    run "$helper" main
    assert_success
    assert_log 'aerospace move-node-to-workspace --window-id 3 --focus-follows-window primary'
    assert_log 'aerospace focus --window-id 3'
}

@test "explicit terminal commands keep the -e contract" {
    run "$helper" main -e echo hi
    assert_success
    assert_log 'zellij terminal -c testhost -e echo hi'
}

@test "an existing host session is attached without -c" {
    windows > "$FAKE_WINDOWS"
    printf 'testhost [Created 1m ago]\n' > "$FAKE_SESSIONS"
    windows "$(window win-9 ws-1 'testhost | zsh')" > "$FAKE_WINDOWS_AFTER"
    umbriel_workspace
    run "$helper" main
    assert_success
    assert_log 'zellij terminal testhost'
    refute_log 'zellij terminal -c testhost'
}

@test "a dead session is created instead of resurrected" {
    windows > "$FAKE_WINDOWS"
    printf 'testhost [Created 1m ago] (EXITED - attach to resurrect)\n' > "$FAKE_SESSIONS"
    windows "$(window win-9 ws-1 'testhost | zsh')" > "$FAKE_WINDOWS_AFTER"
    umbriel_workspace
    run "$helper" main
    assert_success
    assert_log 'zellij terminal -c testhost'
}

@test "a target window on the current workspace wins over one elsewhere" {
    windows "$(window win-3 ws-2 'testhost | one')" \
        "$(window win-8 ws-1 'testhost | two')" > "$FAKE_WINDOWS"
    umbriel_workspace
    run "$helper" main
    assert_success
    assert_log 'umbriel msg window-focus win-8'
    assert_log 'umbriel msg window-close win-3'
    refute_log 'window-move-to-workspace-silent'
}

@test "a stale pane context does not leak into the spawn" {
    windows > "$FAKE_WINDOWS"
    windows "$(window win-9 ws-1 'testhost | zsh')" > "$FAKE_WINDOWS_AFTER"
    umbriel_workspace
    export ZELLIJ_SESSION_NAME=testhost ZELLIJ_PANE_ID=terminal_9
    run "$helper" main
    assert_success
    assert_log 'zellij env unset unset'
    assert_log 'zellij terminal -c testhost'
}

@test "a second target is refused" {
    run "$helper" agents
    assert_failure 2
    assert_output --partial "usage: zellij-terminal [main]"
}

@test "a zellij: <session> title is recognised" {
    windows "$(window win-3 ws-1 'zellij: testhost')" > "$FAKE_WINDOWS"
    umbriel_workspace
    run "$helper" main
    assert_success
    assert_log 'umbriel msg window-focus win-3'
    refute_log 'zellij terminal'
}

@test "a spawn keeps one window" {
    windows > "$FAKE_WINDOWS"
    windows "$(window win-9 ws-1 'testhost | zsh')" \
        "$(window win-3 ws-1 'testhost | zsh')" > "$FAKE_WINDOWS_AFTER"
    umbriel_workspace
    run "$helper" main
    assert_success
    assert_log 'zellij terminal -c testhost'
    assert_log 'umbriel msg window-focus win-9'
    assert_log 'umbriel msg window-close win-3'
}
