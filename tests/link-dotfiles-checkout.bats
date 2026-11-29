#!/usr/bin/env bats
# scripts/link-dotfiles-checkout.sh keeps ~/.dotfiles a symlink to the default
# worktree; it reports what it will not touch, exits 1 for it, and never moves or
# replaces anything.
load helpers

setup() {
    script=$dotfiles_root/scripts/link-dotfiles-checkout.sh
    home=$BATS_TEST_TMPDIR/home
    checkout=$BATS_TEST_TMPDIR/worktree/main
    mkdir -p "$home" "$checkout"
    : >"$checkout/.git"
}

# link <link-path>: run the script against it, leaving $output and $status.
link() {
    run env DOTFILES_LINK="$1" DOTFILES_CHECKOUT="$checkout" sh "$script"
}

# Two runs: the first creates the link, the second finds it correct.
link_twice() {
    link "$home/.dotfiles"
    link "$home/.dotfiles"
}

# A link the script did not create, and a directory where the link belongs.
foreign_link() {
    mkdir -p "$BATS_TEST_TMPDIR/other"
    ln -s "$BATS_TEST_TMPDIR/other" "$home/foreign"
}

directory_in_the_way() {
    mkdir -p "$home/real/inner"
}

unwritable_parent() {
    ro=$BATS_TEST_TMPDIR/ro
    mkdir -p "$ro"
    chmod 555 "$ro"
}

@test "a new link points at the worktree and exits 0" {
    link "$home/.dotfiles"
    assert_success
    run readlink "$home/.dotfiles"
    assert_output "$checkout"
}

@test "a correct link is left alone, silently, with exit 0" {
    link_twice
    assert_success
    assert_output ""
    run readlink "$home/.dotfiles"
    assert_output "$checkout"
}

@test "a foreign link is reported, kept, and exits 1" {
    foreign_link
    link "$home/foreign"
    assert_failure
    assert_output --partial 'points at'
    run readlink "$home/foreign"
    assert_output "$BATS_TEST_TMPDIR/other"
}

@test "a directory in the way is reported, kept, and exits 1" {
    directory_in_the_way
    link "$home/real"
    assert_failure
    assert_output --partial 'not a symlink'
    assert [ -d "$home/real" ]
    refute [ -L "$home/real" ]
}

@test "an absent worktree is reported, links nothing, and exits 0" {
    checkout=$BATS_TEST_TMPDIR/missing/main
    link "$home/absent"
    assert_success
    assert_output --partial 'nothing to link'
    refute [ -e "$home/absent" ]
}

@test "a target that is not a checkout is reported, links nothing, and exits 0" {
    checkout=$BATS_TEST_TMPDIR/empty/main
    mkdir -p "$checkout"
    link "$home/empty"
    assert_success
    assert_output --partial 'no checkout'
    refute [ -e "$home/empty" ]
}

@test "an unwritable parent is reported, creates nothing, and exits 1" {
    unwritable_parent
    link "$ro/.dotfiles"
    chmod 755 "$ro"
    assert_failure
    assert_output --partial 'not writable'
    refute [ -e "$ro/.dotfiles" ]
}
