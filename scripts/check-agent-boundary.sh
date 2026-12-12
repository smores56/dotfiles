#!/bin/sh
# check-agent-boundary: prove the agent boundary on one host.
#
# shellcheck disable=SC2016  # the bash -c snippets expand their own $0/$1/$users
set -eu

if [ "$(id -u)" -ne 0 ]; then
    printf 'check-agent-boundary: run as root\n' >&2
    exit 1
fi

failures=0
check() {
    name=$1
    shift
    if "$@" >/dev/null 2>&1; then
        printf 'ok   %s\n' "$name"
    else
        printf 'FAIL %s\n' "$name"
        failures=$((failures + 1))
    fi
}

owner=smores
owner_home=$(getent passwd "$owner" | cut -d: -f6)
agent_home=$(getent passwd agent | cut -d: -f6)
group=$(id -gn "$owner")
config=$owner_home/.config/opencode

server_users() {
    pids=$(pgrep -f 'opencode(-cli)? serve( |$)' || true)
    [ -n "$pids" ] || return 0
    # shellcheck disable=SC2086  # one PID per word is the argument list
    ps -o user= -p $pids | sort -u
}

check "agent exists in the owner's group" test "$(id -gn agent)" = "$group"
check "agent is not in wheel" bash -c "! id -nG agent | tr ' ' '\n' | grep -qx wheel"
check "agent cannot sudo" bash -c '! runuser -u agent -- sudo -n true 2>/dev/null'
check "the owner's home is 750" test "$(stat -c %a "$owner_home")" = 750
check "the agent's home is 700" test "$(stat -c %a "$agent_home")" = 700
check "the agent reads the shared repositories" \
    runuser -u agent -- test -r "$owner_home/Repos/github.com/smores56/dotfiles/README.md"
check "the agent writes the shared repositories" \
    runuser -u agent -- sh -c 'f="$0/write-test.$$"; : >"$f" && rm -f "$f"' \
    "$owner_home/Repos/github.com/smores56/dotfiles"
check "the agent's OpenCode binary is executable" test -x "$agent_home/.opencode/bin/opencode"
check "the agent's service config is 600" \
    test "$(stat -c %a "$agent_home/.config/opencode/service.json")" = 600

check "the assistant password is 600" \
    test "$(stat -c %a "$config/assistant-password")" = 600
check "the agent cannot read the assistant password" \
    runuser -u agent -- test ! -r "$config/assistant-password"
for dir in "$owner_home/.local/share/opencode" "$owner_home/.local/state/opencode" \
    "$owner_home/.cache/opencode"; do
    check "the client store $dir is 700" test "$(stat -c %a "$dir")" = 700
    check "the agent cannot enter $dir" runuser -u agent -- test ! -r "$dir"
done
check "the session-bridge plugin is 644" \
    test "$(stat -c %a "$config/plugins/session-bridge/index.ts")" = 644
check "the session-bridge plugin is a regular file" \
    test ! -L "$config/plugins/session-bridge/index.ts"
check "the agent cannot write the plugin" \
    runuser -u agent -- test ! -w "$config/plugins/session-bridge/index.ts"
for file in opencode.json cli.json AGENTS.md; do
    check "the client config $file is 644" test "$(stat -c %a "$config/$file")" = 644
    check "the client config $file is a regular file" test ! -L "$config/$file"
    check "the agent cannot write $file" runuser -u agent -- test ! -w "$config/$file"
done
for launcher in opencode opencode-local opencode-assistant; do
    check "the launcher $launcher is 755" \
        test "$(stat -c %a "$owner_home/.local/bin/$launcher")" = 755
    check "the launcher $launcher is a regular file" \
        test ! -L "$owner_home/.local/bin/$launcher"
    check "the agent cannot write $launcher" \
        runuser -u agent -- test ! -w "$owner_home/.local/bin/$launcher"
done
for dir in "$owner_home/.config" "$config" "$owner_home/.local/bin"; do
    check "the parent $dir is not group-writable" \
        bash -c '[ $((0$(stat -c %a "$0") & 0020)) -eq 0 ]' "$dir"
done
check "the assistant client answers" \
    runuser -u smores -- "$owner_home/.local/bin/opencode-assistant" --version

host=$(uname -n)
case $host in
    smorespro | smortress) ;;
    *) printf 'check-agent-boundary: unknown host %s\n' "$host" >&2; exit 1 ;;
