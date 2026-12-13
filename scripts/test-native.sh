#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/swift-cache
xcrun swiftc macos/NativeServer.swift macos/Tunnel.swift macos/Maintenance.swift tests/native/NativeTests.swift \
  -parse-as-library -swift-version 5 -module-cache-path "$PWD/build/swift-cache" \
  -framework Network -framework Security -o build/native-tests
./build/native-tests "$@"
