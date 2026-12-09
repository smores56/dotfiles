#!/bin/sh
# The `bootstrap` task: what mise does not manage declaratively. Runs after the
# tools on every `mise bootstrap`, so every step is safe to repeat.
set -eu

log() { printf 'bootstrap: %s\n' "$*" >&2; }

# A fresh machine's caller has neither ~/.local/bin (mise) nor the shims (gh,
# for decrypt-secrets.sh) on PATH.
PATH=$HOME/.local/bin:${XDG_DATA_HOME:-$HOME/.local/share}/mise/shims:$PATH
export PATH

# The checkout this script lives in.
repo_root=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)

# mise creates ~/.ssh 0755 and copies files 0644; ssh refuses both. The key
# itself is a sops secret, so scripts/decrypt-secrets.sh owns its mode; this only
# holds the directory and repairs a key delivered under an older mode.
tighten_ssh_dir() {
    [ -d "$HOME/.ssh" ] && chmod 700 "$HOME/.ssh"
    [ -f "$HOME/.ssh/id_smortress" ] && chmod 600 "$HOME/.ssh/id_smortress"
    # Git checks these out 0644, and ssh refuses a group/other-readable config.
    chmod 600 "$repo_root/personal/.ssh/config" "$repo_root/personal/.ssh/smortress.conf" 2>/dev/null || true
    return 0
}

# The setup screen's "Copy Zellij to a Permanent Folder" leaves a regular file
# in ~/.local/bin. The image owns /usr/bin/zellij on Linux and mise does on
# macOS, so a copy only shadows them; keep it when neither exists, and never
# remove a symlink (mise's shim or the dotfiles checkout own those).
remove_zellij_copy() {
    f=$HOME/.local/bin/zellij
    [ -f "$f" ] && [ ! -L "$f" ] || return 0
    [ -x /usr/bin/zellij ] || [ -d "$HOME/Applications/Zellij.app" ] || return 0
    rm -f "$f"
    log "removed the setup screen's zellij copy from ~/.local/bin"
}

# The work Mac's personal tailscale and ssh-agent route is retired. Its jobs and
# wrappers live outside the checkout, so a prune cannot remove them.
remove_old_work_route() {
    [ "$(uname -s)" = Darwin ] || return 0
    removed=
    for f in "$HOME/.local/bin/tailscale" "$HOME/.local/bin/tailscaled" \
            "$HOME/.local/bin/ssh-agent-smortress" \
            "$HOME/Library/LaunchAgents/dev.sammohr.tailscaled.plist" \
            "$HOME/Library/LaunchAgents/dev.sammohr.ssh-agent.plist"; do
        [ -e "$f" ] && { rm -f "$f"; removed=1; }
    done
    [ -d "$HOME/.local/state/tailscale" ] && { rm -rf "$HOME/.local/state/tailscale"; removed=1; }
    launchctl bootout "gui/$(id -u)" dev.sammohr.tailscaled 2>/dev/null || true
    launchctl bootout "gui/$(id -u)" dev.sammohr.ssh-agent 2>/dev/null || true
    [ -z "$removed" ] || log "removed the retired personal tailscale and ssh-agent route"
    return 0
}

# load_launch_agent <label> <failure message>: boot out whatever the label was
# running and bootstrap the linked plist. No plist means the lane did not apply
# it, which is not a failure.
load_launch_agent() {
    label=$1
    plist=$HOME/Library/LaunchAgents/$label.plist
    [ -f "$plist" ] || return 0
    launchctl bootout "gui/$(id -u)" "$plist" 2>/dev/null || true
    launchctl bootstrap "gui/$(id -u)" "$plist" || log "$2"
}

# `enable` rewrites the wants symlink and `start` is a bus round trip, so a
# bootstrap on a running machine must not repeat either. The probes are cheap
# enough to run every time; only a unit the manager disowns is touched.
ensure_user_unit() {  # ensure_user_unit <unit> <failure message>
    unit=$1
    systemctl --user is-enabled --quiet "$unit" 2>/dev/null \
        || systemctl --user enable --quiet "$unit" 2>/dev/null \
        || log "could not enable $unit"
    systemctl --user is-active --quiet "$unit" 2>/dev/null \
        || systemctl --user start "$unit" 2>/dev/null || log "$2"
}

# The Linux laptops get the agent from a systemd user unit on a fixed socket.
# Started here because a fresh host has it linked but not yet enabled, and the
# sudo tap has no other way to find it.
load_ssh_agent_linux() {
    [ "$(uname -s)" = Linux ] || return 0
    command -v systemctl >/dev/null 2>&1 || return 0
    ensure_user_unit ssh-agent.service \
        "could not start ssh-agent.service; the sudo tap falls back to the password"
}

