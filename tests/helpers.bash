# shellcheck shell=bash
# Sourced by every .bats file: the checkout fixtures are built around, the
# pinned assertion libraries, and the git hook environment.

# `load` may hand over a bare name, so fall back to the test's own dir.
helpers_dir=$(dirname -- "${BASH_SOURCE[0]}")
case $helpers_dir in /*) ;; *) helpers_dir=$BATS_TEST_DIRNAME ;; esac
# shellcheck disable=SC2034 # the suites read it
dotfiles_root=$(CDPATH='' cd -- "$helpers_dir/.." && pwd -P)

# bats searches only $BATS_LIB_PATH, which defaults to /usr/lib/bats: no root
# here, and the same path on macOS. scripts/install-bats-libs.sh fills it.
# Assigned, never appended: an inherited entry could shadow the pinned library.
BATS_LIB_PATH=${XDG_DATA_HOME:-$HOME/.local/share}/bats
export BATS_LIB_PATH
bats_load_library bats-support
bats_load_library bats-assert

# run --separate-stderr is load-bearing: assert_silent checks both streams.
bats_require_minimum_version 1.5.0
assert_silent() {
    # shellcheck disable=SC2154 # bats sets both from the last `run`
    assert_equal "$output$stderr" ""
}

# checkout_copy <dir>: this tree as a machine's checkout. global/ names its
# checkout in literal `source`s, because mise renders no template there, so the
# copy points both machines' paths at itself. The mise link, and the
# miserc.local.toml written through it, then belong to the copy, not the tree.
checkout_copy() {
    local item f
    mkdir -p "$1"
    for item in "$dotfiles_root"/* "$dotfiles_root"/.[!.]*; do
        case ${item##*/} in .git | .worktrees) continue ;; esac
        cp -a "$item" "$1/"
    done
    for f in "$1"/global/*.toml "$1"/global/conf.d/*.toml; do
        sed -e "s|/srv/git/github.com/smores56/dotfiles|$1|g" \
            -e "s|~/.local/state/dotfiles|$1|g" "$f" >"$f.new"
        mv "$f.new" "$f"
    done
}

# link_checkout <home> <checkout>: what `mise bootstrap --config-dir global` does.
link_checkout() {
    mkdir -p "$1/.config"
    [ -e "$1/.config/mise" ] || ln -s "$2/global" "$1/.config/mise"
}

# A git hook exports GIT_DIR and friends; a test that makes a fixture
# repository would otherwise commit into the invoking checkout.
# shellcheck source=hook-env-lib.bash
. "$helpers_dir/hook-env-lib.bash"
