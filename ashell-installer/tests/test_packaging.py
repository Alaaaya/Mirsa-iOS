import io
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import sys
import zipfile

ROOT=Path(__file__).resolve().parent.parent


class BootstrapTests(unittest.TestCase):
    def setUp(self):
        path=ROOT/'dist/install.sh'
        if not path.is_file():self.skipTest('Run tools/build-release.py first for packaging tests')
        self.script=(ROOT/"bootstrap.py").read_text()
        self.archive=(ROOT/'dist/Mirsa-aShell.zip').read_bytes()
    def execute(self,home,blob=None):
        import hashlib
        with tempfile.NamedTemporaryFile() as archive:
            archive.write(self.archive if blob is None else blob);archive.flush()
            with patch('pathlib.Path.home',return_value=home),patch('sys.argv',["bootstrap.py",archive.name,hashlib.sha256(self.archive).hexdigest()]),patch('builtins.print'):
                exec(compile(self.script,'<bootstrap-fixture>','exec'),{})
    def test_verified_private_install(self):
        with tempfile.TemporaryDirectory() as d:
            home=Path(d);self.execute(home)
            root=home/'Documents/.mirsa-installer'
            self.assertEqual(root.stat().st_mode & 0o777,0o700)
            self.assertTrue((root/'app/mirsa_ashell/__main__.py').is_file())
            self.assertTrue((root/'app/srp/_pysrp.py').is_file())
            self.assertFalse((root/'app/srp/_ctsrp.py').exists())
            self.assertTrue((root/'app/six.py').is_file())
            self.assertTrue((root/'app/licenses/six-MIT.txt').is_file())
            self.assertTrue((root/'app/licenses/srp-MIT.txt').is_file())
            cmd=home/'Documents/bin/mirsa';compile(cmd.read_text(),str(cmd),'exec');self.assertEqual(cmd.stat().st_mode & 0o777,0o700)
            self.assertFalse((root/'.previous-app').exists());self.assertFalse(list(root.glob('.bootstrap-*')))
    def test_digest_failure_no_install(self):
        with tempfile.TemporaryDirectory() as d:
            home=Path(d)
            with self.assertRaises(SystemExit):self.execute(home,b'INVALID-ARCHIVE')
            self.assertFalse((home/'Documents/.mirsa-installer').exists())
    def test_existing_command_not_overwritten(self):
        with tempfile.TemporaryDirectory() as d:
            home=Path(d);binpath=home/'Documents/bin';binpath.mkdir(parents=True);cmd=binpath/'mirsa';cmd.write_text('MY PERSONAL COMMAND')
            with self.assertRaises(SystemExit):self.execute(home)
            self.assertEqual(cmd.read_text(),'MY PERSONAL COMMAND')
    def test_update_preserves_identity_state(self):
        with tempfile.TemporaryDirectory() as d:
            home=Path(d);self.execute(home);root=home/'Documents/.mirsa-installer'
            (root/'state.json').write_text('{"schema":1,"account_id":"SYNTHETIC"}')
            (root/'identity.der').write_bytes(b'SYNTHETIC-IDENTITY')
            self.execute(home)
            self.assertEqual((root/'identity.der').read_bytes(),b'SYNTHETIC-IDENTITY')
            self.assertIn('SYNTHETIC',(root/'state.json').read_text())
    def test_packaged_files_exclude_device_secrets(self):
        with zipfile.ZipFile(io.BytesIO(self.archive)) as z:
            names=z.namelist()
            for forbidden in ('state.json','Mirsa.ipa','MirsaHandoff.json','MirsaHandoff-pairing.plist'):
                self.assertFalse(any(Path(n).name==forbidden for n in names))
            self.assertFalse(any(n.endswith(('.so','.dylib','.wasm','.pyc','.ipa')) for n in names))


if __name__=='__main__':unittest.main()
