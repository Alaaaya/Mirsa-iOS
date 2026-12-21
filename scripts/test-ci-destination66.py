"""CI destination selection and lifecycle controls, independent of macOS hardware."""
import copy
import importlib.util
import json
from pathlib import Path
import re
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import ci_destination66 as target

DEVICE = "2D8D9F01-6CC7-4742-84BA-1765E18F126D"
OTHER = "3D8D9F01-6CC7-4742-84BA-1765E18F126D"
RUNTIME = "com.apple.CoreSimulator.SimRuntime.iOS-26-5"
TEXT = """Available destinations for the "Mirsa" scheme:
 { platform:iOS Simulator, arch:x86_64, id:2D8D9F01-6CC7-4742-84BA-1765E18F126D, OS:26.5, name:iPhone 17 Pro }
 { platform:iOS Simulator, id:dvtdevice-DVTiOSDeviceSimulatorPlaceholder-iphonesimulator:placeholder, name:Any iOS Simulator Device }
"""
INVENTORY = {"runtimes": [{"identifier": RUNTIME, "version": "26.5", "isAvailable": True, "supportedArchitectures": ["x86_64", "arm64"]}],
             "devices": {RUNTIME: [{"udid": DEVICE.lower(), "name": "iPhone 17 Pro", "state": "Booted", "isAvailable": True}]}}


class DestinationTests(unittest.TestCase):
    def setUp(self):
        self.inventory = copy.deepcopy(INVENTORY)
        self.schemes = {s: target.destinations(TEXT) for s in target.SCHEMES}

    def test_actual_x64_runtime_shared_by_both_schemes(self):
        self.assertEqual(target.supported(self.inventory, self.schemes), (DEVICE, RUNTIME))

    def test_placeholder_only_original_failure_denied(self):
        for s in target.SCHEMES:
            self.schemes[s] = target.destinations(TEXT.splitlines()[-1])
        with self.assertRaises(RuntimeError):
            target.supported(self.inventory, self.schemes)

    def test_arm_only_destination_denied(self):
        self.schemes["Mirsa"] = target.destinations(TEXT.replace("arch:x86_64", "arch:arm64"))
        with self.assertRaises(RuntimeError):
            target.supported(self.inventory, self.schemes)

    def test_runtime_unavailable_arch_or_old_version_denied(self):
        for key, value in [("isAvailable", False), ("supportedArchitectures", ["arm64"]), ("version", "18.5")]:
            inv = copy.deepcopy(self.inventory)
            inv["runtimes"][0][key] = value
            with self.assertRaises(RuntimeError):
                target.supported(inv, self.schemes)

    def test_scheme_runtime_mismatch_denied(self):
        self.schemes["MirsaUI"][DEVICE]["OS"] = "26.6"
        with self.assertRaises(RuntimeError):
            target.supported(self.inventory, self.schemes)

    def test_retain_never_switches_missing_device(self):
        with self.assertRaises(RuntimeError):
            target.supported(self.inventory, self.schemes, OTHER)

    def test_shutdown_device_is_retained_not_replaced(self):
        self.inventory["devices"][RUNTIME][0]["state"] = "Shutdown"
        self.assertEqual(target.supported(self.inventory, self.schemes, DEVICE.lower())[0], DEVICE)

    def test_real_destination_error_denied(self):
        self.assertEqual(target.destinations(TEXT.replace("OS:26.5", "error:runtime unavailable, OS:26.5")), {})

    def test_evidence_queries_apply_same_explicit_ci_arch_override(self):
        calls = []
        def capture(out, name, args, seconds):
            calls.append((args, seconds))
            return json.dumps(INVENTORY) if name == "simctl-inventory" else TEXT
        with tempfile.TemporaryDirectory() as tmp, patch.object(target, "capture", capture):
            self.assertEqual(target.verify(Path(tmp)), DEVICE)
            self.assertTrue((Path(tmp) / "selected.json").is_file())
        self.assertEqual(len(calls), 3)
        for args, seconds in calls[1:]:
            self.assertEqual(args[-3:], target.BUILD_SETTINGS)
            self.assertIn("-showdestinations", args)
            self.assertEqual(seconds, 300)

    def test_retain_reboots_and_waits_for_same_udid_without_erase(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(sys, "argv", ["ci_destination66.py", "retain", tmp, DEVICE]), patch.object(target, "verify", return_value=DEVICE), patch.object(target.ci_simulator66, "command") as boot, patch.object(target.ci_simulator66, "wait_ready") as ready:
            target.main()
            self.assertEqual(boot.call_args.args[1], ["xcrun", "simctl", "boot", DEVICE])
            ready.assert_called_once_with(DEVICE, "retained")

    def test_both_actual_test_calls_keep_all_assertions_and_eligibility(self):
        import hashlib
        # Exact pre-fix test invocations, independent of shallow CI Git history.
        expected = {'Mirsa': '3224b8aba4292392377842e9037964a5622fc6fff398d88c2830f330242f230c', 'MirsaUI': '35d721943ac85e17077cd184e5e71040b5659a44e89b7f17c8ea490abe045759'}
        new = (ROOT / ".github/workflows/final-bundle25.yml").read_text()
        for scheme in target.SCHEMES:
            prefix = "          xcodebuild -project Mirsa.xcodeproj -scheme " + scheme + " "
            after = next(l for l in new.splitlines() if l.startswith(prefix))
            normalized = after.replace(" ARCHS=x86_64 EXCLUDED_ARCHS= ONLY_ACTIVE_ARCH=YES", "")
            self.assertEqual(hashlib.sha256(normalized.encode()).hexdigest(), expected[scheme])
            pos = new.index(after)
            self.assertIn("ci_destination66.py retain", new[:pos].splitlines()[-1])
        self.assertEqual(hashlib.sha256((ROOT / "project.yml").read_bytes()).hexdigest(), '5aa5080c2a3cd7e8935844c27d84da9e9a662fdbd0c010bf92a0b46f21c51ec3')


if __name__ == "__main__":
    unittest.main()
