#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/swift-env.sh
mkdir -p build/portal-fixtures build/swift-cache
python3 - <<'PY'
import zipfile, pathlib, struct
root=pathlib.Path('build/portal-fixtures')
for name, entry in [('traversal','../escape.html'),('hidden','.env'),('no-index','other.html')]:
    with zipfile.ZipFile(root/(name+'.zip'),'w') as z:z.writestr(entry,'unsafe')
with zipfile.ZipFile(root/'symlink.zip','w') as z:
    info=zipfile.ZipInfo('index.html');info.create_system=3;info.external_attr=0o120777<<16;z.writestr(info,'/etc/passwd')
with zipfile.ZipFile(root/'duplicate.zip','w') as z:
    z.writestr('index.html','one');z.writestr('INDEX.html','two')
with zipfile.ZipFile(root/'crc.zip','w') as z:z.writestr('index.html','actual')
data=bytearray((root/'crc.zip').read_bytes());data[40]^=1;(root/'crc.zip').write_bytes(data)
data=bytearray(pathlib.Path('portal/web/starter.zip').read_bytes());at=data.index(b'PK\x01\x02');struct.pack_into('<I',data,at+24,50_000_001);(root/'zipbomb.zip').write_bytes(data)
PY
xcrun swiftc ${SWIFT_FIX_FLAGS[@]+"${SWIFT_FIX_FLAGS[@]}"} macos/NativeServer.swift macos/Maintenance.swift macos/Portal.swift macos/PortalDatabase.swift tests/native/PortalTests.swift \
  -parse-as-library -swift-version 5 -module-cache-path "$PWD/build/swift-cache" \
  -framework Network -framework Security -o build/portal-tests
./build/portal-tests

node --check portal/web/app.js
node tests/test_portal_frontend.cjs

xcrun swiftc ${SWIFT_FIX_FLAGS[@]+"${SWIFT_FIX_FLAGS[@]}"} macos/NativeServer.swift macos/Maintenance.swift macos/Portal.swift macos/PortalDatabase.swift tests/native/SubscriptionTests.swift \
  -parse-as-library -swift-version 5 -module-cache-path "$PWD/build/swift-cache" \
  -framework Network -framework Security -o build/subscription-tests
./build/subscription-tests
