#!/usr/bin/env bats
# Cross-file consistency: the checkout root, the plain clone, the shared
# agent rules, the SDLC registries, and the ssh agent forwarding.
load ../helpers

@test "the checkout root matches in repos_root, bootstrap, and the install script" {
    var_root=$(sed -n 's|^repos_root = "\(/[^"]*\)"$|\1|p' "$dotfiles_root/global/mise.identity.toml" | head -1)
    boot_root=$(sed -n 's|^ROOT=${BOOTSTRAP_ROOT:-\(/[^}]*\)}$|\1|p' "$dotfiles_root/scripts/bootstrap.sh" | head -1)
    run test -n "$var_root" -a "$var_root" = "$boot_root"
    assert_success
    # The Linux machines' checkout is the clone under that root.
    run grep -qF "$var_root/github.com/smores56/dotfiles" "$dotfiles_root/scripts/install-mise.sh"
    assert_success
}

# mise renders no template in a dotfile source, so a path there would name one
# machine's checkout; a group's relative source starts at its root instead, and
# reaches at most a sibling group's directory.
@test "no dotfile source names a checkout path" {
    run grep -nE 'source = "(/|~|\.\./\.\.)' "$dotfiles_root"/global/*.toml "$dotfiles_root"/global/conf.d/*.toml
    assert_failure
}

# A more local file's list replaces the others, so an environment that set one
# would silently take over the machine's own.
@test "only the machine's own file selects dotfile groups" {
    run grep -nE '^[[:space:]]*dotfile_groups[[:space:]]*=' "$dotfiles_root"/global/*.toml "$dotfiles_root"/global/conf.d/*.toml
    assert_failure
}

@test "bootstrap makes a plain clone and no git get alias remains" {
    run grep -qF 'git clone "$REMOTE" "$repo"' "$dotfiles_root/scripts/bootstrap.sh"
    assert_success
    run grep -q 'git clone --bare' "$dotfiles_root/scripts/bootstrap.sh"
    assert_failure
    run grep -q 'alias.get' "$dotfiles_root/identity/.config/git/machine.inc.tera"
    assert_failure
    run grep -q '{{ vars.repos_root }}' "$dotfiles_root/identity/.config/git/machine.inc.tera"
    assert_success
    # The work lane renders its own root and depth: its clones are flat in
    # ~/Blitzy, one level below, not <host>/<owner>/<repo>.
    run grep -qF 'reposRoot = "{{ vars.repos_root }}"' "$dotfiles_root/work/.config/git/machine.inc.tera"
    assert_success
    run grep -qF 'reposDepth = "{{ vars.repos_depth }}"' "$dotfiles_root/work/.config/git/machine.inc.tera"
    assert_success
    # The work root stays the laptop's own, never the personal /srv/git.
    run grep -qx 'repos_root = "~/Blitzy"' "$dotfiles_root/global/mise.work.toml"
    assert_success
}

@test "CLAUDE.md imports the shared rules instead of copying them" {
    run grep -qxF '@~/.config/maki/AGENTS.md' "$dotfiles_root/work/.claude/CLAUDE.md"
    assert_success
}

@test "the personal SDLC registry is hardcoded" {
    run grep -q 'SDLC_REPO=smores56/sdlc' "$dotfiles_root/home/.config/shell/env.sh"
    assert_success
}

@test "the work SDLC registry is hardcoded" {
    run grep -q 'SDLC_REPO=smohr-blitzy/sdlc' "$dotfiles_root/work/.config/shell/env.d/30-work.sh"
    assert_success
}

# The terminal URL follows the machine so the VPS hop is only paid off-tailnet:
# personal machines use the tailnet service, the work Mac the public edge.
@test "the terminal URL is the tailnet on personal machines and public on work" {
    run grep -qxF 'export ZELLIJ_REMOTE_URL=https://terminal.stonecat-jazz.ts.net/main' \
        "$dotfiles_root/identity/.config/shell/env.d/20-identity.sh"
    assert_success
    run grep -qxF 'export ZELLIJ_REMOTE_URL=https://terminal.sammohr.dev/main' \
        "$dotfiles_root/work/.config/shell/env.d/30-work.sh"
    assert_success
}

# sudo's touch factor is a signature from the client's agent, so the agent has to
# travel with the session (design #767). Scoped to the smortress host and never a
# global default: the forwarded socket is a signature oracle that any process
# running as the login user on the far end can drive.
@test "ForwardAgent is scoped to the smortress route" {
    run sh -c "[ \"\$(grep -cx '    ForwardAgent yes' '$dotfiles_root/home/.ssh/smortress.conf')\" = 1 ] \
     && ! grep -qi forwardagent '$dotfiles_root/work/.ssh/config'"
    assert_success
}

# A session that joins an existing ControlMaster cannot add agent forwarding, and
# the forwarded socket is what pam_rssh authenticates against, so multiplexing
# here fails as a silent password prompt.
@test "smortress never multiplexes, so the agent is really forwarded" {
    run sh -c "[ \"\$(grep -cx '    ControlMaster no' '$dotfiles_root/home/.ssh/smortress.conf')\" = 1 ]"
    assert_success
}

@test "zellij's ansi theme ships the standalone terminal palette config.kdl names" {
    run grep -qxF 'theme "ansi"' "$dotfiles_root/home/.config/zellij/config.kdl.tera"
    assert_success
    run grep -qF 'terminal_colors {' "$dotfiles_root/home/.config/zellij/themes/ansi.kdl"
    assert_success
}
