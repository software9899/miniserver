#!/bin/bash
# Regenerates macos/AppIcon.icns from scripts/make-icon.swift (commit the .icns; builds just copy it).
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/swift-env.sh
mkdir -p build/icon build/swift-cache
xcrun swiftc ${SWIFT_FIX_FLAGS[@]+"${SWIFT_FIX_FLAGS[@]}"} scripts/make-icon.swift -module-cache-path "$PWD/build/swift-cache" -framework AppKit -o build/icon/make-icon
./build/icon/make-icon build/icon/icon-1024.png
SET=build/icon/AppIcon.iconset
rm -rf "$SET"; mkdir -p "$SET"
for s in 16 32 128 256 512; do
  sips -z $s $s build/icon/icon-1024.png --out "$SET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) build/icon/icon-1024.png --out "$SET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$SET" -o macos/AppIcon.icns
cp build/icon/icon-1024.png macos/AppIcon-1024.png
echo "Icon ready: macos/AppIcon.icns"
