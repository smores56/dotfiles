#!/usr/bin/env bats
# umbriel-run-or-raise focuses the app's first window through Umbriel, or
# launches its desktop entry when no window is open. With no argument it uses
# the current https handler, so Mod+B follows xdg-settings.
load helpers

setup() {
    helper=$dotfiles_root/desktop-linux/.local/bin/umbriel-run-or-raise
    fake=$BATS_TEST_TMPDIR/bin
    mkdir -p "$fake" "$BATS_TEST_TMPDIR/home/.local/share/applications" \
        "$BATS_TEST_TMPDIR/share/applications"
    export CALLS=$BATS_TEST_TMPDIR/calls
    : >"$CALLS"
    export HOME=$BATS_TEST_TMPDIR/home
    export XDG_DATA_HOME=$HOME/.local/share
    export XDG_DATA_DIRS=$BATS_TEST_TMPDIR/share
    export JQ_BIN=/usr/bin/jq
    export FAKE_WINDOWS='[]'
    export FAKE_BROWSER_DESKTOP=waterfox.desktop
    export FAKE_MIME_DESKTOP=

    cat >"$fake/umbriel" <<'EOF'
#!/bin/sh
printf 'umbriel %s\n' "$*" >>"$CALLS"
case $1 in
    windows) printf '%s\n' "${FAKE_WINDOWS:-[]}" ;;
esac
exit 0
EOF
    chmod +x "$fake/umbriel"

    cat >"$fake/xdg-settings" <<'EOF'
#!/bin/sh
printf '%s\n' "${FAKE_BROWSER_DESKTOP:-}"
EOF
    chmod +x "$fake/xdg-settings"

    cat >"$fake/xdg-mime" <<'EOF'
#!/bin/sh
printf '%s\n' "${FAKE_MIME_DESKTOP:-}"
EOF
    chmod +x "$fake/xdg-mime"

    cat >"$fake/gtk-launch" <<'EOF'
#!/bin/sh
printf 'gtk-launch %s\n' "$*" >>"$CALLS"
EOF
    chmod +x "$fake/gtk-launch"

    export PATH=$fake:/usr/bin:/bin
}

@test "the default browser is focused by its StartupWMClass" {
    cat >"$XDG_DATA_HOME/applications/waterfox.desktop" <<'EOF'
[Desktop Entry]
Name=Waterfox
StartupWMClass=waterfox
EOF
    export FAKE_WINDOWS='[
        {"id":"other","app_id":"org.kde.dolphin","title":"Dolphin"},
        {"id":"browser","app_id":"waterfox","title":"Waterfox"}
    ]'
    run "$helper"
    assert_success
    run cat "$CALLS"
    assert_line 'umbriel windows --json'
    assert_line 'umbriel msg window-focus browser'
    refute_line --partial 'gtk-launch'
}

@test "an unset xdg-settings falls back to the https handler" {
    cat >"$XDG_DATA_HOME/applications/firefox.desktop" <<'EOF'
[Desktop Entry]
Name=Firefox
StartupWMClass=firefox
EOF
    export FAKE_BROWSER_DESKTOP=
    export FAKE_MIME_DESKTOP=firefox.desktop
    export FAKE_WINDOWS='[{"id":"browser","app_id":"firefox","title":"Firefox"}]'
    run "$helper"
    assert_success
    run cat "$CALLS"
    assert_line 'umbriel msg window-focus browser'
    refute_line --partial 'gtk-launch'
}

@test "a missing window launches the default browser's desktop entry" {
    cat >"$XDG_DATA_HOME/applications/waterfox.desktop" <<'EOF'
[Desktop Entry]
Name=Waterfox
StartupWMClass=waterfox
EOF
    export FAKE_WINDOWS='[]'
    run "$helper"
    assert_success
    run cat "$CALLS"
    assert_line 'gtk-launch waterfox.desktop'
}

@test "a wrapped windows reply is unwrapped before matching" {
    cat >"$XDG_DATA_HOME/applications/waterfox.desktop" <<'EOF'
[Desktop Entry]
Name=Waterfox
StartupWMClass=waterfox
EOF
    export FAKE_WINDOWS='{"ok":[{"id":"browser","app_id":"waterfox","title":"Waterfox"}]}'
    run "$helper"
    assert_success
    run cat "$CALLS"
    assert_line 'umbriel msg window-focus browser'
    refute_line --partial 'gtk-launch'
}

@test "a desktop entry without StartupWMClass matches its id tail" {
    cat >"$XDG_DATA_DIRS/applications/net.thunderbird.Thunderbird.desktop" <<'EOF'
[Desktop Entry]
Name=Thunderbird
Exec=thunderbird %u
EOF
    export FAKE_WINDOWS='[
        {"id":"mail","app_id":"thunderbird","title":"Thunderbird"}
    ]'
    run "$helper" net.thunderbird.Thunderbird.desktop
    assert_success
    run cat "$CALLS"
    assert_line 'umbriel msg window-focus mail'
}

@test "a namespace variant of the app id matches its last token" {
    cat >"$XDG_DATA_HOME/applications/dev.opencode.rune.desktop" <<'EOF'
[Desktop Entry]
Name=OpenCode Rune
StartupWMClass=opencode-rune
EOF
    export FAKE_WINDOWS='[
        {"id":"rune","app_id":"ai.opencode.rune","title":"OpenCode Rune"}
    ]'
    run "$helper" dev.opencode.rune.desktop
    assert_success
    run cat "$CALLS"
    assert_line 'umbriel msg window-focus rune'
}

@test "a reverse-DNS app id matches the full desktop id" {
    cat >"$XDG_DATA_DIRS/applications/org.kde.dolphin.desktop" <<'EOF'
[Desktop Entry]
Name=Dolphin
Exec=dolphin %u
StartupWMClass=dolphin
EOF
    export FAKE_WINDOWS='[
        {"id":"files","app_id":"org.kde.dolphin","title":"Dolphin"}
    ]'
    run "$helper" org.kde.dolphin.desktop
    assert_success
    run cat "$CALLS"
    assert_line 'umbriel msg window-focus files'
}

@test "no compositor skips the lookup and launches the desktop entry" {
    cat >"$XDG_DATA_HOME/applications/waterfox.desktop" <<'EOF'
[Desktop Entry]
Name=Waterfox
EOF
    export UMBRIEL_BIN=umbriel-missing
    run "$helper"
    assert_success
    run cat "$CALLS"
    refute_line --partial 'umbriel'
    assert_line 'gtk-launch waterfox.desktop'
}

@test "no configured browser fails before launching anything" {
    export FAKE_BROWSER_DESKTOP=
    export FAKE_MIME_DESKTOP=
    run "$helper"
    assert_failure
    assert_output 'umbriel-run-or-raise: no desktop entry'
    run grep -q 'gtk-launch' "$CALLS"
    assert_failure
}
