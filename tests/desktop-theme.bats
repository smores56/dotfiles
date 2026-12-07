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
    # A rename would keep the count, a duplicate would hide the omission.
    run bash -c "grep -oE '^@define-color [a-z_]+' '$home/.config/gtk-4.0/gtk.css' | sort | uniq -d"
    assert_output ''
    for name in window_bg_color view_bg_color headerbar_shade_color sidebar_border_color \
        secondary_sidebar_bg_color card_shade_color dialog_bg_color popover_shade_color \
        thumbnail_bg_color scrollbar_outline_color accent_color destructive_color \
        success_color warning_color error_color shade_color; do
        run grep -q "^@define-color $name " "$home/.config/gtk-4.0/gtk.css"
        assert_success
    done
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
    run grep -q '^@define-color text_view_bg @view_bg_color;$' "$home/.config/gtk-3.0/gtk.css"
    assert_success
    run grep -q '^@define-color theme_unfocused_text_color @view_fg_color;$' "$home/.config/gtk-3.0/gtk.css"
    assert_success
}

@test "Thunderbird chrome is rendered from the palette" {
    css=$home/.config/thunderbird/userChrome.css
    [ -f "$css" ]
    run grep -qx -- '  --rp-base: rgb(35,33,54);' "$css"
    assert_success
    run grep -qx -- '  --layout-background-0: var(--rp-base);' "$css"
    assert_success
    # An unrendered template would still be a readable stylesheet.
    run grep -q '{{' "$css"
    assert_failure
}

@test "kdeglobals selects the Moon scheme and icons" {
    [ -f "$home/.config/kdeglobals" ]
    run grep -q '^ColorScheme=RosePineMoon$' "$home/.config/kdeglobals"
    assert_success
    run grep -A1 '^\[Icons\]$' "$home/.config/kdeglobals"
    assert_output --partial 'Theme=rose-pine-moon-icons'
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
    # 0 would make buttons and frames the window color.
    run grep -qx 'contrast=4' "$scheme"
    assert_success
}

# --- the post-packages script ------------------------------------------------

