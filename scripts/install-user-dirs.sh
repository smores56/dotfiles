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
# A machine that mounts its own data plane at /srv/git and /srv/files
# (smortress's ZFS datasets) gets ~/Repos and ~/Sync as links to it instead; the
# platform never writes into $HOME, so the link is this script's. A link that is
# already there is left alone, even before its target is mounted.
#
# On macOS ~/Sync is Google Drive's folder, which the app keeps under
# ~/Library/CloudStorage and will not move, or it is absent: a plain ~/Sync
# beside Drive would be a second, unsynced place for files.
set -eu

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
confdir=${XDG_CONFIG_HOME:-$HOME/.config}
src=$root/common/.config

srv=${USER_DIRS_SRV:-/srv}
os=${USER_DIRS_OS:-$(uname -s)}

log() { printf 'install-user-dirs: %s\n' "$*" >&2; }

# link_dir <dir> <target>: point dir at target, replacing only an empty dir.
link_dir() {
    [ -L "$1" ] && return 0
    if [ -d "$1" ]; then
        rmdir "$1" 2>/dev/null || { log "$1 is not empty; not linking it to $2"; return 0; }
    fi
    ln -s "$2" "$1"
}

# link_mounted <dir> <target>: link_dir when the machine mounts target.
link_mounted() {
    command -v mountpoint >/dev/null 2>&1 || return 0
    mountpoint -q "$2" || return 0
    link_dir "$1" "$2"
}

# link_drive: ~/Sync to the one Google Drive folder, if there is exactly one.
link_drive() {
    set -- "$HOME"/Library/CloudStorage/GoogleDrive-*/
    [ -d "$1" ] || return 0
    if [ $# -gt 1 ]; then
        log "more than one Google Drive folder; not linking $HOME/Sync"
        return 0
    fi
    link_dir "$HOME/Sync" "${1%/}"
}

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

case $os in
    Darwin) link_drive ;;
    *)
        link_mounted "$HOME/Repos" "$srv/git"
        link_mounted "$HOME/Sync" "$srv/files"
        ;;
esac

# The names first: sourcing is what expands the values' "$HOME".
names=$(sed -n 's/^\(XDG_[A-Z][A-Z0-9_]*_DIR\)=.*/\1/p' "$src/user-dirs.dirs")
# shellcheck source=/dev/null
. "$src/user-dirs.dirs"

for name in $names; do
    eval "dir=\${$name:-}"
    [ "$os" = Darwin ] && [ "$name" = XDG_SYNC_DIR ] && continue
    if [ -n "$dir" ] && [ ! -L "$dir" ]; then
        mkdir -p "$dir"
    fi
done
