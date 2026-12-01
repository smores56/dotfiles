#!/usr/bin/env bats
# Every flatpak id is reverse-DNS, kitty and zellij start fish, the layouts hold, and no config calls exec().
load ../helpers

@test "the terminal, the multiplexer and the screensaver agree on fish" {
    for kitty_conf in "$dotfiles_root"/desktop/.config/kitty/linux.conf \
        "$dotfiles_root"/desktop/.config/kitty/macos.conf; do
        run grep -qxF 'shell ${HOME}/.local/share/mise/shims/fish' "$kitty_conf"
        assert_success
    done
    run grep -qx 'default_shell "fish"' "$dotfiles_root/home/.config/zellij/config.kdl"
    assert_success
    run test -f "$dotfiles_root/home/.terminfo/x/xterm-kitty"
    assert_success
    run grep -qE '^[[:space:]]*pane size=120 focus=true$' \
        "$dotfiles_root/home/.config/zellij/layouts/focus.kdl"
    assert_success
    run sh -c "[ \$(grep -c 'command \"screensavers\"' \
        '$dotfiles_root/home/.config/zellij/layouts/focus.kdl') -eq 2 ]"
    assert_success
    run grep -qx 'abbr -a sv screensavers' \
        "$dotfiles_root/home/.config/fish/conf.d/20-abbreviations.fish"
    assert_success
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
}
