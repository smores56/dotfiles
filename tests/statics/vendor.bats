#!/usr/bin/env bats
# The cbonsai build toolchain stays pinned on every desktop platform.
load ../helpers

@test "the cbonsai build lockfile pins both tools on every desktop platform" {
    python3 -c 'import tomllib' >/dev/null 2>&1 || skip "python3 tomllib missing"
    run python3 -c '
import sys, tomllib
tools = tomllib.load(open(sys.argv[1], "rb"))["tools"]
for name in ("zig", "conda:ncurses"):
    entries = tools[name]
    for platform in ("linux-x64", "linux-arm64", "macos-arm64"):
        assert any("platforms." + platform in entry for entry in entries), (name, platform)
' "$dotfiles_root/mise.build.lock"
    assert_success
}
