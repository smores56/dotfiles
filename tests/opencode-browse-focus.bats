#!/usr/bin/env bats
# common/.local/bin/opencode-browse-focus: toggle from any window to the agent's
# Waterfox tab, and back to the daily tab in the same group.
load helpers

setup() {
    bin=$BATS_TEST_TMPDIR/bin
    mkdir -p "$bin" "$BATS_TEST_TMPDIR/home"
    windows=$BATS_TEST_TMPDIR/windows.json
    log=$BATS_TEST_TMPDIR/calls
    : >"$log"
    jq_bin=$(mise which jq 2>/dev/null || command -v jq 2>/dev/null) || true
    [ -z "$jq_bin" ] || ln -s "$jq_bin" "$bin/jq"
    cat >"$bin/umbriel" <<'EOF'
#!/bin/sh
case $1 in
    windows) cat "$FAKE_WINDOWS" ;;
    msg) printf '%s\n' "$*" >>"$CALL_LOG" ;;
esac
EOF
    cat >"$bin/notify-send" <<'EOF'
#!/bin/sh
printf 'notify %s\n' "$*" >>"$CALL_LOG"
EOF
    chmod +x "$bin/umbriel" "$bin/notify-send"
}

write_windows() {
    cat >"$windows" <<EOF
[
  {"app_id":"ai.opencode.opencode","focused":$1,"column":0,"workspace":"eDP-1:1","tab_index":-1,"id":"oc"},
  {"app_id":"waterfox","focused":$2,"column":1,"workspace":"eDP-1:1","tab_index":0,"id":"daily"},
  {"app_id":"opencode-browse","focused":$3,"column":1,"workspace":"eDP-1:1","tab_index":1,"id":"agent"}
]
EOF
}

write_no_agent() {
    cat >"$windows" <<'EOF'
[
  {"app_id":"ai.opencode.opencode","focused":true,"column":0,"workspace":"eDP-1:1","tab_index":-1,"id":"oc"},
  {"app_id":"waterfox","focused":false,"column":1,"workspace":"eDP-1:1","tab_index":0,"id":"daily"}
]
EOF
}

run_focus() {
    run --separate-stderr env -i \
        HOME="$BATS_TEST_TMPDIR/home" \
        PATH="$BATS_TEST_TMPDIR/bin:/usr/bin:/bin" \
        XDG_CURRENT_DESKTOP=umbriel \
        FAKE_WINDOWS="$windows" \
        CALL_LOG="$log" \
        sh "$dotfiles_root/common/.local/bin/opencode-browse-focus"
}

@test "focuses the agent tab when another window is focused" {
    [ -x "$BATS_TEST_TMPDIR/bin/jq" ] || skip "jq missing"
    write_windows true false false
    run_focus
    assert_success
    run cat "$log"
    assert_output "msg window-focus agent"
}

@test "returns to the daily tab when the agent tab is focused" {
    [ -x "$BATS_TEST_TMPDIR/bin/jq" ] || skip "jq missing"
    write_windows false false true
    run_focus
    assert_success
    run cat "$log"
    assert_output "msg window-focus daily"
}

@test "notifies when no agent browser is running" {
    [ -x "$BATS_TEST_TMPDIR/bin/jq" ] || skip "jq missing"
    write_no_agent
    run_focus
    assert_success
    run cat "$log"
    assert_output "notify browse: no agent browser Run opencode-browse connect"
}
