import json
import plistlib
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

class PublishTests(unittest.TestCase):
    def test_manifest_is_complete_and_relative(self):
        with tempfile.TemporaryDirectory() as directory:
            root=Path(directory)
            app=root/'releases'/'build-123'/'MiniServe.app'
            (app/'Contents').mkdir(parents=True)
            with (app/'Contents/Info.plist').open('wb') as f:
                plistlib.dump({'CFBundleIdentifier':'local.miniserve.app','CFBundleShortVersionString':'0.4.0','MiniServeBuildID':'build-123'},f)
            subprocess.run([sys.executable,'scripts/publish-release.py',str(root),str(app)],check=True,capture_output=True)
            result=json.loads((root/'current.json').read_text())
            self.assertEqual(result['version'],'0.4.0')
            self.assertEqual(result['buildID'],'build-123')
            self.assertEqual(result['appPath'],'releases/build-123/MiniServe.app')
    def test_failed_publication_preserves_previous_pointer(self):
        with tempfile.TemporaryDirectory() as directory:
            root=Path(directory); pointer=root/'current.json'; pointer.write_text('{"version":"previous"}')
            result=subprocess.run([sys.executable,'scripts/publish-release.py',str(root),str(root/'missing.app')],capture_output=True)
            self.assertNotEqual(result.returncode,0)
            self.assertEqual(pointer.read_text(),'{"version":"previous"}')

if __name__=='__main__':unittest.main()
