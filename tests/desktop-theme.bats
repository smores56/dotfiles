#!/usr/bin/env bats
# Renders the desktop theme artifacts into a throwaway HOME and checks the
# palette reached every format. Templates only: no packages, no network.
load helpers

mise_bin=${MISE_BIN:-$(command -v mise || true)}

setup_file() {
    [ -n "$mise_bin" ] || skip "mise not installed"
    [ "$(uname -s)" = Linux ] || skip "the desktop theme entries are Linux-only"
    checkout=$BATS_FILE_TMPDIR/checkout
    checkout_copy "$checkout" desktop
    home=$BATS_FILE_TMPDIR/home
    link_checkout "$home" "$checkout"
    env -i HOME="$home" PATH=/usr/bin:/bin:/usr/sbin:/sbin TERM=dumb \
        MISE_ENV=desktop MISE_YES=1 "$mise_bin" -C "$home" dot apply
    export checkout home
}

@test "GTK4 CSS is the full libadwaita palette" {
    [ -f "$home/.config/gtk-4.0/gtk.css" ]
    # 45 names from libadwaita's _colors.scss, plus the accent pair, which
    # libadwaita generates outside that stylesheet.
    run grep -c '^@define-color ' "$home/.config/gtk-4.0/gtk.css"
    assert_output 47
    run grep -q '^@define-color window_bg_color rgb(35,33,54);$' "$home/.config/gtk-4.0/gtk.css"
    assert_success
    run grep -q '^@define-color accent_bg_color rgb(196,167,231);$' "$home/.config/gtk-4.0/gtk.css"
    assert_success
    run grep -q 'scrollbar_outline_color rgba(224,222,244' "$home/.config/gtk-4.0/gtk.css"
    assert_success
}

@test "GTK3 CSS recolors through the compatibility names" {
    [ -f "$home/.config/gtk-3.0/gtk.css" ]
    run grep -q '^@define-color theme_bg_color @window_bg_color;$' "$home/.config/gtk-3.0/gtk.css"
    assert_success
    run grep -q '^@define-color theme_selected_bg_color @accent_bg_color;$' "$home/.config/gtk-3.0/gtk.css"
    assert_success
    run grep -q '^@define-color view_bg_color rgb(35,33,54);$' "$home/.config/gtk-3.0/gtk.css"
    assert_success
}

@test "kdeglobals selects the Moon scheme and icons" {
    [ -f "$home/.config/kdeglobals" ]
    run grep -q '^ColorScheme=RosePineMoon$' "$home/.config/kdeglobals"
    assert_success
    run grep -q '^Theme=rose-pine-moon-icons$' "$home/.config/kdeglobals"
    assert_success
}

@test "the KDE scheme carries the Moon window and selection colors" {
    scheme=$home/.local/share/color-schemes/RosePineMoon.colors
    [ -f "$scheme" ]
    run grep -q '^Name=Rosé Pine Moon$' "$scheme"
    assert_success
    run grep -A1 '^\[Colors:Window\]$' "$scheme"
    assert_output --partial 'BackgroundNormal=35,33,54'
    run grep -A1 '^\[Colors:Selection\]$' "$scheme"
    assert_output --partial 'BackgroundNormal=196,167,231'
}

# --- the post-packages script ------------------------------------------------

fakes() {
    fake=$BATS_TEST_TMPDIR/bin
    mkdir -p "$fake"
    printf '#!/bin/sh\nprintf "flatpak %%s\\n" "$*" >>"$FAKE_LOG"\n' >"$fake/flatpak"
    printf '#!/bin/sh\nprintf "gsettings %%s\\n" "$*" >>"$FAKE_LOG"\n' >"$fake/gsettings"
    printf '#!/bin/sh\nprintf "Linux\\n"\n' >"$fake/uname"
    chmod +x "$fake/flatpak" "$fake/gsettings" "$fake/uname"
    FAKE_LOG=$BATS_TEST_TMPDIR/argv
    : >"$FAKE_LOG"
    export FAKE_LOG
}

run_theme() {
    home=$BATS_TEST_TMPDIR/home
    mkdir -p "$home"
    run env HOME="$home" PATH="$fake:$PATH" /bin/sh "$dotfiles_root/scripts/install-desktop-theme.sh"
}

@test "the script mounts the GTK CSS and icons into every flatpak" {
    fakes
    run_theme
    assert_success
    run grep -qx 'flatpak override --user --filesystem=xdg-config/gtk-3.0:ro' "$FAKE_LOG"
    assert_success
    run grep -qx 'flatpak override --user --filesystem=xdg-config/gtk-4.0:ro' "$FAKE_LOG"
    assert_success
    run grep -qx 'flatpak override --user --filesystem=xdg-data/icons:ro' "$FAKE_LOG"
    assert_success
}

