#!/usr/bin/env bats
# The one Maki rule the tree can hold without Lua: no exported provider key
# anywhere in home/. The guard's behaviour needs a running maki and a TinyFish
# token, so it is asserted nowhere rather than against the plugin's source text.
load ../helpers

@test "no file exports a provider key" {
    run grep -rnE '^\s*export (NEURALWATT|TINYFISH)_API_KEY' "$dotfiles_root/home" "$dotfiles_root/identity"
    assert_failure
}

@test "the work lane allows only Baseten models" {
    local init="$dotfiles_root/work/.config/maki/init.lua"
    run grep -c '"baseten/\*"' "$init"
    assert_output 1
    # Every quoted provider/model spec, the allowlist and default included.
    run sh -c "grep -oE '\"[A-Za-z0-9_-]+/[^\"]*\"' '$init' | grep -v '^\"baseten/'"
    assert_failure
}
