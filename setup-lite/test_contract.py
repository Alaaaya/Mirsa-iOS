#!/usr/bin/env python3
"""Offline package-isolation and size-reporter regression tests."""
import importlib.util
import json
import plistlib
import subprocess
import tempfile
import unittest
import zipfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
spec = importlib.util.spec_from_file_location("size_report", HERE / "size_report.py")
size_report = importlib.util.module_from_spec(spec)
spec.loader.exec_module(size_report)


class ContractTests(unittest.TestCase):
    def fixture(self, path, bundle="com.alaa.mirsa.lite", extra=None):
        with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED) as z:
            root = "Payload/MirsaSetupLite.app/"
            z.writestr(root + "Info.plist", plistlib.dumps({
                "CFBundleIdentifier": bundle,
                "CFBundleExecutable": "MirsaSetupLite",
            }))
            z.writestr(root + "MirsaSetupLite", b"test-only-not-MachO")
            for name, data in (extra or {}).items():
                z.writestr(root + name, data)

    def test_size_report_actual_not_estimate(self):
        with tempfile.TemporaryDirectory() as directory:
            p = Path(directory) / "Lite.ipa"
            self.fixture(p)
            r = size_report.analyze(p)
            self.assertEqual(r["bytes"], p.stat().st_size)
            self.assertEqual(r["payload"]["executable"]["files"], 1)
            self.assertTrue(r["meets_5mb_target"])
            self.assertEqual(len(r["sha256"]), 64)
            self.assertEqual(
                sum(v["compressed_bytes"] for v in r["payload"].values())
                + r["zip_metadata_bytes"], r["bytes"])

    def test_full_setup_cannot_be_reported_as_lite(self):
        with tempfile.TemporaryDirectory() as directory:
            p = Path(directory) / "Setup.ipa"
            self.fixture(p, bundle="com.alaa.mirsa.setup")
            with self.assertRaises(ValueError):
                size_report.analyze(p)

    def test_accidental_mirsa_features_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            p = Path(directory) / "Lite.ipa"
            self.fixture(p, extra={"PlugIns/Widget.appex/Info.plist": b"no"})
            with self.assertRaises(ValueError):
                size_report.analyze(p)

    def test_separate_target(self):
        spec = (HERE / "project.yml").read_text()
        self.assertIn("com.alaa.mirsa.lite", spec)
        self.assertNotIn("path: ios-app", spec)
        self.assertNotIn("packages:", spec)
        self.assertNotIn("MirsaLiveActivity", spec)

    def test_no_file_sharing_or_audio_background(self):
        info = plistlib.loads((HERE / "Info.plist").read_bytes())
        self.assertFalse(info.get("UIFileSharingEnabled", False))
        self.assertFalse(info.get("LSSupportsOpeningDocumentsInPlace", False))
        self.assertNotIn("audio", info.get("UIBackgroundModes", []))

    def test_readonly_ci_no_release(self):
        workflow = (ROOT / ".github/workflows/setup-lite-test.yml").read_text()
        self.assertIn("contents: read", workflow)
        self.assertNotIn("contents: write", workflow)
        self.assertNotIn("gh release", workflow)
        self.assertNotIn("secrets.", workflow)
        self.assertIn("cargo test", workflow)
        self.assertIn("build-test.sh", workflow)

    def test_native_reductions(self):
        cargo = (ROOT / "rust-lite/Cargo.toml").read_text()
        self.assertIn('opt-level = "z"', cargo)
        self.assertIn('lto = "fat"', cargo)
        self.assertIn('panic = "abort"', cargo)
        self.assertIn('codegen-units = 1', cargo)
        self.assertNotIn('features = ["full"]', cargo)

    def test_only_one_official_icon(self):
        contents = json.loads((HERE / "Assets.xcassets/AppIcon.appiconset/Contents.json").read_text())
        files = [item["filename"] for item in contents["images"] if "filename" in item]
        self.assertEqual(files, ["AppIcon.png"])
        self.assertEqual(
            (HERE / "Assets.xcassets/AppIcon.appiconset/AppIcon.png").read_bytes(),
            (ROOT / "ios-app/Assets.xcassets/AppIcon.appiconset/AppIcon.png").read_bytes())


if __name__ == "__main__":
    unittest.main()
