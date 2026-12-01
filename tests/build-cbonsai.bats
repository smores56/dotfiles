#!/usr/bin/env bats
# scripts/build-cbonsai.sh against a stand-in toolchain whose zig writes into the
# existing output file, as zig's linker does, so mktemp's 0600 mode survives the link.
load helpers

setup() {
    h=$BATS_TEST_TMPDIR/home
    bin=$BATS_TEST_TMPDIR/bin
    prefix=$BATS_TEST_TMPDIR/ncurses
    mkdir -p "$h" "$bin" "$prefix/.mise-bins" "$prefix/lib"
    : >"$prefix/.mise-bins/ncursesw6-config"
    chmod +x "$prefix/.mise-bins/ncursesw6-config"
    cat >"$bin/zig" <<'EOF'
#!/bin/sh
while [ $# -gt 0 ]; do [ "$1" = -o ] && out=$2; shift; done
printf '#!/bin/sh\nexit 0\n' >"$out"
EOF
    chmod +x "$bin/zig"
}

@test "the build installs an executable cbonsai" {
    [ "$(uname -s)" = Darwin ] || skip "the Linux branch links the distro's sonames"
    run env HOME="$h" PATH="$bin:$prefix/.mise-bins:/usr/bin:/bin" \
        sh "$dotfiles_root/scripts/build-cbonsai.sh"
    assert_success
    assert [ -x "$h/.local/bin/cbonsai" ]
}
