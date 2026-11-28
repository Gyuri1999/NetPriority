#!/bin/bash
# Builds a universal (Apple Silicon + Intel) NetPriority.app into dist/
set -euo pipefail
cd "$(dirname "$0")/.."
APP=dist/NetPriority.app
rm -rf build "$APP"; mkdir -p build "$APP/Contents/MacOS" "$APP/Contents/Resources"

for arch in arm64 x86_64; do
  echo "→ compiling $arch"
  swiftc -parse-as-library -O -target "$arch-apple-macos14.0" \
    macos/Sources/NetPriority.swift -o "build/NetPriority-$arch"
done
lipo -create build/NetPriority-arm64 build/NetPriority-x86_64 -output "$APP/Contents/MacOS/NetPriority"
cp macos/Resources/Info.plist "$APP/Contents/"
cp macos/Resources/AppIcon.icns "$APP/Contents/Resources/"
codesign --force --deep -s - "$APP"

(cd dist && rm -f NetPriority-macOS.zip && ditto -c -k --keepParent NetPriority.app NetPriority-macOS.zip)
lipo -info "$APP/Contents/MacOS/NetPriority"
echo "✓ dist/NetPriority.app  +  dist/NetPriority-macOS.zip"
