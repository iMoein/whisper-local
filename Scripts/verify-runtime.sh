#!/bin/bash
set -euo pipefail
APP="${1:?Usage: verify-runtime.sh '/path/Whisper Local.app'}"
for binary in "$APP/Contents/MacOS/WhisperLocal" "$APP/Contents/Resources/Engine/whisper-runtime" "$APP/Contents/Resources/Engine/whisper-worker" "$APP/Contents/Resources/Engine/whisper-quantize" "$APP/Contents/Resources/Engine/deep-filter"; do
  test -x "$binary"
  /usr/bin/file "$binary" | grep -q arm64
  /usr/bin/otool -L "$binary" | tail -n +2 | awk '{print $1}' | while IFS= read -r lib; do
    case "$lib" in
      /System/Library/*|/usr/lib/*) ;;
      *) echo "Unexpected external library: $lib"; exit 1 ;;
    esac
  done
  /usr/bin/vtool -show-build "$binary"
done
test -s "$APP/Contents/Resources/ThirdParty/DeepFilterNet-LICENSE-MIT.txt"
"$APP/Contents/Resources/Engine/deep-filter" --version | grep -q "0.5.6"
test -s "$APP/Contents/Resources/Models.json"
test -s "$APP/Contents/Resources/ModelHeaders/taraneh-wbase-fp16.header"
test ! -e "$APP/Contents/Resources/transcribe.py"
test ! -e "$APP/Contents/Resources/download_model.py"
/usr/bin/codesign --verify --deep --strict "$APP"
/usr/bin/env -i HOME="$HOME" PATH=/usr/bin:/bin "$APP/Contents/Resources/Engine/whisper-runtime" self-test
echo "PASS: arm64 binaries, system-library-only linkage, no Python scripts, valid local signature"
