"""Bootstrap security tests. All HTTP calls are synthetic and network is blocked."""
import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import socket
import stat
import tempfile
import unittest
from unittest.mock import patch
import zipfile

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("ashell_bootstrap", ROOT / "ashell-port-installer/bootstrap.py")
b = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(b)
BUILD_SPEC = importlib.util.spec_from_file_location("ashell_build", ROOT / "ashell-port-installer/tools/build_package.py")
builder = importlib.util.module_from_spec(BUILD_SPEC)
BUILD_SPEC.loader.exec_module(builder)
URL = "https://raw.githubusercontent.com/Alaaaya/Mirsa-iOS/" + "a" * 40 + "/ashell-port-installer/payload/x.zip"


class Headers(dict):
    def get_content_type(self):
        return self.get("Content-Type", "")


class Response(io.BytesIO):
    status = 200
    def __init__(self, blob, **headers):
        super().__init__(blob)
        self.headers = Headers(headers)


class HTTP:
    def __init__(self, response):
        self.response = response
        self.calls = 0
    def open(self, request, timeout):
        self.calls += 1
        return self.response


class BootstrapTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        self.network = patch.object(socket, "create_connection", side_effect=AssertionError("network forbidden"))
        self.network.start()
    def tearDown(self):
        self.network.stop()
        self.temp.cleanup()

    def archive(self, files=None):
        files = files or {"app/run.py": b"# no execution\n", "device_transport/__init__.py": b""}
        manifest = {"files": {name: hashlib.sha256(blob).hexdigest() for name, blob in files.items()}}
        payload = io.BytesIO()
        with zipfile.ZipFile(payload, "w") as z:
            for name, blob in files.items():
                z.writestr(name, blob)
            z.writestr("manifest.json", json.dumps(manifest))
        path = self.root / "input.zip"
        path.write_bytes(payload.getvalue())
        return path

    def test_immutable_url_and_no_foreign_sources(self):
        self.assertEqual(b.raw_url(URL), URL)
        for url in (URL.replace("https:", "http:"), URL.replace("a"*40, "main"),
                    URL.replace("raw.githubusercontent.com", "evil.test"),
                    URL+"?token=secret", URL.replace("/payload/", "/../")):
            with self.assertRaises(b.BootstrapError):
                b.raw_url(url)

    def test_single_download_digest_and_verified_cache(self):
        data = b"safe package"
        sha = hashlib.sha256(data).hexdigest()
        http = HTTP(Response(data, **{"Content-Length": str(len(data))}))
        target = self.root / "payload.zip"
        with patch.object(b, "line"), patch("builtins.print"):
            b.download(URL, target, sha, 1024, "Package", http=http)
            b.download(URL, target, sha, 1024, "Package", http=http)
        self.assertEqual(http.calls, 1)
        self.assertEqual(target.read_bytes(), data)
        self.assertEqual(stat.S_IMODE(target.stat().st_mode), 0o600)

    def test_download_digest_mismatch_removes_partial_and_no_retry(self):
        http = HTTP(Response(b"wrong"))
        target = self.root / "bad.zip"
        with patch.object(b, "line"), self.assertRaises(b.BootstrapError):
            b.download(URL, target, "0"*64, 32, "Package", http=http)
        self.assertEqual(http.calls, 1)
        self.assertFalse(target.exists())
        self.assertFalse(list(self.root.glob(".download-*")))

    def test_deadline_abort_no_retry(self):
        http = HTTP(Response(b"whatever"))
        ticks = iter([0, 181])
        with patch.object(b, "line"), self.assertRaises(b.BootstrapError):
            b.download(URL, self.root/"bad.zip", "0"*64, 32, "Package", http=http, clock=lambda: next(ticks))
        self.assertEqual(http.calls, 1)
        self.assertFalse(list(self.root.glob(".download-*")))

    def test_size_rejected_before_payload_read(self):
        http = HTTP(Response(b"whatever", **{"Content-Length": "999999"}))
        with self.assertRaises(b.BootstrapError):
            b.download(URL, self.root/"bad.zip", "0"*64, 32, "Package", http=http)
        self.assertEqual(http.calls, 1)

    def test_verified_package_before_import(self):
        path = b.extract(self.archive(), self.root / "runtime")
        self.assertEqual((path / "app/run.py").read_bytes(), b"# no execution\n")
        self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o700)
        b.verify_manifest(path)
        (path / "app/run.py").write_bytes(b"tampered")
        with self.assertRaises(b.BootstrapError):
            b.verify_manifest(path)

    def test_zip_traversal_and_symlink_rejected(self):
        for name, symlink in (("../escape", False), ("evil", True), ("/absolute", False)):
            archive = self.root/"bad.zip"
            with zipfile.ZipFile(archive, "w") as z:
                info = zipfile.ZipInfo(name)
                if symlink:
                    info.create_system = 3
                    info.external_attr = (stat.S_IFLNK | 0o777) << 16
                z.writestr(info, "outside")
            with self.assertRaises(b.BootstrapError):
                b.extract(archive, self.root/"runtime")
        self.assertFalse((self.root/"escape").exists())

    def test_casefold_duplicates_rejected(self):
        archive = self.root/"bad.zip"
        with zipfile.ZipFile(archive, "w") as z:
            z.writestr("A.py", "a")
            z.writestr("a.py", "b")
        with self.assertRaises(b.BootstrapError):
            b.extract(archive, self.root/"runtime")

    def test_unlisted_file_and_symlink_runtime_rejected(self):
        path = b.extract(self.archive(), self.root/"runtime")
        (path/"unexpected.py").write_text("bad")
        with self.assertRaises(b.BootstrapError):
            b.verify_manifest(path)
        (path/"unexpected.py").unlink()
        (path/"linked").symlink_to(self.root)
        with self.assertRaises(b.BootstrapError):
            b.verify_manifest(path)
        b.safe_remove_tree(path)
        self.assertTrue(self.root.exists())

    def test_private_directory_and_exclusive_attempt(self):
        private = b.private_dir(self.root/"state")
        marker = private/"attempt"
        b.private_create(marker, b"consumed")
        with self.assertRaises(FileExistsError):
            b.private_create(marker, b"retry")
        self.assertEqual(marker.read_bytes(), b"consumed")
        alias = self.root/"alias"
        alias.symlink_to(private, target_is_directory=True)
        with self.assertRaises(b.BootstrapError):
            b.private_dir(alias/"child")

    def test_descriptor_authenticated_and_strict(self):
        release = {"schema": 1, "source_commit": "a"*40, "package_url": URL,
                   "package_sha256": "1"*64, "ipa_url": URL, "ipa_sha256": "2"*64}
        blob = json.dumps(release).encode()
        path = self.root/"release.json"
        path.write_bytes(blob)
        self.assertEqual(b.load_release(path, hashlib.sha256(blob).hexdigest()), release)
        with self.assertRaises(b.BootstrapError):
            b.load_release(path, "0"*64)

    def test_prepare_default_has_no_action(self):
        args = b.parse_args(["--release", "x", "--release-sha256", "1"*64])
        self.assertFalse(args.pair)
        self.assertFalse(args.install)
        self.assertIsNone(args.attempt_id)

    def test_report_uses_fixed_schema_never_raw_exception(self):
        with patch.object(b, "opener") as op:
            def post(request, timeout):
                payload = json.loads(request.data)
                self.assertEqual(set(payload), {"installer_commit", "stage", "substage", "local_class"})
                reply = {"accepted": True, "eventId": "ins_"+hashlib.sha256(request.data).hexdigest(), "replayed": False}
                response = Response(json.dumps(reply).encode(), **{"Content-Type": "application/json"})
                response.status = 202
                return response
            op.return_value.open.side_effect = post
            self.assertTrue(b.report_bootstrap("a"*40))
            self.assertEqual(op.return_value.open.call_count, 1)

    def test_reproducible_package_and_manifest(self):
        source = self.root/"src"
        for name, blob in {"app/run.py": b"# python\n", "device_transport/__init__.py": b"",
                           "device_transport/LICENSE.BariStore": b"MIT"}.items():
            path = source/name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(blob)
        a, c = self.root/"one.zip", self.root/"two.zip"
        builder.build(a, source)
        builder.build(c, source)
        self.assertEqual(a.read_bytes(), c.read_bytes())
        extracted = b.extract(a, self.root/"runtime")
        b.verify_manifest(extracted)


if __name__ == "__main__":
    unittest.main()