@test "the script gives Dolphin its KDE files and the checkouts" {
    fakes
    run_theme
    assert_success
    run grep -qx 'flatpak override --user --filesystem=xdg-config/kdeglobals:ro --filesystem=xdg-data/color-schemes:ro --filesystem=xdg-data/kio/servicemenus:ro --filesystem=/srv:rw org.kde.dolphin' "$FAKE_LOG"
    assert_success
}

@test "the script gives Sushi read-only access to what Dolphin shows" {
    fakes
    run_theme
    assert_success
    run grep -qx 'flatpak override --user --filesystem=/srv:ro --filesystem=/media:ro --filesystem=/run/media:ro org.gnome.NautilusPreviewer' "$FAKE_LOG"
    assert_success
}

@test "the script selects the GTK3 dark base" {
    fakes
    run_theme
    assert_success
    run grep -qx 'gsettings set org.gnome.desktop.interface gtk-theme adw-gtk3-dark' "$FAKE_LOG"
    assert_success
}

@test "a second run repeats the same calls without duplicating them" {
    fakes
    run_theme
    assert_success
    run_theme
    assert_success
    run grep -cx 'flatpak override --user --filesystem=xdg-config/gtk-4.0:ro' "$FAKE_LOG"
    assert_output 2
    run grep -cx 'flatpak override --user --filesystem=/srv:ro --filesystem=/media:ro --filesystem=/run/media:ro org.gnome.NautilusPreviewer' "$FAKE_LOG"
    assert_output 2
}

@test "the script is silent without flatpak" {
    fakes
    rm "$fake/flatpak"
    mkdir -p "$BATS_TEST_TMPDIR/home"
    run env HOME="$BATS_TEST_TMPDIR/home" PATH="$fake" \
        /bin/sh "$dotfiles_root/scripts/install-desktop-theme.sh"
    assert_success
    [ ! -s "$FAKE_LOG" ]
}

@test "the post-packages hook runs the script" {
    run grep -q 'sh "$checkout/scripts/install-desktop-theme.sh"' "$dotfiles_root/global/mise.desktop.toml"
    assert_success
}

@test "the flatpaks are declared in the desktop lane" {
    run grep -q '^"flatpak-user:org.kde.dolphin"' "$dotfiles_root/global/mise.desktop.toml"
    assert_success
    run grep -q '^"flatpak-user:org.gnome.NautilusPreviewer"' "$dotfiles_root/global/mise.desktop.toml"
    assert_success
}

@test "the service menu drives Sushi from inside the sandbox" {
    menu=$dotfiles_root/desktop/.local/share/kio/servicemenus/sushi-preview.desktop
    run grep -qx 'Actions=Preview;' "$menu"
    assert_success
    run grep -qx 'Exec=/usr/bin/flatpak-spawn --host /usr/bin/flatpak run org.gnome.NautilusPreviewer %f' "$menu"
    assert_success
    [ -L "$home/.local/share/kio/servicemenus/sushi-preview.desktop" ]
}

@test "the script writes the Space binding for the preview action" {
    fakes
    run_theme
    assert_success
    rc=$home/.var/app/org.kde.dolphin/config/dolphinrc
    run grep -qx '\[Shortcuts\]' "$rc"
    assert_success
    run grep -qx 'servicemenu_sushi-preview.desktop::Preview=Space' "$rc"
    assert_success
}

@test "the binding lands in an existing group without duplicating it" {
    fakes
    rc=$BATS_TEST_TMPDIR/home/.var/app/org.kde.dolphin/config/dolphinrc
    mkdir -p "${rc%/*}"
    printf '[General]\nVersion=202\n\n[Shortcuts]\nother=Ctrl+O\n' >"$rc"
    run_theme
    assert_success
    run grep -qx 'servicemenu_sushi-preview.desktop::Preview=Space' "$rc"
    assert_success
    run grep -qx 'other=Ctrl+O' "$rc"
    assert_success
    run grep -c '^\[Shortcuts\]$' "$rc"
    assert_output 1
}

@test "a second run leaves one binding and a user's binding alone" {
    fakes
    run_theme
    assert_success
    run_theme
    assert_success
    rc=$home/.var/app/org.kde.dolphin/config/dolphinrc
    run grep -c '^servicemenu_sushi-preview.desktop::Preview=' "$rc"
    assert_output 1

    rm -rf "$home"
    fakes
    mkdir -p "${rc%/*}"
    printf '[Shortcuts]\nservicemenu_sushi-preview.desktop::Preview=Ctrl+Space\n' >"$rc"
    run_theme
    assert_success
    run grep -qx 'servicemenu_sushi-preview.desktop::Preview=Ctrl+Space' "$rc"
    assert_success
    run grep -c '=Space$' "$rc"
    assert_output 0
}
