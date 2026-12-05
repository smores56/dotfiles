#!/bin/sh
# The non-dotfile half of the Rosé Pine Moon desktop. A sandbox cannot read the
# host's theme files, so flatpak needs overrides for the rendered CSS, the KDE
# scheme and the icon pack; GTK3 has no color-scheme, so gsettings picks its
# dark base. Runs after packages from mise.desktop.toml and is idempotent.
set -eu

[ "$(uname -s)" = Linux ] || exit 0
command -v flatpak >/dev/null 2>&1 || exit 0

# Every flatpak reads the GTK CSS and the icon pack at its own XDG paths, so
# mount the host directories there instead of copying them in.
flatpak override --user --filesystem=xdg-config/gtk-3.0:ro
flatpak override --user --filesystem=xdg-config/gtk-4.0:ro
flatpak override --user --filesystem=xdg-data/icons:ro

# Dolphin is Qt: it reads kdeglobals, the scheme directory, and the service
# menus; /srv holds the checkouts, and the file manager must write there.
if flatpak info org.kde.dolphin >/dev/null 2>&1; then
    flatpak override --user \
        --filesystem=xdg-config/kdeglobals:ro \
        --filesystem=xdg-data/color-schemes:ro \
        --filesystem=xdg-data/kio/servicemenus:ro \
        --filesystem=/srv:rw \
        org.kde.dolphin

    # Dolphin has no declarative shortcut for service menus: it keys one in its
    # own config by the action's object name, so write the Space binding once.
    # A binding the user already set is left alone.
    rc=$HOME/.var/app/org.kde.dolphin/config/dolphinrc
    key=servicemenu_sushi-preview.desktop::Preview
    if [ -f "$rc" ] && grep -qF "$key=" "$rc"; then
        :
    elif [ -f "$rc" ]; then
        awk -v key="$key" '
            { print }
            $0 == "[Shortcuts]" && !added { print key "=Space"; added = 1 }
            END { if (!added) print "[Shortcuts]\n" key "=Space" }
        ' "$rc" >"$rc.new"
        mv "$rc.new" "$rc"
    else
        mkdir -p "${rc%/*}"
        printf '[Shortcuts]\n%s=Space\n' "$key" >"$rc"
    fi
fi

# Sushi previews whatever Dolphin shows, so it needs the same paths read-only.
if flatpak info org.gnome.NautilusPreviewer >/dev/null 2>&1; then
    flatpak override --user \
        --filesystem=/srv:ro \
        --filesystem=/media:ro \
        --filesystem=/run/media:ro \
        org.gnome.NautilusPreviewer
fi

# GTK3 ignores color-scheme. adw-gtk3-dark is its dark base, and flatpak pulls
# the matching org.gtk.Gtk3theme extension for sandboxed apps.
if command -v gsettings >/dev/null 2>&1; then
    gsettings set org.gnome.desktop.interface gtk-theme adw-gtk3-dark
fi
