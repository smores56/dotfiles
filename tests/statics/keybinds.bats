#!/usr/bin/env bats
# The shared keybind grammar: two named workspaces, Shift as the move layer,
# the Nav/Act modifier split, and the explicit macOS exceptions.
load ../helpers

setup() {
    umbriel=$dotfiles_root/desktop-linux/.config/umbriel/config.toml.tera
    aero=$dotfiles_root/desktop-macos/.config/aerospace/aerospace.toml.tera
}

@test "workspaces are the two named monitors, not numbers" {
    run grep -qxF 'persistent-workspaces = ["primary", "secondary"]' "$aero"
    assert_success
    run grep -qxF 'name = "primary"' "$umbriel"
    assert_success
    run grep -qxF 'name = "secondary"' "$umbriel"
    assert_success
    run grep -qxF 'home_output = "DP-1"' "$umbriel"
    assert_success
    run grep -qxF 'home_output = "eDP-1"' "$umbriel"
    assert_success
    # Each output has a static one-workspace inventory, so the built-in
    # Mod+1..9 binds clamp to that workspace instead of adding one.
    run grep -qxF 'workspaces = ["primary"]' "$umbriel"
    assert_success
    run grep -qxF 'workspaces = ["secondary"]' "$umbriel"
    assert_success
    # The laptop's workspace materializes first, so a start without the
    # external monitor focuses it instead of the displaced "primary".
    run grep -qxF 'order = 1' "$umbriel"
    assert_success
    run grep -qxF 'order = 2' "$umbriel"
    assert_success
    run grep -qE '^"Mod\+[1-9]"' "$umbriel"
    assert_failure
    run grep -qE '^[[:space:]]*ctrl-[1-9][[:space:]]*=' "$aero"
    assert_failure
}

# Every external monitor gets three columns; the laptop panel is too narrow
# for two, so its columns open at full width. Both are column extents, not
# compositor fullscreen.
@test "new columns are a third wide externally and full width on the panel" {
    command -v python3 >/dev/null || skip "python3 missing"
    run python3 - "$umbriel" <<'PY'
import sys, tomllib

umbriel = tomllib.load(open(sys.argv[1], "rb"))

assert umbriel["layout"]["scrolling"]["default_extent_fraction"] == 1.0 / 3
# Leaving the presets unset keeps Mod+R on Umbriel's native exact thirds.
assert "extent_presets" not in umbriel["layout"]
assert umbriel["output"]["eDP-1"]["layout"]["scrolling"]["default_extent_fraction"] == 1.0
# The external monitor must inherit the global third, even on another port.
assert "layout" not in umbriel["output"]["DP-1"]
PY
    assert_success
}

# LG's 45GX950A EDID prefers a 3440x1440 fallback, so the 5K2K mode must be
# pinned; otherwise the panel upscales the lower signal across its 5120 pixels
# on top of the compositor scale. The 45" 125 PPI panel takes 1.5, while the
# 260 PPI laptop panel keeps its integer 2x.
@test "the external 5K2K panel pins native mode and scales 1.5 without doubling" {
    command -v python3 >/dev/null || skip "python3 missing"
    run python3 - "$umbriel" <<'PY'
import sys, tomllib

umbriel = tomllib.load(open(sys.argv[1], "rb"))["output"]

assert umbriel["DP-1"]["mode"] == "5120x2160@100"
assert umbriel["DP-1"]["scale"] == 1.5
assert umbriel["eDP-1"]["scale"] == 2.0
PY
    assert_success
}

# niri's natural-scroll and dwt are opt-in flags and its config left them off;
# libinput defaults both on for a touchpad, so the config pins them off.
@test "input and layout keep niri's opt-in defaults off" {
    run grep -qxF 'natural_scroll = false' "$umbriel"
    assert_success
    run grep -qxF 'disable_while_typing = false' "$umbriel"
    assert_success
    run grep -qxF 'center_underfull_strip = false' "$umbriel"
    assert_success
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
    # Space is the one deliberate exception: 1Password Quick Access, not a move.
    run sh -c "grep -oE '^\"Mod\\+Shift\\+[A-Za-z0-9_]+\"' '$umbriel' \
        | sed 's/^\"//;s/\"$//' \
        | grep -vE '^Mod\\+Shift\\+(Left|Right|Up|Down|Page_Up|Page_Down|Home|End|Minus|Equal|F|Space|WheelDown|WheelUp|WheelLeft|WheelRight)\$'"
    assert_failure
}

