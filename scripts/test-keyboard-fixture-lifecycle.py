#!/usr/bin/env python3
"""Fixture regressions and actual host-runner protocol, not Apple runtime proof."""
import collections
import json
import pathlib
import re
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
SOURCE = (ROOT / "keyboard-bar/Tests.m").read_text()
SCRIPT = (ROOT / "keyboard-bar/simulator-tests.sh").read_text()
RUNNER = SCRIPT.split("<<'PYRESULT'\n", 1)[1].split("\nPYRESULT", 1)[0]
BASE = "9e9c5372097a51da46be26ee6a9a62d119d768aa"


class Lifecycle(unittest.TestCase):
    def test_every_existing_assertion_preserved(self):
        before = subprocess.check_output(
            ["git", "show", BASE + ":keyboard-bar/Tests.m"], cwd=ROOT, text=True
        )
        def checks(source):
            source = "\n".join(x for x in source.splitlines() if not x.startswith("#define CHECK"))
            return collections.Counter(re.findall(r"\bCHECK\((.*?)\);", source))
        self.assertFalse(checks(before) - checks(SOURCE))

    def test_background_is_followed_by_foreground_after_cleanup_checks(self):
        cleanup = SOURCE.index('CHECK(!timer.valid);CHECK([KBShared valueForKey:@"repeat"]==nil);')
        resume = SOURCE.index("if(i==3){[KBController foreground:nil];CHECK(!KBSuspended);}")
        next_session = SOURCE.index("[field resignFirstResponder];", cleanup)
        self.assertLess(cleanup, resume)
        self.assertLess(resume, next_session)
        self.assertIn("CHECK(field.isFirstResponder&&KBActiveField==field&&field.inputAccessoryView==KBShared);", SOURCE)
        self.assertIn("if(i+1<7){[field becomeFirstResponder];[KBController attach:field];}", SOURCE)

    def test_nonfinite_diagnostics_still_fail_geometry(self):
        self.assertIn("CHECK(isfinite(target));", SOURCE)
        self.assertIn("CHECK(isfinite(guideTop));", SOURCE)
        self.assertIn('CHECK(!CGRectIsNull(K)&&K.size.height>100&&K.origin.y<win.screen.bounds.size.height);', SOURCE)
        for name in ("target", "guideTop", "KBShared.flushShift",
                     "KBShared.safeAreaInsets.bottom", "win.safeAreaInsets.bottom"):
            self.assertIn("KBFixtureNumber(" + name + ")", SOURCE)
        self.assertIn("if(isfinite(value))return @(value);return NSNull.null;", SOURCE)
        self.assertIn("CHECK(KBFixtureNumber(INFINITY)==NSNull.null);", SOURCE)

    def test_exception_keeps_prior_failures_and_stage(self):
        self.assertIn("NSMutableArray *all=[failures mutableCopy]", SOURCE)
        self.assertIn('@"failures":all', SOURCE)
        self.assertIn('@"stage":fixtureStage?:@"startup"', SOURCE)
        self.assertIn('@"failureDetails":failureDetails?:@[]', SOURCE)

    def run_host(self, outcome):
        with tempfile.TemporaryDirectory() as tmp:
            out = pathlib.Path(tmp)
            docs = out / "Documents"
            docs.mkdir()
            result = docs / "KeyboardBarTests.json"
            (docs / "shot-single.ready").write_text("ready")
            calls = []

            def capture(command, **kwargs):
                if command[:4] != ["xcrun", "simctl", "io", "booted"]:
                    return subprocess.CompletedProcess(command, 0)
                name = pathlib.Path(command[-1]).stem.removeprefix("keyboard-")
                calls.append(name)
                self.assertTrue(kwargs["check"])
                self.assertEqual(kwargs["timeout"], 45)
                pathlib.Path(command[-1]).write_bytes(b"p" * 10001)
                if outcome == "timeout":
                    raise subprocess.TimeoutExpired(command, 45)
                if outcome == "nonzero":
                    raise subprocess.CalledProcessError(1, command)
                return subprocess.CompletedProcess(command, 0)

            def tick(_seconds):
                if (docs / "shot-single.done").exists():
                    (docs / "shot-double.ready").write_text("ready")
                if (docs / "shot-double.done").exists():
                    result.write_text(json.dumps({"passed": True, "checks": 200, "failures": []}))

            with mock.patch.object(sys, "argv", ["runner", str(result), "123", str(out)]), \
                 mock.patch("ci_process66.bounded_run", side_effect=capture), \
                 mock.patch("os.kill"), mock.patch("time.sleep", side_effect=tick), \
                 mock.patch("builtins.print"):
                if outcome == "success":
                    exec(compile(RUNNER, "fixture-host", "exec"), {})
                    self.assertEqual(calls, ["single", "double"])
                else:
                    error = subprocess.TimeoutExpired if outcome == "timeout" else subprocess.CalledProcessError
                    with self.assertRaises(error):
                        exec(compile(RUNNER, "fixture-host", "exec"), {})
                    # A PNG file is never accepted if its command fails or times out.
                    self.assertFalse((docs / "shot-single.done").exists())

    def test_capture_requires_two_successful_commands(self):
        self.run_host("success")

    def test_timeout_even_with_png_is_failure_without_ack(self):
        self.run_host("timeout")

    def test_nonzero_even_with_png_is_failure_without_ack(self):
        self.run_host("nonzero")

    def test_capture_budget_fits_ack_and_lifecycle(self):
        capture = int(re.search(r"check=True,timeout=(\d+)", RUNNER)[1])
        ack = int(re.search(r"dateWithTimeIntervalSinceNow:(\d+).*\n    __weak KBFixtureApp", SOURCE)[1])
        total = int(re.search(r"start < (\d+)", RUNNER)[1])
        self.assertLess(capture + 5 + 2, ack)
        self.assertLess(2 * ack + 30, total)
        self.assertLess(total, 600)
        self.assertIn("sleep 600", SCRIPT)
        self.assertIn("at 610s", SCRIPT)

    def test_diagnostic_sample_cannot_block_screenshot_ack(self):
        self.assertIn("sample=subprocess.Popen(", RUNNER)
        self.assertNotIn("subprocess.run(['/usr/bin/sample'", RUNNER)


if __name__ == "__main__":
    unittest.main(verbosity=2)
