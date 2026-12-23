#!/usr/bin/env python3
"""Linux-safe regression checks for the real simulator gate, not a simulator substitute."""
import importlib.util
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

SCRIPT = Path(__file__).resolve().parents[1] / "test-container-tweaks68.py"
SPEC = importlib.util.spec_from_file_location("tweaks68_runner", SCRIPT)
runner = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(runner)
IOS = "com.apple.CoreSimulator.SimRuntime.iOS-26-4"


def inventory():
    return {
        "runtimes": [
            {"identifier": IOS, "version": "26.4", "isAvailable": True},
            {"identifier": IOS + "-old", "version": "18.5", "isAvailable": True},
            {"identifier": IOS + "-missing", "version": "99.0", "isAvailable": False},
        ],
        "devices": {
            IOS: [{"name": "iPhone 17 Pro", "udid": "phone", "state": "Shutdown", "isAvailable": True}],
            IOS + "-old": [{"name": "iPhone 16", "udid": "old", "state": "Booted", "isAvailable": True}],
            IOS + "-missing": [{"name": "iPhone Future", "udid": "missing", "isAvailable": True}],
        },
    }


def summary(count=9):
    return {"result": "Passed", "totalTestCount": count, "passedTests": count,
            "failedTests": 0, "skippedTests": 0, "expectedFailures": 0}