# A fresh host has the wallpaper timer linked but never enabled, so the cache
# stays empty until someone runs it by hand. The timer itself waits two minutes
# after the user manager starts before the first sync.
load_wallpapers_linux() {
    [ "$(uname -s)" = Linux ] || return 0
    command -v systemctl >/dev/null 2>&1 || return 0
    ensure_user_unit wallpapers.timer "could not start wallpapers.timer; run wallpapers sync by hand"
}

# Every touch in the estate ends at this machine's hidraw device: local pam_u2f
# directly, and pam_rssh on smortress through the forwarded agent, which signs
# here. One unit covers both, so a fresh host has to start it.
load_yubikey_touch_detector_linux() {
    [ "$(uname -s)" = Linux ] || return 0
    command -v systemctl >/dev/null 2>&1 || return 0
    systemctl --user daemon-reload >/dev/null 2>&1 || true
    ensure_user_unit yubikey-touch-detector.service \
        "could not start yubikey-touch-detector.service; touch prompts will not notify"
}

# The primary maki dials this over HTTP. A fresh host has the unit linked but
# not enabled, and the server has to be up before the session it controls.
# The dedicated agents session and its event stream are retired: the machine's
# host session is the only one. A machine that ran the old bootstrap still has
# both units enabled, and the session unit restarts a binary that is gone.
remove_old_agents_units_linux() {
    [ "$(uname -s)" = Linux ] || return 0
    command -v systemctl >/dev/null 2>&1 || return 0
    removed=
    for unit in agents-session.service agents-events@agents.service; do
        systemctl --user is-active --quiet "$unit" 2>/dev/null && {
            systemctl --user stop "$unit" 2>/dev/null || true
            removed=1
        }
        systemctl --user is-enabled --quiet "$unit" 2>/dev/null && {
            systemctl --user disable --quiet "$unit" 2>/dev/null || true
            removed=1
        }
    done
    [ -z "$removed" ] || log "stopped the retired agents session units"
    return 0
}

load_agents_mcp_linux() {
    [ "$(uname -s)" = Linux ] || return 0
    command -v systemctl >/dev/null 2>&1 || return 0
    systemctl --user daemon-reload >/dev/null 2>&1 || true
    ensure_user_unit agents-mcp.service \
        "could not start agents-mcp.service; maki's agents MCP will be unavailable"
}

# The collector turns a finished worker's pane exit into that run's verdict. A
# fresh host has the unit linked but not enabled, and a task whose pane exits
# before it runs stays unread.
load_agents_collect_linux() {
    [ "$(uname -s)" = Linux ] || return 0
    command -v systemctl >/dev/null 2>&1 || return 0
    systemctl --user daemon-reload >/dev/null 2>&1 || true
    ensure_user_unit agents-collect.service \
        "could not start agents-collect.service; finished runs stay uncollected"
}

# git's scheduler prunes only its shadow refs, so origin/* stays at whatever the
# last real fetch saw. This timer is that fetch, and a fresh host has it linked
# but never enabled.
load_git_fetch_linux() {
    [ "$(uname -s)" = Linux ] || return 0
    command -v systemctl >/dev/null 2>&1 || return 0
    systemctl --user daemon-reload >/dev/null 2>&1 || true
    ensure_user_unit git-fetch.timer \
        "could not start git-fetch.timer; origin/* stays stale until git fetch runs"
}

# The Mac's half of the same leg: launchd runs it hourly from the login session.
load_git_fetch_macos() {
    [ "$(uname -s)" = Darwin ] || return 0
    load_launch_agent dev.sammohr.git-fetch \
        "could not load dev.sammohr.git-fetch; origin/* stays stale until git fetch runs"
}

