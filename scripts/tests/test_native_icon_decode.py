"""Exercise the authoritative Mac image decoder, not the Python structural guard."""
import pathlib
import resource
import struct
import subprocess
import sys
import tempfile
import unittest
import zlib

ROOT = pathlib.Path(__file__).resolve().parents[2]


def png(*, alpha=255, broken_idat=False):
    def chunk(kind, data):
        return struct.pack('>I', len(data)) + kind + data + struct.pack('>I', zlib.crc32(kind + data))
    data = b'NOT_ZLIB' if broken_idat else zlib.compress((b'\0' + bytes([80, 90, 100, alpha]) * 120) * 120)
    return (b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', 120, 120, 8, 6, 0, 0, 0)) +
            chunk(b'IDAT', data) + chunk(b'IEND', b''))


@unittest.skipUnless(sys.platform == 'darwin', 'Authoritative ImageIO/CoreGraphics tests require macOS')
class NativeIconDecodeTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        # Negative preconditions must not leave core dumps from expected failures.
        resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
        cls.directory = tempfile.TemporaryDirectory()
        cls.addClassCleanup(cls.directory.cleanup)
        cls.folder = pathlib.Path(cls.directory.name)
        cls.decoder = cls.folder / 'decode-png'
        subprocess.run(['swiftc', str(ROOT / 'scripts/verify_icon_pngs.swift'), '-o', str(cls.decoder)], check=True)

    def decode(self, data):
        file = self.folder / 'MirsaIconNegative60x60@2x.png'
        file.write_bytes(data)
        return subprocess.run([str(self.decoder), str(file)], capture_output=True, text=True)

    def test_opaque_rgba_is_accepted(self):
        result = self.decode(png())
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('120x120', result.stdout)

    def test_transparent_rgba_is_rejected(self):
        for alpha in [0, 128, 254]:
            with self.subTest(alpha=alpha):
                self.assertNotEqual(self.decode(png(alpha=alpha)).returncode, 0)

    def test_crc_valid_but_corrupt_idat_is_rejected(self):
        self.assertNotEqual(self.decode(png(broken_idat=True)).returncode, 0)


class MandatoryNativeGateTests(unittest.TestCase):
    def test_structural_only_report_cannot_be_verified(self):
        report = (ROOT / 'scripts/report_packaged_icons.py').read_text()
        self.assertIn("assert sys.platform == 'darwin'", report)
        self.assertIn("result['native_pixel_verified'] = True", report)
        self.assertLess(report.index("assert sys.platform == 'darwin'"), report.index("result['native_pixel_verified'] = True"))
        workflow = (ROOT / '.github/workflows/precise-build.yml').read_text()
        self.assertIn('python3 scripts/tests/test_native_icon_decode.py', workflow)
        self.assertIn('run: python3 scripts/report_packaged_icons.py build/Mirsa.ipa build/icon-evidence', workflow)
        self.assertNotIn('continue-on-error:', workflow)


if __name__ == '__main__':
    unittest.main()
