#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
BASE="${1:?Usage: build-deepfilter-lab.sh '/path/to/stable/Whisper Local.app'}"
APP="$ROOT/build/Whisper Local DeepFilter Lab.app"
QA="$ROOT/build/qa"
mkdir -p "$QA"
# Build an isolated, locally signed development bundle; never overwrite stable app.
if [[ -e "$APP" ]]; then
  echo "Lab bundle already exists; move it aside before rebuilding." >&2; exit 1
fi
test "$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$BASE/Contents/Info.plist")" = 2.7.0
/usr/bin/codesign --verify --deep --strict "$BASE"
swiftc -swift-version 5 -target arm64-apple-macos14.0 -O Sources/Runtime.swift -o "$QA/whisper-runtime"
swiftc -swift-version 5 -target arm64-apple-macos14.0 Sources/WhisperLocal.swift -o "$QA/WhisperLocal"
ditto "$BASE" "$APP"
ENGINE="$APP/Contents/Resources/Engine"
install -m 755 "$QA/WhisperLocal" "$APP/Contents/MacOS/WhisperLocal"
install -m 755 "$QA/whisper-runtime" "$ENGINE/whisper-runtime"
bash Scripts/prepare-deepfilter.sh "$ENGINE"
for key in CFBundleIdentifier CFBundleDisplayName CFBundleName CFBundleShortVersionString CFBundleVersion; do
  case "$key" in
    CFBundleIdentifier) value=local.whisper.transcription.deepfilter-lab;;
    CFBundleDisplayName|CFBundleName) value='Whisper Local DeepFilter Lab';;
    CFBundleShortVersionString) value=2.8.0;;
    CFBundleVersion) value=30;;
  esac
  /usr/libexec/PlistBuddy -c "Set $key $value" "$APP/Contents/Info.plist"
done
cp docs/deepfilter-lab.md "$APP/Contents/Resources/DeepFilter-Lab.md"
/usr/bin/codesign --force --sign - "$ENGINE/deep-filter"
/usr/bin/codesign --force --sign - "$ENGINE/whisper-runtime"
/usr/bin/codesign --force --sign - "$APP"
/usr/bin/codesign --verify --deep --strict "$APP"
/usr/bin/env -i HOME="$HOME" PATH=/usr/bin:/bin "$ENGINE/whisper-runtime" self-test
"$ENGINE/whisper-runtime" test-enhancement
"$APP/Contents/MacOS/WhisperLocal" --test-project-validation
echo "LOCAL LAB READY: $APP"

