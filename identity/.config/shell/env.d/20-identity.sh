# Personal machines reach the terminal and the OpenCode server over the
# tailnet; the work Mac has neither. The terminal path is the session name, so
# it tracks smortress's `hostname -s`. smortress is the OpenCode server itself,
# so its shim stays on the local service.
export ZELLIJ_REMOTE_URL=https://terminal.stonecat-jazz.ts.net/smortress
export OPENCODE_REMOTE_URL=https://opencode.stonecat-jazz.ts.net