fakes() {
    fake=$BATS_TEST_TMPDIR/bin
    mkdir -p "$fake"
    printf '#!/bin/sh\nprintf "flatpak %%s\\n" "$*" >>"$FAKE_LOG"\nif [ "$1" = info ]; then for id in ${FAKE_ABSENT:-}; do [ "$2" = "$id" ] && exit 1; done; fi\nexit 0\n' >"$fake/flatpak"
    printf '#!/bin/sh\nprintf "gsettings %%s\\n" "$*" >>"$FAKE_LOG"\n' >"$fake/gsettings"
    printf '#!/bin/sh\nprintf "Linux\\n"\n' >"$fake/uname"
    printf '#!/bin/sh\nprintf "sha256sum\\n" >>"$FAKE_LOG"\ncat >/dev/null\n[ "${FAKE_DIGEST_BAD:-}" = 1 ] && exit 1\nexit 0\n' >"$fake/sha256sum"
    chmod +x "$fake/flatpak" "$fake/gsettings" "$fake/uname" "$fake/sha256sum"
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

@test "the script links the theme into every Thunderbird profile" {
    fakes
    tb=$BATS_TEST_TMPDIR/home/.var/app/org.mozilla.thunderbird_esr/.thunderbird
    mkdir -p "$tb"
    printf '[Profile0]\nPath=abc.default-esr\n\n[Profile1]\nPath=def.default\n' >"$tb/profiles.ini"
    run_theme
    assert_success
    run grep -qx 'flatpak override --user --filesystem=xdg-config/thunderbird:ro org.mozilla.thunderbird_esr' "$FAKE_LOG"
    assert_success
    for profile in abc.default-esr def.default; do
        [ -L "$tb/$profile/chrome/userChrome.css" ]
        assert_equal "$(readlink "$tb/$profile/chrome/userChrome.css")" \
            "$home/.config/thunderbird/userChrome.css"
        run grep -qx 'user_pref("toolkit.legacyUserProfileCustomizations.stylesheets", true);' "$tb/$profile/user.js"
        assert_success
        run grep -qx 'user_pref("mailnews.start_page.enabled", true);' "$tb/$profile/user.js"
        assert_success
        run grep -qx "user_pref(\"mailnews.start_page.url\", \"http://127.0.0.1:8099/\");" "$tb/$profile/user.js"
        assert_success
    done
}

@test "the mount lands before Thunderbird has created a profile" {
    fakes
    run_theme
    assert_success
    run grep -qx 'flatpak override --user --filesystem=xdg-config/thunderbird:ro org.mozilla.thunderbird_esr' "$FAKE_LOG"
    assert_success
    [ ! -e "$home/.var/app/org.mozilla.thunderbird_esr/.thunderbird" ]
}

@test "the Thunderbird wiring leaves a hand-written user.js and chrome alone" {
    fakes
    tb=$BATS_TEST_TMPDIR/home/.var/app/org.mozilla.thunderbird_esr/.thunderbird
    mkdir -p "$tb/abc.default-esr/chrome"
    printf '[Profile0]\nPath=abc.default-esr\n' >"$tb/profiles.ini"
    printf 'user_pref("mail.server.server1.hostname", "mail.example");\n' \
        >"$tb/abc.default-esr/user.js"
    printf '/* mine */\n' >"$tb/abc.default-esr/chrome/userChrome.css"
    run_theme
    assert_success
    run grep -qx 'user_pref("mail.server.server1.hostname", "mail.example");' "$tb/abc.default-esr/user.js"
    assert_success
    run grep -qx 'user_pref("mailnews.start_page.enabled", true);' "$tb/abc.default-esr/user.js"
    assert_success
    run grep -qx '/\* mine \*/' "$tb/abc.default-esr/chrome/userChrome.css"
    assert_success
    [ ! -L "$tb/abc.default-esr/chrome/userChrome.css" ]
}

@test "a second run does not duplicate the Thunderbird user.js block" {
    fakes
    tb=$BATS_TEST_TMPDIR/home/.var/app/org.mozilla.thunderbird_esr/.thunderbird
    mkdir -p "$tb"
    printf '[Profile0]\nPath=abc.default-esr\n' >"$tb/profiles.ini"
    run_theme
    assert_success
    run_theme
    assert_success
    run grep -cx 'user_pref("mailnews.start_page.enabled", true);' "$tb/abc.default-esr/user.js"
    assert_output 1
    [ -L "$tb/abc.default-esr/chrome/userChrome.css" ]
}

@test "the post-dotfiles hook reruns the Thunderbird wiring and Glance" {
    run grep -q 'sh "$checkout/scripts/install-desktop-theme.sh" --thunderbird' \
        "$dotfiles_root/global/mise.desktop.toml"
    assert_success
    run grep -q 'systemctl --user try-restart glance.service' \
        "$dotfiles_root/global/mise.desktop.toml"
    assert_success
}

@test "an existing Thunderbird block gets the Glance start page URL" {
    fakes
    tb=$BATS_TEST_TMPDIR/home/.var/app/org.mozilla.thunderbird_esr/.thunderbird
    mkdir -p "$tb/abc.default-esr/chrome"
    printf '[Profile0]\nPath=abc.default-esr\n' >"$tb/profiles.ini"
    cat >"$tb/abc.default-esr/user.js" <<'EOF'
// dotfiles: Thunderbird theme; leave this block in place.
user_pref("toolkit.legacyUserProfileCustomizations.stylesheets", true);
user_pref("mailnews.start_page.enabled", true);
user_pref("mailnews.start_page.url", "file:///home/example/.config/thunderbird/home.html");
user_pref("mail.server.server1.hostname", "mail.example");
EOF
    run_theme
    assert_success
    run grep -qx 'user_pref("mailnews.start_page.url", "http://127.0.0.1:8099/");' "$tb/abc.default-esr/user.js"
    assert_success
    run grep -q 'file:///home/example' "$tb/abc.default-esr/user.js"
    assert_failure
    run grep -qx 'user_pref("mail.server.server1.hostname", "mail.example");' "$tb/abc.default-esr/user.js"
    assert_success
    run grep -cx '// dotfiles: Thunderbird theme; leave this block in place.' "$tb/abc.default-esr/user.js"
    assert_output 1
}

@test "the Glance quadlet is user-level, loopback-only and pinned" {
    unit=$dotfiles_root/desktop/.config/containers/systemd/glance.container
    cfg=$dotfiles_root/desktop/.config/glance/glance.yml
    [ -f "$unit" ]
    run grep -qx 'Image=docker.io/glanceapp/glance:v0.8.8' "$unit"
    assert_success
    run grep -qx 'PublishPort=127.0.0.1:8099:8080' "$unit"
    assert_success
    # A second bare PublishPort would expose the page on every interface.
    run grep -c '^PublishPort=' "$unit"
    assert_output 1
    run grep -qx 'Volume=%h/.config/glance:/app/config:ro,Z' "$unit"
    assert_success
    run grep -qx 'WantedBy=default.target' "$unit"
    assert_success
    # The published container port must be the one Glance listens on.
    [ "$(sed -n 's/^PublishPort=.*:\([0-9]*\)$/\1/p' "$unit")" = \
        "$(sed -n 's/^  port: \([0-9]*\)$/\1/p' "$cfg")" ]
}

@test "the Glance page is the clock and is deployed" {
    cfg=$dotfiles_root/desktop/.config/glance/glance.yml
    [ -f "$cfg" ]
    run grep -qx '          - type: clock' "$cfg"
    assert_success
    run grep -qx '            hour-format: 24h' "$cfg"
    assert_success
    [ -f "$home/.config/glance/glance.yml" ]
    # The container mounts this directory; a symlink into the checkout would
    # dangle inside it.
    [ ! -L "$home/.config/glance/glance.yml" ]
    [ -L "$home/.config/containers/systemd/glance.container" ]
}

@test "the custom start page is gone" {
    [ ! -e "$dotfiles_root/desktop/.config/thunderbird/home.html.tera" ]
    run grep -q 'home.html' "$dotfiles_root/global/conf.d/dotfiles.toml"
    assert_failure
}

@test "the script gives Dolphin its KDE files and the checkouts" {
    fakes
    run_theme
    assert_success
    run grep -qx 'flatpak override --user --filesystem=xdg-config/kdeglobals:ro --filesystem=xdg-data/color-schemes:ro --filesystem=xdg-data/kio/servicemenus:ro --nofilesystem=/srv --filesystem=~/Repos:rw --filesystem=~/Sync:rw org.kde.dolphin' "$FAKE_LOG"
    assert_success
}

@test "the script gives Sushi read-only access to what Dolphin shows" {
    fakes
    run_theme
    assert_success
    run grep -qx 'flatpak override --user --nofilesystem=/srv --filesystem=~/Repos:ro --filesystem=~/Sync:ro --filesystem=/media:ro --filesystem=/run/media:ro org.gnome.NautilusPreviewer' "$FAKE_LOG"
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
    run grep -cx 'flatpak override --user --nofilesystem=/srv --filesystem=~/Repos:ro --filesystem=~/Sync:ro --filesystem=/media:ro --filesystem=/run/media:ro org.gnome.NautilusPreviewer' "$FAKE_LOG"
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

# The key Dolphin derives from the deployed menu: servicemenu_<file>::<Actions>.
preview_key() {
    local menu=$dotfiles_root/desktop/.local/share/kio/servicemenus/sushi-preview.desktop
    local action
    action=$(sed -n 's/^Actions=\([^;]*\);.*/\1/p' "$menu")
    printf 'servicemenu_%s::%s\n' "${menu##*/}" "$action"
}

@test "the script writes the Space binding into Dolphin's kxmlgui document" {
    fakes
    run_theme
    assert_success
    xrc=$home/.var/app/org.kde.dolphin/data/kxmlgui5/dolphin/dolphinui.rc
    [ -f "$xrc" ]
    run grep -q "<Action name=\"$(preview_key)\" shortcut=\"Space\"/>" "$xrc"
    assert_success
}

@test "Space is freed from Dolphin's selection toggle" {
    fakes
    run_theme
    assert_success
    run grep -q '<Action name="toggle_selection_mode" shortcut="Shift+Space"/>' \
        "$home/.var/app/org.kde.dolphin/data/kxmlgui5/dolphin/dolphinui.rc"
    assert_success
}

@test "an existing kxmlgui document keeps its actions" {
    fakes
    xrc=$BATS_TEST_TMPDIR/home/.var/app/org.kde.dolphin/data/kxmlgui5/dolphin/dolphinui.rc
    mkdir -p "${xrc%/*}"
    printf '<gui version="202" name="dolphin">\n  <ActionProperties scheme="Default">\n    <Action name="other" shortcut="Ctrl+O"/>\n  </ActionProperties>\n</gui>\n' >"$xrc"
    run_theme
    assert_success
    run grep -q "<Action name=\"$(preview_key)\" shortcut=\"Space\"/>" "$xrc"
    assert_success
    run grep -q '<Action name="other" shortcut="Ctrl+O"/>' "$xrc"
    assert_success
    run grep -c '<ActionProperties ' "$xrc"
    assert_output 1
}

@test "a second run leaves one binding and a user's binding alone" {
    fakes
    run_theme
    assert_success
    run_theme
    assert_success
    xrc=$home/.var/app/org.kde.dolphin/data/kxmlgui5/dolphin/dolphinui.rc
    run grep -c "name=\"$(preview_key)\"" "$xrc"
    assert_output 1

    rm -rf "$home"
    fakes
    mkdir -p "${xrc%/*}"
    printf '<gui version="202" name="dolphin">\n  <ActionProperties scheme="Default">\n    <Action name="%s" shortcut="Ctrl+Space"/>\n  </ActionProperties>\n</gui>\n' "$(preview_key)" >"$xrc"
    run_theme
    assert_success
    run grep -q "name=\"$(preview_key)\" shortcut=\"Ctrl+Space\"" "$xrc"
    assert_success
}

icon_fixture() {
    src=$BATS_TEST_TMPDIR/icons-src
    mkdir -p "$src/icons/rose-pine-moon-icons"
    printf '[Icon Theme]\nName=rose-pine-moon-icons\n' >"$src/icons/rose-pine-moon-icons/index.theme"
    printf 'junk\n' >"$src/icons/rose-pine-moon-icons/._junk"
    printf 'junk\n' >"$src/icons/._topjunk"
    tar -czf "$BATS_TEST_TMPDIR/icons.tar.gz" -C "$src" icons
    FAKE_ICONS=$BATS_TEST_TMPDIR/icons.tar.gz
    export FAKE_ICONS
    printf '#!/bin/sh\nprintf "curl\\n" >>"$FAKE_LOG"\nout=\nwhile [ $# -gt 0 ]; do case $1 in -o) out=$2; shift 2 ;; *) shift ;; esac; done\ncp "$FAKE_ICONS" "$out"\n' >"$fake/curl"
    chmod +x "$fake/curl"
}

@test "the script installs the pinned icon pack once" {
    fakes
    icon_fixture
    run_theme
    assert_success
    [ -f "$home/.local/share/icons/rose-pine-moon-icons/index.theme" ]
    [ ! -e "$home/.local/share/icons/rose-pine-moon-icons/._junk" ]
    [ ! -e "$home/.local/share/icons/._topjunk" ]
    run grep -qx 'gsettings set org.gnome.desktop.interface icon-theme rose-pine-moon-icons' "$FAKE_LOG"
    assert_success
    run grep -c '^curl$' "$FAKE_LOG"
    assert_output 1

    run_theme
    assert_success
    run grep -c '^curl$' "$FAKE_LOG"
    assert_output 1
}

@test "a failed download warns and leaves no icon directory" {
    fakes
    icon_fixture
    printf '#!/bin/sh\nexit 22\n' >"$fake/curl"
    chmod +x "$fake/curl"
    run_theme
    assert_success
    [ ! -e "$home/.local/share/icons/rose-pine-moon-icons" ]
    run grep -qx 'gsettings set org.gnome.desktop.interface icon-theme rose-pine-moon-icons' "$FAKE_LOG"
    assert_failure
}

@test "a digest mismatch installs no icons" {
    fakes
    icon_fixture
    export FAKE_DIGEST_BAD=1
    run_theme
    assert_success
    [ ! -e "$home/.local/share/icons/rose-pine-moon-icons" ]
    run grep -qx 'gsettings set org.gnome.desktop.interface icon-theme rose-pine-moon-icons' "$FAKE_LOG"
    assert_failure
}

@test "an uninstalled Dolphin gets no overrides and no binding" {
    fakes
    export FAKE_ABSENT=org.kde.dolphin
    run_theme
    assert_success
    run grep -q 'override.*org.kde.dolphin' "$FAKE_LOG"
    assert_failure
    [ ! -e "$home/.var/app/org.kde.dolphin/data/kxmlgui5" ]
    run grep -q 'override.*org.gnome.NautilusPreviewer' "$FAKE_LOG"
    assert_success
}

@test "the Umbriel bind launches the flatpak" {
    run grep -qxF '"Mod+O" = "spawn flatpak run org.kde.dolphin"' \
        "$dotfiles_root/desktop/.config/umbriel/config.toml.tera"
    assert_success
}
