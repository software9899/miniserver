#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/swift-env.sh
VERSION="$(tr -d '\n' < VERSION)"
RELEASE_ID="$VERSION-$(date +%Y%m%d-%H%M%S)-$$"
# app/mac/ = ตัวติดตั้งครั้งแรก (MiniServe-Latest.pkg, Launcher); patch/ (ชั้นบนสุด) = release ที่อัปเดตเรื่อยๆ
APP="../../../patch/releases/$RELEASE_ID/MiniServe.app"
STAGE="build/artifacts-$RELEASE_ID"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/swift-cache "$STAGE"
sed -e "s/__VERSION__/$VERSION/g" -e "s/__BUILD_ID__/$RELEASE_ID/g" macos/Info.plist > "$APP/Contents/Info.plist"
xcrun swiftc ${SWIFT_FIX_FLAGS[@]+"${SWIFT_FIX_FLAGS[@]}"} macos/MiniServe.swift macos/NativeServer.swift macos/Tunnel.swift macos/Maintenance.swift macos/Portal.swift macos/PortalDatabase.swift macos/PortalUI.swift \
  -parse-as-library -swift-version 5 -O -target arm64-apple-macos13.0 \
  -module-cache-path "$PWD/build/swift-cache" \
  -framework SwiftUI -framework Network -framework Security -framework ServiceManagement \
  -o "$APP/Contents/MacOS/MiniServe"
cp -R portal/web "$APP/Contents/Resources/portal"
cp projects/welcome/index.html "$APP/Contents/Resources/welcome.html"
cp macos/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
if [[ -n "${MINISERVE_SIGNING_IDENTITY:-}" ]]; then
  codesign --force --options runtime --timestamp --sign "$MINISERVE_SIGNING_IDENTITY" "$APP"
else
  codesign --force --sign - "$APP"
fi
codesign --verify --deep --strict "$APP"
# The active release pointer is unchanged until every required check and package succeeds.
./scripts/test-all.sh "$(cd "$(dirname "$APP")" && pwd)/MiniServe.app"
./scripts/build-launcher.sh
mkdir -p "$STAGE/package/MiniServe.app"
cp -R "../MiniServe Launcher.app/." "$STAGE/package/MiniServe.app/"
BOOTSTRAP="$STAGE/package/MiniServe.app/Contents/Resources/Bootstrap"
mkdir -p "$BOOTSTRAP/releases/$RELEASE_ID"
cp -R "$APP" "$BOOTSTRAP/releases/$RELEASE_ID/"
python3 scripts/publish-release.py "$BOOTSTRAP" "$BOOTSTRAP/releases/$RELEASE_ID/MiniServe.app"
if [[ -n "${MINISERVE_SIGNING_IDENTITY:-}" ]]; then
  codesign --force --options runtime --timestamp --sign "$MINISERVE_SIGNING_IDENTITY" "$STAGE/package/MiniServe.app"
else
  codesign --force --sign - "$STAGE/package/MiniServe.app"
fi
codesign --verify --deep --strict "$STAGE/package/MiniServe.app"
python3 - "$STAGE/components.plist" <<'PY'
import plistlib,sys
with open(sys.argv[1],'wb') as f:
    plistlib.dump([dict(RootRelativeBundlePath='MiniServe.app',BundleIsRelocatable=False,
                       BundleHasStrictIdentifier=False,BundleIsVersionChecked=False,
                       BundleOverwriteAction='upgrade')],f)
PY
set -- --root "$STAGE/package" --component-plist "$STAGE/components.plist" \
  --identifier local.miniserve.installer --version "$VERSION" --install-location /Applications
if [[ -n "${MINISERVE_INSTALLER_IDENTITY:-}" ]]; then set -- "$@" --sign "$MINISERVE_INSTALLER_IDENTITY"; fi
pkgbuild "$@" "$STAGE/MiniServe-Latest.pkg"
if [[ -n "${MINISERVE_NOTARY_PROFILE:-}" ]]; then
  xcrun notarytool submit "$STAGE/MiniServe-Latest.pkg" --keychain-profile "$MINISERVE_NOTARY_PROFILE" --wait
  xcrun stapler staple "$STAGE/MiniServe-Latest.pkg"
fi
ditto -c -k --sequesterRsrc --keepParent "$STAGE/package/MiniServe.app" "$STAGE/MiniServe-Latest.zip"
python3 scripts/finish-release.py "$STAGE" "$APP"
printf 'Built MiniServe %s (%s).\n  install: app/mac/MiniServe-Latest.pkg  (ดับเบิลคลิกเพื่อติดตั้ง)\n  patch:   patch/ (current.json + releases/)\n' "$VERSION" "$RELEASE_ID"
