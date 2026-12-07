#!/usr/bin/env python3
"""Local safety tests; never boots a simulator or invokes native build tools."""
import hashlib
import importlib.util
import json
from pathlib import Path
import re
import sys
import tempfile
import time
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
def module(name, filename):
    spec = importlib.util.spec_from_file_location(name, ROOT / "scripts" / filename)
    result = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(result)
    return result
capture = module("capture", "sim-debug-capture.py")
driver = module("driver", "sim-debug-once.py")


class SafetyTests(unittest.TestCase):
    def recorded(self, code, seconds=0.3, maximum=4096):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "output.log"
            started = time.monotonic()
            reason = capture.record([sys.executable, "-c", code], path, seconds, maximum)
            return reason, path.read_text(), time.monotonic()-started, path.stat().st_size

    def test_deadline(self):
        reason, text, elapsed, size = self.recorded("import time;time.sleep(5)")
        self.assertEqual(reason, "deadline")
        self.assertLess(elapsed, 2)

    def test_output_cap(self):
        reason, text, elapsed, size = self.recorded("while True: print('x'*10000,flush=True)")
        self.assertEqual(reason, "output-limit")
        self.assertLess(size, 4600)

    def test_failure_exit_preserved(self):
        reason, text, elapsed, size = self.recorded("import sys;print('fixture failed');sys.exit(7)")
        self.assertEqual(reason, "complete")
        self.assertIn("exit=7", text)
        self.assertIn("fixture failed", text)

    def test_completed_command_never_signals_empty_group(self):
        with mock.patch.object(capture.os, "killpg", side_effect=PermissionError("Darwin empty group")) as kill:
            reason, text, elapsed, size = self.recorded("import sys;print('fixture failed');sys.exit(7)")
            self.assertEqual(reason, "complete")
            self.assertIn("exit=7", text)
            self.assertIn("cleanup=not-required", text)
            kill.assert_not_called()

    def test_orphan_pipe_is_bounded(self):
        reason, text, elapsed, size = self.recorded("import os,time;pid=os.fork();time.sleep(10) if pid==0 else None")
        self.assertEqual(reason, "deadline")
        self.assertLess(elapsed, 2)

    def test_missing_command(self):
        with tempfile.TemporaryDirectory() as directory:
            self.assertEqual(capture.record(["/nonexistent-command"],Path(directory)/"x",1), "unavailable")

    def test_exact_original_assertions_unchanged(self):
        source = (ROOT / "keyboard-bar/Tests.m").read_text()
        checks = []
        for match in re.finditer(r"\bCHECK\(", source):
            start = match.end()
            depth, index = 1, start
            while depth:
                if source[index] == "(":
                    depth += 1
                elif source[index] == ")":
                    depth -= 1
                index += 1
            checks.append(source[start:index-1])
        self.assertEqual(len(checks), 58)
        self.assertEqual(hashlib.sha256("\n".join(checks).encode()).hexdigest(),
                         "e0392f07634fb5424c2de53f023e319510b8b355e358ad9c3f6ce0f4fa36df42")
        shell = (ROOT / "keyboard-bar/simulator-tests.sh").read_text()
        self.assertIn("result.get('checks') == 117", shell)
        self.assertIn("shots == {'single','double'}", shell)
        self.assertIn("stat().st_size > 10000", shell)

    def test_artifact_budget_and_full_small_json(self):
        previous = driver.ROOT, driver.EVIDENCE, driver.RAW
        try:
            with tempfile.TemporaryDirectory() as directory:
                driver.ROOT = Path(directory)
                driver.EVIDENCE = Path(directory) / "sim-debug-evidence"
                driver.RAW = Path(directory) / "raw"
                driver.EVIDENCE.mkdir()
                driver.RAW.mkdir()
                progress = {"stage":"secure-enable-before","checks":21,"failures":[]}
                (driver.EVIDENCE/"KeyboardBarProgress.json").write_text(json.dumps(progress))
                for index in range(20):
                    (driver.EVIDENCE/("sample-%02d.log" % index)).write_bytes(b"e"*600000)
                (driver.RAW/"stderr.log").write_bytes(b"log"*300000)
                driver.pack()
                upload = Path(directory)/"sim-debug-upload"
                self.assertEqual(json.loads((upload/"KeyboardBarProgress.json").read_text()),progress)
                self.assertLessEqual(sum(p.stat().st_size for p in upload.rglob("*") if p.is_file()),8388608)
                self.assertTrue(all(p.stat().st_size <= 524288 for p in upload.rglob("*") if p.is_file()))
                self.assertTrue((upload/"upload-manifest.json").is_file())
        finally:
            driver.ROOT, driver.EVIDENCE, driver.RAW = previous

    def test_workflow_only_one_fixture_no_release(self):
        workflow = (ROOT/".github/workflows/final-bundle25.yml").read_text()
        self.assertEqual(workflow.count("run: python3 scripts/sim-debug-once.py\n"),1)
        self.assertIn("if: always()",workflow)
        for forbidden in ("xcodebuild","cargo ","live-edit/","release create","IPAEditor","exportArchive","test_build_only","push:"):
            self.assertNotIn(forbidden,workflow)
        self.assertIn("path: sim-debug-upload/",workflow)


if __name__ == "__main__":
    unittest.main()
