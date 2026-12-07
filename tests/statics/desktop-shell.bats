#!/usr/bin/env bats
# Every flatpak id is reverse-DNS, zellij starts fish, the layouts hold, and no config calls exec().
load ../helpers

@test "the multiplexer starts fish and sv is a function" {
    run grep -qx 'default_shell "fish"' "$dotfiles_root/home/.config/zellij/config.kdl.tera"
    assert_success
    run test -f "$dotfiles_root/home/.config/fish/functions/sv.fish"
    assert_success
    # The screen-sized tree is computed by the function; no script or
    # abbreviation may reappear beside it.
    run grep -qx 'abbr -a sv screensavers' \
        "$dotfiles_root/home/.config/fish/conf.d/20-abbreviations.fish"
    assert_failure
}

@test "the flatpak ids are well-formed" {
    run sh -c \
        "sed -n 's/^\"flatpak-user:\([^\"]*\)\".*/\1/p' '$dotfiles_root/global/mise.desktop.toml' \
            | grep -vE '^[A-Za-z0-9_]+(\.[A-Za-z0-9_-]+)+\$'"
    assert_failure
}

# nym is provisioned as the Flathub GUI alone: the sudo-wrapped CLI it replaced
# is not installed any more, so an abbreviation that drove it would fail.
@test "nym is a Flathub app and no CLI wrapper comes back" {
    run grep -q '^"flatpak-user:net.nymtech.NymVPN" =' "$dotfiles_root/global/mise.desktop.toml"
    assert_success
    run grep -rn 'nym-vpnc' "$dotfiles_root"/home "$dotfiles_root"/desktop
    assert_failure
}

