#!/bin/sh
# The non-dotfile half of the Rosé Pine Moon desktop. A sandbox cannot read the
# host's theme files, so flatpak needs overrides for the rendered CSS, the KDE
# scheme and the icons; GTK3 has no color-scheme, so gsettings picks its dark
# base. Runs after packages from mise.desktop.toml and is idempotent.
set -eu

[ "$(uname -s)" = Linux ] || exit 0
command -v flatpak >/dev/null 2>&1 || exit 0

# Thunderbird is Gecko: the GTK files below never reach its chrome, and its
# Dark theme is Mozilla grey. The palette is the dotfiles' userChrome.css; each
# profile gets a symlink so an edit is one `d` away, and user.js points the start
# page at the desktop's Glance dashboard on loopback. The mount lets the sandbox
# follow the link into ~/.config. Thunderbird only creates its profile on first
# launch, so the post-dotfiles hook reruns this mode: a bootstrap before that
# launch adds the mount and stops.
wire_thunderbird() {
    tb_dir=$HOME/.var/app/org.mozilla.thunderbird_esr/.thunderbird
    flatpak override --user --filesystem=xdg-config/thunderbird:ro \
        org.mozilla.thunderbird_esr
    [ -f "$tb_dir/profiles.ini" ] || return 0
    sed -n 's/^Path=//p' "$tb_dir/profiles.ini" | while IFS= read -r profile; do
        [ -n "$profile" ] || continue
        mkdir -p "$tb_dir/$profile/chrome"
        link=$tb_dir/$profile/chrome/userChrome.css
        if [ -L "$link" ] || [ ! -e "$link" ]; then
            ln -sfn "$HOME/.config/thunderbird/userChrome.css" "$link"
        else
            printf 'thunderbird: leaving %s alone; it is not a dotfiles symlink\n' \
                "$link" >&2
        fi
        # Append once instead of rewriting: user.js is where hand-written prefs
        # live, and Thunderbird reads it on every start. The URL is rewritten in
        # place so an existing block moves off the old file start page.
        user_js=$tb_dir/$profile/user.js
        if grep -qF '// dotfiles: Thunderbird theme' "$user_js" 2>/dev/null; then
            sed -i 's#^user_pref("mailnews.start_page.url", .*$#user_pref("mailnews.start_page.url", "http://127.0.0.1:8099/");#' \
                "$user_js"
        else
            {
                printf '\n// dotfiles: Thunderbird theme; leave this block in place.\n'
                printf '%s\n' 'user_pref("toolkit.legacyUserProfileCustomizations.stylesheets", true);'
                printf '%s\n' 'user_pref("mailnews.start_page.enabled", true);'
                printf '%s\n' 'user_pref("mailnews.start_page.url", "http://127.0.0.1:8099/");'
            } >>"$user_js"
        fi
    done
}

case ${1:-} in
    --thunderbird) wire_thunderbird; exit 0 ;;
    '') ;;
    *) printf 'usage: %s [--thunderbird]\n' "$0" >&2; exit 2 ;;
esac

# Every flatpak reads the GTK CSS and the icon pack at its own XDG paths, so
# mount the host directories there instead of copying them in.
flatpak override --user --filesystem=xdg-config/gtk-3.0:ro
flatpak override --user --filesystem=xdg-config/gtk-4.0:ro
flatpak override --user --filesystem=xdg-data/icons:ro

