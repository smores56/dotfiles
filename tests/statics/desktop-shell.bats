#!/usr/bin/env bats
# Every flatpak id is reverse-DNS, zellij starts fish, the layouts hold, and no config calls exec().
load ../helpers

@test "the multiplexer starts fish and sv is a function" {
    run grep -qx 'default_shell "fish"' "$dotfiles_root/home/.config/zellij/config.kdl"
    assert_success
    run test -f "$dotfiles_root/home/.config/fish/functions/sv.fish"
    assert_success
    # The screen-sized tree is computed by the function; no script or
    # abbreviation may reappear beside it.
    run grep -qx 'abbr -a sv screensavers' \
        "$dotfiles_root/home/.config/fish/conf.d/20-abbreviations.fish"
    assert_failure
}

@test "the flatpak ids and the maki pins are well-formed" {
    run sh -c \
        "sed -n 's/^\"flatpak-user:\([^\"]*\)\".*/\1/p' '$dotfiles_root/mise.desktop.toml' \
            | grep -vE '^[A-Za-z0-9_]+(\.[A-Za-z0-9_-]+)+\$'"
    assert_failure
    run sh -c \
        "grep -qE '^MAKI_VERSION=v[0-9]+\.[0-9]+\.[0-9]+\$' '$dotfiles_root/maki/pins.env' \
            && grep -qE '^MAKI_SHA256=[0-9a-f]{64}\$' '$dotfiles_root/maki/pins.env' \
            && grep -qE '^MAKI_TARGET=[A-Za-z0-9_-]+\$' '$dotfiles_root/maki/pins.env'"
    assert_success
}

# nym is provisioned as the Flathub GUI alone: the sudo-wrapped CLI it replaced
# is not installed any more, so an abbreviation that drove it would fail.
@test "nym is a Flathub app and no CLI wrapper comes back" {
    run grep -q '^"flatpak-user:net.nymtech.NymVPN" =' "$dotfiles_root/mise.desktop.toml"
    assert_success
    run grep -rn 'nym-vpnc' "$dotfiles_root"/home "$dotfiles_root"/desktop
    assert_failure
}

# `mise dot status` renders templates and hooks, so an exec() there would run.
# `--config-dir global` links ~/.config/mise to global/; a copy under home/
# would drift. And zsh gets no interactive config at all.
@test "no template or hook calls exec(), and the shared configs stay in one place" {
    run grep -rnE 'exec\(' "$dotfiles_root"/identity "$dotfiles_root"/desktop "$dotfiles_root"/home \
        "$dotfiles_root"/mise.toml "$dotfiles_root"/mise.*.toml
    assert_failure
    run test -e "$dotfiles_root/home/.config/mise"
    assert_failure
    run sh -c "[ -e '$dotfiles_root/home/.config/zsh' ] || grep -rnE 'zim|zsh-plugins|conda:zsh|ZDOTDIR' \
        '$dotfiles_root/mise.toml' '$dotfiles_root'/mise.*.toml \
        '$dotfiles_root/global/config.toml' '$dotfiles_root/scripts'"
    assert_failure
}

@test "every terminal launcher opens the main session" {
    entry=$dotfiles_root/desktop/.local/share/applications/dev.zellij.Zellij.desktop
    for line in 'Exec=zellij terminal -c main' 'TryExec=zellij' \
        'StartupWMClass=dev.zellij.Zellij' \
        'MimeType=application/x-terminal-emulator;x-scheme-handler/terminal;'; do
        run grep -qxF "$line" "$entry" || break
    done
    assert_success
    run grep -qF 'spawn "zellij" "terminal" "-c" "main"' \
        "$dotfiles_root/desktop/.config/niri/config.kdl"
    assert_success
    launcher='exec-and-forget "$HOME/Applications/Zellij.app/Contents/MacOS/zellij" terminal -c main'
    run grep -qF "$launcher" "$dotfiles_root/desktop/.config/aerospace/aerospace.toml"
    assert_success
    run grep -qx 'application/x-terminal-emulator=dev.zellij.Zellij.desktop' \
        "$dotfiles_root/desktop/.config/mimeapps.list"
    assert_success
    run grep -qx 'x-scheme-handler/terminal=dev.zellij.Zellij.desktop' \
        "$dotfiles_root/desktop/.config/mimeapps.list"
    assert_success
    # Zellij.app is generated and runs a bare `zellij`, so only the config can
    # point a Dock or Spotlight launch at the main session.
    for line in 'session_name "main"' 'attach_to_session true'; do
        run grep -qxF "$line" "$dotfiles_root/home/.config/zellij/config.kdl" || break
    done
    assert_success
}

# window_decorations false leaves the window without title-bar buttons, which
# AeroSpace's dialog heuristic floats unless the rule tiles it.
@test "AeroSpace tiles the borderless zellij window" {
    run grep -A2 -xF 'if.app-id = "dev.zellij.Zellij"' \
        "$dotfiles_root/desktop/.config/aerospace/aerospace.toml"
    assert_output --partial 'run = ["layout tiling", "move-node-to-workspace 1"]'
}

@test "Zellij.app is refreshed from the mise binary, not a version guess" {
    hook=$dotfiles_root/mise.desktop.toml
    run grep -qF 'bin=$(mise which zellij' "$hook"
    assert_success
    run grep -qF '"$bin" setup --install-desktop-entry' "$hook"
    assert_success
    # zellij compares the installed build itself; a version guard here would
    # leave the app on the old build when a rebuild keeps the version.
    run grep -qF 'CFBundleShortVersionString' "$hook"
    assert_failure
}
