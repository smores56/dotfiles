#!/bin/sh
# Install the XDG user dirs every machine gets: the two ~/.config files and the
# directories they name. Runs as the pre-dotfiles hook, before the apply links
# the files.
#
# xdg-user-dirs writes those files itself, and on Fedora its defaults also add
# Desktop, Templates, Public, and Projects. A machine that has logged into a
# desktop session holds regular files there already, and the apply refuses to
# replace a file it does not own, so the checkout takes both: a copy that is not
# this checkout's own link is the package's, and goes.
#
# user-dirs.conf turns the login service off, and a headless machine never runs
# it, so the directories are created here from the same declarative list.
#
# ~/Repos is a plain directory on every machine, including the one that mounts a
# machine-owned workspace at /srv/git; that tree is the machine's, not the
# operator's clone root. A link an earlier bootstrap left behind is not removed
# here: the operator migrates the tree first, then removes the link.
#
# ~/Sync only exists on the Linux desktop: it is the Syncthing file plane, which
# the server does not expose to the account and the work Mac does not run. The
# common user-dirs file still declares the path, so `xdg-user-dir SYNC` answers
# on a desktop that has it. It holds the notes and vault, and the agent is a
# separate user with no access to the owner's home, so the directory is 700.
#
# The Linux desktop also gets the file managers' view of those dirs. Yazi lists
# the filesystem and has no places sidebar, so the XDG trash is exposed as a
# home entry; Dolphin keeps its places in a mutable XBEL, not in user-dirs.dirs,
# so a fresh seed is the only way the custom Repos and Sync keys reach it.
set -eu

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
confdir=${XDG_CONFIG_HOME:-$HOME/.config}
src=$root/common/.config
envs=${DOTFILES_ENVS:-${MISE_ENV:-}}
data_home=${XDG_DATA_HOME:-$HOME/.local/share}
state_home=${XDG_STATE_HOME:-$HOME/.local/state}
case $data_home in /*) ;; *) data_home=$HOME/.local/share ;; esac
case $state_home in /*) ;; *) state_home=$HOME/.local/state ;; esac

log() { printf 'install-user-dirs: %s\n' "$*" >&2; }

xml_escape() {
    printf '%s' "$1" | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g; s/"/\&quot;/g'
}

bookmark() { # href label icon
    places_id=$((places_id + 1))
    printf ' <bookmark href="%s">\n' "$(xml_escape "$1")"
    printf '  <title>%s</title>\n' "$(xml_escape "$2")"
    printf '  <info><metadata owner="http://freedesktop.org"><bookmark:icon name="%s"/></metadata><metadata owner="http://www.kde.org"><ID>dotfiles/%s</ID><isSystemItem>true</isSystemItem></metadata></info>\n' "$(xml_escape "$3")" "$places_id"
    printf ' </bookmark>\n'
}

place() { # dir label icon
    [ -n "$1" ] && [ -d "$1" ] || return 0
    case $1 in
        "$HOME"|"$HOME/") return 0 ;;
    esac
    bookmark "file://$1" "$2" "$3"
}

# Only dirs the repository's user-dirs file declares; an ambient XDG_MUSIC_DIR
# in the bootstrap environment must not add back a dir that file omits.
place_declared() { # name label icon
    case " $names " in
        *" $1 "*) eval "dir=\${$1-}"; place "$dir" "$2" "$3" ;;
    esac
}

install_trash_link() {
    trash=$data_home/Trash
    (umask 077 && mkdir -p "$trash/files" "$trash/info")
    chmod 700 "$trash" "$trash/files" "$trash/info"
    if [ ! -e "$HOME/Trash" ] && [ ! -L "$HOME/Trash" ]; then
        ln -s "$trash/files" "$HOME/Trash"
    fi
}

# KFilePlacesModel seeds its system bookmarks only when the XBEL is new or its
# format version moves; a machine that has opened Dolphin keeps the old default
# set forever. Seed the managed set once, leave a stamp, then leave the file to
# Dolphin so places the operator adds later survive.
seed_dolphin_places() {
    places=$data_home/user-places.xbel
    stamp=$state_home/dotfiles/dolphin-places.v1
    if [ -L "$places" ]; then
        log "$places is a symlink; leaving it alone"
        return 0
    fi
    if [ -f "$stamp" ] && [ -f "$places" ]; then
        return 0
    fi

    # A file the previous seed already manages gets the stamp, not a rewrite.
    if [ -f "$places" ] &&
        grep -q '<title>Root</title>' "$places" &&
        grep -q '<title>Trash</title>' "$places" &&
        grep -q '<GroupState-Devices-IsHidden>true</GroupState-Devices-IsHidden>' "$places"; then
        mkdir -p "${stamp%/*}"
        : >"$stamp"
        return 0
    fi

    # Dolphin's system bookmarks all carry isSystemItem. A file with more
    # bookmarks than that has operator places; replacing it would lose them.
    if [ -f "$places" ]; then
        bookmarks=$(grep -c '<bookmark ' "$places" || true)
        system=$(grep -c '<isSystemItem>true</isSystemItem>' "$places" || true)
        if [ "$bookmarks" -gt "$system" ]; then
            log "$places has operator places; leaving it alone"
            mkdir -p "${stamp%/*}"
            : >"$stamp"
            return 0
        fi
        # The stock file is ours to replace, but keep it for the operator.
        cp -p "$places" "$places.before-dotfiles"
    fi

    mkdir -p "$data_home"
    tmp=$(mktemp "$data_home/user-places.xbel.XXXXXX")
    places_id=0
    {
        cat <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE xbel>
<xbel xmlns:bookmark="http://www.freedesktop.org/standards/desktop-bookmarks" xmlns:kdepriv="http://www.kde.org/kdepriv" xmlns:mime="http://www.freedesktop.org/standards/shared-mime-info">
 <info>
  <metadata owner="http://www.kde.org">
   <kde_places_version>4</kde_places_version>
   <GroupState-Places-IsHidden>false</GroupState-Places-IsHidden>
   <GroupState-Remote-IsHidden>false</GroupState-Remote-IsHidden>
   <GroupState-Devices-IsHidden>true</GroupState-Devices-IsHidden>
   <GroupState-RemovableDevices-IsHidden>false</GroupState-RemovableDevices-IsHidden>
   <GroupState-Tags-IsHidden>false</GroupState-Tags-IsHidden>
   <GroupState-SearchFor-IsHidden>false</GroupState-SearchFor-IsHidden>
   <GroupState-RecentlySaved-IsHidden>true</GroupState-RecentlySaved-IsHidden>
   <withBaloo>true</withBaloo>
   <withRecentlyUsed>true</withRecentlyUsed>
  </metadata>
 </info>
EOF
        bookmark "file://$HOME" Home user-home
        place_declared XDG_DESKTOP_DIR Desktop user-desktop
        place_declared XDG_DOCUMENTS_DIR Documents folder-documents
        place_declared XDG_DOWNLOAD_DIR Downloads folder-downloads
        place_declared XDG_MUSIC_DIR Music folder-music
        place_declared XDG_PICTURES_DIR Pictures folder-pictures
        place_declared XDG_VIDEOS_DIR Videos folder-videos
        place_declared XDG_TEMPLATES_DIR Templates folder-templates
        place_declared XDG_PUBLICSHARE_DIR Public folder-publicshare
        place_declared XDG_REPOS_DIR Repos folder-git
        place_declared XDG_SYNC_DIR Sync folder-sync
        bookmark "trash:/" Trash user-trash
        bookmark "file:///" Root drive-harddisk-root
        printf '</xbel>\n'
    } >"$tmp"
    mv -- "$tmp" "$places"
    mkdir -p "${stamp%/*}"
    : >"$stamp"
}

sync=false
case ",$envs," in
    *,desktop-linux,*) sync=true ;;
esac

for name in user-dirs.dirs user-dirs.conf; do
    dest=$confdir/$name
    if [ -L "$dest" ] && [ "$(readlink "$dest")" = "$src/$name" ]; then
        continue
    fi
    if [ -e "$dest" ] || [ -L "$dest" ]; then
        rm -f -- "$dest"
        log "replaced the copy at $dest"
    fi
done

# The names first: sourcing is what expands the values' "$HOME".
names=$(sed -n 's/^\(XDG_[A-Z][A-Z0-9_]*_DIR\)=.*/\1/p' "$src/user-dirs.dirs" | tr '\n' ' ')
# shellcheck source=/dev/null
. "$src/user-dirs.dirs"

for name in $names; do
    eval "dir=\${$name:-}"
    [ "$name" = XDG_SYNC_DIR ] && [ "$sync" = false ] && continue
    if [ -n "$dir" ] && [ ! -L "$dir" ]; then
        if [ "$name" = XDG_SYNC_DIR ]; then
            (umask 077 && mkdir -p "$dir")
            chmod 700 "$dir"
        else
            mkdir -p "$dir"
        fi
    fi
done

if [ "$sync" = true ]; then
    install_trash_link
    seed_dolphin_places
fi

# The OpenCode client stores the owner's sessions, state and cache here. The
# agent is a separate user with only ~/Documents shared, so these three
# directories are 700 and the client inherits umask 077.
(
    umask 077
    for dir in "$HOME/.local/share/opencode" "$HOME/.local/state/opencode" \
        "$HOME/.cache/opencode"; do
        mkdir -p "$dir"
        chmod 700 "$dir"
    done
)

if [ -L "$HOME/Repos" ]; then
    log "$HOME/Repos is a symlink (~/Repos); migrate the tree it names, then remove the link"
fi
if [ -L "$HOME/Sync" ]; then
    log "$HOME/Sync is a symlink (~/Sync); remove it once the file plane is migrated"
fi
