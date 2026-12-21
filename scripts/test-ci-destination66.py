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


EFFECTIVE = [{"target": "Mirsa", "settings": {
    "ARCHS": "x86_64", "VALID_ARCHS": "arm64 x86_64", "EXCLUDED_ARCHS": "",
    "PLATFORM_NAME": "iphonesimulator", "SUPPORTED_PLATFORMS": "iphoneos iphonesimulator",
    "IPHONEOS_DEPLOYMENT_TARGET": "18.0"}}]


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
            return TEXT
        with tempfile.TemporaryDirectory() as tmp, patch.object(target, "capture", capture), patch.object(target, "actual_settings", return_value=EFFECTIVE):
            proof = target.inspect_profile(Path(tmp), target.BUILD_SETTINGS, INVENTORY, None)
            self.assertEqual(proof["device"], DEVICE)
            self.assertTrue((Path(tmp) / "profile-evidence.json").is_file())
        self.assertEqual(len(calls), 2)
        for args, seconds in calls:
            self.assertEqual(args[-3:], target.BUILD_SETTINGS)
            self.assertIn("-showdestinations", args)
            self.assertEqual(seconds, 300)

    def test_retain_reboots_and_waits_for_same_udid_without_erase(self):
        with tempfile.TemporaryDirectory() as tmp:
            settings = Path(tmp) / "original.json"
            settings.write_text(json.dumps({"device": DEVICE, "settings": target.BUILD_SETTINGS}))
            with patch.object(sys, "argv", ["ci_destination66.py", "retain", tmp, DEVICE, "--settings-file", str(settings)]), patch.object(target, "verify", return_value=DEVICE) as verify, patch.object(target.ci_simulator66, "command") as boot, patch.object(target.ci_simulator66, "wait_ready") as ready:
                target.main()
                self.assertEqual(boot.call_args.args[1], ["xcrun", "simctl", "boot", DEVICE])
                verify.assert_called_once_with(Path(tmp), DEVICE, target.BUILD_SETTINGS)
                ready.assert_called_once_with(DEVICE, "retained")

    def test_both_actual_test_calls_keep_all_assertions_and_eligibility(self):
        import hashlib
        # Exact pre-fix test invocations, independent of shallow CI Git history.
        expected = {'Mirsa': '3224b8aba4292392377842e9037964a5622fc6fff398d88c2830f330242f230c', 'MirsaUI': '35d721943ac85e17077cd184e5e71040b5659a44e89b7f17c8ea490abe045759'}
        new = (ROOT / ".github/workflows/final-bundle25.yml").read_text()
        for scheme in target.SCHEMES:
            prefix = "          xcodebuild -project Mirsa.xcodeproj -scheme " + scheme + " "
            after = next(l for l in new.splitlines() if l.startswith(prefix))
            normalized = after.replace(' "${SIMULATOR_SETTINGS[@]}"', "")
            self.assertEqual(hashlib.sha256(normalized.encode()).hexdigest(), expected[scheme])
            pos = new.index(after)
            self.assertIn("ci_destination66.py retain", new[:pos].splitlines()[-1])
        self.assertEqual(hashlib.sha256((ROOT / "project.yml").read_bytes()).hexdigest(), '5aa5080c2a3cd7e8935844c27d84da9e9a662fdbd0c010bf92a0b46f21c51ec3')

    def test_effective_arch_platform_and_runtime_fail_closed(self):
        for key, value in [
            ("ARCHS", "arm64"), ("EXCLUDED_ARCHS", "x86_64"),
            ("VALID_ARCHS", "arm64"), ("PLATFORM_NAME", "iphoneos"),
            ("SUPPORTED_PLATFORMS", "iphoneos"), ("IPHONEOS_DEPLOYMENT_TARGET", "27.0"),
            ("IPHONEOS_DEPLOYMENT_TARGET", ""), ("IPHONEOS_DEPLOYMENT_TARGET", "bad"),
        ]:
            values = copy.deepcopy(EFFECTIVE)
            values[0]["settings"][key] = value
            with self.assertRaises(ValueError, msg=key):
                target.settings_allow(values, "26.5")
        target.settings_allow(EFFECTIVE, "26.5")
        values = copy.deepcopy(EFFECTIVE)
        values[0]["settings"]["IPHONEOS_DEPLOYMENT_TARGET"] = "26.5.0"
        target.settings_allow(values, "26.5")

    def test_every_test_and_extension_target_must_be_eligible(self):
        for name in ["MirsaLiveActivity", "MirsaTests", "MirsaUITests"]:
            values = copy.deepcopy(EFFECTIVE)
            bad = copy.deepcopy(values[0])
            bad["target"] = name
            bad["settings"]["EXCLUDED_ARCHS"] = "x86_64"
            with self.assertRaises(ValueError):
                target.settings_allow(values + [bad], "26.5")

    def test_effective_settings_never_persist_inherited_secret(self):
        def run(args, **kwargs):
            self.assertIn("-showBuildSettings", args)
            values = [{"target": "Mirsa", "buildSettings": {
                **EFFECTIVE[0]["settings"], "TEST_RUNNER_PRIVATE_TOKEN": "private-test-sentinel"}}]
            kwargs["stdout"].write(json.dumps(values).encode())
            return type("Result", (), {"returncode": 0})()
        with tempfile.TemporaryDirectory() as tmp, patch.object(target.ci_process66, "bounded_run", side_effect=run):
            values = target.actual_settings(Path(tmp), "Mirsa", target.BUILD_SETTINGS)
            self.assertEqual(values, EFFECTIVE)
            self.assertNotIn("private-test-sentinel", (Path(tmp) / "Mirsa-effective-settings.json").read_text())

    def test_error_diagnostics_redact_environment_secrets(self):
        import os
        def run(args, **kwargs):
            kwargs["stdout"].write(b"xcodebuild: error: Cannot use private-test-sentinel")
            kwargs["stderr"].write(b"runtime unavailable private-test-sentinel")
            return type("Result", (), {"returncode": 70})()
        with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, {"TEST_RUNNER_CI_SECRET": "private-test-sentinel"}), patch.object(target.ci_process66, "bounded_run", side_effect=run):
            with self.assertRaises(RuntimeError):
                target.actual_settings(Path(tmp), "Mirsa", target.BUILD_SETTINGS)
            for path in Path(tmp).iterdir():
                self.assertNotIn("private-test-sentinel", path.read_text())
            self.assertIn("Cannot use [redacted]", (Path(tmp) / "Mirsa-settings-error.log").read_text())

    def test_show_settings_failure_or_missing_target_denied(self):
        def run(args, **kwargs):
            kwargs["stdout"].write(b'[{"target":"Other","buildSettings":{}}]')
            return type("Result", (), {"returncode": 0})()
        with tempfile.TemporaryDirectory() as tmp, patch.object(target.ci_process66, "bounded_run", side_effect=run):
            with self.assertRaises(RuntimeError):
                target.actual_settings(Path(tmp), "Mirsa", target.BUILD_SETTINGS)

    def capture_inventory(self, out, name, args, seconds):
        return json.dumps(INVENTORY) if name == "simctl-inventory" else "toolchain evidence"

    def profile_proof(self, settings):
        return {"device": DEVICE, "runtime": RUNTIME, "runtimeVersion": "26.5",
                "arch": "x86_64", "settings": settings,
                "schemes": self.schemes, "effectiveSettings": {s: EFFECTIVE for s in target.SCHEMES}}

    def test_selection_requires_real_profile_and_reproduced_exclusion_evidence(self):
        calls = []
        def inspect(out, settings, inventory, preferred):
            calls.append(settings)
            out.mkdir(parents=True, exist_ok=True)
            if settings == target.BUILD_SETTINGS:
                old = copy.deepcopy(EFFECTIVE)
                old[0]["settings"]["EXCLUDED_ARCHS"] = "x86_64"
                (out / "profile-evidence.json").write_text(json.dumps({
                    "effectiveSettings": {s: old for s in target.SCHEMES}}))
                raise RuntimeError("No common real destination")
            return self.profile_proof(settings)
        with tempfile.TemporaryDirectory() as tmp, patch.object(target, "capture", side_effect=self.capture_inventory), patch.object(target, "inspect_profile", side_effect=inspect):
            self.assertEqual(target.verify(Path(tmp)), DEVICE)
            diagnosis = json.loads((Path(tmp) / "diagnosis.json").read_text())
            selection = json.loads((Path(tmp) / "selected.json").read_text())
            self.assertTrue(diagnosis["rootCauseEstablished"])
            self.assertTrue(diagnosis["failedCommandReproduced"])
            self.assertEqual(selection["profile"], "qualified-exclusion")
            self.assertEqual(selection["settings"], target.PROFILES["qualified-exclusion"])
            self.assertEqual(calls.count(target.BUILD_SETTINGS), 2)

    def test_no_root_claim_from_transient_or_unexplained_placeholder_failure(self):
        for transient in [False, True]:
            count = 0
            def inspect(out, settings, inventory, preferred):
                nonlocal count
                out.mkdir(parents=True, exist_ok=True)
                if settings == target.BUILD_SETTINGS:
                    count += 1
                    if count == 1 or not transient:
                        (out / "profile-evidence.json").write_text(json.dumps({
                            "effectiveSettings": {s: EFFECTIVE for s in target.SCHEMES}}))
                        raise RuntimeError("No common real destination")
                return self.profile_proof(settings)
            with tempfile.TemporaryDirectory() as tmp, patch.object(target, "capture", side_effect=self.capture_inventory), patch.object(target, "inspect_profile", side_effect=inspect):
                target.verify(Path(tmp))
                diagnosis = json.loads((Path(tmp) / "diagnosis.json").read_text())
                self.assertFalse(diagnosis["rootCauseEstablished"])
                self.assertEqual(diagnosis["failedCommandReproduced"], not transient)

    def test_all_unusable_profiles_leave_diagnosis_but_no_selection(self):
        import subprocess
        for error in [RuntimeError("only placeholders"), subprocess.TimeoutExpired(["xcodebuild"], 300)]:
            with tempfile.TemporaryDirectory() as tmp, patch.object(target, "capture", side_effect=self.capture_inventory), patch.object(target, "inspect_profile", side_effect=error):
                with self.assertRaises(RuntimeError):
                    target.verify(Path(tmp))
                diagnosis = json.loads((Path(tmp) / "diagnosis.json").read_text())
                self.assertEqual(len(diagnosis["profiles"]), len(target.PROFILES))
                self.assertFalse(diagnosis["rootCauseEstablished"])
                self.assertFalse((Path(tmp) / "selected.json").exists())

    def test_retention_never_switches_profile_or_accepts_unrecognized_flags(self):
        settings = target.PROFILES["explicit-simulator-sdk"]
        with tempfile.TemporaryDirectory() as tmp, patch.object(target, "capture", side_effect=self.capture_inventory), patch.object(target, "inspect_profile", return_value=self.profile_proof(settings)) as inspect:
            target.verify(Path(tmp), DEVICE, settings)
            inspect.assert_called_once()
            self.assertEqual(inspect.call_args.args[1], settings)
            self.assertEqual(inspect.call_args.args[3], DEVICE)
        with tempfile.TemporaryDirectory() as tmp, patch.object(target, "capture", side_effect=self.capture_inventory):
            with self.assertRaises(ValueError):
                target.verify(Path(tmp), DEVICE, ["CODE_SIGNING_ALLOWED=NO"])

    def test_workflow_uses_exact_selected_array_without_eval_for_both_tests(self):
        workflow = (ROOT / ".github/workflows/final-bundle25.yml").read_text()
        self.assertEqual(workflow.count('test "${SIMULATOR_SETTINGS[@]}" CODE_SIGNING_ALLOWED=YES'), 2)
        self.assertIn('done < build/destination-initial/settings.args', workflow)
        self.assertEqual(workflow.count('--settings-file build/destination-initial/selected.json'), 2)
        self.assertNotIn('eval ', workflow[workflow.index("SIMULATOR_SETTINGS=()"):workflow.index("CONTAINER=$(python3 scripts/ci_process66.py 90")])


if __name__ == "__main__":
    unittest.main(buffer=True)
