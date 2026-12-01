#!/usr/bin/env bats
# scripts/build-cbonsai.sh on macOS against a stand-in toolchain: cc writes into
# the existing output file, as a linker may, so mktemp's 0600 mode survives the
# link, and zig crashes the way 0.17.1's linker does on macOS 27.
load helpers

setup() {
    h=$BATS_TEST_TMPDIR/home
    bin=$BATS_TEST_TMPDIR/bin
    prefix=$BATS_TEST_TMPDIR/ncurses
    mkdir -p "$h" "$bin" "$prefix/.mise-bins" "$prefix/lib"
    : >"$prefix/.mise-bins/ncursesw6-config"
    chmod +x "$prefix/.mise-bins/ncursesw6-config"
    cat >"$bin/cc" <<'EOF'
#!/bin/sh
while [ $# -gt 0 ]; do [ "$1" = -o ] && out=$2; shift; done
printf '#!/bin/sh\nexit 0\n' >"$out"
EOF
    printf '#!/bin/sh\nkill -TRAP $$\n' >"$bin/zig"
    chmod +x "$bin/cc" "$bin/zig"
}

@test "the build installs an executable cbonsai without zig" {
    [ "$(uname -s)" = Darwin ] || skip "the Linux branch links the distro's sonames"
    run env HOME="$h" PATH="$bin:$prefix/.mise-bins:/usr/bin:/bin" \
        sh "$dotfiles_root/scripts/build-cbonsai.sh"
    assert_success
    assert [ -x "$h/.local/bin/cbonsai" ]
}
