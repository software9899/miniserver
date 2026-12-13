#!/usr/bin/env python3
from pathlib import Path
import os, secrets, subprocess, json
root=Path(__file__).resolve().parents[1]
env=root/'.env'
if not env.exists():
    endpoint=json.loads(subprocess.check_output(['docker','context','inspect']))[0]['Endpoints']['docker']['Host']
    if not endpoint.startswith('unix://'): raise SystemExit('Local Docker Unix socket required')
    if "'" in str(root): raise SystemExit('Project path must not contain single quotes')
    text=f"ADMIN_PASSWORD={secrets.token_urlsafe(24)}\nHOST_DATA_ROOT='{root}'\nDOCKER_SOCKET_PATH='{endpoint[7:]}'\nBACKUP_INTERVAL_HOURS=24\nCLOUDFLARE_TUNNEL_TOKEN=\n"
    fd=os.open(env, os.O_WRONLY|os.O_CREAT|os.O_EXCL,0o600)
    with os.fdopen(fd,'w') as f: f.write(text)
for name in ('state','site-data','backups'): (root/name).mkdir(exist_ok=True)
print('Setup ready. Password is stored in .env (not printed).')
