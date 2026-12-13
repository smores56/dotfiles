#!/usr/bin/env bats
# The pre-dotfiles step that installs the XDG user dirs the dotfiles declare.
load helpers

setup() {
    home=$BATS_TEST_TMPDIR/home
    mkdir -p "$home/.config"
}

mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }

# install <env set>: the script as a machine with that DOTFILES_ENVS runs it.
install() {
    env -u XDG_CONFIG_HOME -u XDG_DATA_HOME -u XDG_STATE_HOME HOME="$home" \
        DOTFILES_ENVS="${1:-personal}" \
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

@test "the Linux desktop gets a private ~/Sync beside ~/Repos" {
    run install desktop-linux,personal
    assert_success
    run test -d "$home/Repos" -a -d "$home/Sync"
    assert_success
    run test "$(mode "$home/Sync")" = 700
    assert_success
}

@test "the Linux desktop exposes the XDG trash in the home directory" {
    run install desktop-linux,personal
    assert_success
    run test -L "$home/Trash"
    assert_success
    run readlink "$home/Trash"
    assert_output "$home/.local/share/Trash/files"
    run test -d "$home/.local/share/Trash/files" -a -d "$home/.local/share/Trash/info"
    assert_success
}

@test "a server gets no home trash link" {
    run install personal
    assert_success
    run test -L "$home/Trash"
    assert_failure
    run test -e "$home/Trash"
    assert_failure
}

@test "an existing ~/Trash is left alone" {
    mkdir -p "$home/Trash"
    run install desktop-linux,personal
    assert_success
    run test -d "$home/Trash"
    assert_success
    run test -L "$home/Trash"
    assert_failure
}

@test "the Linux desktop seeds Dolphin's managed places" {
    run install desktop-linux,personal
    assert_success
    places=$home/.local/share/user-places.xbel
    run test -f "$places"
    assert_success
    run python3 - "$places" "$home" <<'PY'
import sys
import xml.etree.ElementTree as ET

root = ET.parse(sys.argv[1]).getroot()
home = sys.argv[2]
by_title = {b.findtext('title'): b.get('href') for b in root.findall('bookmark')}
expect = {
    'Home': f'file://{home}',
    'Documents': f'file://{home}/Documents',
    'Downloads': f'file://{home}/Downloads',
    'Pictures': f'file://{home}/Pictures',
    'Repos': f'file://{home}/Repos',
    'Sync': f'file://{home}/Sync',
    'Trash': 'trash:/',
    'Root': 'file:///',
}
for title, href in expect.items():
    assert by_title.get(title) == href, (title, by_title.get(title))
for title in ('Desktop', 'Music', 'Videos', 'Public', 'Templates', 'Network'):
    assert title not in by_title, title
meta = root.find('info/metadata')
assert meta is not None
assert meta.findtext('GroupState-Devices-IsHidden') == 'true'
assert meta.findtext('GroupState-RemovableDevices-IsHidden') == 'false'
assert meta.findtext('GroupState-Remote-IsHidden') == 'false'
assert meta.findtext('GroupState-RecentlySaved-IsHidden') == 'true'
PY
    assert_success
}

@test "a seeded Dolphin places file keeps the operator's later places" {
    run install desktop-linux,personal
    assert_success
    places=$home/.local/share/user-places.xbel
    sed 's#</xbel># <bookmark href="file:///tmp/operator"><title>Operator</title></bookmark>\n <bookmark href="remote:/"><title>Network</title></bookmark>\n</xbel>#' \
        "$places" >"$places.new"
    mv "$places.new" "$places"
    run install desktop-linux,personal
    assert_success
    run grep -q '<title>Operator</title>' "$places"
    assert_success
    run grep -q '<title>Network</title>' "$places"
    assert_success
}

@test "a machine without Repos still seeds once and keeps operator places" {
    repo=$BATS_TEST_TMPDIR/repo
    mkdir -p "$repo/common/.config" "$repo/scripts"
    cp "$dotfiles_root/scripts/install-user-dirs.sh" "$repo/scripts/"
    printf 'XDG_DOCUMENTS_DIR="$HOME/Documents"\n' >"$repo/common/.config/user-dirs.dirs"
    printf 'enabled=False\n' >"$repo/common/.config/user-dirs.conf"
    run env -u XDG_CONFIG_HOME -u XDG_DATA_HOME -u XDG_STATE_HOME HOME="$home" \
        DOTFILES_ENVS=desktop-linux,personal \
        sh "$repo/scripts/install-user-dirs.sh"
    assert_success
    places=$home/.local/share/user-places.xbel
    run grep -q '<title>Root</title>' "$places"
    assert_success
    sed 's#</xbel># <bookmark href="file:///tmp/operator"><title>Operator</title></bookmark>\n</xbel>#' \
        "$places" >"$places.new"
    mv "$places.new" "$places"
    run env -u XDG_CONFIG_HOME -u XDG_DATA_HOME -u XDG_STATE_HOME HOME="$home" \
        DOTFILES_ENVS=desktop-linux,personal \
        sh "$repo/scripts/install-user-dirs.sh"
    assert_success
    run grep -q '<title>Operator</title>' "$places"
    assert_success
}

@test "the desktop trash link and places follow XDG_DATA_HOME" {
    data=$BATS_TEST_TMPDIR/data
    run env -u XDG_CONFIG_HOME -u XDG_STATE_HOME HOME="$home" XDG_DATA_HOME="$data" \
        DOTFILES_ENVS=desktop-linux,personal \
        sh "$dotfiles_root/scripts/install-user-dirs.sh"
    assert_success
    run test -L "$home/Trash"
    assert_success
    run readlink "$home/Trash"
    assert_output "$data/Trash/files"
    run test -d "$data/Trash/files" -a -d "$data/Trash/info"
    assert_success
    for dir in "$data/Trash" "$data/Trash/files" "$data/Trash/info"; do
        run test "$(mode "$dir")" = 700
        assert_success
    done
    run test -f "$data/user-places.xbel"
    assert_success
}

@test "the Linux desktop keeps the trash private" {
    mkdir -p "$home/.local/share/Trash/files" "$home/.local/share/Trash/info"
    chmod 755 "$home/.local/share/Trash" "$home/.local/share/Trash/files" \
        "$home/.local/share/Trash/info"
    run install desktop-linux,personal
    assert_success
    for dir in "$home/.local/share/Trash" "$home/.local/share/Trash/files" \
        "$home/.local/share/Trash/info"; do
        run test "$(mode "$dir")" = 700
        assert_success
    done
}

@test "an ambient XDG dir outside the repo's list is ignored" {
    mkdir -p "$home/Music"
    run env -u XDG_CONFIG_HOME -u XDG_DATA_HOME -u XDG_STATE_HOME HOME="$home" \
        XDG_MUSIC_DIR="$home/Music" DOTFILES_ENVS=desktop-linux,personal \
        sh "$dotfiles_root/scripts/install-user-dirs.sh"
    assert_success
    places=$home/.local/share/user-places.xbel
    run grep -q '<title>Music</title>' "$places"
    assert_failure
}

@test "a stock places file is backed up before the seed" {
    mkdir -p "$home/.local/share"
    places=$home/.local/share/user-places.xbel
    printf '<xbel><bookmark href="file:///home/x"><title>Home</title><info><metadata owner="http://www.kde.org"><isSystemItem>true</isSystemItem></metadata></info></bookmark></xbel>\n' >"$places"
    run install desktop-linux,personal
    assert_success
    run test -f "$places.before-dotfiles"
    assert_success
    run grep -q '<title>Home</title>' "$places.before-dotfiles"
    assert_success
    run grep -q '<title>Root</title>' "$places"
    assert_success
}

@test "a places file with operator places is left alone" {
    mkdir -p "$home/.local/share"
    places=$home/.local/share/user-places.xbel
    printf '<xbel><bookmark href="file:///tmp/operator"><title>Operator</title></bookmark></xbel>\n' >"$places"
    run install desktop-linux,personal
    assert_success
    assert_output --partial "$places has operator places"
    run grep -q '<title>Operator</title>' "$places"
    assert_success
    run grep -q '<title>Root</title>' "$places"
    assert_failure
}

@test "a symlinked user-places.xbel is left alone" {
    mkdir -p "$home/.local/share"
    printf '<xbel/>\n' >"$home/elsewhere.xbel"
    ln -s "$home/elsewhere.xbel" "$home/.local/share/user-places.xbel"
    run install desktop-linux,personal
    assert_success
    assert_output --partial "$home/.local/share/user-places.xbel is a symlink"
    run readlink "$home/.local/share/user-places.xbel"
    assert_output "$home/elsewhere.xbel"
    run grep -q '<title>Root</title>' "$home/elsewhere.xbel"
    assert_failure
}

@test "an existing 755 ~/Sync is repaired to 700" {
    mkdir -p "$home/Sync"
    chmod 755 "$home/Sync"
    run install desktop-linux,personal
    assert_success
    run test "$(mode "$home/Sync")" = 700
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

@test "the OpenCode client stores are owner-only" {
    for dir in "$home/.local/share/opencode" "$home/.local/state/opencode" \
        "$home/.cache/opencode"; do
        mkdir -p "$dir"
        chmod 755 "$dir"
    done
    run install personal
    assert_success
    for dir in "$home/.local/share/opencode" "$home/.local/state/opencode" \
        "$home/.cache/opencode"; do
        run test "$(mode "$dir")" = 700
        assert_success
    done
}

@test "XDG_CONFIG_HOME names another config dir" {
    cfg=$BATS_TEST_TMPDIR/cfg
    mkdir -p "$cfg"
    run env -u XDG_DATA_HOME -u XDG_STATE_HOME XDG_CONFIG_HOME="$cfg" HOME="$home" \
        DOTFILES_ENVS=personal sh "$dotfiles_root/scripts/install-user-dirs.sh"
    assert_success
    run test -e "$cfg/user-dirs.dirs"
    assert_failure
    run test -d "$home/Documents"
    assert_success
}
