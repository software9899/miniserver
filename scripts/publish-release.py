#!/usr/bin/env python3
"""Publish a local release pointer only after the signed bundle is ready."""
import json
import os
import plistlib
import sys
import uuid
from pathlib import Path

root, app = (Path(p).resolve() for p in sys.argv[1:3])
relative = app.relative_to(root)
with (app / 'Contents/Info.plist').open('rb') as handle:
    info = plistlib.load(handle)
assert info['CFBundleIdentifier'] == 'local.miniserve.app'
manifest = {'version': info['CFBundleShortVersionString'], 'appPath': relative.as_posix(), 'buildID': info.get('MiniServeBuildID')}
temporary = root / ('.current-' + uuid.uuid4().hex)
temporary.write_text(json.dumps(manifest, indent=2) + '\n')
os.replace(temporary, root / 'current.json')
print('Release pointer updated:', manifest['version'])
