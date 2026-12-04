#!/usr/bin/env bats
# The MCP server's protocol, session binding, and write guards, against fixture
# zellij output. The live path is manual: tests/agents-mcp/test_mcp.py --live.
load helpers

@test "mcp server speaks the protocol against fixtures" {
    command -v python3 >/dev/null 2>&1 || skip "python3 is not installed"
    run env AGENTS_MCP_SERVER="$dotfiles_root/home/.local/bin/agents-mcp" \
        python3 "$dotfiles_root/tests/agents-mcp/test_mcp.py"
    assert_success
    assert_output --partial "unit: ok"
}

@test "the maki agents URL and the unit port agree" {
    url=$(sed -n 's|^url = "http://127.0.0.1:\([0-9]*\)/mcp"$|\1|p' "$dotfiles_root/identity/.config/maki/mcp.toml")
    port=$(sed -n 's|.*--port \([0-9]*\).*|\1|p' "$dotfiles_root/desktop/.config/systemd/user/agents-mcp.service")
    assert_equal "$url" "$port"
}
