#!/bin/sh
# Link the opencode plugins directory to ~/.config/opencode/plugins.
# mise symlinks individual dotfiles but not directories containing them, so
# plugins/ is linked here instead of by mise's bootstrap.
#
# The checkout is optional on a fresh machine (this script exits 0 without it),
# and existing plugins are merged, not replaced.
set -eu

config_dir=${XDG_CONFIG_HOME:-$HOME/.config}
dotfiles=$HOME/Repos/github.com/smores56/dotfiles
source_plugins=$dotfiles/common/.config/opencode/plugins
target_plugins=$config_dir/opencode/plugins

# If the checkout doesn't exist or has no plugins yet, exit cleanly.
if [ ! -d "$source_plugins" ]; then
    exit 0
fi

# Remove an existing non-link directory (should not happen, but be safe).
if [ -d "$target_plugins" ] && [ ! -L "$target_plugins" ]; then
    if rmdir "$target_plugins" 2>/dev/null; then
        : # directory was empty, removed
    else
        printf 'link-opencode-plugins: %s is a non-empty directory; remove it and re-run bootstrap\n' "$target_plugins" >&2
        exit 1
    fi
fi

# Link the directory.
install -d "$config_dir/opencode"
ln -sfn "$source_plugins" "$target_plugins"
