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

@test "the maki wrapper forwards the agents MCP token" {
    h=$BATS_TEST_TMPDIR/home
    mkdir -p "$h/.local/bin" "$h/.local/libexec" "$h/.local/state/agents-mcp" "$h/.config/maki"
    printf 'TOKEN123\n' >"$h/.local/state/agents-mcp/token"
    chmod 600 "$h/.local/state/agents-mcp/token"
    printf 'NEURALWATT_API_KEY=dummy\nTINYFISH_API_KEY=dummy\n' >"$h/.config/maki/secrets.env"
    chmod 600 "$h/.config/maki/secrets.env"
    cat >"$h/.local/libexec/maki" <<'SCRIPT'
#!/bin/sh
printf '%s' "${AGENTS_MCP_TOKEN:-missing}"
SCRIPT
    chmod +x "$h/.local/libexec/maki"
    run env -i HOME="$h" MAKI_BIN="$h/.local/libexec/maki" sh "$dotfiles_root/home/.local/bin/maki"
    assert_success
    assert_output "TOKEN123"
}

@test "the maki agents URL and the unit port agree" {
    url=$(sed -n 's|^url = "http://127.0.0.1:\([0-9]*\)/mcp"$|\1|p' "$dotfiles_root/home/.config/maki/mcp.toml")
    port=$(sed -n 's|.*--port \([0-9]*\).*|\1|p' "$dotfiles_root/desktop/.config/systemd/user/agents-mcp.service")
    assert_equal "$url" "$port"
    run grep -q -- '--token-file' "$dotfiles_root/desktop/.config/systemd/user/agents-mcp.service"
    assert_success
    run grep -q 'AGENTS_MCP_TOKEN' "$dotfiles_root/home/.config/maki/mcp.toml"
    assert_success
}
