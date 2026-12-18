#!/usr/bin/env python3
"""Run preparation/receipt logic with a compiler substitute, not Apple compile proof."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("prepare", ROOT / "scripts/prepare-keyboard-fixture.py")
fixture = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fixture)


class Prepare(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        for name in fixture.SOURCES:
            path = self.root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(name)
        self.app = self.root / "build/Test.app"
        self.logs = self.root / "logs"
        self.calls = []

    def compile(self, command, **kwargs):
        self.calls.append(command)
        if "--seconds" in command:
            self.assertEqual(command[command.index("--seconds") + 1], "120")
            self.assertEqual(kwargs["timeout"], 130)
            self.assertIn("-Werror", command)
            self.assertIn("-ftime-report", command)
            (self.app / "KeyboardBarTests").write_bytes(b"native-substitute")
        else:
            self.assertEqual(command[:4], ["codesign", "--force", "--sign", "-"])
        return subprocess.CompletedProcess(command, 0)

    def prepare(self):
        with patch.object(fixture.subprocess, "run", side_effect=self.compile):
            fixture.prepare(self.root, self.app, self.logs, "/SDK", "arm64")

    def test_same_inputs_and_outputs_pass(self):
        self.prepare()
        fixture.verify(self.root, self.app, "/SDK", "arm64")
        self.assertEqual(len(self.calls), 2)
        self.assertTrue(self.app.with_suffix(".inputs.json").is_file())
        self.assertFalse((self.app / "fixture-inputs.json").exists())

    def test_changed_source_sdk_arch_and_binary_fail_closed(self):
        self.prepare()
        for sdk, arch in [("/OTHER", "arm64"), ("/SDK", "x86_64")]:
            with self.assertRaises(ValueError):
                fixture.verify(self.root, self.app, sdk, arch)
        for path in [self.root / fixture.SOURCES[0], self.app / "KeyboardBarTests", self.app / "Info.plist"]:
            original = path.read_bytes()
            path.write_bytes(original + b"change")
            with self.assertRaises(ValueError):
                fixture.verify(self.root, self.app, "/SDK", "arm64")
            path.write_bytes(original)

    def test_failed_compile_invalidates_previous_receipt(self):
        self.prepare()
        with patch.object(fixture.subprocess, "run", side_effect=subprocess.CalledProcessError(124, ["clang"])):
            with self.assertRaises(subprocess.CalledProcessError):
                fixture.prepare(self.root, self.app, self.logs, "/SDK", "arm64")
        with self.assertRaises(ValueError):
            fixture.verify(self.root, self.app, "/SDK", "arm64")

    def test_failed_codesign_cannot_publish_receipt(self):
        def command(args, **kwargs):
            if args[0] == "codesign":
                raise subprocess.CalledProcessError(1, args)
            return self.compile(args, **kwargs)
        with patch.object(fixture.subprocess, "run", side_effect=command):
            with self.assertRaises(subprocess.CalledProcessError):
                fixture.prepare(self.root, self.app, self.logs, "/SDK", "arm64")
        with self.assertRaises(ValueError):
            fixture.verify(self.root, self.app, "/SDK", "arm64")

    def test_change_during_compile_cannot_publish_receipt(self):
        def command(args, **kwargs):
            result = self.compile(args, **kwargs)
            (self.root / fixture.SOURCES[0]).write_text("changed-during-compile")
            return result
        with patch.object(fixture.subprocess, "run", side_effect=command):
            with self.assertRaises(ValueError):
                fixture.prepare(self.root, self.app, self.logs, "/SDK", "arm64")
        with self.assertRaises(ValueError):
            fixture.verify(self.root, self.app, "/SDK", "arm64")

    def test_workflow_prepares_before_boot_and_checks_prebuilt(self):
        workflow = (ROOT / ".github/workflows/final-bundle25.yml").read_text()
        start = workflow.index("Execute inspector and keyboard UIKit fixtures")
        section = workflow[start:workflow.index("- uses: actions/upload-artifact", start)]
        self.assertLess(section.index("prepare-keyboard-fixture.py"), section.index("simctl boot "))
        self.assertIn('MIRSA_KEYBOARD_PREBUILT_APP="$PWD/build/keyboard-fixture/KeyboardBarTests.app"', section)
        script = (ROOT / "keyboard-bar/simulator-tests.sh").read_text()
        self.assertIn('--app "$APP" --verify-only', script)
        self.assertIn("checks',0) >= 117", script)


if __name__ == "__main__":
    unittest.main(verbosity=2)
