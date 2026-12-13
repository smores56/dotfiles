#!/usr/bin/env bats
# The compact bar is a reference, not a fixture: the bar controller hides it in
# the base mode with one tab and shows it in any other mode or with a second
# tab. These hold the config, the layout, the plugin release and the installer
# together so a tag or digest change cannot strand the running config.
load helpers

config=$dotfiles_root/common/.config/zellij/config.kdl.tera
layout=$dotfiles_root/common/.config/zellij/layouts/minimal.kdl
plugin=$dotfiles_root/zellij-bar-controller
install=$dotfiles_root/scripts/install-zellij-bar-controller.sh

digest() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | cut -d' ' -f1
    else
        shasum -a 256 "$1" | cut -d' ' -f1
    fi
}

@test "the config hides the bar and its notices" {
    run grep -qxF 'bars_hidden_on_start "compact-bar"' "$config"
    assert_success
    run grep -qxF 'hidden_bars_notification false' "$config"
    assert_success
    run grep -qxF 'mode_hints_when_bars_hidden false' "$config"
    assert_success
    run grep -qxF 'session_indicator false' "$config"
    assert_success
}

@test "the layout mounts the controller before the compact bar" {
    run grep -qF 'plugin location="file:bar-controller"' "$layout"
    assert_success
    run grep -qF 'plugin location="compact-bar"' "$layout"
    assert_success
    controller=$(grep -n 'file:bar-controller' "$layout" | cut -d: -f1)
    compact=$(grep -n 'compact-bar' "$layout" | cut -d: -f1)
    [ -n "$controller" ] && [ -n "$compact" ] && [ "$controller" -lt "$compact" ]
}

@test "the config and layout keep the plugin local" {
    run grep -qE '^[[:space:]]*load_plugins' "$config"
    assert_failure
    run grep -qF 'https://' "$layout"
    assert_failure
}

@test "the install pins the release version and digest" {
    version=$(cat "$plugin/VERSION")
    run grep -qxF "version=$version" "$install"
    assert_success
    run grep -qxE 'sha256=[0-9a-f]{64}' "$install"
    assert_success
    run grep -qxE 'sha256=0{64}' "$install"
    assert_failure
    run grep -qF 'bar-controller-v$version' "$install"
    assert_success
}

@test "the bootstrap task installs the controller" {
    run grep -qxF 'depends = ["build:cbonsai", "build:yubikey-touch-detector", "install:zellij-bar-controller"]' \
        "$dotfiles_root/global/conf.d/bootstrap.toml"
    assert_success
}

@test "the install verifies and installs the plugin" {
    home=$BATS_TEST_TMPDIR/home
    release=$BATS_TEST_TMPDIR/release
    plugins=$BATS_TEST_TMPDIR/plugins
    mkdir -p "$home" "$release"
    printf 'wasm bytes\n' >"$release/bar-controller.wasm"
    sha=$(digest "$release/bar-controller.wasm")
    run env HOME="$home" XDG_DATA_HOME="$home/.local/share" \
        XDG_STATE_HOME="$home/.local/state" \
        ZELLIJ_BAR_CONTROLLER_PLUGIN_DIR="$plugins" \
        ZELLIJ_BAR_CONTROLLER_BASE_URL="file://$release" \
        ZELLIJ_BAR_CONTROLLER_SHA256="$sha" sh "$install"
    assert_success
    assert_equal "$(cat "$plugins/bar-controller.wasm")" 'wasm bytes'
    # A matching install and stamp skip the network entirely.
    run env HOME="$home" XDG_DATA_HOME="$home/.local/share" \
        XDG_STATE_HOME="$home/.local/state" \
        ZELLIJ_BAR_CONTROLLER_PLUGIN_DIR="$plugins" \
        ZELLIJ_BAR_CONTROLLER_BASE_URL="file://$BATS_TEST_TMPDIR/missing" \
        ZELLIJ_BAR_CONTROLLER_SHA256="$sha" sh "$install"
    assert_success
}

@test "the install refuses a mismatched digest" {
    home=$BATS_TEST_TMPDIR/home
    release=$BATS_TEST_TMPDIR/release
    plugins=$BATS_TEST_TMPDIR/plugins
    mkdir -p "$home" "$release"
    printf 'wasm bytes\n' >"$release/bar-controller.wasm"
    run env HOME="$home" XDG_DATA_HOME="$home/.local/share" \
        XDG_STATE_HOME="$home/.local/state" \
        ZELLIJ_BAR_CONTROLLER_PLUGIN_DIR="$plugins" \
        ZELLIJ_BAR_CONTROLLER_BASE_URL="file://$release" \
        ZELLIJ_BAR_CONTROLLER_SHA256="$(printf '%064d' 0)" \
        sh "$install"
    assert_failure
    [ ! -e "$plugins/bar-controller.wasm" ]
}

@test "the controller asks only for the state permissions" {
    src=$plugin/src/main.rs
    run grep -qF 'PermissionType::ReadApplicationState' "$src"
    assert_success
    run grep -qF 'PermissionType::ChangeApplicationState' "$src"
    assert_success
    run grep -qF 'PermissionType::RunCommands' "$src"
    assert_failure
    run grep -qF 'PermissionType::WriteToStdin' "$src"
    assert_failure
    run grep -qF 'register_shared_plugin!(BarController)' "$src"
    assert_success
    run grep -qF 'set_collapsed_slot' "$src"
    assert_success
}

@test "the plugin targets the Zellij release the Mac tracks" {
    run grep -qF 'zellij-tile = "=0.46.1"' "$plugin/Cargo.toml"
    assert_success
    run grep -qF '"aqua:zellij-org/zellij" = { version = "0.46.1"' \
        "$dotfiles_root/global/mise.macos.toml"
    assert_success
}
