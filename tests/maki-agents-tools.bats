#!/usr/bin/env bats
# The MCP-free read and write tools: argv-table calls to agents-zellij-rpc,
# the agents-mcp row shapes and error strings, and the checked-in parity fixture
# that keeps name, description, and schema equal to agents-mcp's TOOLS.
load helpers

@test "agents_tools tools" {
    run lua "$dotfiles_root/tests/lua/agents_tools_spec.lua"
    assert_success
    assert_output --partial ", 0 failed"
}

@test "tool metadata matches agents-mcp" {
    command -v python3 >/dev/null 2>&1 || skip "python3 is not installed"
    run python3 "$dotfiles_root/tests/agents-mcp/read_tools_fixture.py" --check
    assert_success
    assert_output --partial "agents tools fixture: ok"
}

@test "init.lua registers the tools" {
    run grep -q 'require, "agents_tools"' "$dotfiles_root/common/.config/maki/init.lua"
    assert_success
    run grep -q 'agents_tools.setup' "$dotfiles_root/common/.config/maki/init.lua"
    assert_success
}
