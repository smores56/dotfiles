#!/usr/bin/env bats
# The global lockfiles cover every pinned tool on every platform it runs on.
# The pairing rule is tests/statics/lockfiles.py, shared with conventions.bats.
load ../helpers

@test "the global lockfiles cover every pinned tool on its platforms" {
    python3 -c 'import tomllib' >/dev/null 2>&1 || skip "python3 tomllib missing"
    run python3 "$BATS_TEST_DIRNAME/lockfiles.py" uncovered "$dotfiles_root/global"
    assert_success
    assert_output ""
}