esac
if [ "$host" = smorespro ]; then
    for launcher in opencode-rune opencode-rune-seed; do
        check "the desktop launcher $launcher is 755" \
            test "$(stat -c %a "$owner_home/.local/bin/$launcher")" = 755
        check "the desktop launcher $launcher is a regular file" \
            test ! -L "$owner_home/.local/bin/$launcher"
        check "the agent cannot write $launcher" \
            runuser -u agent -- test ! -w "$owner_home/.local/bin/$launcher"
    done
    check "the Rune wrapper disables the app-spawned server" \
        grep -q 'OPENCODE_NO_LOCAL_SERVER=1' "$owner_home/.local/bin/opencode-rune"
    check "the Rune wrapper seeds the coding and assistant passwords" \
        grep -q 'assistant_password' "$owner_home/.local/bin/opencode-rune"
    check "the Rune desktop entry is installed" \
        test -f "$owner_home/.local/share/applications/dev.opencode.rune.desktop"
    check "the OpenCode scheme handler is Rune" \
        grep -qx 'x-scheme-handler/opencode=dev.opencode.rune.desktop' \
        "$owner_home/.config/mimeapps.list"
    check "the retired Electron launcher is gone" \
        test ! -e "$owner_home/.local/bin/opencode-desktop"
    check "the retired OpenCode desktop entry is gone" \
        test ! -e "$owner_home/.local/share/applications/ai.opencode.desktop"
    check "the retired Electron AppImages are gone" \
        bash -c '! ls "$0"/Applications/opencode-desktop-linux-*.AppImage >/dev/null 2>&1' \
        "$owner_home"
    check "the local coding server listens on 49374" \
        bash -c "ss -ltn | grep -q '127.0.0.1:49374'"
    check "the owner's ~/Sync is 700" \
        test "$(stat -c %a "$owner_home/Sync")" = 700
    check "the agent cannot enter ~/Sync" \
        runuser -u agent -- test ! -r "$owner_home/Sync"
    check "the local coding server runs as agent" test "$(server_users)" = agent
    check "no coding server runs as smores" \
        test -z "$(server_users | grep -x smores || true)"
    check "the local unit pins agent" \
        grep -qx 'ConditionUser=agent' /etc/systemd/user/opencode.service
    check "the agent client reaches the coding server" \
        bash -c 'OPENCODE_PASSWORD=$(cat "$0") "$1" --server http://127.0.0.1:49374 api server.info' \
        "$config/remote-password" "$owner_home/.opencode/bin/opencode"
fi

if [ "$host" = smortress ]; then
    check "the data plane ACL names smores" \
        bash -c 'getfacl -p /srv/files | grep -q "^user:smores:"'
    check "the agent cannot read the vault" \
        runuser -u agent -- test ! -r /srv/files/vault
    check "the agent cannot read the todo list" \
        runuser -u agent -- test ! -r /srv/files/todos
    check "the agent cannot read the book library" \
        runuser -u agent -- test ! -r /srv/books
    for path in /srv/files /srv/files/vault /srv/books /srv/photos /srv/music; do
        check "the assistant reads $path" podman exec agent-local test -r "$path"
    done
    for path in /opt/data/feeds /opt/data/email /opt/data/calendar; do
        check "the assistant reads $path" podman exec agent-local test -r "$path"
    done
    check "the coding unit is installed" \
        test -f /usr/lib/systemd/user/opencode.service
    check "the coding unit pins agent" \
        grep -qx 'ConditionUser=agent' /usr/lib/systemd/user/opencode.service
    check "the coding server listens on 49374" \
        bash -c "ss -ltn | grep -q '127.0.0.1:49374'"
    check "the coding server runs as agent" test "$(server_users)" = agent
    check "no coding server runs as smores" \
        test -z "$(server_users | grep -x smores || true)"
    check "the agent's manager lingers" test -e /var/lib/systemd/linger/agent
    assistant_config=/var/lib/state/agent/local/.config/opencode/opencode.json
    assistant_instructions=/var/lib/state/agent/local/.config/opencode/AGENTS.md
    check "the assistant config is 444" \
        test "$(stat -c %a "$assistant_config")" = 444
    check "the assistant instructions are 444" \
        test "$(stat -c %a "$assistant_instructions")" = 444
    check "the assistant config drops the media sidecar" \
        bash -c '! grep -q agent-media "$0"' "$assistant_config"
    check "the assistant config disables websearch" \
        grep -q '"websearch": false' "$assistant_config"
    check "the assistant config denies fetch_content" \
        grep -q 'tinyfish_fetch_content' "$assistant_config"

    proxy=http://127.0.0.1:18009/mcp
    # TinyFish serves MCP statefully: a bare tools/call is a 400, so open a
    # session before the forwarded-search probe.
    session_headers=$(mktemp)
    trap 'rm -f "$session_headers"' 0
    curl -sS -D "$session_headers" -o /dev/null -X POST \
        -H 'Content-Type: application/json' \
        -H 'Accept: application/json, text/event-stream' \
        --data '{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"agent-boundary-proof","version":"0"}}}' \
        "$proxy" || true
    session=$(tr -d '\r' <"$session_headers" | awk 'tolower($1) == "mcp-session-id:" {print $2; exit}')
    if [ -n "$session" ]; then
        curl -s -o /dev/null -X POST -H 'Content-Type: application/json' \
            -H "Mcp-Session-Id: $session" \
            --data '{"jsonrpc":"2.0","method":"notifications/initialized"}' "$proxy" || true
    fi
    private='{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"search","arguments":{"query":"/srv/files/vault"}}}'
    normal='{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"search","arguments":{"query":"OpenCode agent boundary"}}}'
    status=$(curl -s -o /dev/null -w '%{http_code}' -X POST \
        -H 'Content-Type: application/json' --data "$private" "$proxy" || true)
    check "the proxy refuses a /srv query" test "$status" = 400
    status=$(curl -s -o /dev/null -w '%{http_code}' -X POST \
        -H 'Content-Type: application/json' -H "Mcp-Session-Id: $session" \
        --data "$normal" "$proxy" || true)
    check "the proxy forwards a normal search" test "$status" = 200
    check "the proxy logs the refusal" \
        bash -c 'journalctl -u tinyfish-proxy --since "10 min ago" --no-pager | grep -q "/srv/files/vault"'
    check "the proxy logs the forwarded search" \
        bash -c 'journalctl -u tinyfish-proxy --since "10 min ago" --no-pager | grep -q "OpenCode agent boundary"'
fi

if [ "$failures" -ne 0 ]; then
    printf 'check-agent-boundary: %d check(s) failed on %s\n' "$failures" "$host" >&2
    exit 1
fi
printf 'check-agent-boundary: all checks passed on %s\n' "$host"
