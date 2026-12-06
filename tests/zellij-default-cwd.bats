#!/usr/bin/env bats
# default_cwd sends panes the zellij server creates with no cwd -- a session's
# first pane, a keybinding tab/pane, the desktop app -- to the operator's home.
# `zellij action new-tab|new-pane` is not one of those paths: the CLI fills its
# own process cwd before sending, so it bypasses default_cwd by design. Every
# caller that needs a directory therefore keeps passing --cwd, which still wins
# over default_cwd, and this suite pins those call sites.
load helpers

config=$dotfiles_root/home/.config/zellij/config.kdl.tera
dispatch=$dotfiles_root/home/.local/bin/agents-dispatch
rpc=$dotfiles_root/home/.local/bin/zellij_rpc.py
lookup=$dotfiles_root/home/.local/bin/agents_zellij.py
tab=$dotfiles_root/home/.local/bin/agents-tab

@test "the config renders default_cwd from the environment" {
    # zellij does not expand ~ here, so the absolute path comes from Tera's env
    # context rather than a literal or a shell expansion.
    run grep -qxF 'default_cwd "{{ env.HOME }}"' "$config"
    assert_success
    run grep -qE '^default_cwd "~' "$config"
    assert_failure
    # The entry is deployed as a template, so mise renders that env reference.
    run grep -qF '"~/.config/zellij/config.kdl" = { mode = "template" }' \
        "$dotfiles_root/global/conf.d/dotfiles.toml"
    assert_success
}

@test "dispatch panes keep their explicit cwd" {
    # new-pane and set-resurrect-command both name the worktree or repo.
    run grep -cF -- '"--cwd", cwd' "$dispatch"
    assert_output 2
}

@test "the rpc layer always serializes a cwd" {
    # Explicit, else the CLI process cwd: the action never omits the field.
    run grep -qF 'return os.path.join(os.getcwd(), cwd) if cwd else os.getcwd()' "$rpc"
    assert_success
    # The definition plus the new-pane and new-tab payload builders.
    run grep -cF '_target_dir(' "$rpc"
    assert_output 3
}

@test "the MCP and RPC bridges forward the caller's cwd" {
    run grep -qF 'cwd=str(cwd) if cwd else None' "$dotfiles_root/home/.local/bin/agents-mcp"
    assert_success
    run grep -qF 'cwd=request.get("cwd")' "$dotfiles_root/home/.local/bin/agents-zellij-rpc"
    assert_success
}

@test "the lookup helper never opens a pane or tab" {
    # It only lists, so changing where a new pane starts cannot affect it.
    run grep -qE 'new-pane|new-tab' "$lookup"
    assert_failure
}

@test "the tab helper launches an absolute program, so no cwd is its target" {
    # agents-tab passes no --cwd and lets the CLI fill its process cwd, but the
    # orchestrator path is absolute, so the inherited directory never matters.
    run grep -qF 'ORCHESTRATOR = Path.home() / ".local" / "bin" / "agents-orchestrator"' "$tab"
    assert_success
    run grep -qF -- '"--cwd"' "$tab"
    assert_failure
}
