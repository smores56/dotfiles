#!/usr/bin/env bats
# The Lua-facing RPC helper and the ported doc handlers, against a fake zellij
# socket. State assertions span separate helper processes, so they prove the
# file-backed doc/write state survives a reload.
load helpers

@test "agents-zellij-rpc and agents_docs speak the pinned socket contract" {
    command -v python3 >/dev/null 2>&1 || skip "python3 is not installed"
    run env AGENTS_ZELLIJ_RPC="$dotfiles_root/common/.local/bin/agents-zellij-rpc" \
        python3 "$dotfiles_root/tests/agents-zellij-rpc/test_rpc.py"
    assert_success
    assert_output --partial "unit: ok"
}
