"""Bootstrap security tests. All HTTP calls are synthetic and network is blocked."""
import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import socket
import stat
import types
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

    def pair_flow(self, attempt=None, pair_error=None, install=False):
        docs = self.root / "Documents"
        docs.mkdir(exist_ok=True)
        release = {"source_commit": "a"*40, "package_url": URL,
                   "package_sha256": "1"*64, "ipa_url": URL, "ipa_sha256": "2"*64}
        adapter = types.ModuleType("device_transport")
        def pair(*args, **kwargs):
            marker = docs / ".mirsa-ashell-port/attempts" / (attempt + ".bootstrap")
            self.assertTrue(marker.is_file())
            self.assertEqual(stat.S_IMODE(marker.stat().st_mode), 0o600)
            if pair_error:
                raise pair_error
        adapter.pair = unittest.mock.Mock(side_effect=pair)
        def extracted(*args):
            runtime = self.root / "synthetic-code"
            runtime.mkdir(exist_ok=True)
            return runtime
        argv = ["--release", "x", "--release-sha256", "1"*64,
                "--install" if install else "--pair"]
        if attempt is not None:
            argv.extend(["--attempt-id", attempt])
        with patch.object(b, "load_release", return_value=release),              patch.dict(os.environ, {"TERM_PROGRAM": "a-Shell"}),              patch.object(b, "dependency_check"), patch.object(Path, "home", return_value=self.root),              patch.object(b, "download", return_value=self.root/"mock.zip") as download,              patch.object(b, "extract", side_effect=extracted),              patch.dict(b.sys.modules, {"device_transport": adapter}),              patch.object(b, "report_bootstrap", return_value=False), patch.object(b, "line") as output,              patch.object(b.sys, "path", list(b.sys.path)), patch.object(b.sys, "dont_write_bytecode"):
            result = b.main(argv)
        return result, adapter.pair, download, output

    def test_pair_requires_explicit_valid_attempt_before_download_or_connection(self):
        for attempt in (None, "", "../escape", "x"*97):
            result, pair, download, _ = self.pair_flow(attempt)
            self.assertEqual(result, 1)
            pair.assert_not_called()
            download.assert_not_called()
        self.assertFalse((self.root/"Documents/.mirsa-ashell-port/attempts").exists())

    def test_pair_consumes_grant_before_connection_and_rejects_replay(self):
        result, pair, download, output = self.pair_flow("test-pair-approved")
        self.assertEqual(result, 0)
        pair.assert_called_once()
        self.assertEqual(download.call_count, 1)
        self.assertNotIn("test-pair-approved", str(output.call_args_list))
        result, pair, download, _ = self.pair_flow("test-pair-approved")
        self.assertEqual(result, 1)
        pair.assert_not_called()
        download.assert_not_called()
        result, pair, download, _ = self.pair_flow("test-pair-approved", install=True)
        self.assertEqual(result, 1)
        pair.assert_not_called()
        download.assert_not_called()

    def test_failed_or_cancelled_pair_consumes_grant_without_retry(self):
        for name, failure, status in (("test-failed-pair", ConnectionError(), 1),
                                      ("test-cancelled-pair", KeyboardInterrupt(), 130)):
            result, pair, _, _ = self.pair_flow(name, pair_error=failure)
            self.assertEqual(result, status)
            pair.assert_called_once()
            result, pair, download, _ = self.pair_flow(name)
            self.assertEqual(result, 1)
            pair.assert_not_called()
            download.assert_not_called()

    def test_prepare_rejects_device_attempt_token(self):
        result, pair, download, _ = self.pair_flow("test-prepare")
        self.assertEqual(result, 0)
        with patch.object(b, "load_release", return_value={"source_commit": "a"*40}),              patch.dict(os.environ, {"TERM_PROGRAM": "a-Shell"}), patch.object(b, "dependency_check"),              patch.object(b, "download") as download, patch.object(b, "report_bootstrap"), patch.object(b, "line"):
            self.assertEqual(b.main(["--release", "x", "--release-sha256", "1"*64,
                                     "--prepare", "--attempt-id", "test-prepare"]), 1)
            download.assert_not_called()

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
                           "device_transport/LICENSE.BariStore": b"MIT",
                           "app/vendor/six.py": b"# offline fixture\n", "app/vendor/six-LICENSE": b"MIT"}.items():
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
