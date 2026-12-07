#!/usr/bin/env bats
# aerospace-layout rebuilds the standing layout: Zellij | Chrome on primary and
# Mail over Calendar | Slack on secondary, from the first window of each app.
load helpers

setup() {
    helper=$dotfiles_root/work/.local/bin/aerospace-layout
    fake=$BATS_TEST_TMPDIR/bin
    mkdir -p "$fake"
    export CALLS=$BATS_TEST_TMPDIR/calls
    : >"$CALLS"
    # Ids by bundle; FAKE_MISSING drops one app. Every other call is logged.
    cat >"$fake/aerospace" <<'SH'
#!/bin/sh
if [ "$1" = list-windows ] && [ "${4-}" = --count ]; then
    # Primary also holds a stray window, so ordering must walk past it.
    case $3 in primary) printf '3\n' ;; secondary) printf '3\n' ;; esac
    exit 0
fi
if [ "$1" = list-windows ]; then
    for arg; do case $prev in --app-bundle-id) bundle=$arg ;; esac; prev=$arg; done
    [ "$bundle" = "${FAKE_MISSING:-}" ] && exit 0
    # Chrome lists its floating Bitwarden pop-out first; move rejects it.
    case $bundle in
        dev.zellij.Zellij) printf '11 h_tiles\n12 h_tiles\n' ;;
        com.google.Chrome) printf '29 floating\n21 h_tiles\n' ;;
        com.apple.mail) printf '31 h_tiles\n' ;;
        com.apple.iCal) printf '41 v_tiles\n' ;;
        com.tinyspeck.slackmacgap) printf '51 h_tiles\n' ;;
    esac
    exit 0
fi
printf '%s\n' "$*" >>"$CALLS"
SH
    chmod +x "$fake/aerospace"
    export AEROSPACE_BIN=$fake/aerospace
}

@test "primary holds Zellij left of Chrome, split evenly" {
    run "$helper"
    assert_success
    run grep -E 'primary|--window-id (11|21) ' "$CALLS"
    assert_output 'move-node-to-workspace --window-id 11 primary
move-node-to-workspace --window-id 21 primary
flatten-workspace-tree --workspace primary
layout --workspace primary --root h_tiles
move --window-id 21 --boundaries workspace --boundaries-action stop left
move --window-id 21 --boundaries workspace --boundaries-action stop left
move --window-id 21 --boundaries workspace --boundaries-action stop left
move --window-id 11 --boundaries workspace --boundaries-action stop left
move --window-id 11 --boundaries workspace --boundaries-action stop left
move --window-id 11 --boundaries workspace --boundaries-action stop left
balance-sizes --workspace primary'
}

@test "secondary stacks Mail over Calendar left of Slack" {
    run "$helper"
    assert_success
    run grep -E 'secondary|--window-id (31|41|51) ' "$CALLS"
    assert_output 'move-node-to-workspace --window-id 31 secondary
move-node-to-workspace --window-id 41 secondary
move-node-to-workspace --window-id 51 secondary
flatten-workspace-tree --workspace secondary
layout --workspace secondary --root h_tiles
move --window-id 51 --boundaries workspace --boundaries-action stop left
move --window-id 51 --boundaries workspace --boundaries-action stop left
move --window-id 51 --boundaries workspace --boundaries-action stop left
move --window-id 41 --boundaries workspace --boundaries-action stop left
move --window-id 41 --boundaries workspace --boundaries-action stop left
move --window-id 41 --boundaries workspace --boundaries-action stop left
move --window-id 31 --boundaries workspace --boundaries-action stop left
move --window-id 31 --boundaries workspace --boundaries-action stop left
move --window-id 31 --boundaries workspace --boundaries-action stop left
join-with --window-id 41 left
balance-sizes --workspace secondary'
}

@test "only the first tiled window of an app is placed" {
    run "$helper"
    assert_success
    run grep -q -- '--window-id 12 ' "$CALLS"
    assert_failure
    run grep -q -- '--window-id 29 ' "$CALLS"
    assert_failure
}

@test "a missing app is reported and the rest still lands" {
    export FAKE_MISSING=com.apple.iCal
    run "$helper"
    assert_success
    assert_output --partial 'aerospace-layout: no com.apple.iCal window'
    run grep -c -- '--window-id 41 ' "$CALLS"
    assert_output 0
    run grep -qx 'balance-sizes --workspace secondary' "$CALLS"
    assert_success
}

@test "Calendar is not joined when there is no Mail to stack under" {
    export FAKE_MISSING=com.apple.mail
    run "$helper"
    assert_success
    run grep -q '^join-with' "$CALLS"
    assert_failure
}
