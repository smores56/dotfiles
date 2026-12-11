#!/usr/bin/env bats
# The pre-dotfiles step that installs the XDG user dirs the dotfiles declare.
load helpers

setup() {
    home=$BATS_TEST_TMPDIR/home
    mkdir -p "$home/.config"
}

# install <env set>: the script as a machine with that DOTFILES_ENVS runs it.
install() {
    env -u XDG_CONFIG_HOME HOME="$home" DOTFILES_ENVS="${1:-personal}" \
        sh "$dotfiles_root/scripts/install-user-dirs.sh"
}

@test "a personal server gets ~/Repos and no ~/Sync" {
    run install personal
    assert_success
    run test -d "$home/Documents" -a -d "$home/Downloads" -a -d "$home/Pictures" \
        -a -d "$home/Repos"
    assert_success
    run test -e "$home/Sync"
    assert_failure
    for dropped in Desktop Templates Public Projects Music Videos; do
        run test -e "$home/$dropped"
        assert_failure
    done
}

@test "the Linux desktop gets ~/Sync beside ~/Repos" {
    run install desktop-linux,personal
    assert_success
    run test -d "$home/Repos" -a -d "$home/Sync"
    assert_success
}

@test "the work Mac gets neither ~/Sync nor a Drive link" {
    mkdir -p "$home/Library/CloudStorage/GoogleDrive-test"
    run install desktop-macos,work
    assert_success
    run test -d "$home/Repos"
    assert_success
    run test -e "$home/Sync"
    assert_failure
}

@test "the pre-dotfiles hook passes the machine's environment set" {
    run grep -qF 'DOTFILES_ENVS="{{ mise_env | default(value=[]) | join(sep=",") }}"' \
        "$dotfiles_root/global/conf.d/bootstrap.toml"
    assert_success
    run grep -qF 'sh "$checkout/scripts/install-user-dirs.sh"' \
        "$dotfiles_root/global/conf.d/bootstrap.toml"
    assert_success
}

# A link someone else made is never replaced: the operator migrates the tree it
# names before removing it.
@test "an existing ~/Repos link is left alone and called out" {
    ln -s "$BATS_TEST_TMPDIR/pool/git" "$home/Repos"
    run install personal
    assert_success
    assert_output --partial "$home/Repos is a symlink"
    run readlink "$home/Repos"
    assert_output "$BATS_TEST_TMPDIR/pool/git"
}

@test "an existing ~/Sync link is left alone and called out" {
    ln -s "$BATS_TEST_TMPDIR/elsewhere" "$home/Sync"
    run install desktop-linux,personal
    assert_success
    assert_output --partial "$home/Sync is a symlink"
    run readlink "$home/Sync"
    assert_output "$BATS_TEST_TMPDIR/elsewhere"
}

@test "the package's own copies are replaced, so the apply can link them" {
    printf 'XDG_DESKTOP_DIR="$HOME/Desktop"\n' >"$home/.config/user-dirs.dirs"
    printf 'enabled=True\n' >"$home/.config/user-dirs.conf"
    run install personal
    assert_success
    run test -e "$home/.config/user-dirs.dirs"
    assert_failure
    run test -e "$home/.config/user-dirs.conf"
    assert_failure
}

@test "another checkout's link is replaced" {
    ln -s "$BATS_TEST_TMPDIR/elsewhere/user-dirs.dirs" "$home/.config/user-dirs.dirs"
    run install personal
    assert_success
    run test -L "$home/.config/user-dirs.dirs"
    assert_failure
}

@test "this checkout's link stays" {
    ln -s "$dotfiles_root/common/.config/user-dirs.dirs" "$home/.config/user-dirs.dirs"
    run install personal
    assert_success
    run readlink "$home/.config/user-dirs.dirs"
    assert_output "$dotfiles_root/common/.config/user-dirs.dirs"
}

@test "XDG_CONFIG_HOME names another config dir" {
    cfg=$BATS_TEST_TMPDIR/cfg
    mkdir -p "$cfg"
    run env XDG_CONFIG_HOME="$cfg" HOME="$home" DOTFILES_ENVS=personal \
        sh "$dotfiles_root/scripts/install-user-dirs.sh"
    assert_success
    run test -e "$cfg/user-dirs.dirs"
    assert_failure
    run test -d "$home/Documents"
    assert_success
}
