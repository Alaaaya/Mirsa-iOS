#!/usr/bin/env python3
import pathlib, runpy, struct, tempfile, unittest
ROOT = pathlib.Path(__file__).resolve().parents[1]
verify = runpy.run_path(str(ROOT / "scripts/verify-keyboard-library-signatures.py"))["verify"]
SOURCE = ROOT / "ios-app/AddonAssets/MirsaKeyboardBar.dylib"
class SignatureGates(unittest.TestCase):
    def altered(self, mutate):
        data = bytearray(SOURCE.read_bytes())
        mutate(data)
        with tempfile.TemporaryDirectory() as directory:
            path = pathlib.Path(directory) / SOURCE.name
            path.write_bytes(data)
            with self.assertRaises(AssertionError):
                verify(path)
    def test_signature_required(self):
        def remove(data):
            offset = 32
            for _ in range(struct.unpack_from("<I", data, 16)[0]):
                command, length = struct.unpack_from("<II", data, offset)
                if command == 0x1d:
                    struct.pack_into("<I", data, offset, 0x7fffffff)
                    return
                offset += length
            self.fail("fixture lacks signature")
        self.altered(remove)
    def test_signature_bounds_required(self):
        def corrupt(data):
            offset = 32
            for _ in range(struct.unpack_from("<I", data, 16)[0]):
                command, length = struct.unpack_from("<II", data, offset)
                if command == 0x1d:
                    struct.pack_into("<II", data, offset + 8, len(data), 100)
                    return
                offset += length
        self.altered(corrupt)
if __name__ == "__main__":
    unittest.main()
