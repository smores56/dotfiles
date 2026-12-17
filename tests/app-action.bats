#!/usr/bin/env bats
# app-action focuses an app, then drives it: Slack's quick switcher, or a new
# default-browser tab in one of its search engines.
load helpers

setup() {
    helper=$dotfiles_root/desktop-macos/.local/bin/app-action
    fake=$BATS_TEST_TMPDIR/bin
    mkdir -p "$fake"
    export CALLS=$BATS_TEST_TMPDIR/calls
    : >"$CALLS"
    # The JXA program arrives on stdin; only its arguments matter here.
    cat >"$fake/osascript" <<'SH'
#!/bin/sh
cat >/dev/null
shift 3
printf 'osascript %s\n' "$*" >>"$CALLS"
SH
    cat >"$fake/default-app" <<'SH'
#!/bin/sh
printf 'default-app %s\n' "$*" >>"$CALLS"
[ -z "${FAKE_UNRESOLVED:-}" ] || exit 1
echo app.zen-browser.zen
SH
    chmod +x "$fake"/*
    export PATH="$fake:$PATH"
    export DEFAULT_APP_BIN=$fake/default-app
}

@test "slack drives Slack by bundle id" {
    run "$helper" slack
    [ "$status" -eq 0 ]
    [ "$(cat "$CALLS")" = "osascript slack com.tinyspeck.slackmacgap" ]
}

@test "search types the engine alias into the default browser" {
    run "$helper" search jira
    [ "$status" -eq 0 ]
    [ "$(cat "$CALLS")" = "$(printf 'default-app https\nosascript search app.zen-browser.zen @jira ')" ]
}

@test "search fails when no browser handles https" {
    FAKE_UNRESOLVED=1 run "$helper" search jira
    [ "$status" -ne 0 ]
    ! grep -q osascript "$CALLS"
}

@test "anything else is a usage error" {
    for args in "" "search" "search a b" "slack x" "jira"; do
        # shellcheck disable=SC2086
        run "$helper" $args
        [ "$status" -eq 2 ]
    done
    [ ! -s "$CALLS" ]
}
