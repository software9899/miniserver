#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/swift-env.sh
./scripts/test-native.sh
./scripts/test-portal.sh
xcrun swiftc ${SWIFT_FIX_FLAGS[@]+"${SWIFT_FIX_FLAGS[@]}"} macos/ReleasePath.swift macos/SelfUpdate.swift macos/NativeServer.swift macos/Maintenance.swift tests/native/ReleaseTests.swift \
  -parse-as-library -swift-version 5 -module-cache-path "$PWD/build/swift-cache" \
  -framework Security -framework Network -o build/release-tests
./build/release-tests "${1:-$(cd ../../.. && pwd)/patch}"
xcrun swiftc ${SWIFT_FIX_FLAGS[@]+"${SWIFT_FIX_FLAGS[@]}"} macos/NativeServer.swift macos/Tunnel.swift macos/Maintenance.swift tests/native/LifecycleTests.swift \
  -parse-as-library -swift-version 5 -module-cache-path "$PWD/build/swift-cache" \
  -framework Security -framework Network -o build/lifecycle-tests
./build/lifecycle-tests
python3 tests/test_release_pipeline.py
python3 tests/test_self_update.py
if [[ "${MINISERVE_NETWORK_TESTS:-0}" == 1 ]]; then ./build/native-tests --network; fi
