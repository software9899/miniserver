#!/usr/bin/env python3
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys

stage, app = (Path(p).resolve() for p in sys.argv[1:3])
root = Path(__file__).resolve().parents[1]
dist = root / 'dist'
install = dist / 'install'   # installed once: pkg/zip + Launcher
patch = dist / 'patch'       # updated every build: current.json + releases/
install.mkdir(parents=True, exist_ok=True)
patch.mkdir(parents=True, exist_ok=True)
with (app/'Contents/Info.plist').open('rb') as f:
    info=plistlib.load(f)
for name in ('MiniServe-Latest.pkg','MiniServe-Latest.zip'):
    source=stage/name
    if not source.is_file() or source.stat().st_size == 0:
        raise SystemExit('Incomplete release artifact: '+name)
checks=[]
for name in ('MiniServe-Latest.pkg','MiniServe-Latest.zip'):
    temporary=install/('.'+name+'.next')
    shutil.copyfile(stage/name,temporary)
    os.replace(temporary,install/name)
    checks.append(hashlib.sha256((install/name).read_bytes()).hexdigest()+'  '+name)
(install/'SHA256SUMS.txt').write_text('\n'.join(checks)+'\n')
(install/'release-info.json').write_text(json.dumps({'version':info['CFBundleShortVersionString'],'buildID':info['MiniServeBuildID'],'installer':'MiniServe-Latest.pkg'},indent=2)+'\n')
subprocess.run([sys.executable,str(root/'scripts/publish-release.py'),str(patch),str(app)],check=True)
# Only generated legacy installer archives are removed. Running release folders are retained.
for pattern in ('MiniServe-*-arm64.pkg','MiniServe-*-arm64.zip'):
    for artifact in (*dist.glob(pattern),*install.glob(pattern)):
        artifact.unlink()
