#!/usr/bin/env bats
# The linker that points the agent skill directories at the sdlc checkout.
load helpers

setup() {
    checkout=$BATS_TEST_TMPDIR/sdlc
    home=$BATS_TEST_TMPDIR/home
    mkdir -p "$checkout/skills/sdlc" "$home"
    printf '%s\n' '---' 'name: sdlc' '---' >"$checkout/skills/sdlc/SKILL.md"
}

link() {
    env HOME="$home" SDLC_CHECKOUT="$checkout" MISE_ENV="${1:-}" \
        sh "$dotfiles_root/scripts/link-sdlc-skills.sh"
}

@test "every machine links ~/.agents/skills at the checkout" {
    run link personal
    assert_success
    run readlink "$home/.agents/skills"
    assert_output "$checkout/skills"
    run test -f "$home/.agents/skills/sdlc/SKILL.md"
    assert_success
}

@test "only the work environment links ~/.claude/skills" {
    run link personal
    assert_success
    run test -e "$home/.claude/skills"
    assert_failure

    rm -rf "$home/.agents" "$home/.claude"
    run link desktop-macos,work
    assert_success
    run readlink "$home/.claude/skills"
    assert_output "$checkout/skills"
}

@test "a missing checkout is left alone" {
    run env HOME="$home" SDLC_CHECKOUT="$BATS_TEST_TMPDIR/missing" MISE_ENV=personal \
        sh "$dotfiles_root/scripts/link-sdlc-skills.sh"
    assert_success
    assert_output --partial "is missing"
    run test -e "$home/.agents/skills"
    assert_failure
}
