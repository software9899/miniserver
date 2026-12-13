"""Runs macos/apply-update.sh against fake app bundles with stub system commands."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / 'macos' / 'apply-update.sh'

STUB_OPEN = r'''#!/bin/bash
# Stub `open`: records the call; writes the startup receipt only when the app is "healthy".
receipt=""; token=""
while [ $# -gt 1 ]; do
  case "$1" in --env) case "$2" in MINISERVE_LAUNCH_RECEIPT=*) receipt="${2#*=}";; MINISERVE_LAUNCH_TOKEN=*) token="${2#*=}";; esac; shift 2;; *) shift;; esac
done
app="$1"; echo "$app" >> "$STUB_LOG"
if [ -n "$receipt" ] && [ -f "$app/healthy" ]; then echo "{\"token\":\"$token\"}" > "$receipt"; fi
exit 0
'''

def fake_app(path, marker, healthy=True):
    (path / 'Contents/MacOS').mkdir(parents=True)
    (path / 'Contents/marker').write_text(marker)
    if healthy:
        (path / 'healthy').write_text('yes')

class ApplyUpdateTests(unittest.TestCase):
    def run_update(self, healthy):
        tmp = Path(tempfile.mkdtemp())
        stubs = tmp / 'bin'; stubs.mkdir()
        for name, body in {'open': STUB_OPEN, 'codesign': '#!/bin/bash\nexit 0\n',
                           'osascript': '#!/bin/bash\nexit 0\n', 'pkill': '#!/bin/bash\nexit 0\n'}.items():
            (stubs / name).write_text(body); (stubs / name).chmod(0o755)
        apps = tmp / 'Applications'; apps.mkdir()
        cur = apps / 'MiniServe.app'; fake_app(cur, 'old')
        new = tmp / 'patch' / 'MiniServe.app'; fake_app(new, 'new', healthy)
        support = tmp / 'support'
        dead = subprocess.Popen(['true']); dead.wait()
        env = dict(os.environ, PATH=f'{stubs}:{os.environ["PATH"]}', STUB_LOG=str(tmp / 'open.log'), MINISERVE_UPDATE_WAIT='4')
        result = subprocess.run(['/bin/bash', str(SCRIPT), str(dead.pid), str(cur), str(new), str(support), 'build-new'],
                                env=env, capture_output=True, timeout=60)
        return result, cur, support, tmp

    def test_successful_update_replaces_app_and_keeps_previous(self):
        result, cur, support, tmp = self.run_update(healthy=True)
        self.assertEqual(result.returncode, 0, (support / 'update.log').read_text())
        self.assertEqual((cur / 'Contents/marker').read_text(), 'new')
        self.assertEqual((support / 'previous/MiniServe.app/Contents/marker').read_text(), 'old')
        self.assertFalse((support / 'blocked-builds.txt').exists())
        self.assertEqual([p.name for p in cur.parent.iterdir()], ['MiniServe.app'], 'no staging leftovers')

    def test_failed_start_rolls_back_and_blocks_build(self):
        result, cur, support, tmp = self.run_update(healthy=False)
        self.assertEqual(result.returncode, 1)
        self.assertEqual((cur / 'Contents/marker').read_text(), 'old')
        self.assertIn('build-new', (support / 'blocked-builds.txt').read_text())
        self.assertIn('rolling back', (support / 'update.log').read_text())
        self.assertEqual((tmp / 'open.log').read_text().count(str(cur)), 2, 'new build opened, then old reopened')

    def test_signature_failure_keeps_installed_app(self):
        tmp = Path(tempfile.mkdtemp())
        stubs = tmp / 'bin'; stubs.mkdir()
        (stubs / 'codesign').write_text('#!/bin/bash\nexit 1\n'); (stubs / 'codesign').chmod(0o755)
        (stubs / 'open').write_text(STUB_OPEN); (stubs / 'open').chmod(0o755)
        cur = tmp / 'Applications/MiniServe.app'; fake_app(cur, 'old')
        new = tmp / 'new/MiniServe.app'; fake_app(new, 'new')
        dead = subprocess.Popen(['true']); dead.wait()
        env = dict(os.environ, PATH=f'{stubs}:{os.environ["PATH"]}', STUB_LOG=str(tmp / 'open.log'))
        result = subprocess.run(['/bin/bash', str(SCRIPT), str(dead.pid), str(cur), str(new), str(tmp / 'support'), 'b'], env=env, timeout=30)
        self.assertEqual(result.returncode, 1)
        self.assertEqual((cur / 'Contents/marker').read_text(), 'old')

if __name__ == '__main__':
    unittest.main()
