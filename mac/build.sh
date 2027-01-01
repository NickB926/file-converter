#!/bin/bash
# Builds "File Converter.app" for both Apple silicon and Intel Macs. Needs Apple's command line tools (xcode-select --install).
set -euo pipefail
cd "$(dirname "$0")"
app="build/File Converter.app"
rm -rf build
mkdir -p "$app/Contents/MacOS"
for arch in arm64 x86_64; do
  swiftc -O -swift-version 5 -target $arch-apple-macos12.0 -o build/$arch *.swift &
  pids+=($!)
done
for pid in "${pids[@]}"; do wait "$pid"; done
lipo -create build/arm64 build/x86_64 -output "$app/Contents/MacOS/FileConverter"
rm build/arm64 build/x86_64
cp Info.plist "$app/Contents/Info.plist"
codesign --force --sign - "$app"
ditto -c -k --keepParent "$app" build/FileConverter-mac.zip
echo "Built mac/$app"
