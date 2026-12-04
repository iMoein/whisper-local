#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
VERSION=0.5.6
ASSET="deep-filter-$VERSION-aarch64-apple-darwin"
# Recorded from the official GitHub release asset on the development Mac.
# The upstream release API did not publish its own SHA-256 digest.
SHA=4601e7f4e4c03e59a4c5b5000216ef3add3e808799cfccd95e14e83ea4611081
DEST="${1:?Usage: prepare-deepfilter.sh '/path/to/Engine'}"
mkdir -p "$ROOT/build" "$DEST"
CACHE="$ROOT/build/$ASSET"
verify(){ printf '%s  %s\n' "$SHA" "$1" | /usr/bin/shasum -a 256 -c -; }
if [[ ! -f "$CACHE" ]]; then
  PART="$CACHE.part"
  trap 'rm -f "$PART"' EXIT
  /usr/bin/curl -fL --retry 4 "https://github.com/Rikorose/DeepFilterNet/releases/download/v$VERSION/$ASSET" -o "$PART"
  verify "$PART"
  mv "$PART" "$CACHE"
fi
verify "$CACHE"
install -m 755 "$CACHE" "$DEST/deep-filter"
/usr/bin/file "$DEST/deep-filter" | grep -q arm64
"$DEST/deep-filter" --version