# The systemd timers `start` installs run `for-each-repo` over the registered
# list, so registration below keeps the repos current and `start` only has work
# when the units are gone or git itself moved. SMORES_REPOS_ROOT lets the tests
# name a throwaway root instead of the machine's.
maintenance_scheduled() {
    [ "$(cat "${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles/git-maintenance.version" 2>/dev/null)" = "$(git --version)" ] || return 1
    case $(uname -s) in
        Linux)
            command -v systemctl >/dev/null 2>&1 || return 1
            [ -f "${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/git-maintenance@.service" ] || return 1
            # is-enabled passes when any of its units is enabled, so each timer is
            # its own question: a half-installed scheduler must be repaired.
            for timer in hourly daily weekly; do
                systemctl --user is-enabled --quiet "git-maintenance@$timer.timer" 2>/dev/null || return 1
            done
            ;;
        Darwin)
            # The plists are the schedule; the labels say whether launchd runs
            # them. Each one is its own question, as on Linux.
            for freq in hourly daily weekly; do
                [ -f "$HOME/Library/LaunchAgents/org.git-scm.git.$freq.plist" ] || return 1
                launchctl print "gui/$(id -u)/org.git-scm.git.$freq" >/dev/null 2>&1 || return 1
            done
            ;;
        *) return 1 ;;
    esac
}

# register_checkout <physical dir>: first is the checkout the scheduler starts from.
register_checkout() {
    GIT_CONFIG_GLOBAL=$local_cfg git -C "$1" maintenance register 2>/dev/null \
        || log "could not register $1 for git maintenance"
    first=${first:-$1}
}

