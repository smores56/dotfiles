#!/usr/bin/env bats
# The shared keybind grammar: two named workspaces, Shift as the move layer,
# the Nav/Act modifier split, and the explicit macOS exceptions.
load ../helpers

setup() {
    umbriel=$dotfiles_root/desktop/.config/umbriel/config.toml
    aero=$dotfiles_root/desktop/.config/aerospace/aerospace.toml
}

@test "workspaces are the two named monitors, not numbers" {
    run grep -qxF 'persistent-workspaces = ["primary", "secondary"]' "$aero"
    assert_success
    run grep -qxF 'name = "primary"' "$umbriel"
    assert_success
    run grep -qxF 'name = "secondary"' "$umbriel"
    assert_success
    run grep -qxF 'output = "DP-1"' "$umbriel"
    assert_success
    run grep -qxF 'output = "eDP-1"' "$umbriel"
    assert_success
    # Umbriel merges in its built-in Mod+1..9 workspace binds; ours adds none.
    run grep -qE '^"Mod\+[1-9]"' "$umbriel"
    assert_failure
    run grep -qE '^[[:space:]]*ctrl-[1-9][[:space:]]*=' "$aero"
    assert_failure
}

@test "Umbriel moves with Shift, not the old Mod+Ctrl layer" {
    run grep -qE '^"Mod\+Ctrl\+(Left|Right|Up|Down|Page_Up|Page_Down|Home|End|Wheel)' "$umbriel"
    assert_failure
    for bind in Mod+Shift+Left Mod+Shift+Right Mod+Shift+Up Mod+Shift+Down \
        Mod+Shift+Page_Up Mod+Shift+Page_Down Mod+Shift+Home Mod+Shift+End; do
        run grep -qF "\"$bind\" = " "$umbriel" || break
    done
    assert_success
}

@test "Umbriel Shift binds are only movement or escalation" {
    run grep -qE '^"Mod\+Shift\+' "$umbriel"
    assert_success
    run sh -c "grep -oE '^\"Mod\\+Shift\\+[A-Za-z0-9_]+\"' '$umbriel' \
        | sed 's/^\"//;s/\"$//' \
        | grep -vE '^Mod\\+Shift\\+(Left|Right|Up|Down|Page_Up|Page_Down|Home|End|Minus|Equal|F|WheelDown|WheelUp|WheelLeft|WheelRight)\$'"
    assert_failure
}

@test "macOS keeps ctrl for navigation and cmd-ctrl for actions" {
    run grep -qE '^[[:space:]]*ctrl-' "$aero"
    assert_success
    run sh -c "grep -oE '^[[:space:]]*ctrl-[A-Za-z0-9_-]+' '$aero' \
        | sed 's/^[[:space:]]*//' \
        | grep -vE '^ctrl-(left|right|up|down|shift-left|shift-right|shift-up|shift-down|pageUp|pageDown|shift-pageUp|shift-pageDown)\$'"
    assert_failure
    for pair in 'ctrl-pageUp = "workspace primary"' \
        'ctrl-pageDown = "workspace secondary"' \
        'ctrl-shift-pageUp = "move-node-to-workspace --focus-follows-window primary"' \
        'ctrl-shift-pageDown = "move-node-to-workspace --focus-follows-window secondary"'; do
        run grep -qF "$pair" "$aero" || break
    done
    assert_success
}

@test "both platforms bind the same action letters" {
    for pair in T:t A:a B:b O:o E:e W:w V:v F:f L:l Comma:comma; do
        nkey=${pair%%:*}
        akey=${pair##*:}
        run grep -qF "\"Mod+$nkey\"" "$umbriel" || break
        run grep -qE "^[[:space:]]*cmd-ctrl-$akey[[:space:]]*=" "$aero" || break
    done
    assert_success
}

@test "the Linux utility layer is complete" {
    for bind in 'Mod+Alt+V' 'Mod+Alt+C' 'Mod+Alt+S' 'Mod+Alt+O' 'Mod+Alt+P' \
        'Mod+Alt+Slash' 'Mod+Alt+Escape'; do
        run grep -qF "\"$bind\"" "$umbriel" || break
    done
    assert_success
    # switch-layout prev has no Umbriel action; the bind is deliberately gone.
    run grep -qF '"Mod+Alt+Space"' "$umbriel"
    assert_failure
}

@test "the macOS close exception and the Umbriel switcher/overview stay explicit" {
    run grep -qE '^[[:space:]]*cmd-q = "close --quit-if-last-window"' "$aero"
    assert_success
    run grep -qF '"Mod+Tab" = { action = "spawn noctalia msg window-switcher", repeat = false }' "$umbriel"
    assert_success
    run grep -qF '"Mod+Alt+O" = { action = "overview-toggle", repeat = false }' "$umbriel"
    assert_success
    run grep -qF '"Mod+Q" = { action = "window-close", repeat = false }' "$umbriel"
    assert_success
    run grep -qE '^"Mod\+Shift\+(V|P|Slash|Escape|Space|R)"' "$umbriel"
    assert_failure
    run grep -qF '"Mod+Shift+Page_Down" = { action = "column-move-to-workspace secondary", repeat = false }' "$umbriel"
    assert_success
    # niri-only surface: screenshots, layout presets, centre-visible-columns.
    run sh -c "grep -v '^#' '$umbriel' | grep -qE 'Print|screenshot|switch-layout|center-visible-columns'"
    assert_failure
}
