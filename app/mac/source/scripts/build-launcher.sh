#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/swift-env.sh
LAUNCHER="../MiniServe Launcher.app"
mkdir -p "$LAUNCHER/Contents/MacOS" "$LAUNCHER/Contents/Resources" build/swift-cache
cp macos/AppIcon.icns "$LAUNCHER/Contents/Resources/AppIcon.icns"
PATCH_DIR="$(cd ../../.. && pwd)/patch"
python3 - "$LAUNCHER/Contents/Info.plist" "$PATCH_DIR" <<'PY'
import plistlib,sys
with open(sys.argv[1],'wb') as handle:
    plistlib.dump(dict(CFBundleName='MiniServe Launcher', CFBundleDisplayName='MiniServe Launcher',
        CFBundleIdentifier='local.miniserve.launcher', CFBundleExecutable='MiniServeLauncher',
        CFBundlePackageType='APPL', CFBundleIconFile='AppIcon', CFBundleShortVersionString='1.4.0', CFBundleVersion='5',
        LSMinimumSystemVersion='13.0', NSHighResolutionCapable=True, LSUIElement=True,
        MiniServePatchPath=sys.argv[2]),handle)
PY
xcrun swiftc ${SWIFT_FIX_FLAGS[@]+"${SWIFT_FIX_FLAGS[@]}"} macos/Launcher.swift macos/ReleasePath.swift macos/NativeServer.swift macos/Maintenance.swift \
  -parse-as-library -swift-version 5 -O -target arm64-apple-macos13.0 \
  -module-cache-path "$PWD/build/swift-cache" -framework SwiftUI -framework Security -framework Network \
  -o "$LAUNCHER/Contents/MacOS/MiniServeLauncher"
codesign --force --deep --sign - "$LAUNCHER"
codesign --verify --deep --strict "$LAUNCHER"
printf '%s\n' 'Launcher ready. Open app/mac/MiniServe Launcher.app; it follows patch/current.json.'