# Every checkout under the machine's repos root; a host without one has none.
register_repos_root() {
    root=${SMORES_REPOS_ROOT:-$(git config --get smores.reposRoot 2>/dev/null || true)}
    # A lane may write ~/ for its root; git config hands it back verbatim.
    case $root in "~") root=$HOME ;; "~"/*) root=$HOME${root#\~} ;; esac
    if [ -z "$root" ] || [ ! -d "$root" ]; then
        return 0
    fi
    root_phys=$(cd "$root" 2>/dev/null && pwd -P) || return 0
    depth=${SMORES_REPOS_DEPTH:-$(git config --get smores.reposDepth 2>/dev/null || true)}
    # Personal clones are <host>/<owner>/<repo>; the work Mac keeps its flat.
    # The hook accepts the same 1..4; a layout outside that is a code change.
    case ${depth:-3} in
        1) set -- "$root"/*/ ;;
        2) set -- "$root"/*/*/ ;;
        3) set -- "$root"/*/*/*/ ;;
        4) set -- "$root"/*/*/*/*/ ;;
        *)
            log "smores.reposDepth '$depth' names no layout; skipping maintenance registration"
            return 0 ;;
    esac
    for dir do
        dir=${dir%/}
        [ -d "$dir/.git" ] || continue
        # A symlinked child must not smuggle in a checkout from outside the root.
        physical=$(cd "$dir" 2>/dev/null && pwd -P) || continue
        case $physical/ in "$root_phys"/*) ;; *) continue ;; esac
        register_checkout "$physical"
    done
}

# Background maintenance is per-user state: git's scheduler plus a registration
# for every checkout. Registration is idempotent, so a re-run only adds clones
# that appeared since the last bootstrap.
register_git_maintenance() {
    # The global config is a symlink into the checkout; register into the
    # untracked include so a write never dirties the dotfiles repository.
    local_cfg=$HOME/.config/git/local.inc
    mkdir -p "${local_cfg%/*}" 2>/dev/null || return 0
    [ -e "$local_cfg" ] || : >"$local_cfg" 2>/dev/null || return 0
    # Prefetch rewrites every destination into refs/prefetch/, so it warms objects
    # and never moves origin/*; the linked timer or agent is that leg, and a
    # second hourly network pass would only duplicate it. A host that did not
    # get one keeps prefetch: losing both legs is worse than duplicating.
    if [ -f "$HOME/.config/systemd/user/git-fetch.timer" ] \
        || [ -f "$HOME/Library/LaunchAgents/dev.sammohr.git-fetch.plist" ]; then
        git config --file "$local_cfg" maintenance.prefetch.enabled false 2>/dev/null \
            || log "could not disable the scheduled prefetch in $local_cfg"
    fi
    first=
    # The dotfiles checkout is registered wherever it sits: the work Mac keeps it
    # in its state directory, outside the flat repos root, and a task worktree
    # has a .git file instead of a directory.
    if [ -e "$repo_root/.git" ]; then
        own=$(cd "$repo_root" 2>/dev/null && pwd -P) && register_checkout "$own"
    fi
    register_repos_root
    [ -n "$first" ] || return 0
    maintenance_scheduled && return 0
    # Start from a real checkout: start writes that repository's local config and
    # the systemd/launchd units. A host with no user bus must not fail bootstrap.
    if GIT_CONFIG_GLOBAL=$local_cfg git -C "$first" maintenance start --scheduler=auto 2>/dev/null; then
        # The version is part of the stamp because a git upgrade rewrites the
        # units; a failed start must not latch, so only a success stamps.
        version_file=${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles/git-maintenance.version
        mkdir -p "${version_file%/*}" 2>/dev/null || true
        printf '%s\n' "$(git --version)" >"$version_file.new" 2>/dev/null \
            && mv -f "$version_file.new" "$version_file" 2>/dev/null || true
    else
        log "could not start the git maintenance scheduler; run it once by hand"
    fi
    return 0
}

# Google Sans Code carries no emoji, so the terminal falls back to Noto Color
# Emoji for them. One 10 MB file is too big to keep in the repo, so fetch it
# here; the digest is the pin, and a mismatched download is discarded.
install_noto_color_emoji() {
    digest=15671215ab769fdc7162a045d56fd7d7e477c51b04e6b3c761d914d8fdd6cc44
    url=https://raw.githubusercontent.com/googlefonts/noto-emoji/99701e07d3d1fe1bdbcdb14964547f0fd592966f/2D/fonts/NotoColorEmoji.ttf
    case $(uname -s) in
        Darwin) dir=$HOME/Library/Fonts ;;
        *) dir=$HOME/.local/share/fonts ;;
    esac
    dest=$dir/NotoColorEmoji.ttf
    file_digest() {
        if command -v sha256sum >/dev/null 2>&1; then
            sha256sum "$1" | cut -d' ' -f1
        else
            shasum -a 256 "$1" | cut -d' ' -f1
        fi
    }
    if [ -f "$dest" ] && [ "$(file_digest "$dest")" = "$digest" ]; then
        return 0
    fi
    log "installing Noto Color Emoji"
    mkdir -p "$dir"
    rm -f "$dest.new"
    if ! curl -fsSL --retry 3 -o "$dest.new" "$url"; then
        log "could not download Noto Color Emoji"
        rm -f "$dest.new"
        return 1
    fi
    if [ "$(file_digest "$dest.new")" != "$digest" ]; then
        log "Noto Color Emoji checksum mismatch; leaving the old file alone"
        rm -f "$dest.new"
        return 1
    fi
    mv -f "$dest.new" "$dest"
    if [ "$(uname -s)" = Linux ] && command -v fc-cache >/dev/null 2>&1; then
        fc-cache -f >/dev/null 2>&1 || true
    fi
}

tighten_ssh_dir
remove_zellij_copy || log "could not remove the setup screen's zellij copy"
# No identity at all is decrypt-secrets' exit 0; an identity that cannot decrypt
# fails the run at the end, so the final hook keeps "bootstrap needed" set.
secrets_failed=
sh "$(dirname "$0")/decrypt-secrets.sh" || {
    secrets_failed=1
    log "secrets refresh failed; run scripts/decrypt-secrets.sh by hand to see why"
}
load_ssh_agent_linux
remove_old_work_route
load_yubikey_touch_detector_linux
load_wallpapers_linux
remove_old_agents_units_linux
load_agents_mcp_linux
# After the server: a collect is what the orchestrator's MCP tool reads.
load_agents_collect_linux
load_git_fetch_linux
load_git_fetch_macos
register_git_maintenance
install_noto_color_emoji \
    || log "terminal emoji will not render; run scripts/bootstrap-task.sh by hand to see why"
sh "$(dirname "$0")/install-bats-libs.sh" \
    || log "the gate's bats libraries are missing; run scripts/install-bats-libs.sh"
if [ "$(uname -s)" = Linux ]; then
    # After the agent, never before: the loader is a no-op until the socket is
    # bound. The loader is its own file so the test drives it with stubs.
    sh "$(dirname "$0")/add-sudo-credential.sh"
    # The image pins what may sudo; a handle it does not pin is a touch that
    # falls through to the password, and a pin no handle here answers stays
    # authorized.
    sh "$(dirname "$0")/check-sudo-pins.sh" \
        || log "the sudo pin check needs attention; see the lines above"
fi
# After dotfiles: the server is a symlink into the checkout by now. Skips when
# Claude is not installed, so the home machine needs nothing.
sh "$(dirname "$0")/install-claude-mcp.sh" \
    || log "the agents MCP server was not registered with Claude"
sh "$(dirname "$0")/install-opencode-browse.sh" \
    || log "browse was not installed; OpenCode's browse MCP server will be unavailable"
# Last, and fatal: mise bootstrap exits 0 with dotfiles left unapplied. The
# --json probe keeps a clean run silent; only drift prints the table.
mise dot status --missing --json >/dev/null 2>&1 || {
    mise dot status --missing >&2
    exit 1
}
[ -z "$secrets_failed" ] || exit 1
