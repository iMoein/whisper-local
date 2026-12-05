#!/bin/bash
set -euo pipefail
APP="${1:?app bundle required}"
BUILD="${2:?output directory required}"
VERSION="${3:?version required}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
test -d "$APP/Contents"
mkdir -p "$BUILD"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/whisper-package.XXXXXXXX")
trap 'rm -rf -- "$WORK"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
mkdir "$WORK/staging"
ditto "$APP" "$WORK/staging/Whisper Local.app"
ln -s /Applications "$WORK/staging/Applications"
NAME="Whisper-Local-$VERSION-macOS-arm64"
DMG="$WORK/$NAME.dmg"
ZIP="$WORK/$NAME.zip"
# DiskImages can briefly report Resource busy on hosted macOS runners.
# Retry creation from the isolated staging folder, never detach unrelated
# images or change global system services.
for attempt in 1 2 3 4; do
  rm -f -- "$DMG"
  if hdiutil create -ov -volname "Whisper Local" -srcfolder "$WORK/staging" -format UDZO "$DMG"; then
    hdiutil verify "$DMG"
    break
  fi
  if [[ "$attempt" == 4 ]]; then
    echo "DMG creation failed after four attempts" >&2
    exit 1
  fi
  echo "DMG creation attempt $attempt failed; retrying" >&2
  sleep "$((attempt * 3))"
done
test -s "$DMG"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
unzip -tq "$ZIP"
(cd "$WORK" && shasum -a 256 "$NAME.dmg" "$NAME.zip" > SHA256SUMS.txt)
# Publish only the validated pair, with the checksum manifest last.
mv -f "$DMG" "$BUILD/$NAME.dmg"
mv -f "$ZIP" "$BUILD/$NAME.zip"
mv -f "$WORK/SHA256SUMS.txt" "$BUILD/SHA256SUMS.txt"
(cd "$BUILD" && shasum -a 256 -c SHA256SUMS.txt)