@test "macOS keeps ctrl for navigation and cmd-ctrl for actions" {
    run grep -qE '^[[:space:]]*ctrl-' "$aero"
    assert_success
    run sh -c "grep -oE '^[[:space:]]*ctrl-[A-Za-z0-9_-]+' '$aero' \
        | sed 's/^[[:space:]]*//' \
        | grep -vE '^ctrl-(left|right|up|down|shift-left|shift-right|shift-up|shift-down|pageUp|pageDown|shift-pageUp|shift-pageDown|f13)\$'"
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
    for pair in T:t A:a B:b C:c O:o E:e D:d W:w V:v F:f Comma:comma; do
        nkey=${pair%%:*}
        akey=${pair##*:}
        run -1 grep -qF "\"Mod+$nkey\"" "$umbriel" || break
        run -1 grep -qE "^[[:space:]]*cmd-ctrl-$akey[[:space:]]*=" "$aero" || break
    done
    assert_success
}

# macOS locks on its native Cmd+Ctrl+Q, which AeroSpace must leave alone, so
# Cmd+Ctrl+L is free for the layout that Umbriel has no counterpart for.
@test "lock is Mod+L on Linux and native on macOS, where L is the layout" {
    run grep -qF '"Mod+L" = "spawn noctalia msg session lock"' "$umbriel"
    assert_success
    run grep -qxF "cmd-ctrl-l = 'exec-and-forget \"\$HOME/.local/bin/aerospace-layout\"'" "$aero"
    assert_success
    run grep -qE '^[[:space:]]*cmd-ctrl-q[[:space:]]*=' "$aero"
    assert_failure
}

@test "the Linux utility layer is complete" {
    for bind in 'Mod+Alt+V' 'Mod+Alt+C' 'Mod+Alt+S' 'Mod+Alt+O' \
        'Mod+Alt+P' 'Mod+Alt+Slash' 'Mod+Alt+Escape'; do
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
    # Space is deliberately Quick Access now; desktop-shell pins that exact bind.
    run grep -qE '^"Mod\+Shift\+(V|P|Slash|Escape|R)"' "$umbriel"
    assert_failure
    run grep -qF '"Mod+Shift+Page_Down" = { action = "column-move-to-workspace secondary", repeat = false }' "$umbriel"
    assert_success
    # niri-only surface: layout presets, centre-visible-columns.
    run sh -c "grep -v '^#' '$umbriel' | grep -qE 'switch-layout|center-visible-columns'"
    assert_failure
}

@test "screenshots return through Noctalia from the niri chords" {
    for pair in Print:screenshot-region Ctrl+Print:screenshot-fullscreen \
        Alt+Print:screenshot-window; do
        key=${pair%%:*}
        cmd=${pair##*:}
        run grep -qF "\"$key\" = { action = \"spawn noctalia msg $cmd\", repeat = false }" "$umbriel" || break
    done
    assert_success
    # niri's screenshot-path moved to Noctalia's output policy.
    noctalia=$dotfiles_root/desktop-linux/.config/noctalia/config.toml
    for line in '[shell.screenshot]' 'directory = "~/Pictures/Screenshots"' \
        'filename_pattern = "Screenshot from %Y-%m-%d %H-%M-%S"' \
        'save_to_file = true' 'copy_to_clipboard = true'; do
        run grep -qxF "$line" "$noctalia" || break
    done
    assert_success
    run grep -qF '`Print` opens Noctalia' "$dotfiles_root/desktop-linux/KEYBINDS.md"
    assert_success
}

# A PC keyboard's Print key is F13 on macOS. AeroSpace takes the same three
# chords, so macOS's own screenshot shortcuts go back to Shift+Cmd+3/4/5.
@test "macOS takes the Print chords through the screenshot helper" {
    for pair in f13:region ctrl-f13:monitor alt-f13:window; do
        key=${pair%%:*}
        mode=${pair##*:}
        run grep -qxF "$key = 'exec-and-forget \"\$HOME/.local/bin/screenshot\" $mode'" "$aero" || break
    done
    assert_success
    run test -x "$dotfiles_root/desktop-macos/.local/bin/screenshot"
    assert_success
    mise_work=$dotfiles_root/global/mise.desktop-macos.toml
    run grep -qF '65535, 105,' "$mise_work"
    assert_failure
    for entry in '"28"], value = { enabled = true, value = { parameters = [51, 20, 1179648]' \
        '"30"], value = { enabled = true, value = { parameters = [52, 21, 1179648]' \
        '"184"], value = { enabled = true, value = { parameters = [53, 23, 1179648]'; do
        run grep -qF "$entry" "$mise_work" || break
    done
    assert_success
    # macOS's own captures land in the same folder; its stock one is ~/Desktop.
    run grep -A1 -xF '[bootstrap.settings.macos.defaults."com.apple.screencapture"]' "$mise_work"
    assert_output --partial 'location = "~/Pictures/Screenshots"'
    run grep -qxF '[bootstrap.directories."~/Pictures/Screenshots"]' "$mise_work"
    assert_success
    run grep -qF '| screenshot region / monitor / window | `Print` / `Ctrl+Print` / `Alt+Print` | `f13` / `ctrl-f13` / `alt-f13` |' "$dotfiles_root/desktop-linux/KEYBINDS.md"
    assert_success
}

# Slack sends on Enter, so the chord lands on the self-DM, where a stray send
# reaches no one. macOS-only: Slack runs only on the work Mac.
@test "cmd-ctrl-s opens Slack on the self-DM" {
    bind="cmd-ctrl-s = 'exec-and-forget /usr/bin/open \"slack://channel?team=T071N861W3E&id=D0C6LGMPJD9\"'"
    run grep -qxF "$bind" "$aero"
    assert_success
    run grep -qF '`cmd-ctrl-s` opens Slack on the self-DM' "$dotfiles_root/desktop-linux/KEYBINDS.md"
    assert_success
}

@test "Calendar is Mod+C on Umbriel; column-center moved to the Mod+Ctrl layer" {
    run grep -qxF '"Mod+C" = "spawn thunderbird -calendar"' "$umbriel"
    assert_success
    run grep -qxF '"Mod+Ctrl+C" = "column-center"' "$umbriel"
    assert_success
}

# The A chord carries the platform's own AI client: OpenCode's desktop AppImage
# on Linux, Claude's desktop app on the work Mac. O keeps the file browser.
@test "Mod+A opens OpenCode, cmd-ctrl-a opens Claude, and Mod+O stays files" {
    run grep -qxF '"Mod+A" = { action = "spawn opencode-desktop", repeat = false }' "$umbriel"
    assert_success
    run grep -qxF 'cmd-ctrl-a = "exec-and-forget /usr/bin/open -b com.anthropic.claudefordesktop"' "$aero"
    assert_success
    run grep -qxF '"Mod+O" = "spawn dolphin"' "$umbriel"
    assert_success
    run grep -qxF 'cmd-ctrl-o = "exec-and-forget /usr/bin/open -b com.apple.finder"' "$aero"
    assert_success
    page=$dotfiles_root/desktop-linux/KEYBINDS.md
    run grep -qxF '| opencode / Claude | `Mod+A` | `cmd-ctrl-a` |' "$page"
    assert_success
    run grep -qxF '| files | `Mod+O` | `cmd-ctrl-o` |' "$page"
    assert_success
    run grep -qF '`Mod+A` opens the OpenCode desktop app from its self-updating AppImage' "$page"
    assert_success
    run grep -qF '`cmd-ctrl-a` opens the Claude desktop app' "$page"
    assert_success
}
