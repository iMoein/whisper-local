#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Resources/Info.plist)
BUILD="$ROOT/build"
APP="$BUILD/Whisper Local.app"
mkdir -p "$BUILD" "$APP/Contents/MacOS" "$APP/Contents/Resources/Engine"
if [[ "$(uname -m)" != arm64 ]]; then echo "Apple Silicon required"; exit 1; fi
if [[ ! -f "$BUILD/whisper-v1.7.6.tar.gz" ]]; then
  curl -fL --retry 4 https://github.com/ggml-org/whisper.cpp/archive/refs/tags/v1.7.6.tar.gz -o "$BUILD/whisper-v1.7.6.tar.gz"
fi
if [[ ! -d "$BUILD/whisper.cpp-1.7.6" ]]; then tar -xzf "$BUILD/whisper-v1.7.6.tar.gz" -C "$BUILD"; fi
UP="$BUILD/whisper.cpp-1.7.6"
cp Engine/worker.cpp "$UP/whisper-local-worker.cpp"
if ! grep -q '^add_executable(whisper-worker ' "$UP/CMakeLists.txt"; then
cat >> "$UP/CMakeLists.txt" <<'EOF'
add_executable(whisper-worker whisper-local-worker.cpp)
target_link_libraries(whisper-worker PRIVATE whisper)
target_compile_features(whisper-worker PRIVATE cxx_std_17)
set_target_properties(whisper-worker PROPERTIES RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/bin")
EOF
fi
cmake -S "$UP" -B "$BUILD/engine" -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 -DBUILD_SHARED_LIBS=OFF -DGGML_METAL=ON -DGGML_METAL_EMBED_LIBRARY=ON -DWHISPER_COREML=OFF -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_EXAMPLES=OFF -DGGML_NATIVE=OFF
cmake --build "$BUILD/engine" --config Release --target whisper-worker -j 2
cp "$BUILD/engine/bin/whisper-worker" "$APP/Contents/Resources/Engine/whisper-worker"
cmake -S "$UP" -B "$BUILD/quantizer" -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 -DBUILD_SHARED_LIBS=OFF -DGGML_METAL=OFF -DWHISPER_COREML=OFF -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_EXAMPLES=ON -DGGML_NATIVE=OFF
cmake --build "$BUILD/quantizer" --config Release --target quantize -j 2
cp "$BUILD/quantizer/bin/quantize" "$APP/Contents/Resources/Engine/whisper-quantize"
swiftc -swift-version 5 -target arm64-apple-macos14.0 Sources/WhisperLocal.swift -o "$APP/Contents/MacOS/WhisperLocal"
swiftc -swift-version 5 -target arm64-apple-macos14.0 -O Sources/Runtime.swift -o "$APP/Contents/Resources/Engine/whisper-runtime"
bash Scripts/prepare-deepfilter.sh "$APP/Contents/Resources/Engine"
# Remove obsolete runtime scripts from an incremental build.
rm -f "$APP/Contents/Resources/transcribe.py" "$APP/Contents/Resources/download_model.py"
"$APP/Contents/Resources/Engine/whisper-runtime" self-test
"$APP/Contents/Resources/Engine/whisper-runtime" test-enhancement
mkdir -p "$APP/Contents/Resources/Fonts" "$BUILD/fonts"
for weight in Regular Medium SemiBold; do
  f=Vazirmatn-$weight.ttf
  if [[ ! -f "$BUILD/fonts/$f" ]]; then curl -fL --retry 4 "https://raw.githubusercontent.com/rastikerdar/vazirmatn/v33.003/fonts/ttf/$f" -o "$BUILD/fonts/$f"; fi
  cp "$BUILD/fonts/$f" "$APP/Contents/Resources/Fonts/"
done
cp Resources/Fonts/OFL.txt "$APP/Contents/Resources/Fonts/"
cp -R Resources/ThirdParty "$APP/Contents/Resources/"
swift Scripts/make-icon.swift "$BUILD/Whisper.iconset"
iconutil -c icns "$BUILD/Whisper.iconset" -o "$APP/Contents/Resources/Whisper.icns"
cp LICENSE "$APP/Contents/Resources/LICENSE.txt"
cp NOTICE "$APP/Contents/Resources/NOTICE.txt"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/Models.json "$APP/Contents/Resources/Models.json"
cp -R Resources/ModelHeaders "$APP/Contents/Resources/"
codesign --force --sign - "$APP/Contents/Resources/Engine/deep-filter"
codesign --force --sign - "$APP/Contents/Resources/Engine/whisper-quantize"
codesign --force --sign - "$APP/Contents/Resources/Engine/whisper-runtime"
codesign --force --sign - "$APP/Contents/Resources/Engine/whisper-worker"
codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"
bash Scripts/verify-runtime.sh "$APP"
mkdir -p "$BUILD/dmg"
# Remove only the previous generated bundle to prevent stale resources.
rm -rf "$BUILD/dmg/Whisper Local.app"
ditto "$APP" "$BUILD/dmg/Whisper Local.app"
ln -sfn /Applications "$BUILD/dmg/Applications"
hdiutil create -ov -volname "Whisper Local" -srcfolder "$BUILD/dmg" -format UDZO "$BUILD/Whisper-Local-$VERSION-macOS-arm64.dmg"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$BUILD/Whisper-Local-$VERSION-macOS-arm64.zip"
(cd "$BUILD" && shasum -a 256 "Whisper-Local-$VERSION-macOS-arm64.dmg" "Whisper-Local-$VERSION-macOS-arm64.zip" > SHA256SUMS.txt)
