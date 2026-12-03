#!/usr/bin/env bats
# The shared keybind grammar: two named workspaces, Shift as the move layer,
# the Nav/Act modifier split, and the explicit macOS exceptions.
load ../helpers

setup() {
    niri=$dotfiles_root/desktop/.config/niri/config.kdl
    aero=$dotfiles_root/desktop/.config/aerospace/aerospace.toml
}

@test "workspaces are the two named monitors, not numbers" {
    run grep -qxF 'persistent-workspaces = ["primary", "secondary"]' "$aero"
    assert_success
    run grep -qE '^workspace "primary"' "$niri"
    assert_success
    run grep -qE '^workspace "secondary"' "$niri"
    assert_success
    run grep -qE '^[[:space:]]*Mod[+][1-9]([[:space:]]|\{)' "$niri"
    assert_failure
    run grep -qE '^[[:space:]]*ctrl-[1-9][[:space:]]*=' "$aero"
    assert_failure
}

@test "niri moves with Shift, not the old Mod+Ctrl layer" {
    run grep -qE '^[[:space:]]*Mod[+]Ctrl[+](Left|Right|Up|Down|Page_Up|Page_Down|Home|End|WheelScrollUp|WheelScrollDown|WheelScrollLeft|WheelScrollRight)([[:space:]]|\{)' "$niri"
    assert_failure
    run grep -qE 'Mod[+]Shift[+]Page_(Up|Down)' "$niri"
    assert_success
    for bind in Mod+Shift+Left Mod+Shift+Right Mod+Shift+Up Mod+Shift+Down \
        Mod+Shift+Page_Up Mod+Shift+Page_Down Mod+Shift+Home Mod+Shift+End; do
        run grep -qE "^[[:space:]]*${bind//+/[+]}([[:space:]]|\{)" "$niri" || break
    done
    assert_success
}

@test "niri Shift binds are only movement or escalation" {
    run grep -qE 'Mod[+]Shift[+]' "$niri"
    assert_success
    run sh -c "grep -oE 'Mod[+]Shift[+][A-Za-z0-9_]+' '$niri' \
        | grep -vE '^Mod[+]Shift[+](Left|Right|Up|Down|Page_Up|Page_Down|Home|End|Minus|Equal|F|WheelScrollDown|WheelScrollUp|WheelScrollLeft|WheelScrollRight)\$'"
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
        run grep -qE "^[[:space:]]*Mod[+]$nkey([[:space:]]|\{)" "$niri" || break
        run grep -qE "^[[:space:]]*cmd-ctrl-$akey[[:space:]]*=" "$aero" || break
    done
    assert_success
}

@test "the Linux utility layer is complete" {
    for bind in 'Mod+Alt+V' 'Mod+Alt+C' 'Mod+Alt+S' 'Mod+Alt+O' 'Mod+Alt+P' \
        'Mod+Alt+Slash' 'Mod+Alt+Escape' 'Mod+Alt+Space'; do
        run grep -qE "^[[:space:]]*${bind//+/[+]}([[:space:]]|\{)" "$niri" || break
    done
    assert_success
}

@test "the macOS close exception and the niri switcher/overview stay explicit" {
    run grep -qE '^[[:space:]]*cmd-q = "close --quit-if-last-window"' "$aero"
    assert_success
    run grep -qE '^[[:space:]]*Mod[+]Tab repeat=false .*spawn "noctalia" "msg" "window-switcher"' "$niri"
    assert_success
    run grep -qF 'Mod+Alt+O repeat=false { toggle-overview; }' "$niri"
    assert_success
    run grep -qE '^[[:space:]]*Mod[+]Shift[+](V|P|Slash|Escape|Space|R)([[:space:]]|\{)' "$niri"
    assert_failure
    run grep -qE '^[[:space:]]*Mod[+]Shift[+]Page_Down .*move-column-to-workspace secondary && niri msg action focus-workspace secondary' "$niri"
    assert_success
}
