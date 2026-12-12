#!/usr/bin/env bats
# The live proof is root-run on each host; the suite holds its refusal and the
# checks that must be present, so a deleted leg fails the gate before the human
# runs it.
load helpers

setup() {
    script=$dotfiles_root/scripts/check-agent-boundary.sh
}

@test "the proof refuses to run without root" {
    [ "$(id -u)" -ne 0 ] || skip "the test would run the live proof"
    run sh "$script"
    assert_failure
    assert_output --partial 'run as root'
}

@test "the proof covers the account, stores, data plane, servers, and egress" {
    run grep -qF 'the agent cannot read the assistant password' "$script"
    assert_success
    run grep -qF 'the client store' "$script"
    assert_success
    run grep -qF "the owner's ~/Sync is 700" "$script"
    assert_success
    run grep -qF 'the Rune wrapper disables the app-spawned server' "$script"
    assert_success
    run grep -qF 'the retired Electron launcher is gone' "$script"
    assert_success
    run grep -qF 'the OpenCode scheme handler is Rune' "$script"
    assert_success
    run grep -qF 'the agent cannot enter ~/Sync' "$script"
    assert_success
    run grep -qF 'the local coding server runs as agent' "$script"
    assert_success
    run grep -qF 'the assistant reads' "$script"
    assert_success
    run grep -qF 'the proxy refuses a /srv query' "$script"
    assert_success
    run grep -qF 'the proxy logs the refusal' "$script"
    assert_success
    run grep -qF 'Mcp-Session-Id' "$script"
    assert_success
    run grep -qF '"method":"initialize"' "$script"
    assert_success
}

@test "the proof never prints a secret" {
    run grep -qE 'cat .*assistant-password|cat .*service\.json' "$script"
    assert_failure
}
