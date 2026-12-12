#!/usr/bin/env bats
# Rune is a client over the agent's coding server. The wrapper must disable the
# app-spawned server, name the agent endpoint, and never read the assistant
# password.
load helpers

setup() {
    wrapper=$dotfiles_root/desktop-linux/.local/bin/opencode-rune
    home=$BATS_TEST_TMPDIR/home
    mkdir -p "$home/.config/opencode"
    app=$BATS_TEST_TMPDIR/OpenCode-Rune.AppImage
    cat >"$app" <<'EOF'
#!/bin/sh
printf 'no_local=%s\nurl=%s\npassword=%s\n' \
    "$OPENCODE_NO_LOCAL_SERVER" "$OPENCODE_SERVER_URL" "$OPENCODE_SERVER_PASSWORD"
EOF
    chmod 755 "$app"
    password=$home/.config/opencode/remote-password
    printf 'coding-pw\n' >"$password"
    chmod 600 "$password"
}

@test "the Rune wrapper points at the agent server and disables the app server" {
    run env HOME="$home" OPENCODE_RUNE_APPIMAGE="$app" sh "$wrapper"
    assert_success
    assert_line 'no_local=1'
    assert_line 'url=http://127.0.0.1:49374'
    assert_line 'password=coding-pw'
}

@test "the Rune wrapper refuses without an AppImage" {
    run env HOME="$home" OPENCODE_RUNE_APPIMAGE="$BATS_TEST_TMPDIR/missing" sh "$wrapper"
    assert_failure
    assert_output --partial 'no AppImage'
}

@test "the Rune wrapper refuses without the coding-server password" {
    rm -f "$password"
    run env HOME="$home" OPENCODE_RUNE_APPIMAGE="$app" sh "$wrapper"
    assert_failure
    assert_output --partial 'no coding-server password'
}

@test "the Rune entry starts the wrapper" {
    run grep -qx 'Exec=opencode-rune %U' \
        "$dotfiles_root/desktop-linux/.local/share/applications/dev.opencode.rune.desktop"
    assert_success
}
