#!/usr/bin/env bats
# zellij-remote: every attach hands over the login token from the decrypted
# file, so the four-week session token is never what a machine depends on.
load helpers

setup() {
    script=$dotfiles_root/home/.local/bin/zellij-remote
    bin=$BATS_TEST_TMPDIR/bin
    home=$BATS_TEST_TMPDIR/home
    CALLS=$BATS_TEST_TMPDIR/calls
    export CALLS
    mkdir -p "$bin" "$home/.config/zellij"
    # One argument per line, so an argument that was split or unquoted shows up.
    cat >"$bin/zellij" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" >>"$CALLS"
EOF
    chmod +x "$bin/zellij"
    export PATH=$bin:$PATH
    export HOME=$home XDG_CONFIG_HOME=$home/.config
    unset ZELLIJ_REMOTE_URL
}

token_file() { printf '%s/.config/zellij/web-token' "$home"; }

@test "an attach hands the decrypted token to the client" {
    printf 'tok-abc\n' >"$(token_file)"
    chmod 600 "$(token_file)"
    run sh "$script"
    assert_success
    run cat "$CALLS"
    assert_line --index 0 "attach"
    assert_line --index 1 "https://terminal.sammohr.dev/main"
    assert_line --index 2 "--token"
    assert_line --index 3 "tok-abc"
    assert_line --index 4 "--remember"
}

@test "the url can be overridden without editing the script" {
    printf 'tok-abc\n' >"$(token_file)"
    run env ZELLIJ_REMOTE_URL=https://example.test/other sh "$script"
    assert_success
    run grep -x 'https://example.test/other' "$CALLS"
    assert_success
}

@test "a machine with no token says which file is missing and writes nothing" {
    run sh "$script"
    assert_failure
    assert_output --partial "no token at $home/.config/zellij/web-token"
    assert_output --partial "ZELLIJ_WEB_TOKEN"
    run test -e "$CALLS"
    assert_failure
}
