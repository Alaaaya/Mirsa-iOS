"""Exercise the exact build 65 gate using synthetic package metadata only."""
import json
import pathlib
import plistlib
import subprocess
import sys
import tempfile
import unittest
import zipfile

GATE = pathlib.Path(__file__).with_name('verify-release298.py')
APP = 'Payload/Mirsa.app/Info.plist'
EXT = 'Payload/Mirsa.app/PlugIns/Widget.appex/Info.plist'

class ReleaseMetadataTests(unittest.TestCase):
    def run_gate(self, mutate=lambda p: None, accepted=False):
        main = {'CFBundleIdentifier': 'com.alaa.mirsa', 'CFBundleShortVersionString': '3.8', 'CFBundleVersion': '8.544.68'}
        extension = dict(main, CFBundleIdentifier='com.alaa.mirsa.widget')
        entries = {APP: main, EXT: extension}
        mutate(entries)
        with tempfile.TemporaryDirectory() as folder:
            path = pathlib.Path(folder) / 'fixture.ipa'
            with zipfile.ZipFile(path, 'w') as archive:
                for name, value in entries.items():
                    archive.writestr(name, plistlib.dumps(value))
            result = subprocess.run([sys.executable, str(GATE), str(path)], capture_output=True, text=True)
            self.assertEqual(result.returncode == 0, accepted, result.stdout + result.stderr)
            if accepted:
                proof = json.loads(result.stdout)
                self.assertEqual(proof['build'], '8.544.68')
                self.assertEqual(proof['checkedMainAndExtensions'], 2)
                self.assertEqual(proof['bytes'], path.stat().st_size)

    def test_exact_main_and_extension(self):
        self.run_gate(accepted=True)

    def test_wrong_or_missing_versions_rejected_for_both_bundles(self):
        for name in (APP, EXT):
            for key, bad_values in [('CFBundleVersion', ('8.544.64', '8.544.69', None)), ('CFBundleShortVersionString', ('2.9.12', '3.2', '3.3', '3.3.1', '3.4', '3.6', '3.7', None))]:
                for value in bad_values:
                    with self.subTest(name=name, key=key, value=value):
                        def mutate(entries):
                            if value is None:
                                entries[name].pop(key)
                            else:
                                entries[name][key] = value
                        self.run_gate(mutate)

    def test_original_identity_and_setup_guards(self):
        cases = [
            lambda p: p[APP].update(CFBundleIdentifier='com.other.app'),
            lambda p: p[EXT].update(CFBundleIdentifier='com.other.widget'),
            lambda p: p[APP].update(MirsaSetupMode=True),
            lambda p: p[APP].update(QASESSION46=True),
            lambda p: p.update({'Payload/session-reset46/Info.plist': {}}),
            lambda p: p.update({'Payload/Other.app/Info.plist': dict(p[APP])}),
            lambda p: p.pop(APP),
        ]
        for case in cases:
            with self.subTest(case=case):
                self.run_gate(case)

if __name__ == '__main__':
    unittest.main()
