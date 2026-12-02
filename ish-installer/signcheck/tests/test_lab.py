import sys
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import lab
import offline_guard
import base64
import hashlib
import importlib.util
import json
import os
import plistlib
import shutil
import socket
import subprocess
import tempfile
import unittest
import urllib.request
import zipfile
from mirsa_ashell import archive, codesign, sign
from mirsa_ashell.errors import BoundaryError

spec = importlib.util.spec_from_file_location('upstream_sign_tests', lab.ROOT / 'vendor/tests/test_sign.py')
upstream = importlib.util.module_from_spec(spec)
spec.loader.exec_module(upstream)


def make_source(parent):
    app = Path(parent) / 'own.app'
    app.mkdir()
    shutil.copyfile(lab.ROOT / 'app/Info.plist', app / 'Info.plist')
    (app / 'MirsaSigncheck').write_bytes(upstream.minimal_macho_with_empty_signature())
    (app / 'MirsaSigncheck').chmod(0o755)
    (app / 'NOT-INSTALLABLE.txt').write_text('Synthetic unit fixture. Not compiled or installable.\n')
    return app


class SafetyTests(unittest.TestCase):
    def test_pins(self):
        self.assertGreater(lab.verify_pins(), 10)

    def test_upstream_test_pin(self):
        p = json.loads((lab.ROOT / 'golden/manifest.json').read_text())
        self.assertEqual(hashlib.sha256(Path(upstream.__file__).read_bytes()).hexdigest(), p['test_source_sha256'])

    def test_golden_byte_match(self):
        p = json.loads((lab.ROOT / 'golden/manifest.json').read_text())
        actual = codesign.sign_macho_data(upstream.minimal_macho_with_empty_signature(),
                                          codesign.MachOConfig('com.example.test', 'TEAMID', {}))
        expected = base64.b64decode((lab.ROOT / 'golden/adhoc-signature.b64').read_bytes())
        self.assertEqual(actual, expected)
        self.assertEqual(hashlib.sha256(actual).hexdigest(), p['adhoc_signed_sha256'])
        self.assertEqual(codesign.der_entitlements({}), bytes.fromhex('7005020101b000'))

    def test_plan_imports_no_auth_or_provisioning(self):
        lab.plan()
        for n in ('auth', 'grandslam', 'anisette', 'provisioning', 'devsession', 'installer', 'handoff', 'device', 'install'):
            self.assertNotIn('mirsa_ashell.' + n, sys.modules)

    def test_no_handoff_or_install_shipped(self):
        for n in ('handoff', 'installer', 'install', 'device', 'afc', 'lockdown'):
            self.assertFalse((lab.ROOT / 'vendor/mirsa_ashell' / (n + '.py')).exists())

    def test_future_auth_blocked(self):
        with self.assertRaises(offline_guard.OfflineOnlyError): lab.future_auth()

    def test_future_install_independently_blocked(self):
        with self.assertRaises(offline_guard.OfflineOnlyError): lab.future_install()

    def test_socket_creation_blocked_before_connect(self):
        with self.assertRaises(offline_guard.OfflineOnlyError): socket.socket()

    def test_dns_blocked(self):
        with self.assertRaises(offline_guard.OfflineOnlyError): socket.getaddrinfo('127.0.0.1', 1)

    def test_http_denied_before_request(self):
        with self.assertRaises(offline_guard.OfflineOnlyError): urllib.request.urlopen('https://127.0.0.1:1/DO-NOT-CONNECT')

    def test_no_subprocess_escape(self):
        with self.assertRaises(offline_guard.OfflineOnlyError): subprocess.run(['/bin/true'])

    def test_no_shell_escape(self):
        with self.assertRaises(offline_guard.OfflineOnlyError): os.system('true')

    def test_default_bundle_disjoint_from_installed(self):
        self.assertNotIn(lab.BASE_BUNDLE, lab.PROTECTED)
        self.assertNotIn(lab.SIGNED_BUNDLE, lab.PROTECTED)

    def test_reject_protected_bundles(self):
        for bundle in lab.PROTECTED:
            with tempfile.TemporaryDirectory() as d:
                app = make_source(d)
                info = plistlib.loads((app / 'Info.plist').read_bytes())
                info['CFBundleIdentifier'] = bundle
                (app / 'Info.plist').write_bytes(plistlib.dumps(info))
                with self.assertRaises(ValueError): lab.check_source(app)

    def test_reject_handoff_or_extensions(self):
        with tempfile.TemporaryDirectory() as d:
            app = make_source(d)
            (app / 'MirsaHandoff.json').write_text('{}')
            with self.assertRaises(ValueError): lab.check_source(app)

    def test_reject_background_capability(self):
        with tempfile.TemporaryDirectory() as d:
            app = make_source(d)
            info = plistlib.loads((app / 'Info.plist').read_bytes()); info['UIBackgroundModes'] = ['fetch']
            (app / 'Info.plist').write_bytes(plistlib.dumps(info))
            with self.assertRaises(ValueError): lab.check_source(app)

    def test_reject_symlink(self):
        with tempfile.TemporaryDirectory() as d:
            app = make_source(d); (app / 'secret-link').symlink_to('/tmp')
            with self.assertRaises(ValueError): lab.check_source(app)

    def test_key_mismatch(self):
        k, _ = lab.synthetic_identity(); _, c = lab.synthetic_identity()
        with self.assertRaises(BoundaryError): sign.validate_key_certificate(k, c)

    def test_zip_slip_rejected(self):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / 'bad.zip'
            with zipfile.ZipFile(p, 'w') as z: z.writestr('../bad', b'no')
            with self.assertRaises(BoundaryError): archive.inspect_ipa(p, lab.BASE_BUNDLE)


class SyntheticSigningTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory()
        root = Path(cls.temp.name)
        cls.source = make_source(root)
        before = {str(p): p.read_bytes() for p in cls.source.iterdir()}
        cls.result = lab.build_synthetic(cls.source, root / 'out')
        assert all(p.read_bytes() == before[str(p)] for p in cls.source.iterdir())
        cls.extracted = root / 'extracted'
        archive.extract_ipa(root / 'out' / cls.result['artifact'], cls.extracted, lab.SIGNED_BUNDLE)
        cls.app = cls.extracted / 'Payload/MirsaSigncheck.app'

    @classmethod
    def tearDownClass(cls): cls.temp.cleanup()

    def test_signed_and_packaged_self_verification(self):
        self.assertTrue(lab.verify_synthetic(self.app)['cryptographic_self_check'])
        self.assertFalse(self.result['device_valid'])
        self.assertFalse(self.result['installable'])
        self.assertFalse(self.result['apple_trust'])

    def test_artifact_has_no_private_keys_or_handoff(self):
        self.assertEqual(lab._files(self.app), lab.SIGNED_FILES)
        self.assertFalse((self.app / 'embedded.mobileprovision').exists())
        self.assertFalse(self.result['private_key_saved'])

    def test_untouched_input_bundle(self):
        self.assertEqual(plistlib.loads((self.source / 'Info.plist').read_bytes())['CFBundleIdentifier'], lab.BASE_BUNDLE)

    def mutate(self, path, fn):
        with tempfile.TemporaryDirectory() as d:
            app = Path(d) / 'copy.app'; shutil.copytree(self.app, app)
            target = app / path; target.write_bytes(fn(target.read_bytes()))
            with self.assertRaises((ValueError, BoundaryError)): lab.verify_synthetic(app)

    def test_tamper_code_page(self):
        def flip(b):
            b = bytearray(b); b[400] ^= 1; return bytes(b)
        self.mutate('MirsaSigncheck', flip)

    def test_tamper_info_plist(self):
        self.mutate('Info.plist', lambda b: b + b'\n')

    def test_tamper_coderesources(self):
        self.mutate('_CodeSignature/CodeResources', lambda b: b + b'\n')

    def test_tamper_resource_content(self):
        self.mutate('NOT-INSTALLABLE.txt', lambda b: b + b'tamper')

    def test_reject_extra_unsigned_file(self):
        with tempfile.TemporaryDirectory() as d:
            app = Path(d) / 'copy.app'; shutil.copytree(self.app, app); (app / 'extra').write_text('bad')
            with self.assertRaises(ValueError): lab.verify_synthetic(app)

    def test_refuse_output_overwrite(self):
        with self.assertRaises(FileExistsError): lab.build_synthetic(self.source, Path(self.temp.name) / 'out')


def load_tests(loader, tests, pattern):
    tests.addTests(loader.loadTestsFromModule(upstream))
    return tests
