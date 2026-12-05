#!/usr/bin/env bash
# Install the latest Maki release into ~/.local/bin. Maki reads its TinyFish key
# from ~/.config/maki/.env and its provider auth from the state directory itself,
# so it is the only `maki` on PATH. The release's sha256sums.txt must name the
# asset, and the tarball must match it, or nothing is installed.
set -euo pipefail

prefix=${HOME:+$HOME/.local}
dry_run=false

fail() { printf 'install-maki: %s\n' "$*" >&2; exit 1; }

usage() {
    cat <<'EOF'
usage: install-maki.sh [--prefix DIR] [--dry-run]

  --prefix DIR  install into DIR/bin (default: ~/.local)
  --dry-run     print the target and destination; write nothing
EOF
}

while [ $# -gt 0 ]; do
    case $1 in
        --prefix)
            [ $# -ge 2 ] || { printf 'install-maki: --prefix needs a value\n' >&2; exit 2; }
            prefix=$2
            shift 2 ;;
        --prefix=*) prefix=${1#*=}; shift ;;
        --dry-run) dry_run=true; shift ;;
        -h|--help) usage; exit 0 ;;
        *) printf 'install-maki: unknown argument: %s\n' "$1" >&2; usage >&2; exit 2 ;;
    esac
done

[ -n "$prefix" ] || { printf 'install-maki: no prefix: set HOME or pass --prefix\n' >&2; exit 2; }

# The release asset name carries the Rust target triple.
detect_target() {
    case $(uname -s)-$(uname -m) in
        Linux-x86_64) printf '%s\n' x86_64-unknown-linux-musl ;;
        Linux-aarch64|Linux-arm64) printf '%s\n' aarch64-unknown-linux-musl ;;
        Darwin-x86_64) printf '%s\n' x86_64-apple-darwin ;;
        Darwin-arm64) printf '%s\n' aarch64-apple-darwin ;;
        *) fail "no Maki build for $(uname -s)-$(uname -m)" ;;
    esac
}

target=$(detect_target)
base=https://github.com/tontinton/maki/releases/latest/download
dest=$prefix/bin/maki

if $dry_run; then
    printf 'would install the latest maki for %s at %s\n' "$target" "$dest"
    exit 0
fi

work=$(mktemp -d) || fail "cannot create a temporary directory"
trap 'rm -rf "$work"' EXIT HUP INT TERM

curl -fL --proto '=https' --tlsv1.2 -o "$work/sha256sums.txt" "$base/sha256sums.txt" \
    || fail "could not download $base/sha256sums.txt; refusing to install without a published checksum"

asset=$(awk -v t="$target" '$2 ~ ("-" t "\\.tar\\.gz$") { print $2; exit }' "$work/sha256sums.txt")
[ -n "$asset" ] || fail "sha256sums.txt has no entry for $target"
want=$(awk -v n="$asset" '$2 == n { print $1; exit }' "$work/sha256sums.txt")
[ -n "$want" ] || fail "sha256sums.txt has no checksum for $asset"

curl -fL --proto '=https' --tlsv1.2 -o "$work/$asset" "$base/$asset" \
    || fail "could not download $base/$asset"

got=$({ sha256sum "$work/$asset" 2>/dev/null || shasum -a 256 "$work/$asset"; } | awk '{ print $1 }')
[ "$got" = "$want" ] || fail "$asset is $got, not the published $want"

tar -xzf "$work/$asset" -C "$work" || fail "could not extract $asset"
binary=$(find "$work" -type f -name maki -perm -u+x | head -n 1)
[ -n "$binary" ] || fail "$asset contains no maki executable"

mkdir -p "$prefix/bin"
install -m 0755 "$binary" "$dest.tmp"
mv -- "$dest.tmp" "$dest"
version=${asset#maki-}
version=${version%-"$target".tar.gz}
printf 'installed maki %s at %s\n' "$version" "$dest"
