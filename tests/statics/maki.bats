#!/usr/bin/env bats
# The one Maki rule the tree can hold without Lua: no exported provider key
# anywhere in home/. The guard's behaviour needs a running maki and a TinyFish
# token, so it is asserted nowhere rather than against the plugin's source text.
load ../helpers

@test "no file exports a provider key" {
    run grep -rnE '^\s*export (NEURALWATT|TINYFISH)_API_KEY' "$dotfiles_root/home"
    assert_failure
}
