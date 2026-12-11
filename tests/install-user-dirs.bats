#!/usr/bin/env bats
# The pre-dotfiles step that installs the XDG user dirs the dotfiles declare.
load helpers

setup() {
    home=$BATS_TEST_TMPDIR/home
    srv=$BATS_TEST_TMPDIR/srv
    mkdir -p "$home/.config" "$srv/git" "$srv/files" "$BATS_TEST_TMPDIR/bin"
    # The fake mountpoint answers for the paths listed in $mounts.
    mounts=$BATS_TEST_TMPDIR/mounts
    : >"$mounts"
    printf '#!/bin/sh\n[ "$1" = -q ] && shift\ngrep -qxF "$1" "%s"\n' "$mounts" \
        >"$BATS_TEST_TMPDIR/bin/mountpoint"
    chmod +x "$BATS_TEST_TMPDIR/bin/mountpoint"
}

# install [os]: the script as that OS runs it, Linux unless named.
install() {
    env -u XDG_CONFIG_HOME HOME="$home" USER_DIRS_SRV="$srv" USER_DIRS_OS="${1:-Linux}" \
        PATH="$BATS_TEST_TMPDIR/bin:$PATH" sh "$dotfiles_root/scripts/install-user-dirs.sh"
}

drive=Library/CloudStorage/GoogleDrive-me@example.com

mounted() {
    printf '%s\n' "$@" >>"$mounts"
}

@test "the declared dirs are created and the dropped ones are not" {
    run install
    assert_success
    run test -d "$home/Documents" -a -d "$home/Downloads" -a -d "$home/Pictures" \
        -a -d "$home/Repos" -a -d "$home/Sync"
    assert_success
    for dropped in Desktop Templates Public Projects Music Videos; do
        run test -e "$home/$dropped"
        assert_failure
    done
}

# A link someone else made, or one whose dataset is not mounted yet.
@test "a dir that is already a link is left alone, even a dangling one" {
    ln -s "$BATS_TEST_TMPDIR/pool/git" "$home/Repos"
    run install
    assert_success
    run readlink "$home/Repos"
    assert_output "$BATS_TEST_TMPDIR/pool/git"
    run test -e "$BATS_TEST_TMPDIR/pool/git"
    assert_failure
}

@test "a machine that mounts /srv/git and /srv/files gets ~/Repos and ~/Sync as links to them" {
    mounted "$srv/git" "$srv/files"
    run install
    assert_success
    run readlink "$home/Repos"
    assert_output "$srv/git"
    run readlink "$home/Sync"
    assert_output "$srv/files"
}

@test "an unmounted /srv path is not linked" {
    run install
    assert_success
    run test -d "$home/Repos" -a ! -L "$home/Repos"
    assert_success
}

# A bootstrap that ran before the pool mounted left an empty dir; the next run
# fixes it.
@test "an empty dir gives way to the mounted dataset" {
    mkdir -p "$home/Repos"
    mounted "$srv/git"
    run install
    assert_success
    run readlink "$home/Repos"
    assert_output "$srv/git"
}

@test "a dir with content is never replaced" {
    mkdir -p "$home/Repos/github.com"
    mounted "$srv/git"
    run install
    assert_success
    assert_output --partial "$home/Repos is not empty"
    run test -d "$home/Repos/github.com" -a ! -L "$home/Repos"
    assert_success
}

# The work Mac's ~/Sync is Google Drive's folder, which the app keeps at a path
# it will not move, or nothing: never a plain dir beside it.
@test "a Mac with one Google Drive account gets ~/Sync as a link to it" {
    mkdir -p "$home/$drive"
    run install Darwin
    assert_success
    run readlink "$home/Sync"
    assert_output "$home/$drive"
    run test -d "$home/Repos" -a ! -L "$home/Repos"
    assert_success
}

@test "a Mac without Google Drive gets no ~/Sync" {
    run install Darwin
    assert_success
    run test -e "$home/Sync"
    assert_failure
    run test -d "$home/Repos"
    assert_success
}

@test "a Mac with two Drive accounts links neither" {
    mkdir -p "$home/$drive" "$home/Library/CloudStorage/GoogleDrive-other@example.com"
    run install Darwin
    assert_success
    assert_output --partial "more than one Google Drive folder"
    run test -e "$home/Sync"
    assert_failure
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
    ln -s "$dotfiles_root/common/.config/user-dirs.dirs" "$home/.config/user-dirs.dirs"
    run install
    assert_success
    run readlink "$home/.config/user-dirs.dirs"
    assert_output "$dotfiles_root/common/.config/user-dirs.dirs"
}

@test "XDG_CONFIG_HOME names another config dir" {
    cfg=$BATS_TEST_TMPDIR/cfg
    mkdir -p "$cfg"
    run env XDG_CONFIG_HOME="$cfg" HOME="$home" USER_DIRS_SRV="$BATS_TEST_TMPDIR/srv-unmounted" \
        sh "$dotfiles_root/scripts/install-user-dirs.sh"
    assert_success
    run test -e "$cfg/user-dirs.dirs"
    assert_failure
    run test -d "$home/Documents"
    assert_success
}
