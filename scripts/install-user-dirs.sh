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
# home entry; Thunar's sidebar reads the XDG user dirs themselves.
set -eu

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
confdir=${XDG_CONFIG_HOME:-$HOME/.config}
src=$root/common/.config
envs=${DOTFILES_ENVS:-${MISE_ENV:-}}
data_home=${XDG_DATA_HOME:-$HOME/.local/share}
case $data_home in /*) ;; *) data_home=$HOME/.local/share ;; esac

log() { printf 'install-user-dirs: %s\n' "$*" >&2; }

install_trash_link() {
    trash=$data_home/Trash
    (umask 077 && mkdir -p "$trash/files" "$trash/info")
    chmod 700 "$trash" "$trash/files" "$trash/info"
    if [ ! -e "$HOME/Trash" ] && [ ! -L "$HOME/Trash" ]; then
        ln -s "$trash/files" "$HOME/Trash"
    fi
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
