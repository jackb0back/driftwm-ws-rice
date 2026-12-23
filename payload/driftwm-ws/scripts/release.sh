#!/usr/bin/env bash
# release.sh — build --release and pack an install-ready tarball into dist/.
#
#   scripts/release.sh
#     -> dist/driftwm-ws-<version>-<arch>.tar.gz
#
# The tarball unpacks to driftwm-ws-<version>/ holding the prebuilt binary,
# scripts/driftwm-ws-menu, install.sh and README.md. On the target device:
# untar and run ./install.sh (no Rust toolchain needed there). Errors go to
# stderr with exit code 1.

set -euo pipefail

say() { printf '%s\n' "$*"; }
die() {
  printf 'release.sh: %s\n' "$*" >&2
  exit 1
}

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

version="$(sed -n 's/^version = "\(.*\)"$/\1/p' Cargo.toml | head -n1)"
[ -n "$version" ] || die "could not read the version from Cargo.toml"
arch="$(uname -m)"

command -v cargo >/dev/null 2>&1 || die "cargo not found — install rustup (https://rustup.rs)"

cargo build --release
binary="$root/target/release/driftwm-ws"
[ -x "$binary" ] || die "build finished but $binary is missing"

stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
pkg="$stage/driftwm-ws-$version"
mkdir -p "$pkg/scripts"
cp "$binary" "$pkg/driftwm-ws"
cp install.sh README.md "$pkg/"
cp scripts/driftwm-ws-menu "$pkg/scripts/"
[ -f scripts/driftwm-ws-buttons ] && cp scripts/driftwm-ws-buttons "$pkg/scripts/"
chmod 0755 "$pkg/install.sh" "$pkg/driftwm-ws" "$pkg/scripts/driftwm-ws-menu"
[ -f "$pkg/scripts/driftwm-ws-buttons" ] && chmod 0755 "$pkg/scripts/driftwm-ws-buttons"
[ -f LICENSE ] && cp LICENSE "$pkg/" # included once the repo has one
if [ -d quickshell ]; then
  cp -R quickshell "$pkg/quickshell"
fi

mkdir -p dist
out="dist/driftwm-ws-$version-$arch.tar.gz"
tar -czf "$out" -C "$stage" "driftwm-ws-$version"

say "packed $(ls -lh "$out" | awk '{print $5, $NF}')"
if command -v sha256sum >/dev/null 2>&1; then
  sha256sum "$out"
fi
say "on the target device:"
say "  tar xf $(basename "$out")"
say "  cd driftwm-ws-$version && ./install.sh"
