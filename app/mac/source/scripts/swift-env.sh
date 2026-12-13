#!/bin/bash
# Sourced by build/test scripts. Sets SWIFT_FIX_FLAGS for xcrun swiftc.
# Works around a stale Command Line Tools file: an old usr/include/swift/module.modulemap
# that redefines SwiftBridging next to bridging.modulemap ("redefinition of module
# 'SwiftBridging'"). A VFS overlay hides it from the compiler without touching system files.
# Permanent fix: sudo rm /Library/Developer/CommandLineTools/usr/include/swift/module.modulemap
SWIFT_FIX_FLAGS=()
_swift_inc="$(xcode-select -p 2>/dev/null)/usr/include/swift"
if [[ -f "$_swift_inc/module.modulemap" && -f "$_swift_inc/bridging.modulemap" ]] && grep -q 'module SwiftBridging' "$_swift_inc/module.modulemap"; then
  mkdir -p build/swift-vfs
  printf '// hides a stale duplicate SwiftBridging module map\n' > build/swift-vfs/empty.modulemap
  printf '{"version":0,"case-sensitive":"false","roots":[{"type":"directory","name":"%s","contents":[{"type":"file","name":"module.modulemap","external-contents":"%s"}]}]}\n' \
    "$_swift_inc" "$PWD/build/swift-vfs/empty.modulemap" > build/swift-vfs/overlay.yaml
  SWIFT_FIX_FLAGS=(-vfsoverlay "$PWD/build/swift-vfs/overlay.yaml")
fi
unset _swift_inc
