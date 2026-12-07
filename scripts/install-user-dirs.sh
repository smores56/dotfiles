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
set -eu

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
confdir=${XDG_CONFIG_HOME:-$HOME/.config}
src=$root/home/.config

log() { printf 'install-user-dirs: %s\n' "$*" >&2; }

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
names=$(sed -n 's/^\(XDG_[A-Z][A-Z0-9_]*_DIR\)=.*/\1/p' "$src/user-dirs.dirs")
# shellcheck source=/dev/null
. "$src/user-dirs.dirs"

for name in $names; do
    eval "dir=\${$name:-}"
    if [ -n "$dir" ]; then
        mkdir -p "$dir"
    fi
done
