#!/usr/bin/env bats
# Every shell script in the tree parses, along with the zsh, fish, and python
# entry points and every toml config.
load ../helpers
load ../shell-scripts-lib

# A mise shim whose version is unset is on PATH but fails at exec. Treating it
# as installed turns one environment gap into a pile of misleading failures.
usable_shell() {  # usable_shell <shell>: print its path when it runs
    local bin
    bin=$(command -v "$1" 2>/dev/null) || return 1
    "$bin" -c ':' >/dev/null 2>&1 || return 1
    printf '%s\n' "$bin"
}

@test "every shell script parses" {
    while read -r dialect script; do
        run "$dialect" -n "$script"
        assert_success
    done < <(shell_scripts)
}

@test "syntax common/.zshenv (zsh)" {
    zsh_bin=$(usable_shell zsh) || skip "zsh not installed"
    run "$zsh_bin" -n "$dotfiles_root/common/.zshenv"
    assert_success
}

@test "every fish file parses (fish)" {
    fish_bin=$(usable_shell fish) || skip "fish not installed"
    for fish_file in "$dotfiles_root"/common/.config/fish/*.fish \
            "$dotfiles_root"/common/.config/fish/functions/*.fish \
            "$dotfiles_root"/*/.config/fish/conf.d/*.fish "$dotfiles_root"/*/.config/fish/conf.d/*.fish.tera; do
        [ -f "$fish_file" ] || continue
        run "$fish_bin" --no-config -n "$fish_file"
        assert_success
    done
}

@test "python scripts/sops-policy.py parses" {
    run python3 -c 'import sys; compile(open(sys.argv[1]).read(), sys.argv[1], "exec")' \
        "$dotfiles_root/scripts/sops-policy.py"
    assert_success
}

# Noctalia's offline validator cannot load plugin manifests, so the plugin
# widget type is the one warning this config may produce. Any other warning or
# error is a real schema problem.
noctalia_config_ok() {
    output=$(noctalia config validate "$1" 2>&1) || { printf '%s\n' "$output"; return 1; }
    ! printf '%s\n' "$output" \
        | grep -vF 'widget.tailnet: unrecognized widget type "rylos/tailnet:bar"' \
        | grep -qE '^(ERROR|WARN)'
}

@test "every toml config parses" {
    python3 -c 'import tomllib' >/dev/null 2>&1 || skip "python3 tomllib missing"
    for cfg in "$dotfiles_root"/mise.toml "$dotfiles_root"/mise.*.toml "$dotfiles_root"/mise.*.lock \
            "$dotfiles_root"/global/*.toml "$dotfiles_root"/global/*.lock \
            "$dotfiles_root"/macos/.config/aerospace/aerospace.toml.tera \
            "$dotfiles_root"/linux/.config/noctalia/config.toml \
            "$dotfiles_root"/linux/.config/umbriel/config.toml.tera \
            "$dotfiles_root"/common/.config/maki/*.toml \
            "$dotfiles_root"/personal/.config/maki/*.toml \
            "$dotfiles_root"/common/.config/helix/*.toml \
            "$dotfiles_root"/common/.config/mitos/*.toml; do
        [ -f "$cfg" ] || continue
        run python3 -c 'import sys, tomllib; tomllib.load(open(sys.argv[1], "rb"))' "$cfg"
        assert_success
    done
}

@test "the Umbriel config validates" {
    command -v umbriel >/dev/null 2>&1 || skip "umbriel not installed"
    run umbriel config validate -c "$dotfiles_root/linux/.config/umbriel/config.toml.tera"
    assert_success
}

@test "the Noctalia config validates" {
    command -v noctalia >/dev/null 2>&1 \
        && noctalia config validate --help >/dev/null 2>&1 \
        || skip "noctalia with config validate not installed"
    run noctalia_config_ok "$dotfiles_root/linux/.config/noctalia/config.toml"
    assert_success
}

@test "the Noctalia bar carries the Tailnet widget" {
    python3 -c 'import tomllib' >/dev/null 2>&1 || skip "python3 tomllib missing"
    run python3 -c '
import sys, tomllib
cfg = tomllib.load(open(sys.argv[1], "rb"))
assert "rylos/tailnet" in cfg["plugins"]["enabled"]
assert cfg["widget"]["tailnet"]["type"] == "rylos/tailnet:bar"
assert "tailnet" in cfg["bar"]["main"]["end"]
' "$dotfiles_root/linux/.config/noctalia/config.toml"
    assert_success
}

@test "the only enabled Noctalia plugin is the Tailnet one" {
    python3 -c 'import tomllib' >/dev/null 2>&1 || skip "python3 tomllib missing"
    run python3 -c '
import sys, tomllib
cfg = tomllib.load(open(sys.argv[1], "rb"))
assert cfg["plugins"]["enabled"] == ["rylos/tailnet"], cfg["plugins"]["enabled"]
' "$dotfiles_root/linux/.config/noctalia/config.toml"
    assert_success
}

@test "the 1Password flatpak is declared" {
    python3 -c 'import tomllib' >/dev/null 2>&1 || skip "python3 tomllib missing"
    run python3 -c '
import sys, tomllib
cfg = tomllib.load(open(sys.argv[1], "rb"))
assert cfg["bootstrap"]["packages"]["flatpak-user:com.onepassword.OnePassword"] == {
    "version": "latest",
    "os": ["linux"],
}
' "$dotfiles_root/global/mise.linux.toml"
    assert_success
}

@test "the 1Password sandbox sees the host wayland socket" {
    python3 -c 'import tomllib' >/dev/null 2>&1 || skip "python3 tomllib missing"
    run python3 -c '
import sys, tomllib
cfg = tomllib.load(open(sys.argv[1], "rb"))
hook = cfg["bootstrap"]["hooks"]["post-packages"]["run"]
line = [l for l in hook.splitlines()
        if "flatpak override" in l and "com.onepassword.OnePassword" in l]
assert len(line) == 1, line
assert "--filesystem=\"/run/user/$(id -u)\"" in line[0], line[0]
' "$dotfiles_root/global/mise.linux.toml"
    assert_success
}
