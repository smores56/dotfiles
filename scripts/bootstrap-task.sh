#!/bin/sh
# The `bootstrap` task: what mise does not manage declaratively. Runs after the
# tools on every `mise bootstrap`, so every step is safe to repeat.
set -eu

log() { printf 'bootstrap: %s\n' "$*" >&2; }

# A fresh machine's caller has neither ~/.local/bin (mise) nor the shims (gh,
# for decrypt-secrets.sh) on PATH.
PATH=$HOME/.local/bin:${XDG_DATA_HOME:-$HOME/.local/share}/mise/shims:$PATH
export PATH

# The checkout this script lives in: the only place mise reads mise.work.toml.
repo_root=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)

# mise creates ~/.ssh 0755 and copies files 0644; ssh refuses both. The key
# itself is a sops secret, so scripts/decrypt-secrets.sh owns its mode; this only
# holds the directory and repairs a key delivered under an older mode.
tighten_ssh_dir() {
    [ -d "$HOME/.ssh" ] && chmod 700 "$HOME/.ssh"
    [ -f "$HOME/.ssh/id_smortress" ] && chmod 600 "$HOME/.ssh/id_smortress"
    # Git checks these out 0644, and ssh refuses a group/other-readable config.
    chmod 600 "$repo_root/identity/.ssh/config" "$repo_root/home/.ssh/smortress.conf" 2>/dev/null || true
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

# mise resolves a tool version from the invocation cwd upward, so a shim works
# only inside this checkout with MISE_ENV=work set. launchd runs at `/` and ssh
# runs a ProxyCommand outside any checkout, so neither can use one: these
# wrappers exec the real binary mise resolves here, and never a shim.
write_wrapper() {  # write_wrapper <name> <absolute target>
    dest=$HOME/.local/bin/$1
    mkdir -p "$HOME/.local/bin"
    {
        printf '#!/bin/sh\n'
        printf '# scripts/bootstrap-task.sh wrote this: %s is a mise tool, and a shim\n' "$1"
        printf '# only resolves inside the dotfiles checkout, which launchd and ssh\n'
        printf '# never start from.\n'
        printf "exec '%s' \"\$@\"\n" "$2"
    } >"$dest.new"
    chmod 755 "$dest.new"
    # Idempotent: an unchanged wrapper keeps its inode and mtime.
    if cmp -s "$dest.new" "$dest"; then
        rm -f "$dest.new"
    else
        mv -f "$dest.new" "$dest"
    fi
}

install_tailscale_wrappers() {
    [ "$(uname -s)" = Darwin ] || return 0
    for tool in tailscale tailscaled; do
        resolved=$(MISE_ENV=work mise -C "$repo_root" which "$tool" 2>/dev/null) || resolved=
        case $resolved in
            */mise/shims/*)
                log "$tool resolved to the shim $resolved, which needs a cwd inside the checkout"
                return 1
                ;;
            /*) ;;
            *)
                log "cannot resolve $tool: MISE_ENV=work mise -C $repo_root which $tool"
                return 1
                ;;
        esac
        write_wrapper "$tool" "$resolved" || return 1
    done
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

# The work Mac runs tailscaled unprivileged, so it is a LaunchAgent rather than a
# system daemon: no admin, and it dies with the login session.
load_tailscaled_agent() {
    [ "$(uname -s)" = Darwin ] || return 0
    load_launch_agent dev.sammohr.tailscaled \
        "could not load dev.sammohr.tailscaled; load it with launchctl bootstrap by hand"
}

# launchd has no ExecStartPost, so the Mac's plist execs a script that runs the
# agent in the foreground and loads the sudo credentials into it. The wrapper
# carries the absolute path, because launchd never starts inside the checkout.
install_ssh_agent_serve() {
    [ "$(uname -s)" = Darwin ] || return 0
    write_wrapper ssh-agent-smortress "$repo_root/scripts/ssh-agent-serve.sh"
}

# The work Mac's ssh-agent is a LaunchAgent too, because the sudo tap needs an
# agent that outlives one terminal: ssh -A forwards whatever SSH_AUTH_SOCK names,
# and pam_rssh on smortress signs through it.
load_ssh_agent() {
    [ "$(uname -s)" = Darwin ] || return 0
    load_launch_agent dev.sammohr.ssh-agent \
        "could not load dev.sammohr.ssh-agent; load it with launchctl bootstrap by hand"
}

# A moved checkout root drops the ~/.dotfiles link, which every mise command needs.
link_dotfiles_checkout() {
    [ "$(uname -s)" = Linux ] || return 0
    sh "$(dirname "$0")/link-dotfiles-checkout.sh" \
        || log "dotfiles link unchanged; see scripts/link-dotfiles-checkout.sh"
}

# mise reuses $MISE_DATA_DIR/bootstrap-repo for `mise bootstrap --from`, so a
# link to this checkout makes that command pull and apply this repository. A
# real clone someone made there is theirs; leave it alone.
link_bootstrap_repo() {
    data=${XDG_DATA_HOME:-$HOME/.local/share}/mise
    link=$data/bootstrap-repo
    mkdir -p "$data" 2>/dev/null || return 0
    if [ -e "$link" ] || [ -L "$link" ]; then
        want=$(cd "$repo_root" 2>/dev/null && pwd -P) || return 0
        target=$(cd "$link" 2>/dev/null && pwd -P) || target=
        [ "$target" = "$want" ] && return 0
        log "$link points elsewhere; leaving it alone"
        return 0
    fi
    ln -s "$repo_root" "$link" 2>/dev/null || log "could not link $link"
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

# The Linux laptops get the same agent from a systemd user unit on the socket
# the Mac's LaunchAgent binds. Started here because a fresh host has it linked
# but not yet enabled, and the sudo tap has no other way to find it.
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
load_agents_mcp_linux() {
    [ "$(uname -s)" = Linux ] || return 0
    command -v systemctl >/dev/null 2>&1 || return 0
    systemctl --user daemon-reload >/dev/null 2>&1 || true
    ensure_user_unit agents-mcp.service \
        "could not start agents-mcp.service; maki's agents MCP will be unavailable"
    ensure_user_unit agents-session.service \
        "could not start agents-session.service; the agents session is not running"
}

load_agents_events_linux() {
    [ "$(uname -s)" = Linux ] || return 0
    command -v systemctl >/dev/null 2>&1 || return 0
    ensure_user_unit agents-events@agents.service \
        "could not start agents-events@agents.service; the event record is missing"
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
    first=
    for dir do
        dir=${dir%/}
        # A parked migration directory is not a checkout to maintain.
        case $dir in *.old) continue ;; esac
        [ -d "$dir/.git" ] || continue
        # A symlinked child must not smuggle in a checkout from outside the root.
        physical=$(cd "$dir" 2>/dev/null && pwd -P) || continue
        case $physical/ in "$root_phys"/*) ;; *) continue ;; esac
        GIT_CONFIG_GLOBAL=$local_cfg git -C "$physical" maintenance register 2>/dev/null \
            || log "could not register $physical for git maintenance"
        first=${first:-$physical}
    done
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

link_dotfiles_checkout
link_bootstrap_repo
tighten_ssh_dir
remove_zellij_copy || log "could not remove the setup screen's zellij copy"
sh "$(dirname "$0")/decrypt-secrets.sh" \
    || log "secrets refresh failed; run scripts/decrypt-secrets.sh by hand to see why"
# Before the agent: its plist and the smortress ProxyCommand both exec a wrapper.
install_tailscale_wrappers \
    || log "the tailscaled agent and the smortress ProxyCommand have no wrapper to run"
load_tailscaled_agent
# Before the agent: the plist it loads execs this wrapper.
install_ssh_agent_serve
load_ssh_agent
load_ssh_agent_linux
load_yubikey_touch_detector_linux
load_wallpapers_linux
load_agents_mcp_linux
# After the session: the event stream follows it, and agents-watch resumes from
# a journal cursor, so the stream must outlive any single attach.
load_agents_events_linux
load_git_fetch_linux
load_git_fetch_macos
register_git_maintenance
install_noto_color_emoji \
    || log "terminal emoji will not render; run scripts/bootstrap-task.sh by hand to see why"
sh "$(dirname "$0")/install-bats-libs.sh" \
    || log "the gate's bats libraries are missing; run scripts/install-bats-libs.sh"
# After the agent, never before: the loader is a no-op until the socket is bound.
# The loader is its own file so the test drives it with stubs.
sh "$(dirname "$0")/add-sudo-credential.sh"
# The image pins what may sudo; a handle it does not pin is a touch that falls
# through to the password, and a pin no handle here answers stays authorized.
sh "$(dirname "$0")/check-sudo-pins.sh" \
    || log "the sudo pin check needs attention; see the lines above"
# After dotfiles: the server is a symlink into the checkout by now. Skips when
# Claude is not installed, so the home machine needs nothing.
sh "$(dirname "$0")/install-claude-mcp.sh" \
    || log "the agents MCP server was not registered with Claude"
# Last, and fatal: mise bootstrap exits 0 with dotfiles left unapplied. The
# --json probe keeps a clean run silent; only drift prints the table.
mise -C "$repo_root" dot status --missing --json >/dev/null 2>&1 || {
    mise -C "$repo_root" dot status --missing >&2
    exit 1
}
