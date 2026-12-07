#!/usr/bin/env bats
# The pre-dotfiles step that installs the XDG user dirs the dotfiles declare.
load helpers

setup() {
    home=$BATS_TEST_TMPDIR/home
    mkdir -p "$home/.config"
}

install() {
    env -u XDG_CONFIG_HOME HOME="$home" sh "$dotfiles_root/scripts/install-user-dirs.sh"
}

@test "the declared dirs are created and the dropped ones are not" {
    run install
    assert_success
    run test -d "$home/Documents" -a -d "$home/Downloads" -a -d "$home/Music" \
        -a -d "$home/Pictures" -a -d "$home/Videos"
    assert_success
    for dropped in Desktop Templates Public Projects; do
        run test -e "$home/$dropped"
        assert_failure
    done
}

@test "the package's own copies are replaced, so the apply can link them" {
    printf 'XDG_DESKTOP_DIR="$HOME/Desktop"\n' >"$home/.config/user-dirs.dirs"
    printf 'enabled=True\n' >"$home/.config/user-dirs.conf"
    run install
    assert_success
    run test -e "$home/.config/user-dirs.dirs"
    assert_failure
    run test -e "$home/.config/user-dirs.conf"
    assert_failure
}

@test "another checkout's link is replaced" {
    ln -s "$BATS_TEST_TMPDIR/elsewhere/user-dirs.dirs" "$home/.config/user-dirs.dirs"
    run install
    assert_success
    run test -L "$home/.config/user-dirs.dirs"
    assert_failure
}

@test "this checkout's link stays" {
    ln -s "$dotfiles_root/home/.config/user-dirs.dirs" "$home/.config/user-dirs.dirs"
    run install
    assert_success
    run readlink "$home/.config/user-dirs.dirs"
    assert_output "$dotfiles_root/home/.config/user-dirs.dirs"
}

@test "XDG_CONFIG_HOME names another config dir" {
    cfg=$BATS_TEST_TMPDIR/cfg
    mkdir -p "$cfg"
    run env XDG_CONFIG_HOME="$cfg" HOME="$home" sh "$dotfiles_root/scripts/install-user-dirs.sh"
    assert_success
    run test -e "$cfg/user-dirs.dirs"
    assert_failure
    run test -d "$home/Documents"
    assert_success
}
