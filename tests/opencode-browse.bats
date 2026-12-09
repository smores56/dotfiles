#!/usr/bin/env bats
# common/.local/bin/opencode-browse: the MCP hop from OpenCode's Flatpak to the
# host relay, and the app shim browse launches for a dedicated Waterfox profile.
load helpers

setup() {
    # This suite runs inside OpenCode's own Flatpak too; a leaked FLATPAK_ID
    # would make every host-path test take the flatpak-spawn branch.
    unset FLATPAK_ID
    home=$BATS_TEST_TMPDIR/home
    mkdir -p "$home/.local/bin" "$BATS_TEST_TMPDIR/bin"
    ln -s "$dotfiles_root/common/.local/bin/opencode-browse" "$home/.local/bin/opencode-browse"
    log=$BATS_TEST_TMPDIR/calls
    : >"$log"
    cat >"$home/.local/bin/browse" <<'EOF'
#!/bin/sh
printf 'browse %s\n' "$*" >>"$CALL_LOG"
EOF
    cat >"$BATS_TEST_TMPDIR/bin/flatpak" <<'EOF'
#!/bin/sh
printf 'flatpak %s\n' "$*" >>"$CALL_LOG"
EOF
    cat >"$BATS_TEST_TMPDIR/bin/flatpak-spawn" <<'EOF'
#!/bin/sh
printf 'spawn %s\n' "$*" >>"$CALL_LOG"
EOF
    chmod +x "$home/.local/bin/browse" "$BATS_TEST_TMPDIR/bin/flatpak" "$BATS_TEST_TMPDIR/bin/flatpak-spawn"
}

run_wrapper() {
    run --separate-stderr env -i \
        HOME="$home" PATH="$BATS_TEST_TMPDIR/bin:/usr/bin:/bin" \
        CALL_LOG="$log" BROWSE_BIN="$home/.local/bin/browse" \
        FLATPAK_ID="${FLATPAK_ID-}" \
        "$home/.local/bin/opencode-browse" "$@"
}

@test "connect opens a dedicated profile on the host" {
    run_wrapper connect
    assert_success
    run cat "$log"
    assert_output "browse firefox --dedicated --app $home/.local/bin/opencode-browse"
}

@test "connect passes flags through to the browser command" {
    run_wrapper connect --headless
    assert_success
    run cat "$log"
    assert_output "browse firefox --dedicated --app $home/.local/bin/opencode-browse --headless"
}

@test "mcp runs browse on the host from OpenCode's Flatpak" {
    FLATPAK_ID=ai.opencode.opencode run_wrapper mcp
    assert_success
    run cat "$log"
    assert_output "spawn --host $home/.local/bin/browse mcp"
}

@test "mcp runs browse directly outside a Flatpak" {
    run_wrapper mcp
    assert_success
    run cat "$log"
    assert_output "browse mcp"
}

@test "browse's launch flags start the Waterfox Flatpak with a distinct app id" {
    run_wrapper --profile /p --remote-debugging-port 0 --no-remote
    assert_success
    run cat "$log"
    assert_output "flatpak run net.waterfox.waterfox --name opencode-browse --profile /p --remote-debugging-port 0 --no-remote"
}

@test "installs the agent title extension and start page in the browser profile" {
    [ -x /usr/bin/python3 ] || skip "python3 missing"
    src=$home/.local/share/opencode-browse/agent-title
    mkdir -p "$src"
    printf '{"manifest_version":2}\n' >"$src/manifest.json"
    printf '// title\n' >"$src/title.js"
    printf '<!doctype html><title>Agent Browser</title>\n' >"$src/newtab.html"
    profile=$BATS_TEST_TMPDIR/profile
    mkdir -p "$profile"
    run_wrapper --profile "$profile" --remote-debugging-port 0
    assert_success
    run test -s "$profile/extensions/agent-title@local.xpi"
    assert_success
    run python3 -c 'import sys, zipfile; print(sorted(zipfile.ZipFile(sys.argv[1]).namelist()))' \
        "$profile/extensions/agent-title@local.xpi"
    assert_output "['manifest.json', 'newtab.html', 'title.js']"
    run test -s "$profile/agent-browser.html"
    assert_success
    run grep -F "user_pref(\"browser.startup.homepage\", \"file://$profile/agent-browser.html\");" "$profile/user.js"
    assert_success
    run grep -F 'xpinstall.signatures.required' "$profile/user.js"
    assert_success
    run_wrapper --profile "$profile" --remote-debugging-port 0
    assert_success
    run grep -c 'opencode-browse: agent title' "$profile/user.js"
    assert_output "1"
    run grep -c 'opencode-browse: agent start page' "$profile/user.js"
    assert_output "1"
}

@test "the agent extension supplies the start page for new tabs" {
    src=$dotfiles_root/common/.local/share/opencode-browse/agent-title
    run test -s "$src/newtab.html"
    assert_success
    run grep -F '"newtab": "newtab.html"' "$src/manifest.json"
    assert_success
    run grep -F 'current === "Agent Browser"' "$src/title.js"
    assert_success
}

@test "a missing browse binary fails with an install hint" {
    rm "$home/.local/bin/browse"
    run_wrapper status
    assert_failure
    assert_equal "$status" 2
    assert_equal "$stderr" "opencode-browse: $home/.local/bin/browse is missing; run mise bootstrap to install browse"
}
