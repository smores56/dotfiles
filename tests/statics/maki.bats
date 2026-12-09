#!/usr/bin/env bats
# The one Maki rule the tree can hold without Lua: no exported provider key
# anywhere in common/. The guard's behaviour needs a running maki and a TinyFish
# token, so it is asserted nowhere rather than against the plugin's source text.
load ../helpers

@test "no file exports a provider key" {
    run grep -rnE '^\s*export (NEURALWATT|TINYFISH)_API_KEY' "$dotfiles_root/common" "$dotfiles_root/personal"
    assert_failure
}

@test "the work lane allows only Baseten models" {
    local choice="$dotfiles_root/work/.config/maki/lua/model_choice.lua"
    run grep -Fqx '  allowed_models = { "baseten/*" },' "$choice"
    assert_success
    # Every quoted provider/model spec, the allowlist and default included.
    run sh -c "grep -oE '\"[A-Za-z0-9_-]+/[^\"]*\"' '$choice' | grep -v '^\"baseten/'"
    assert_failure
}

@test "the personal lane allows only Neuralwatt models" {
    local choice="$dotfiles_root/personal/.config/maki/lua/model_choice.lua"
    run grep -Fqx '  allowed_models = { "neuralwatt/*" },' "$choice"
    assert_success
    run sh -c "grep -oE '\"[A-Za-z0-9_-]+/[^\"]*\"' '$choice' | grep -v '^\"neuralwatt/'"
    assert_failure
}

@test "the shared init names no provider model" {
    run grep -nE 'neuralwatt/|baseten/' "$dotfiles_root/common/.config/maki/init.lua"
    assert_failure
}

# The digest reads the whole board, so only the process that owns the
# orchestrator identity may load it; a worker requiring it would count itself.
@test "housekeeping is required only on the orchestrator branch" {
    local init="$dotfiles_root/common/.config/maki/init.lua"
    run grep -c 'pcall(require, "housekeeping")' "$init"
    assert_output "1"
    run awk '
        /^if orchestrator_session then$/ { branch = 1 }
        /^else$/ { branch = 0 }
        /pcall\(require, "housekeeping"\)/ { print branch ? "orchestrator" : "outside" }
    ' "$init"
    assert_output "orchestrator"
}

# Pause and resume write one shared marker, so a worker holding them could stop
# the whole factory; only the orchestrator's branch may register the pair.
@test "factory tools are required only on the orchestrator branch" {
    local init="$dotfiles_root/common/.config/maki/init.lua"
    run grep -c 'pcall(require, "factory")' "$init"
    assert_output "1"
    run awk '
        /^if orchestrator_session then$/ { branch = 1 }
        /^else$/ { branch = 0 }
        /pcall\(require, "factory"\)/ { print branch ? "orchestrator" : "outside" }
    ' "$init"
    assert_output "orchestrator"
}

# /reload rebuilds every session this process runs, so a worker must not be
# able to ask for one; only the orchestrator's branch may register the tool.
@test "the reload tool registers only on the orchestrator branch" {
    local init="$dotfiles_root/common/.config/maki/init.lua"
    run grep -c 'name = "reload",' "$init"
    assert_output "1"
    run awk '
        /^if orchestrator_session then$/ { branch = 1 }
        /^else$/ { branch = 0 }
        /name = "reload",/ { print branch ? "orchestrator" : "outside" }
    ' "$init"
    assert_output "orchestrator"
}

@test "the bash deny list covers absolute and home paths" {
    local perms="$dotfiles_root/common/.config/maki/permissions.toml"
    # The /** form is a path scope; bash commands need the string prefixes.
    run grep -F -- '"rm -rf /*"' "$perms"
    assert_success
    run grep -F -- '"rm -rf ~/.config*"' "$perms"
    assert_success
    run grep -F -- '"rm -rf $HOME/.ssh*"' "$perms"
    assert_success
    run grep -nE -- '^[[:space:]]*"[^"]*/\*\*"' "$perms"
    assert_failure
}

@test "init.lua runs the reload tick from the inbox ticker, never at load" {
    local init="$dotfiles_root/common/.config/maki/init.lua"
    run grep -F 'pcall(require, "reload")' "$init"
    assert_success
    # The same watcher the inbox drains on owns the reload cadence.
    run grep -F 'ticks = rok and { reload.tick } or nil,' "$init"
    assert_success
    # A top-level call would run inside the plugin-load window, where
    # run_command is unavailable; every real call sits in a callback.
    run grep -nE '^[^[:space:]].*run_command' "$init"
    assert_failure
}

# Goal mode is session-wide, but init.lua only wires it: the module owns the
# callbacks, the gate, and the prompt, so a load can install the autocmds
# without running a turn or a job.
@test "init.lua wires goal mode with one require and nothing else" {
    local init="$dotfiles_root/common/.config/maki/init.lua"
    run grep -c 'require("goal")' "$init"
    assert_output "1"
    run grep -nE 'MAKI_GOAL|maki\.fn\.jobstart|maki\.fn\.jobwait|maki\.async\.spawn|maki\.session\.prompt' "$init"
    assert_failure
}

@test "goal.lua installs the turn and idle autocmds" {
    local goal="$dotfiles_root/common/.config/maki/lua/goal.lua"
    run grep -F 'create_autocmd("TurnStart"' "$goal"
    assert_success
    run grep -F 'create_autocmd("TurnEnd"' "$goal"
    assert_success
    run grep -F 'create_autocmd("SessionStatusChanged"' "$goal"
    assert_success
}

# jobwait parks whichever Lua task calls it: inside TurnEnd that is the single
# plugin host, stalling every other plugin for the gate's whole runtime.
@test "the goal gate waits inside a spawned task, not the plugin host" {
    local goal="$dotfiles_root/common/.config/maki/lua/goal.lua"
    run grep -F 'maki.async.spawn(function()' "$goal"
    assert_success
    run grep -F 'maki.fn.jobwait(id, timeout_ms)' "$goal"
    assert_success
    run grep -F '{ "bash", "-lc", command }' "$goal"
    assert_success
}