# `mise dot status` renders templates and hooks, so an exec() there would run.
# `--config-dir global` links ~/.config/mise to global/; a copy under home/
# would drift. And zsh gets no interactive config at all.
@test "no template or hook calls exec(), and the shared configs stay in one place" {
    run grep -rnE 'exec\(' "$dotfiles_root"/identity "$dotfiles_root"/desktop "$dotfiles_root"/home \
        "$dotfiles_root"/mise.toml "$dotfiles_root"/mise.*.toml \
        "$dotfiles_root"/global/*.toml "$dotfiles_root"/global/conf.d
    assert_failure
    run test -e "$dotfiles_root/home/.config/mise"
    assert_failure
    run sh -c "[ -e '$dotfiles_root/home/.config/zsh' ] || grep -rnE 'zim|zsh-plugins|conda:zsh|ZDOTDIR' \
        '$dotfiles_root/mise.toml' '$dotfiles_root'/mise.*.toml \
        '$dotfiles_root'/global/*.toml '$dotfiles_root/global/conf.d' '$dotfiles_root/scripts'"
    assert_failure
}

@test "every terminal launcher opens the machine's session natively" {
    entry=$dotfiles_root/desktop/.local/share/applications/dev.zellij.Zellij.desktop.tera
    for line in 'Exec=zellij-terminal main' 'TryExec=zellij' \
        'StartupWMClass=dev.zellij.Zellij' \
        'MimeType=application/x-terminal-emulator;x-scheme-handler/terminal;'; do
        run grep -qxF "$line" "$entry" || break
    done
    assert_success
    run grep -qF '"Mod+T" = { action = "spawn zellij-terminal main", repeat = false }' \
        "$dotfiles_root/desktop/.config/umbriel/config.toml.tera"
    assert_success
    launcher="cmd-ctrl-t = 'exec-and-forget \"\$HOME/.local/bin/zellij-terminal\" main'"
    run grep -qF "$launcher" "$dotfiles_root/work/.config/aerospace/aerospace.toml.tera"
    assert_success
    # The desktop app owns one window per session and the panels; the launcher
    # only branches attach vs create because --create always opens a window.
    run grep -qF 'terminal_requests "existing_session"' \
        "$dotfiles_root/home/.config/zellij/config.kdl.tera"
    assert_success
    run test -x "$dotfiles_root/home/.local/bin/zellij-terminal"
    assert_success
    run grep -qF 'Run "zellij" "terminal" "--inbox"' \
        "$dotfiles_root/home/.config/zellij/config.kdl.tera"
    assert_success
    run grep -qx 'application/x-terminal-emulator=dev.zellij.Zellij.desktop' \
        "$dotfiles_root/desktop/.config/mimeapps.list"
    assert_success
    run grep -qx 'x-scheme-handler/terminal=dev.zellij.Zellij.desktop' \
        "$dotfiles_root/desktop/.config/mimeapps.list"
    assert_success
}

# The inbox is a panel window the desktop app toggles, so the chord is an Act
# letter on both platforms. Mod+A came back for the orchestrator helper, not
# for an agents tab.
@test "the inbox opens from Mod+I and Mod+A raises the orchestrator" {
    run grep -qxF '"Mod+I" = { action = "spawn zellij-inbox", repeat = false }' \
        "$dotfiles_root/desktop/.config/umbriel/config.toml.tera"
    assert_success
    launcher="cmd-ctrl-i = 'exec-and-forget \"\$HOME/.local/bin/zellij-inbox\"'"
    run grep -qxF "$launcher" "$dotfiles_root/work/.config/aerospace/aerospace.toml.tera"
    assert_success
    run grep -qF '"Mod+A" = { action = "spawn agents-focus-orchestrator", repeat = false }' \
        "$dotfiles_root/desktop/.config/umbriel/config.toml.tera"
    assert_success
    run grep -qE '^[[:space:]]*cmd-ctrl-a[[:space:]]*=' \
        "$dotfiles_root/work/.config/aerospace/aerospace.toml.tera"
    assert_success
    run test -x "$dotfiles_root/home/.local/bin/zellij-inbox"
    assert_success
}

# Without decorations the macOS window is borderless: it cannot be dragged or
# resized, and AeroSpace's dialog heuristic floats it.
@test "the zellij window keeps its title bar" {
    run grep -qE '^\s*window_decorations\s+false' "$dotfiles_root/home/.config/zellij/config.kdl.tera"
    assert_failure
}

@test "Zellij.app is refreshed from the mise binary, not a version guess" {
    hook=$dotfiles_root/global/mise.desktop.toml
    run grep -qF 'bin=$(mise which zellij' "$hook"
    assert_success
    run grep -qF '"$bin" setup --install-desktop-entry' "$hook"
    assert_success
    # zellij compares the installed build itself; a version guard here would
    # leave the app on the old build when a rebuild keeps the version.
    run grep -qF 'CFBundleShortVersionString' "$hook"
    assert_failure
}

# A mail link from a browser opens the TUI in a terminal; the entry names the
# tool, not its versioned install path, so a matcha bump keeps working.
@test "mailto opens matcha" {
    run grep -qx 'x-scheme-handler/mailto=matcha.desktop' \
        "$dotfiles_root/desktop/.config/mimeapps.list"
    assert_success
    entry=$dotfiles_root/desktop/.local/share/applications/matcha.desktop
    for line in 'Exec=matcha %u' 'TryExec=matcha' 'Terminal=true' \
        'MimeType=x-scheme-handler/mailto;'; do
        run grep -qxF "$line" "$entry" || break
    done
    assert_success
}

@test "the Bitwarden popup opens centered and floating" {
    command -v python3 >/dev/null || skip "python3 missing"
    run python3 - "$dotfiles_root/desktop/.config/umbriel/config.toml.tera" \
        "$dotfiles_root/work/.config/aerospace/aerospace.toml.tera" <<'PY'
import re, sys, tomllib

umbriel = tomllib.load(open(sys.argv[1], "rb"))
rule = next(r for r in umbriel["window_rule"] if "Bitwarden" in r["match"].get("title", ""))
assert rule["default_floating"] is True
assert rule["default_position"] == {"x": 0, "y": 0, "anchor": "center"}, rule

# AeroSpace runs only the first matching callback, so the float rule has to
# precede the one that sends every Chrome window to primary.
rules = tomllib.load(open(sys.argv[2], "rb"))["on-window-detected"]
chrome = [r for r in rules if r["if"].get("app-id") == "com.google.Chrome"]
popup = chrome[0]
assert popup["run"] == "layout floating", popup
title = re.compile(popup["if"]["window-title-regex-substring"])
assert title.search("Bitwarden - Sam")
assert title.search("Bitwarden")
assert not title.search("Bitwarden Web vault - Google Chrome - Sam")
assert not title.search("Sign in to GitHub · GitHub - Google Chrome - Sam")
assert chrome[1]["run"] == "move-node-to-workspace primary"
PY
    assert_success
}
