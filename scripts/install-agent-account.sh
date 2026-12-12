#!/bin/sh
# Create the coding agent's account and share the owner's home and repositories.
#
# The agent is one system account in the owner's primary group, not a second
# group and not a second home tree. The owner's home becomes group-traversable
# (750), the repositories become group-writable with setgid (2775), and the
# agent gets its own home, OpenCode binary and mise binary. The assistant
# secret, the client data and /srv stay 600/700 and are not touched here.
#
# Run as root on each machine. `--dry-run` prints the actions and changes
# nothing, so a test can read the plan without root.
set -eu

usage() {
    cat >&2 <<'EOF'
usage: install-agent-account.sh [--dry-run] [--unit PATH]

Run as root. Creates the `agent` system account in the owner's primary group,
sets the owner's home 750 and the repositories group-writable/setgid, installs
the owner's OpenCode and mise binaries into the agent's home, installs the
agent's OpenCode user unit and service password, and enables linger. `--unit`
names the feature-worktree unit; the default is the homelab checkout's copy.
EOF
}

dry_run=false
unit_arg=
while [ $# -gt 0 ]; do
    case $1 in
        --dry-run) dry_run=true ;;
        --unit)
            [ $# -ge 2 ] || usage
            unit_arg=$2
            shift
            ;;
        --help | -h) usage; exit 0 ;;
        *) usage; exit 2 ;;
    esac
    shift
done

die() { printf 'install-agent-account: %s\n' "$*" >&2; exit 1; }

if [ "$dry_run" = false ] && [ "$(id -u)" -ne 0 ]; then
    die "run as root (or use --dry-run to print the plan)"
fi

run() {
    if [ "$dry_run" = true ]; then
        printf 'would: %s\n' "$*"
    else
        "$@"
    fi
}

owner=${AGENT_OWNER:-smores}
owner_home=$(getent passwd "$owner" | cut -d: -f6)
[ -n "$owner_home" ] || die "no home for owner $owner"
group=$(id -gn "$owner")

# The server keeps homes under /var/home; the laptop uses /home.
case $owner_home in
    /var/home/*) agent_home=/var/home/agent ;;
    *) agent_home=/home/agent ;;
esac
agent_bin=$agent_home/.opencode/bin
agent_local=$agent_home/.local/bin

host=${AGENT_HOST:-$(uname -n)}
case $host in
    smorespro)
        unit_source=${unit_arg:-${HOMELAB_UNIT:-$owner_home/Repos/github.com/smores56/homelab-platform/hosts/server/rootfs/usr/lib/systemd/user/opencode.service}}
        [ -f "$unit_source" ] || die "no agent unit at $unit_source; pass --unit"
        grep -qx 'ConditionUser=agent' "$unit_source" ||
            die "$unit_source does not pin agent; pass the feature worktree's unit"
        ;;
    smortress)
        [ -f /usr/lib/systemd/user/opencode.service ] ||
            die "smortress has no image opencode unit; apply the sysext first"
        ;;
    *) die "unknown host $host" ;;
esac

if getent passwd agent >/dev/null 2>&1; then
    [ "$(id -gn agent)" = "$group" ] ||
        die "agent exists with primary group $(id -gn agent), expected $group"
else
    run useradd --system --gid "$group" --home-dir "$agent_home" \
        --shell /usr/sbin/nologin agent
fi

run install -d -m 0700 "$agent_home"
run chown agent:"$group" "$agent_home"
run chmod 0700 "$agent_home"

# The group may traverse the owner's home; 600 files and 700 directories still
# refuse it. The group may read and write the repositories, and setgid keeps
# the agent's new files in the shared group.
run chmod 0750 "$owner_home"
run chmod -R g+rwX "$owner_home/Repos"
run find "$owner_home/Repos" -type d -exec chmod g+s {} +

if [ "$dry_run" = false ]; then
    for source in "$owner_home/.opencode/bin/opencode" "$owner_home/.local/bin/mise"; do
        [ -x "$source" ] || die "missing executable $source; install it as $owner first"
    done
fi
run install -d -m 0755 -o agent -g "$group" "$agent_bin"
run install -d -m 0755 -o agent -g "$group" "$agent_local"
run install -m 0755 -o agent -g "$group" "$owner_home/.opencode/bin/opencode" "$agent_bin/opencode"
run install -m 0755 -o agent -g "$group" "$owner_home/.local/bin/mise" "$agent_local/mise"

if id -nG agent | tr ' ' '\n' | grep -qx wheel; then
    die "agent is in wheel; remove it before continuing"
fi
if cat /etc/sudoers /etc/sudoers.d/* 2>/dev/null | sed 's/#.*//' |
    grep -qE '(^|[[:space:],])agent([[:space:],]|$)'; then
    die "a sudoers entry names agent; remove it before continuing"
