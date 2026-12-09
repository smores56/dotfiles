#!/bin/sh
# Install browse for OpenCode's MCP setup. The MCP entry is in the dotfiles;
# this only supplies the self-updating binary. Linux + Flatpak Waterfox only:
# browse's Firefox driver is what this machine drives, and the work Mac gets
# neither. --agent none keeps the installer out of agent configs.
set -eu

log() { printf 'install-opencode-browse: %s\n' "$*" >&2; }

[ "$(uname -s)" = Linux ] || exit 0
bin=${XDG_BIN_HOME:-$HOME/.local/bin}/browse
[ -x "$bin" ] && exit 0
command -v curl >/dev/null 2>&1 || {
    log "curl is missing; browse stays uninstalled"
    exit 0
}
command -v flatpak >/dev/null 2>&1 || exit 0
flatpak info net.waterfox.waterfox >/dev/null 2>&1 || exit 0

tmp=$(mktemp "${TMPDIR:-/tmp}/browse-install.XXXXXX")
trap 'rm -f "$tmp"' 0 HUP INT TERM
if ! curl -fsSL -o "$tmp" https://opencode.ai/browse/install; then
    log "could not download the installer"
    exit 1
fi
bash "$tmp" --agent none --no-open --no-wait --no-modify-path
[ -x "$bin" ] || {
    log "the installer finished but $bin is missing"
    exit 1
}
log "installed $bin"
