"""Offline package regression checks without ambient site-packages dependencies."""
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import sysconfig
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("clean_bootstrap", ROOT / "ashell-port-installer/bootstrap.py")
bootstrap = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(bootstrap)

# Child has -I -S. Only the documented, a-Shell-provided crypto dependencies
# may resolve from these directories. No generic site-packages path is added.
CHILD = r"""
import importlib.abc, importlib.machinery, importlib.util
import json, pathlib, socket, sys, unittest
root, crypto_roots, mode = json.loads(sys.argv[1])
root = pathlib.Path(root)
assert sys.flags.isolated and sys.flags.no_site
assert "six" not in sys.modules
assert importlib.util.find_spec("six") is None, "ambient six was visible"
assert not any("site-packages" in p or "dist-packages" in p for p in sys.path)
class CryptoOnly(importlib.abc.MetaPathFinder):
    def find_spec(self, fullname, path=None, target=None):
        if path is None and fullname in {"cryptography", "_cffi_backend", "cffi", "pycparser"}:
            return importlib.machinery.PathFinder.find_spec(fullname, crypto_roots)
        return None
sys.meta_path.insert(0, CryptoOnly())
def no_network(*args, **kwargs):
    raise AssertionError("network forbidden in offline package regression")
socket.create_connection = no_network
socket.socket.connect = no_network
socket.socket.connect_ex = no_network
code = root / "ashell-port-installer"
vendor = code / "app/vendor"
sys.dont_write_bytecode = True
sys.path[:0] = [str(code / "app"), str(vendor), str(code)]
if mode == "missing-six":
    try:
        import srp
    except ModuleNotFoundError as error:
        assert error.name == "six", error.name
        print("Missing-six regression reproduced in isolated runtime")
        raise SystemExit(0)
    raise AssertionError("missing six did not fail, ambient dependency leaked")
import six, srp
from mirsa_ashell.auth import _srp
assert pathlib.Path(six.__file__).resolve() == (vendor / "six.py").resolve()
assert pathlib.Path(srp.__file__).resolve() == (vendor / "srp/__init__.py").resolve()
_srp()
# Importing background support must not start a UI, probe or native runtime.
import device_transport.keepalive, device_transport.local_network
assert pathlib.Path(device_transport.keepalive.__file__).resolve().is_relative_to(code)
assert pathlib.Path(device_transport.local_network.__file__).resolve().is_relative_to(code)
if mode in ("application-suite", "certificate-suite", "pairing-suite"):
    filename = {"application-suite": "test_app_ashell.py", "certificate-suite": "test_ashell_certificate_quota.py", "pairing-suite": "test_ashell_inline_pairing.py"}[mode]
    spec = importlib.util.spec_from_file_location("isolated_app_tests", root / "tests" / filename)
    tests = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(tests)
    suite = unittest.defaultTestLoader.loadTestsFromModule(tests)
    assert suite.countTestCases() == {"application-suite": 27, "certificate-suite": 36, "pairing-suite": 21}[mode]
    result = unittest.TextTestRunner(verbosity=1).run(suite)
    if not result.wasSuccessful():
        raise SystemExit(1)
assert pathlib.Path(six.__file__).resolve() == (vendor / "six.py").resolve()
assert not any("site-packages" in p or "dist-packages" in p for p in sys.path)
for name in ("six", "srp", "prompt_toolkit", "wcwidth", "mirsa_ashell"):
    for key, module in tuple(sys.modules.items()):
        if key == name or key.startswith(name + "."):
            file = getattr(module, "__file__", None)
            if file is not None:
                assert pathlib.Path(file).resolve().is_relative_to(vendor), (key, file)
print("Isolated runtime passed, six resolved only from payload")
"""


class CleanPackageTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        package = Path(os.environ.get(
            "MIRSA_ASHELL_TEST_PACKAGE",
            ROOT / "ashell-port-installer/payload/Mirsa-aShell-port.zip"))
        extracted = bootstrap.extract(package, self.root / "cache")
        self.code = self.root / "ashell-port-installer"
        extracted.rename(self.code)
        (self.root / "tests").mkdir()
        shutil.copyfile(ROOT / "tests/test_app_ashell.py", self.root / "tests/test_app_ashell.py")
        shutil.copyfile(ROOT / "tests/test_ashell_certificate_quota.py",
                        self.root / "tests/test_ashell_certificate_quota.py")

        shutil.copyfile(ROOT / "tests/test_ashell_inline_pairing.py",
                        self.root / "tests/test_ashell_inline_pairing.py")

    def test_inline_pairing_without_ambient_packages(self):
        self.assertIn("six resolved only from payload", self.isolated("pairing-suite"))

    def tearDown(self):
        self.temp.cleanup()

    def isolated(self, mode):
        # Extra target allows the same clean check with the older crypto build.
        extra = os.environ.get("MIRSA_ASHELL_CRYPTO_ROOT")
        paths = [extra] if extra else []
        paths += [sysconfig.get_path("purelib"), sysconfig.get_path("platlib")]
        paths += [p for p in sys.path if "site-packages" in p or "dist-packages" in p]
        paths = list(dict.fromkeys(str(Path(p).resolve()) for p in paths if p))
        proc = subprocess.run(
            [sys.executable, "-I", "-S", "-B", "-c", CHILD,
             json.dumps([str(self.root), paths, mode])],
            cwd=self.root, env={"PATH": os.defpath}, text=True,
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=120)
        self.assertEqual(proc.returncode, 0, proc.stdout)
        return proc.stdout

    def test_extracted_package_all_26_app_tests_without_ambient_six(self):
        self.assertIn("six resolved only from payload", self.isolated("application-suite"))

    def test_quota_flow_and_confirmation_buttons_without_ambient_packages(self):
        self.assertIn("six resolved only from payload", self.isolated("certificate-suite"))

    def test_missing_six_is_detected_without_site_packages_fallback(self):
        six = self.code / "app/vendor/six.py"
        self.assertTrue(six.is_file())
        six.unlink()
        self.assertIn("Missing-six regression reproduced", self.isolated("missing-six"))

    def test_six_and_license_are_exact_baseline_copies_and_manifest_pinned(self):
        manifest = json.loads((self.code / "manifest.json").read_text())["files"]
        for name in ("six.py", "six-LICENSE"):
            packaged = self.code / "app/vendor" / name
            baseline = ROOT / "ish-installer/signcheck/live/vendor" / name
            self.assertEqual(packaged.read_bytes(), baseline.read_bytes())
            self.assertEqual(manifest["app/vendor/" + name],
                             hashlib.sha256(packaged.read_bytes()).hexdigest())


if __name__ == "__main__":
    unittest.main()
