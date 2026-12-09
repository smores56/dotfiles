#!/usr/bin/env bats
# scripts/install-opencode-browse.sh: install the self-updating browse binary
# once, on a Linux desktop with Flatpak Waterfox, without touching agent config.
load helpers

setup() {
    home=$BATS_TEST_TMPDIR/home
    mkdir -p "$home/.local/bin" "$BATS_TEST_TMPDIR/bin" "$BATS_TEST_TMPDIR/tmp"
    log=$BATS_TEST_TMPDIR/install.log
    installer=$BATS_TEST_TMPDIR/installer
    : >"$log"
    cat >"$installer" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$FAKE_INSTALL_LOG"
mkdir -p "$(dirname "$FAKE_BROWSE_BIN")"
: >"$FAKE_BROWSE_BIN"
chmod +x "$FAKE_BROWSE_BIN"
EOF
    cat >"$BATS_TEST_TMPDIR/bin/uname" <<'EOF'
#!/bin/sh
printf '%s\n' "${FAKE_UNAME:-Linux}"
EOF
    cat >"$BATS_TEST_TMPDIR/bin/flatpak" <<'EOF'
#!/bin/sh
exit "${FAKE_FLATPAK_STATUS:-0}"
EOF
    cat >"$BATS_TEST_TMPDIR/bin/curl" <<'EOF'
#!/bin/sh
[ "${FAKE_CURL_FAIL:-0}" = 1 ] && exit 22
cat "$FAKE_INSTALLER" >"$3"
EOF
    chmod +x "$installer" "$BATS_TEST_TMPDIR/bin/uname" "$BATS_TEST_TMPDIR/bin/flatpak" "$BATS_TEST_TMPDIR/bin/curl"
}

run_step() {
    run --separate-stderr env -i \
        HOME="$home" PATH="$BATS_TEST_TMPDIR/bin:/usr/bin:/bin" TMPDIR="$BATS_TEST_TMPDIR/tmp" \
        FAKE_UNAME="${FAKE_UNAME:-Linux}" \
        FAKE_FLATPAK_STATUS="${FAKE_FLATPAK_STATUS:-0}" \
        FAKE_CURL_FAIL="${FAKE_CURL_FAIL:-0}" \
        FAKE_INSTALLER="$installer" \
        FAKE_INSTALL_LOG="$log" \
        FAKE_BROWSE_BIN="$home/.local/bin/browse" \
        sh "$dotfiles_root/scripts/install-opencode-browse.sh"
}

@test "installs with the agent and browser prompts disabled" {
    run_step
    assert_success
    run cat "$log"
    assert_output "--agent none --no-open --no-wait --no-modify-path"
}

@test "leaves no installer behind" {
    run_step
    assert_success
    run find "$BATS_TEST_TMPDIR/tmp" -mindepth 1 -maxdepth 1 -name 'browse-install.*'
    assert_output ""
}

@test "skips on macOS" {
    FAKE_UNAME=Darwin run_step
    assert_success
    run test -s "$log"
    assert_failure
}

@test "skips without the Waterfox Flatpak" {
    FAKE_FLATPAK_STATUS=1 run_step
    assert_success
    run test -s "$log"
    assert_failure
}

@test "skips when browse is already installed" {
    : >"$home/.local/bin/browse"
    chmod +x "$home/.local/bin/browse"
    run_step
    assert_success
    run test -s "$log"
    assert_failure
}

@test "fails when the installer cannot be downloaded" {
    FAKE_CURL_FAIL=1 run_step
    assert_failure
    assert_equal "$stderr" "install-opencode-browse: could not download the installer"
}
