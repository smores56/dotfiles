#!/usr/bin/env bats
# Zellij keeps no bar on screen: the bar controller owns the floating tab
# overlay in the minimal layout and calls a desktop-linux helper on mode changes
# so Umbriel paints the focused border. These hold the config, the layout, the
# plugin release and the installer together.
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

@test "the config keeps bar notices quiet and selects the minimal layout" {
    run grep -qxF 'hidden_bars_notification false' "$config"
    assert_success
    run grep -qxF 'mode_hints_when_bars_hidden false' "$config"
    assert_success
    run grep -qxF 'session_indicator false' "$config"
    assert_success
    run grep -qxF 'default_layout "minimal"' "$config"
    assert_success
    run grep -qE '^[[:space:]]*bars_hidden_on_start' "$config"
    assert_failure
}

@test "the layout has no bars and mounts the floating tab overlay" {
    run grep -qE 'compact-bar|tab-bar|status-bar' "$layout"
    assert_failure
    run grep -qF 'plugin location="file:bar-controller"' "$layout"
    assert_success
    run grep -qF 'role "tabs"' "$layout"
    assert_success
    run grep -qF 'floating_panes {' "$layout"
    assert_success
    run grep -qE 'borderless=true pinned=true focus=false' "$layout"
    assert_success
}

@test "the config loads the controller locally and wires the helper only when configured" {
    run grep -qE '^[[:space:]]*load_plugins[[:space:]]*\{' "$config"
    assert_success
    run grep -qF '"file:bar-controller"{% if vars.zellij_mode_border is defined %}' "$config"
    assert_success
    run grep -qF 'mode_helper "{{ env.HOME }}/.local/bin/{{ vars.zellij_mode_border }}"' "$config"
    assert_success
    run grep -qF 'https://' "$config"
    assert_failure
    run grep -qF 'https://' "$layout"
    assert_failure
    # Only the desktop-linux profile defines the helper, so macOS omits the
    # command entirely.
    run grep -lx 'zellij_mode_border = "zellij-mode-border"' "$dotfiles_root"/global/mise.*.toml
    assert_output "$dotfiles_root/global/mise.desktop-linux.toml"
}

@test "the install pins the release version and digest" {
    version=$(cat "$plugin/VERSION")
    run grep -qxF "version=$version" "$install"
    assert_success
    run grep -qxE 'sha256=[0-9a-f]{64}' "$install"
    assert_success
    run grep -qxE 'sha256=0{64}' "$install"
    assert_failure
}

@test "the bootstrap task installs the controller" {
    command -v python3 >/dev/null || skip "python3 missing"
    run python3 -c '
import sys, tomllib
depends = tomllib.load(open(sys.argv[1], "rb"))["tasks"]["bootstrap"]["depends"]
assert depends == [
    "build:cbonsai",
    "build:yubikey-touch-detector",
    "build:umbriel-focus-or-tab",
    "install:zellij-bar-controller",
], depends
' "$dotfiles_root/global/conf.d/bootstrap.toml"
    assert_success
}

@test "the install verifies, installs, and grants the controller" {
    home=$BATS_TEST_TMPDIR/home
    release=$BATS_TEST_TMPDIR/release
    plugins=$BATS_TEST_TMPDIR/plugins
    cache=$BATS_TEST_TMPDIR/permissions.kdl
    mkdir -p "$home" "$release"
    printf 'wasm bytes\n' >"$release/bar-controller.wasm"
    cat >"$cache" <<'EOF'
other-plugin {
    ReadApplicationState
}
EOF
    sha=$(digest "$release/bar-controller.wasm")
    run env HOME="$home" XDG_DATA_HOME="$home/.local/share" \
        XDG_STATE_HOME="$home/.local/state" \
        ZELLIJ_BAR_CONTROLLER_PLUGIN_DIR="$plugins" \
        ZELLIJ_BAR_CONTROLLER_CACHE_FILE="$cache" \
        ZELLIJ_BAR_CONTROLLER_BASE_URL="file://$release" \
        ZELLIJ_BAR_CONTROLLER_SHA256="$sha" sh "$install"
    assert_success
    assert_equal "$(cat "$plugins/bar-controller.wasm")" 'wasm bytes'
    run grep -qxF 'bar-controller {' "$cache"
    assert_success
    run grep -qxF '    ChangeApplicationState' "$cache"
    assert_success
    run grep -qxF '    ReadApplicationState' "$cache"
    assert_success
    run grep -qxF '    RunCommands' "$cache"
    assert_success
    run grep -qxF 'other-plugin {' "$cache"
    assert_success
    # A matching install and stamp skip the network, but still restore the grant.
    rm -f "$cache"
    run env HOME="$home" XDG_DATA_HOME="$home/.local/share" \
        XDG_STATE_HOME="$home/.local/state" \
        ZELLIJ_BAR_CONTROLLER_PLUGIN_DIR="$plugins" \
        ZELLIJ_BAR_CONTROLLER_CACHE_FILE="$cache" \
        ZELLIJ_BAR_CONTROLLER_BASE_URL="file://$BATS_TEST_TMPDIR/missing" \
        ZELLIJ_BAR_CONTROLLER_SHA256="$sha" sh "$install"
    assert_success
    run grep -qxF 'bar-controller {' "$cache"
    assert_success
    run grep -qxF '    RunCommands' "$cache"
    assert_success
}

@test "the install refuses a mismatched digest without granting" {
    home=$BATS_TEST_TMPDIR/home
    release=$BATS_TEST_TMPDIR/release
    plugins=$BATS_TEST_TMPDIR/plugins
    cache=$BATS_TEST_TMPDIR/permissions.kdl
    mkdir -p "$home" "$release"
    printf 'wasm bytes\n' >"$release/bar-controller.wasm"
    run env HOME="$home" XDG_DATA_HOME="$home/.local/share" \
        XDG_STATE_HOME="$home/.local/state" \
        ZELLIJ_BAR_CONTROLLER_PLUGIN_DIR="$plugins" \
        ZELLIJ_BAR_CONTROLLER_CACHE_FILE="$cache" \
        ZELLIJ_BAR_CONTROLLER_BASE_URL="file://$release" \
        ZELLIJ_BAR_CONTROLLER_SHA256="$(printf '%064d' 0)" \
        sh "$install"
    assert_failure
    [ ! -e "$plugins/bar-controller.wasm" ]
    [ ! -e "$cache" ]
}

@test "the controller requests state access and runs the helper only when configured" {
    src=$plugin/src/main.rs
    run grep -qF 'PermissionType::ReadApplicationState' "$src"
    assert_success
    run grep -qF 'PermissionType::ChangeApplicationState' "$src"
    assert_success
    run grep -qF 'PermissionType::RunCommands' "$src"
    assert_success
    run grep -qF 'if self.mode_helper.is_some()' "$src"
    assert_success
    run grep -qF 'PermissionType::WriteToStdin' "$src"
    assert_failure
    run grep -qF 'register_shared_plugin!(Controller)' "$src"
    assert_success
    run grep -qF 'set_collapsed_slot' "$src"
    assert_failure
}

@test "the plugin targets the Zellij release the Mac tracks" {
    run grep -qF 'zellij-tile = "=0.46.1"' "$plugin/Cargo.toml"
    assert_success
    run grep -qF '"aqua:zellij-org/zellij" = { version = "0.46.1"' \
        "$dotfiles_root/global/mise.macos.toml"
    assert_success
}
