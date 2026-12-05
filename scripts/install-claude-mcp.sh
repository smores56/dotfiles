#!/bin/sh
# Register the agents MCP server with Claude Code at user scope, when both are
# present. bootstrap-task.sh runs this after dotfiles, so the server symlink
# exists by then. Safe to repeat: the entry is removed and re-added so a changed
# command or env lands. Skipping is normal on a machine without Claude.
set -eu

log() { printf 'install-claude-mcp: %s\n' "$*" >&2; }

command -v claude >/dev/null 2>&1 || exit 0

server=${AGENTS_MCP_BIN:-$HOME/.local/bin/agents-mcp}
[ -x "$server" ] || exit 0

session=${AGENTS_SESSION:-$(hostname -s)}

# A missing entry is the normal first run; only the add below matters.
claude mcp remove agents --scope user >/dev/null 2>&1 || true
claude mcp add --scope user --env "AGENTS_SESSION=$session" --transport stdio \
    agents -- "$server" >/dev/null
log "registered agents ($session) -> $server"