# Dolphin is Qt: it reads kdeglobals, the scheme directory, and the service
# menus; it must write to the checkouts in ~/Repos and the share in ~/Sync.
# /srv held both before they moved home, so its old grant is dropped.
if flatpak info org.kde.dolphin >/dev/null 2>&1; then
    flatpak override --user \
        --filesystem=xdg-config/kdeglobals:ro \
        --filesystem=xdg-data/color-schemes:ro \
        --filesystem=xdg-data/kio/servicemenus:ro \
        --nofilesystem=/srv \
        --filesystem=~/Repos:rw \
        --filesystem=~/Sync:rw \
        org.kde.dolphin

    # Dolphin is an XMLGUI client: its shortcuts live in the kxmlgui state
    # document, not dolphinrc (KActionCollection::readSettings only runs for
    # clients without an XML file). A local dolphinui.rc carrying only
    # ActionProperties is merged into the built-in UI document at startup.
    # Space opens Sushi; toggle_selection_mode owns Space by default, so move
    # it unless the user already chose a chord.
    xrc=$HOME/.var/app/org.kde.dolphin/data/kxmlgui5/dolphin/dolphinui.rc
    key=servicemenu_sushi-preview.desktop::Preview
    if [ -f "$xrc" ] && grep -qF "name=\"$key\"" "$xrc"; then
        :
    else
        mkdir -p "${xrc%/*}"
        actions="    <Action name=\"$key\" shortcut=\"Space\"/>"
        grep -qF 'name="toggle_selection_mode"' "$xrc" 2>/dev/null \
            || actions="$actions
    <Action name=\"toggle_selection_mode\" shortcut=\"Shift+Space\"/>"
        if [ ! -f "$xrc" ]; then
            printf '<gui version="1" name="dolphin">\n  <ActionProperties scheme="Default">\n%s\n  </ActionProperties>\n</gui>\n' "$actions" >"$xrc"
        elif grep -qF '</ActionProperties>' "$xrc"; then
            awk -v actions="$actions" '
                { print }
                /<\/ActionProperties>/ && !added { print actions; added = 1 }
            ' "$xrc" >"$xrc.new" && mv "$xrc.new" "$xrc"
        else
            awk -v actions="$actions" '
                { print }
                /<gui/ && !added { print "  <ActionProperties scheme=\"Default\">"; print actions; print "  </ActionProperties>"; added = 1 }
            ' "$xrc" >"$xrc.new" && mv "$xrc.new" "$xrc"
        fi
        chmod 600 "$xrc"
    fi
fi

# Sushi previews whatever Dolphin shows, so it needs the same paths read-only.
if flatpak info org.gnome.NautilusPreviewer >/dev/null 2>&1; then
    flatpak override --user \
        --nofilesystem=/srv \
        --filesystem=~/Repos:ro \
        --filesystem=~/Sync:ro \
        --filesystem=/media:ro \
        --filesystem=/run/media:ro \
        org.gnome.NautilusPreviewer
fi

# The icon pack is a 33 MB release tarball (189 MB extracted) and its sha256 is
# pinned; a stamp in the state dir keeps a bootstrap from refetching it. The
# macOS packaging leaves AppleDouble files, which are junk to an icon theme.
icon_url=https://github.com/rose-pine/gtk/releases/download/v2.2.0/rose-pine-moon-icons.tar.gz
icon_sha=2953cecf761814cb429921f09832f32f38d80f5ee40acfd7bca5422979b44d40
icon_dir=$HOME/.local/share/icons
icon_stamp=${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles/icons.sha256
if [ "$(cat "$icon_stamp" 2>/dev/null)" != "$icon_sha" ] \
        || [ ! -f "$icon_dir/rose-pine-moon-icons/index.theme" ]; then
    tmp=$(mktemp -d)
    if command -v curl >/dev/null 2>&1 \
            && curl -fsSL "$icon_url" -o "$tmp/icons.tar.gz" 2>/dev/null \
            && printf '%s  %s\n' "$icon_sha" "$tmp/icons.tar.gz" | sha256sum -c - >/dev/null 2>&1; then
        mkdir -p "$icon_dir"
        rm -rf "$icon_dir/rose-pine-moon-icons"
        tar --warning=no-unknown-keyword -xzf "$tmp/icons.tar.gz" \
            -C "$icon_dir" --strip-components=1 --exclude='*/._*' --exclude='._*'
        mkdir -p "${icon_stamp%/*}"
        printf '%s\n' "$icon_sha" >"$icon_stamp"
    else
        printf '%s\n' "the Rosé Pine icon pack is unavailable; GTK icons stay Adwaita" >&2
    fi
    rm -rf "$tmp"
fi

# GTK3 ignores color-scheme. adw-gtk3-dark is its dark base and the extension
# that provides it is a declared package, so sandboxed GTK3 apps find it too.
wire_thunderbird
if command -v gsettings >/dev/null 2>&1; then
    gsettings set org.gnome.desktop.interface gtk-theme adw-gtk3-dark || true
    if [ -f "$icon_dir/rose-pine-moon-icons/index.theme" ]; then
        gsettings set org.gnome.desktop.interface icon-theme rose-pine-moon-icons || true
    fi
fi
