#!/usr/bin/env bats
# The bar is a real pane, not a stock Zellij compact-bar or a bespoke
# controller. These hold the layout, the plugin release, the config that loads
# it, and the installer together so a URL or digest change cannot strand the
# running config.
load helpers

config=$dotfiles_root/common/.config/zellij/config.kdl.tera
layout=$dotfiles_root/common/.config/zellij/layouts/minimal.kdl
install=$dotfiles_root/scripts/install-zjstatus.sh
fish_title=$dotfiles_root/common/.config/fish/conf.d/90-config.fish

digest() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | cut -d' ' -f1
    else
        shasum -a 256 "$1" | cut -d' ' -f1
    fi
}

@test "the layout uses zjstatus, not the stock compact bar" {
    run grep -qF 'plugin location="file:zjstatus"' "$layout"
    assert_success
    run grep -qF 'compact-bar' "$layout"
    assert_failure
    run grep -qF 'file:bar-controller' "$layout"
    assert_failure
    run grep -qF '"https://' "$layout"
    assert_failure
}

@test "the layout shows mode, tab indicators, and current title" {
    run grep -qF 'format_left' "$layout"
    assert_success
    run grep -qF '{mode}' "$layout"
    assert_success
    run grep -qF '{tabs}' "$layout"
    assert_success
    # One dot per tab; active dot is the title carrier.
    run grep -qF 'tab_normal' "$layout"
    assert_success
    run grep -qF 'tab_active' "$layout"
    assert_success
    run grep -qF '{name}' "$layout"
    assert_success
}

@test "the layout leaves gaps transparent (no background fill)" {
    run grep -qF 'format_space ""' "$layout"
    assert_success
    # Neither the space nor the tab formats paint a full-row background that
    # would opaque a transparent terminal's wallpaper. Only the mode chip may
    # carry a bg.
    run grep -qE 'format_space[[:space:]]+"#\[bg=' "$layout"
    assert_failure
    run grep -qE 'tab_normal[[:space:]]+"#\[.*bg=' "$layout"
    assert_failure
}

@test "the layout does not add border chrome" {
    run grep -qF 'border_enabled "false"' "$layout"
    assert_success
    run grep -qF 'hide_frame_for_single_pane "false"' "$layout"
    assert_success
}

@test "the config no longer loads the bar controller" {
    run grep -qF 'file:bar-controller' "$config"
    assert_failure
    run grep -qF 'load_plugins' "$config"
    assert_failure
    run grep -qF 'hidden_bars_notification' "$config"
    assert_failure
    run grep -qF 'mode_hints_when_bars_hidden' "$config"
    assert_failure
    run grep -qF 'session_indicator false' "$config"
    assert_failure
}

@test "the install pins the zjstatus release version and digest" {
    run grep -qxF 'version=0.25.0' "$install"
    assert_success
    run grep -qxE 'sha256=[0-9a-f]{64}' "$install"
    assert_success
    run grep -qxE 'sha256=0{64}' "$install"
    assert_failure
    run grep -qF 'zjstatus.wasm' "$install"
    assert_success
}

@test "the bootstrap task installs zjstatus" {
    run grep -qF '"install:zjstatus"' "$dotfiles_root/global/conf.d/bootstrap.toml"
    assert_success
    run grep -qF 'zellij-bar-controller' "$dotfiles_root/global/conf.d/bootstrap.toml"
    assert_failure
}

@test "the install verifies, installs, and grants zjstatus" {
    home=$BATS_TEST_TMPDIR/home
    release=$BATS_TEST_TMPDIR/release
    plugins=$BATS_TEST_TMPDIR/plugins
    cache=$BATS_TEST_TMPDIR/permissions.kdl
    mkdir -p "$home" "$release"
    printf 'wasm bytes\n' >"$release/zjstatus.wasm"
    cat >"$cache" <<'EOF'
other-plugin {
    ReadApplicationState
}
EOF
    sha=$(digest "$release/zjstatus.wasm")
    run env HOME="$home" XDG_DATA_HOME="$home/.local/share" \
        XDG_STATE_HOME="$home/.local/state" \
        ZJSTATUS_PLUGIN_DIR="$plugins" \
        ZJSTATUS_CACHE_FILE="$cache" \
        ZJSTATUS_BASE_URL="file://$release" \
        ZJSTATUS_SHA256="$sha" sh "$install"
    assert_success
    assert_equal "$(cat "$plugins/zjstatus.wasm")" 'wasm bytes'
    run grep -qxF 'zjstatus {' "$cache"
    assert_success
    run grep -qxF '    ChangeApplicationState' "$cache"
    assert_success
    run grep -qxF '    ReadApplicationState' "$cache"
    assert_success
    run grep -qxF 'other-plugin {' "$cache"
    assert_success
    # A matching install and stamp skip the network, but still restore the grant.
    rm -f "$cache"
    run env HOME="$home" XDG_DATA_HOME="$home/.local/share" \
        XDG_STATE_HOME="$home/.local/state" \
        ZJSTATUS_PLUGIN_DIR="$plugins" \
        ZJSTATUS_CACHE_FILE="$cache" \
        ZJSTATUS_BASE_URL="file://$BATS_TEST_TMPDIR/missing" \
        ZJSTATUS_SHA256="$sha" sh "$install"
    assert_success
    run grep -qxF 'zjstatus {' "$cache"
    assert_success
}

@test "the install refuses a mismatched digest without granting" {
    home=$BATS_TEST_TMPDIR/home
    release=$BATS_TEST_TMPDIR/release
    plugins=$BATS_TEST_TMPDIR/plugins
    cache=$BATS_TEST_TMPDIR/permissions.kdl
    mkdir -p "$home" "$release"
    printf 'wasm bytes\n' >"$release/zjstatus.wasm"
    run env HOME="$home" XDG_DATA_HOME="$home/.local/share" \
        XDG_STATE_HOME="$home/.local/state" \
        ZJSTATUS_PLUGIN_DIR="$plugins" \
        ZJSTATUS_CACHE_FILE="$cache" \
        ZJSTATUS_BASE_URL="file://$release" \
        ZJSTATUS_SHA256="$(printf '%064d' 0)" \
        sh "$install"
    assert_failure
    [ ! -e "$plugins/zjstatus.wasm" ]
    [ ! -e "$cache" ]
}

@test "fish keeps the macOS window decoration static inside Zellij" {
    run grep -qF 'set -q ZELLIJ' "$fish_title"
    assert_success
    run grep -qF 'echo -n "zellij"' "$fish_title"
    assert_success
    # Tab names are computed directly, not via the now-static fish_title.
    run grep -qF 'zellij-tab-name $name' "$fish_title"
    assert_success
}
