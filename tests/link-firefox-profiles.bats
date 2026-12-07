#!/usr/bin/env bats
# The linker that points every Firefox profile's user.js at the dotfiles prefs.
load helpers

setup() {
    home=$BATS_TEST_TMPDIR/home
    ff=$home/Library/Application\ Support/Firefox
    prefs=$home/.config/firefox/user.js
    mkdir -p "$ff/Profiles/abc.dev-edition-default" "${prefs%/*}" "$BATS_TEST_TMPDIR/elsewhere"
    printf 'user_pref("browser.shell.checkDefaultBrowser", false);\n' >"$prefs"
    printf '[Profile0]\nName=dev-edition-default\nIsRelative=1\nPath=Profiles/abc.dev-edition-default\n\n[Profile1]\nIsRelative=0\nPath=%s\n' \
        "$BATS_TEST_TMPDIR/elsewhere" >"$ff/profiles.ini"
}

link() {
    env HOME="$home" sh "$dotfiles_root/scripts/link-firefox-profiles.sh"
}

@test "every profile, relative or absolute, links user.js at the dotfiles prefs" {
    run link
    assert_success
    run readlink "$ff/Profiles/abc.dev-edition-default/user.js"
    assert_output "$prefs"
    run readlink "$BATS_TEST_TMPDIR/elsewhere/user.js"
    assert_output "$prefs"
    run link
    assert_success
}

@test "a hand-written user.js is left alone" {
    printf 'user_pref("mine", true);\n' >"$ff/Profiles/abc.dev-edition-default/user.js"
    run link
    assert_success
    assert_output --partial 'leaving'
    run test -L "$ff/Profiles/abc.dev-edition-default/user.js"
    assert_failure
    run grep -qxF 'user_pref("mine", true);' "$ff/Profiles/abc.dev-edition-default/user.js"
    assert_success
}

@test "a machine without the prefs or without Firefox is left alone" {
    rm "$prefs"
    run link
    assert_success
    run test -e "$ff/Profiles/abc.dev-edition-default/user.js"
    assert_failure

    rm -rf "$home/Library"
    printf 'x\n' >"$prefs"
    run link
    assert_success
}

@test "the post-dotfiles hook runs the linker" {
    run grep -qF 'sh "$checkout/scripts/link-firefox-profiles.sh"' "$dotfiles_root/global/mise.desktop.toml"
    assert_success
}
