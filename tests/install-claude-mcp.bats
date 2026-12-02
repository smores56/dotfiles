#!/usr/bin/env bats
# The bootstrap step that registers the agents MCP server with Claude Code.
# No real Claude or HOME is touched.
load helpers

setup() {
    h=$BATS_TEST_TMPDIR/home
    mkdir -p "$h/.local/bin"
    cat >"$h/.local/bin/agents-mcp" <<'EOF'
#!/bin/sh
exit 0
EOF
    chmod +x "$h/.local/bin/agents-mcp"
    log=$BATS_TEST_TMPDIR/claude.log
    : >"$log"
}

# fake_claude <shell body>: log every argv, then run the body.
fake_claude() {
    {
        printf '#!/bin/sh\n'
        printf 'printf "%%s\\n" "$*" >> "%s"\n' "$log"
        printf '%s\n' "$1"
    } >"$h/.local/bin/claude"
    chmod +x "$h/.local/bin/claude"
}

run_step() {
    run env -i HOME="$h" PATH="$h/.local/bin:/usr/bin:/bin" \
        AGENTS_MCP_BIN="${AGENTS_MCP_BIN:-$h/.local/bin/agents-mcp}" \
        AGENTS_SESSION="${AGENTS_SESSION:-agents}" \
        sh "$dotfiles_root/scripts/install-claude-mcp.sh"
}

@test "registers the server with Claude at user scope" {
    fake_claude 'exit 0'
    run_step
    assert_success
    run cat "$log"
    assert_line --index 0 "mcp remove agents --scope user"
    assert_line --index 1 "mcp add --scope user --env AGENTS_SESSION=agents --transport stdio agents -- $h/.local/bin/agents-mcp"
}

@test "skips when Claude is not installed" {
    run_step
    assert_success
    run test -s "$log"
    assert_failure
}

@test "skips when the server is missing" {
    fake_claude 'exit 0'
    rm "$h/.local/bin/agents-mcp"
    run_step
    assert_success
    run test -s "$log"
    assert_failure
}

@test "re-adds after a failed remove" {
    fake_claude 'case "$*" in "mcp remove"*) exit 1 ;; esac; exit 0'
    run_step
    assert_success
    run grep -q "mcp add --scope user" "$log"
    assert_success
}

@test "carries the session name through" {
    fake_claude 'exit 0'
    AGENTS_SESSION=workers run_step
    assert_success
    run grep -q "AGENTS_SESSION=workers" "$log"
    assert_success
}

@test "fails when the add fails" {
    fake_claude 'case "$*" in "mcp add"*) exit 1 ;; esac; exit 0'
    run_step
    assert_failure
}
