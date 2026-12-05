#!/usr/bin/env bats
# Mod+I toggles the Zellij inbox panel. The toggle is one call, so the helper
# only maximizes when the panel came up focused: a close hands the focus back to
# the session window and must leave it alone.
load helpers

setup() {
    helper=$dotfiles_root/home/.local/bin/zellij-inbox
    fake=$BATS_TEST_TMPDIR/bin
    mkdir -p "$fake"
    export CALLS=$BATS_TEST_TMPDIR/calls
    : >"$CALLS"
    # One line per call, so a split or reordered argument shows up.
    cat >"$fake/zellij" <<'EOF'
#!/bin/sh
printf 'zellij %s\n' "$*" >>"$CALLS"
exit 0
EOF
    cat >"$fake/umbriel" <<'EOF'
#!/bin/sh
printf 'umbriel %s\n' "$*" >>"$CALLS"
case $1 in
    focused-window) [ -n "${FAKE_FOCUSED:-}" ] && printf '%s\n' "$FAKE_FOCUSED" ;;
esac
exit 0
EOF
    cat >"$fake/aerospace" <<'EOF'
#!/bin/sh
printf 'aerospace %s\n' "$*" >>"$CALLS"
case $1 in
    list-windows) [ -n "${FAKE_FOCUSED:-}" ] && printf '%s\n' "$FAKE_FOCUSED" ;;
esac
exit 0
EOF
    chmod +x "$fake"/*
    export PATH=$fake:$PATH
    unset ZELLIJ_BIN
    # Umbriel's own listing: app id, title, geometry, tab separated; the focus
    # marker leads the app id.
    panel=$'*dev.zellij.Zellij\tsmorespro | .zj-panel | Zellij · Inbox\t[tile 703x906+10+44]'
    session=$'*dev.zellij.Zellij\tsmorespro | Yazi: Documents\t[tile 1420x906+10+44]'
}

@test "the helper is a valid POSIX script" {
    run sh -n "$helper"
    assert_success
}

@test "the toggle is one desktop-app request" {
    export FAKE_FOCUSED=$session
    run "$helper"
    assert_success
    run cat "$CALLS"
    assert_line --index 0 'zellij terminal --inbox'
}

@test "an opened panel is maximized" {
    export FAKE_FOCUSED=$panel
    run "$helper"
    assert_success
    run cat "$CALLS"
    assert_line 'umbriel msg window-set-primary-extent 1.0'
}

# The title is transient: the panel reports `Zellij` while it is still building,
# and the app id alone is shared with the session window.
@test "every panel title the app reports maximizes" {
    export FAKE_FOCUSED=$'*dev.zellij.Zellij\tsmorespro | Zellij\t[tile 703x906+10+44]'
    run "$helper"
    assert_success
    run cat "$CALLS"
    assert_line 'umbriel msg window-set-primary-extent 1.0'

    : >"$CALLS"
    export FAKE_FOCUSED=$'*dev.zellij.Zellij\tsmorespro | Inbox\t[tile 703x906+10+44]'
    run "$helper"
    assert_success
    run cat "$CALLS"
    assert_line 'umbriel msg window-set-primary-extent 1.0'
}

@test "the toggle that closes the panel does not maximize the session" {
    export FAKE_FOCUSED=$session
    run "$helper"
    assert_success
    run cat "$CALLS"
    refute_line 'umbriel msg window-set-primary-extent 1.0'
}

@test "another app carrying the title does not maximize" {
    export FAKE_FOCUSED=$'*waterfox\tZellij · Inbox\t[tile 1420x906+10+44]'
    run "$helper"
    assert_success
    run cat "$CALLS"
    refute_line 'umbriel msg window-set-primary-extent 1.0'
}

# macOS: AeroSpace has no extent, so the branch asks it for the focused window
# and expands it with its own fullscreen. The app reports the bundle name.
@test "AeroSpace takes the panel when Umbriel is absent" {
    rm "$fake/umbriel"
    # No umbriel on PATH at all, so the branch really is the macOS one.
    ln -s "$(command -v awk)" "$(command -v sleep)" "$fake/"
    export FAKE_FOCUSED='Zellij .zj-panel | Zellij · Inbox'
    run env PATH=$fake "$helper"
    assert_success
    run cat "$CALLS"
    assert_line 'aerospace fullscreen on --no-outer-gaps'
}

@test "AeroSpace matches a lowercase app name" {
    rm "$fake/umbriel"
    ln -s "$(command -v awk)" "$(command -v sleep)" "$fake/"
    export FAKE_FOCUSED='zellij .zj-panel | Zellij · Inbox'
    run env PATH=$fake "$helper"
    assert_success
    run cat "$CALLS"
    assert_line 'aerospace fullscreen on --no-outer-gaps'
}

@test "a missing zellij is an error, not a silent keybind" {
    run -127 env PATH=$fake ZELLIJ_BIN=/nonexistent/zellij HOME=/nonexistent "$helper"
    assert_failure 127
}
