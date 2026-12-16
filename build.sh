#!/bin/bash
# Builds Shitbox.app (Apple Silicon + Intel in one file, macOS 12+) into dist/, ad-hoc signed, plus the
# self-test. Runs on a Mac (GitHub Actions). Usage: ./build.sh <version>
set -euo pipefail
cd "$(dirname "$0")"
VERSION=${1:-0.1.0}
rm -rf build dist && mkdir -p build dist
for arch in arm64 x86_64; do
  swiftc -O -target "$arch-apple-macos12.0" -framework AppKit -framework WebKit -o "build/Shitbox-$arch" Sources/main.swift
done
APP=build/Shitbox.app
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
lipo -create build/Shitbox-arm64 build/Shitbox-x86_64 -output "$APP/Contents/MacOS/Shitbox"
sed "s/VERSION/$VERSION/g" Resources/Info.plist > "$APP/Contents/Info.plist"
swift tools/make_icon.swift build/AppIcon.iconset
iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
codesign --force --deep -s - "$APP"
codesign --verify --deep "$APP"
lipo -archs "$APP/Contents/MacOS/Shitbox"