class RunnerTests(unittest.TestCase):
    def test_all_existing_cases_and_exact_production_source(self):
        names = runner.test_names()
        self.assertEqual(len(names), 12)
        target = runner.project_spec()["targets"][runner.TARGET]
        self.assertEqual(target["sources"], [{"path": str(runner.MODEL)}, {"path": str(runner.TESTS)}])
        self.assertEqual(target["type"], "bundle.unit-test")
        self.assertEqual(target["platform"], "iOS")
        self.assertEqual(target["settings"]["base"]["TEST_HOST"], "")
        self.assertNotIn("dependencies", target)

    def test_scheme_does_not_filter_or_skip_cases(self):
        scheme = runner.project_spec()["schemes"][runner.TARGET]
        self.assertEqual(scheme["test"], {"config": "Debug", "targets": [runner.TARGET]})

    def test_newest_installed_available_ios_wins(self):
        self.assertEqual(runner.simulator(inventory())["udid"], "phone")

    def test_booted_device_preferred_within_runtime(self):
        data = inventory()
        data["devices"][IOS].append({"name": "iPhone SE", "udid": "booted",
                                     "state": "Booted", "isAvailable": True})
        self.assertEqual(runner.simulator(data)["udid"], "booted")

    def test_unavailable_phone_and_ipad_not_selected(self):
        data = inventory()
        data["devices"][IOS][0]["isAvailable"] = False
        data["devices"][IOS].append({"name": "iPad Pro", "udid": "pad", "isAvailable": True})
        self.assertEqual(runner.simulator(data)["udid"], "old")

    def test_non_ios_runtime_not_selected(self):
        data = inventory()
        other = "com.apple.CoreSimulator.SimRuntime.visionOS-99-0"
        data["runtimes"].append({"identifier": other, "version": "99.0", "isAvailable": True})
        data["devices"][other] = [{"name": "iPhone Fake", "udid": "wrong", "isAvailable": True}]
        self.assertEqual(runner.simulator(data)["udid"], "phone")

    def test_missing_simulator_is_error_not_skip(self):
        data = inventory()
        data["devices"] = {}
        with self.assertRaisesRegex(RuntimeError, "cannot be skipped"):
            runner.simulator(data)

    def test_exact_complete_summary_passes(self):
        self.assertEqual(runner.verify_summary(summary(), 9)["passedTests"], 9)

    def test_missing_failed_skipped_expected_failure_or_zero_cases_rejected(self):
        changes = [{"totalTestCount": 0, "passedTests": 0}, {"totalTestCount": 8},
                   {"passedTests": 8}, {"failedTests": 1}, {"skippedTests": 1},
                   {"expectedFailures": 1}, {"result": "Failed"}, {"result": "Unknown"}]
        for change in changes:
            with self.subTest(change=change), self.assertRaises(RuntimeError):
                runner.verify_summary({**summary(), **change}, 9)
        with self.assertRaises(RuntimeError):
            runner.verify_summary({}, 9)

    def test_real_simulator_command_sdk_destination_logs_and_counts(self):
        for state in ("Shutdown", "Booted"):
            with self.subTest(state=state), tempfile.TemporaryDirectory() as temp:
                data = inventory()
                data["devices"][IOS][0]["state"] = state
                calls = []
                def record(command, directory, name, env):
                    calls.append(command)
                    self.assertNotIn("SDKROOT", env)
                    self.assertNotIn("IPHONEOS_DEPLOYMENT_TARGET", env)
                with patch.object(runner, "ROOT", Path(temp)), \
                     patch.dict(os.environ, {"SDKROOT": "/device/sdk", "IPHONEOS_DEPLOYMENT_TARGET": "26.4"}), \
                     patch.object(runner, "logged", side_effect=record), \
                     patch.object(runner.subprocess, "check_output",
                                  side_effect=[json.dumps(data), json.dumps(summary(len(runner.test_names())))]):
                    runner.run_simulator(runner.test_names())
                command = next(c for c in calls if c[0] == "xcodebuild")
                self.assertEqual(command[1], "test")
                self.assertEqual(command[command.index("-sdk") + 1], "iphonesimulator")
                self.assertEqual(command[command.index("-destination") + 1], "platform=iOS Simulator,id=phone")
                self.assertFalse(any("skip" in part or "only-testing" in part for part in command))
                self.assertFalse(any(c[0] == "swiftc" for c in calls))
                self.assertEqual(any(c[:3] == ["xcrun", "simctl", "boot"] for c in calls), state != "Booted")
                self.assertTrue(list(Path(temp).glob("build/xctest68/run-*/summary.json")))
                self.assertTrue(list(Path(temp).glob("build/xctest68/run-*/selection.json")))

    def test_test_command_failure_propagates(self):
        import subprocess
        with tempfile.TemporaryDirectory() as temp:
            with patch.object(runner, "ROOT", Path(temp)), \
                 patch.object(runner.subprocess, "check_output", return_value=json.dumps(inventory())), \
                 patch.object(runner, "logged", side_effect=subprocess.CalledProcessError(65, "xcodebuild")), \
                 self.assertRaises(subprocess.CalledProcessError):
                runner.run_simulator(runner.test_names())

    def test_logged_process_failure_is_not_success(self):
        import subprocess
        with tempfile.TemporaryDirectory() as temp:
            with self.assertRaises(subprocess.CalledProcessError):
                runner.logged(["python3", "-c", "print('fixture failure'); raise SystemExit(7)"],
                              Path(temp), "failure.log", os.environ.copy())
            self.assertIn("fixture failure", (Path(temp) / "failure.log").read_text())

    def test_jit_host_tools_pin_macos_sdk_not_ambient_device_sdk(self):
        jit = SCRIPT.with_name("test-jit-helper68.py")
        prefix = jit.read_text().split("with tempfile.TemporaryDirectory", 1)[0]
        namespace = {"__file__": str(jit)}
        with patch("platform.system", return_value="Darwin"), \
             patch("platform.machine", return_value="arm64"), \
             patch("subprocess.check_output", return_value="/Xcode/MacOSX.sdk\n"), \
             patch.dict(os.environ, {"SDKROOT": "/device/sdk", "IPHONEOS_DEPLOYMENT_TARGET": "26.4"}):
            exec(compile(prefix, str(jit), "exec"), namespace)
        self.assertEqual(namespace["SWIFTC"], ["xcrun", "--sdk", "macosx", "swiftc"])
        self.assertEqual(namespace["SWIFT_FLAGS"], ["-sdk", "/Xcode/MacOSX.sdk", "-target", "arm64-apple-macosx13.0"])
        self.assertEqual(namespace["CC"], ["xcrun", "--sdk", "macosx", "clang",
                                         "-isysroot", "/Xcode/MacOSX.sdk", "-target", "arm64-apple-macosx13.0"])
        self.assertNotIn("SDKROOT", namespace["HOST_ENV"])
        self.assertNotIn("IPHONEOS_DEPLOYMENT_TARGET", namespace["HOST_ENV"])


if __name__ == "__main__":
    unittest.main(verbosity=2)