fi

# The user manager executes a binary under the home; label the tree so SELinux
# permits it, matching the owner's home label.
if command -v restorecon >/dev/null 2>&1; then
    run restorecon -RF "$agent_home"
fi

# The shared user unit only on the laptop; smortress uses the image's unit.
# The global wants link is how the image starts the unit for the agent's
# manager; enabling it per-user writes into the agent's home instead.
if [ "$host" = smorespro ]; then
    run install -d -m 0755 /etc/systemd/user
    run install -m 0644 -o root -g root "$unit_source" /etc/systemd/user/opencode.service
    run install -d -m 0755 /etc/systemd/user/default.target.wants
    run ln -sfn /etc/systemd/user/opencode.service /etc/systemd/user/default.target.wants/opencode.service
    run restorecon -RF /etc/systemd/user
fi

# The agent's 600 service.json and the owner's 600 remote-password carry the
# same coding-server password. The password goes through a 600 scratch file,
# never argv; the owner's provider env is copied when a service.json exists.
agent_config=$agent_home/.config/opencode
owner_password=$owner_home/.config/opencode/remote-password
owner_service=$owner_home/.config/opencode/service.json
agent_service=$agent_config/service.json
run install -d -m 0700 -o agent -g "$group" "$agent_config"
if [ "$dry_run" = true ]; then
    printf 'would: write %s (port 49374) from %s\n' "$agent_service" "$owner_password"
else
    [ -r "$owner_password" ] ||
        die "no coding-server password at $owner_password; run scripts/decrypt-secrets.sh first"
    password_file=$(mktemp)
    trap 'rm -f "$password_file"' EXIT
    chmod 0600 "$password_file"
    cat "$owner_password" >"$password_file"
    python3 - "$agent_service" "$owner_service" "$password_file" \
        "$(id -u agent)" "$(id -g agent)" <<'PY'
import json
import os
import sys

service, owner_service, password_path, uid, gid = sys.argv[1:]
with open(password_path, encoding="utf-8") as handle:
    password = handle.read().strip()
if not password:
    raise SystemExit("empty coding-server password")
env = {"SHELL": "/bin/bash"}
try:
    with open(owner_service, encoding="utf-8") as handle:
        env.update(json.load(handle).get("env") or {})
except (OSError, ValueError):
    pass
data = {"port": 49374, "password": password, "env": env}
tmp = service + ".tmp"
with open(tmp, "w", encoding="utf-8") as handle:
    json.dump(data, handle, indent=2)
    handle.write("\n")
os.chmod(tmp, 0o600)
os.chown(tmp, int(uid), int(gid))
os.replace(tmp, service)
PY
    rm -f "$password_file"
    trap - EXIT
fi

# install -d creates the parents it needs; make sure nothing below the agent's
# home stayed root-owned, so the server can create its state and log trees.
run chown -R agent:"$group" "$agent_home"
if command -v restorecon >/dev/null 2>&1; then
    run restorecon -RF "$agent_home"
fi

# Stop the old smores coding server before the agent unit owns 49374; the
# manager then starts the agent's unit. The agent's manager lingers at boot.
agent_uid=$(id -u agent 2>/dev/null || printf '<uid>')
run sh -c "systemctl --user -M $owner@.host stop opencode.service 2>/dev/null || true"
run loginctl enable-linger agent
run systemctl start "user@$agent_uid.service"
run systemctl --user --machine="agent@.host" daemon-reload
run systemctl --user --machine="agent@.host" start opencode.service

printf 'install-agent-account: %s is ready in %s (group %s)\n' agent "$agent_home" "$group"
