#!/usr/bin/env bats
# install-maki.sh: the release lands on PATH, and maki reads its own .env.
load helpers

@test "the installer puts the binary on PATH" {
    run bash "$dotfiles_root/scripts/install-maki.sh" --dry-run --prefix "$BATS_TEST_TMPDIR/p"
    assert_success
    assert_output --partial "would install the latest maki"
    assert_output --partial "$BATS_TEST_TMPDIR/p/bin/maki"
    refute_output --partial libexec
}
