#!/bin/sh
# Installs the pinned Zellij bar controller plugin into the Zellij plugin dir.
#
# The wasm is a release asset, not a dotfile: mise installs the checkout and the
# plugin sits beside Zellij's builtin wasm files. The digest below is the pin;
# the URL is only its address, so a moved tag or replaced asset fails here
# instead of running. The stamp makes the bootstrap a no-op once the installed
# file matches.
set -eu

version=1
sha256=ec6e2aa49551253cce76677a22d175d1ceed4c7a93c2339f04a59cf48754954d

# Test seams: a local file:// release, its digest, and the install target. The
# committed pin and platform path stay the defaults, so a run without them
# verifies the real asset.
base=${ZELLIJ_BAR_CONTROLLER_BASE_URL:-https://github.com/smores56/dotfiles/releases/download/bar-controller-v$version}
expected=${ZELLIJ_BAR_CONTROLLER_SHA256:-$sha256}
# Zellij's ProjectDirs: Linux follows XDG, macOS uses Application Support.
case $(uname -s) in
    Darwin) plugin_dir="$HOME/Library/Application Support/Zellij/plugins" ;;
    *) plugin_dir=${XDG_DATA_HOME:-$HOME/.local/share}/zellij/plugins ;;
esac
plugin_dir=${ZELLIJ_BAR_CONTROLLER_PLUGIN_DIR:-$plugin_dir}
dest=$plugin_dir/bar-controller.wasm
stamp=${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles/zellij-bar-controller.stamp

log() { printf 'zellij-bar-controller: %s\n' "$*" >&2; }

digest() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | cut -d' ' -f1
    else
        shasum -a 256 "$1" | cut -d' ' -f1
    fi
}

installed=
if [ -f "$dest" ]; then
    installed=$(digest "$dest")
fi
if [ "$installed" = "$expected" ] &&
    [ "$(cat "$stamp" 2>/dev/null)" = "$version $expected $installed" ]; then
    exit 0
fi

tmp=$(mktemp "${TMPDIR:-/tmp}/zellij-bar-controller.XXXXXX")
trap 'rm -f "$tmp"' EXIT
if ! curl -fsSL --retry 3 --connect-timeout 10 -o "$tmp" "$base/bar-controller.wasm"; then
    log "could not download $base/bar-controller.wasm"
    exit 1
fi
got=$(digest "$tmp")
if [ "$got" != "$expected" ]; then
    log "checksum mismatch for $base/bar-controller.wasm: expected $expected, got $got"
    exit 1
fi

mkdir -p "$(dirname -- "$dest")" "$(dirname -- "$stamp")"
install -m 0644 "$tmp" "$dest"
printf '%s\n' "$version $expected $got" >"$stamp"
log "installed $dest"
