#!/usr/bin/env bats
# OpenCode Desktop: the static desktop integration, then the launcher's install
# and mount paths. The AppImage is a small fixture that records its argv, so
# nothing here launches the app or reaches the network.
load helpers

setup() {
    [ "$(uname -s)" = Linux ] || skip "the launcher is Linux-only"
    case $(uname -m) in
        x86_64) arch=x86_64 ;;
        aarch64 | arm64) arch=arm64 ;;
        *) skip "no AppImage for $(uname -m)" ;;
    esac
    home=$BATS_TEST_TMPDIR/home
    bin=$BATS_TEST_TMPDIR/bin
    record=$BATS_TEST_TMPDIR/record
    wrapper=$dotfiles_root/linux/.local/bin/opencode-desktop
    mkdir -p "$home/Applications" "$bin"
    printf '#!/bin/sh\nexit 0\n' >"$bin/notify-send"
    chmod +x "$bin/notify-send"
    appimage=$home/Applications/opencode-desktop-linux-$arch.AppImage
    cat >"$appimage" <<'APP'
#!/bin/sh
printf '%s\n' "$@" >"$RECORD.args"
printf 'tmp=%s\nextract=%s\n' "${TMPDIR:-}" "${APPIMAGE_EXTRACT_AND_RUN:-}" >"$RECORD.env"
APP
    chmod +x "$appimage"
}

# launch [args...]: the launcher against the fixture HOME. A FUSE 2 library the
# test does not name is absent, so the fallback is the default.
launch() {
    run env HOME="$home" XDG_CACHE_HOME="$home/.cache" RECORD="$record" \
        PATH="$bin:$PATH" OPENCODE_FUSE_LIB="${fuse_lib:-$BATS_TEST_TMPDIR/no-fuse}" \
        sh "$wrapper" "$@"
}

# curl_stub: serve the feed fixture and write a recording AppImage for any
# other URL. The real checksum is stubbed in the test that installs.
curl_stub() {
    cat >"$bin/curl" <<'EOF'
#!/bin/sh
out=
url=
while [ $# -gt 0 ]; do
    case $1 in
        -o) shift; out=$1 ;;
        -*) ;;
        *) url=$1 ;;
    esac
    shift
done
case $url in
    *latest-linux.yml) cat "$FEED" ;;
    *)
        cat >"$out" <<'APP'
#!/bin/sh
printf 'installed\n' >"$RECORD.args"
printf 'tmp=%s\nextract=%s\n' "${TMPDIR:-}" "${APPIMAGE_EXTRACT_AND_RUN:-}" >"$RECORD.env"
APP
        ;;
esac
EOF
    chmod +x "$bin/curl"
}

@test "the desktop entry, icons, and scheme default come from the linux group" {
    entry=$dotfiles_root/linux/.local/share/applications/ai.opencode.desktop
    for line in 'Exec=opencode-desktop %U' 'TryExec=opencode-desktop' 'Icon=ai.opencode' \
        'StartupWMClass=ai.opencode.desktop' 'MimeType=x-scheme-handler/opencode;'; do
        run grep -qxF "$line" "$entry" || break
    done
    assert_success
    run test -x "$wrapper"
    assert_success
    for size in 32 64 128; do
        run test -f "$dotfiles_root/linux/.local/share/icons/hicolor/${size}x${size}/apps/ai.opencode.png" || break
    done
    assert_success
    run grep -qx 'x-scheme-handler/opencode=ai.opencode.desktop' \
        "$dotfiles_root/linux/.config/mimeapps.list"
    assert_success
}

@test "the launcher execs the AppImage when FUSE 2 is present" {
    fuse_lib=$BATS_TEST_TMPDIR/libfuse.so.2
    : >"$fuse_lib"
    printf '#!/bin/sh\nexit 0\n' >"$bin/fusermount"
    chmod +x "$bin/fusermount"
    launch --user-data-dir=/tmp/profile https://example.invalid/link
    assert_success
    run cat "$record.args"
    assert_output "--no-sandbox
--user-data-dir=/tmp/profile
https://example.invalid/link"
    run grep -qx 'extract=' "$record.env"
    assert_success
}

@test "the launcher extracts into the cache when FUSE 2 is absent" {
    launch
    assert_success
    run grep -qx 'extract=1' "$record.env"
    assert_success
    run grep -qx "tmp=$home/.cache/opencode-desktop" "$record.env"
    assert_success
}

@test "a missing AppImage is installed from the feed after its checksum matches" {
    rm -f "$appimage"
    feed=$BATS_TEST_TMPDIR/feed.yml
    sha=$(printf fake-digest | base64 | tr -d '\n')
    cat >"$feed" <<EOF
files:
  - url: https://example.invalid/opencode-desktop-linux-$arch.AppImage
    sha512: $sha
    size: 1
version: 9.9.9
EOF
    curl_stub
    printf '#!/bin/sh\nprintf fake-digest\n' >"$bin/openssl"
    chmod +x "$bin/openssl"
    fuse_lib=$BATS_TEST_TMPDIR/libfuse.so.2
    : >"$fuse_lib"
    printf '#!/bin/sh\nexit 0\n' >"$bin/fusermount"
    chmod +x "$bin/fusermount"

    run env HOME="$home" XDG_CACHE_HOME="$home/.cache" RECORD="$record" FEED="$feed" \
        PATH="$bin:$PATH" OPENCODE_FUSE_LIB="$fuse_lib" sh "$wrapper"
    assert_success
    run test -x "$appimage"
    assert_success
    run cat "$record.args"
    assert_output "installed"
}

@test "a checksum mismatch installs nothing" {
    rm -f "$appimage"
    feed=$BATS_TEST_TMPDIR/feed.yml
    cat >"$feed" <<EOF
files:
  - url: https://example.invalid/opencode-desktop-linux-$arch.AppImage
    sha512: AAAA
    size: 1
version: 9.9.9
EOF
    curl_stub
    printf '#!/bin/sh\nprintf fake-digest\n' >"$bin/openssl"
    chmod +x "$bin/openssl"

    run env HOME="$home" XDG_CACHE_HOME="$home/.cache" RECORD="$record" FEED="$feed" \
        PATH="$bin:$PATH" sh "$wrapper"
    assert_failure
    assert_output --partial 'checksum mismatch'
    run test -e "$appimage"
    assert_failure
}
