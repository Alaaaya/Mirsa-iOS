"""Approved metadata-only rebuild and actual updater comparison regression tests."""
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
BASELINES = ('8.536.1', '8.543.12', '8.544.1', '8.544.2', '8.544.3', '8.544.4')


def approved_build():
    workflow = (ROOT / '.github/workflows/precise-build.yml').read_text()
    return re.search(r'MIRSA_RELEASE_BUILD: "([0-9.]+)"', workflow).group(1)


class ReleaseBuildTests(unittest.TestCase):
    def test_newer_than_published_and_installed(self):
        build = approved_build()
        self.assertEqual(build, '8.544.5')
        for old in BASELINES:
            self.assertGreater(tuple(map(int, build.split('.'))), tuple(map(int, old.split('.'))))

    def test_stamp_actual_parent_and_extension(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            paths = [root / 'Info.plist', root / 'PlugIns/Live.appex/Info.plist']
            for p in paths:
                p.parent.mkdir(parents=True, exist_ok=True)
                p.write_bytes(plistlib.dumps({'CFBundleVersion': '2.66.1', 'CFBundleShortVersionString': '2.9.7'}))
            env = dict(os.environ, GITHUB_RUN_NUMBER='66', GITHUB_RUN_ATTEMPT='1', MIRSA_RELEASE_BUILD=approved_build())
            subprocess.run([sys.executable, str(ROOT / 'scripts/stamp_ci_build.py'), d], env=env, check=True, capture_output=True)
            for p in paths:
                info = plistlib.loads(p.read_bytes())
                self.assertEqual(info['CFBundleVersion'], approved_build())
                self.assertEqual(info['CFBundleShortVersionString'], '2.9.7')

    def test_invalid_override_does_not_change_plist(self):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / 'Info.plist'
            original = plistlib.dumps({'CFBundleVersion': '2.66.1'})
            for bad in ['8.544', '8.544.1.1', 'bad', '10000.1.1']:
                p.write_bytes(original)
                env = dict(os.environ, GITHUB_RUN_NUMBER='66', GITHUB_RUN_ATTEMPT='1', MIRSA_RELEASE_BUILD=bad)
                result = subprocess.run([sys.executable, str(ROOT / 'scripts/stamp_ci_build.py'), d], env=env, capture_output=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(p.read_bytes(), original)

    def test_actual_swift_updater_both_directions(self):
        compiler = shutil.which('swiftc')
        if compiler is None:
            if os.environ.get('CI') == 'true':
                self.fail('CI must execute the actual Swift updater comparison')
            self.skipTest('Swift compiler unavailable locally; required in CI')
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            main = root / 'main.swift'
            main.write_text('''import Foundation
let target = "8.544.5"
for previous in ["8.536.1", "8.543.12", "8.544.1", "8.544.2", "8.544.3", "8.544.4", "2.66.1"] {
    precondition(UpdaterMetadata.isNewer(remote: target, installed: previous))
    precondition(!UpdaterMetadata.isNewer(remote: previous, installed: target))
}
precondition(!UpdaterMetadata.isNewer(remote: target, installed: target))
precondition(!UpdaterMetadata.isNewer(remote: "invalid", installed: target))
print("Actual Swift updater comparisons passed")
''')
            binary = root / 'updater-check'
            subprocess.run([compiler, str(ROOT / 'ios-app/Apps/UpdaterMetadata.swift'), str(main), '-o', str(binary)], check=True)
            subprocess.run([str(binary)], check=True)


if __name__ == '__main__':
    unittest.main()
