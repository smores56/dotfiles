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
