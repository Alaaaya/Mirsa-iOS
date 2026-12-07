#!/usr/bin/env python3
"""Local safety tests; never boots a simulator or invokes native build tools."""
import hashlib
import importlib.util
import json
import os
import subprocess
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

    def test_command_zero_and_nonzero_classification(self):
        previous = driver.EVIDENCE
        try:
            with tempfile.TemporaryDirectory() as directory:
                driver.EVIDENCE = Path(directory)
                self.assertTrue(driver.command("zero", [sys.executable, "-c", "print('ok')"], 2))
                self.assertFalse(driver.command("seven", [sys.executable, "-c", "import sys;sys.exit(7)"], 2))
        finally:
            driver.EVIDENCE = previous

    def test_exact_driver_fake_tools_preserves_fixture_failure(self):
        # Test doubles only, not a native UIKit execution. Exercise the actual
        # committed driver, capture helper, shell, wrapper and failure upload.
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            container = root / "home/Library/Developer/CoreSimulator/Devices/FAKE/data/Containers/Data/Application/OWN"
            (container / "Documents").mkdir(parents=True)
            for name in ("scripts/sim-debug-once.py", "scripts/sim-debug-capture.py",
                         "scripts/run-fixture-bounded.py", "scripts/emit-fixture-diagnostics.py",
                         "keyboard-bar/simulator-tests.sh"):
                target = root/name
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_bytes((ROOT/name).read_bytes())
            binary = root/"bin"
            binary.mkdir()
            fake = binary/"xcrun"
            fake.write_text("""#!/usr/bin/env python3
import json,os,sys
from pathlib import Path
args=sys.argv[1:]
with open(os.environ['TOOL_CALLS'],'a') as calls: calls.write(json.dumps(args)+'\\n')
if args==['--sdk','iphonesimulator','--show-sdk-version']: print('26.7')
elif args==['--sdk','iphonesimulator','--show-sdk-path']: print('/test-sdk')
elif args[:3]==['simctl','list','devices']: print(json.dumps({'devices':{'fake-runtime':[{'udid':'FAKE','name':'iPhone fixture'}]}}))
elif 'clang' in args: Path(args[args.index('-o')+1]).touch()
elif args[:2]==['simctl','get_app_container']: print(os.environ['TEST_CONTAINER'])
elif args[:2]==['simctl','launch']:
 docs=Path(os.environ['TEST_CONTAINER'])/'Documents'
 (docs/'KeyboardBarTests.json').write_text(json.dumps({'passed':False,'checks':117,'failures':['driver regression failure']}))
 (docs/'KeyboardBarProgress.json').write_text(json.dumps({'stage':'driver-regression-stage','checks':117,'failures':['driver regression failure']}))
 print('com.alaa.mirsa.keyboard.fixture: '+str(os.getppid()))
elif args[:2]==['simctl','spawn']: print('test double only')
""")
            fake.chmod(0o755)
            for name in ("codesign", "defaults", "sudo", "git"):
                path = binary/name
                path.write_text("#!/bin/sh\nexit 0\n")
                path.chmod(0o755)
            calls = root/"calls.jsonl"
            env = dict(os.environ, PATH=str(binary)+os.pathsep+os.environ["PATH"],
                       HOME=str(root/"home"), TEST_CONTAINER=str(container), TOOL_CALLS=str(calls))
            result = subprocess.run([sys.executable,"scripts/sim-debug-once.py"],cwd=root,env=env,
                                    stdout=subprocess.PIPE,stderr=subprocess.PIPE,timeout=15)
            self.assertEqual(result.returncode,1,(result.stdout,result.stderr))
            upload = root/"sim-debug-upload"
            self.assertTrue((upload/"outcome.json").exists(), (result.stderr, [(str(p.relative_to(root)), p.read_text(errors="replace")[:4096]) for p in (root/"sim-debug-evidence").glob("*") if p.is_file()]))
            self.assertFalse(json.loads((upload/"outcome.json").read_text())["passed"])
            self.assertEqual(json.loads((upload/"raw-result.json").read_text())["checks"],117)
            self.assertIn("driver regression failure",(upload/"raw-keyboard-fixture.log").read_text())
            commands=[json.loads(line) for line in calls.read_text().splitlines()]
            self.assertEqual(sum(cmd[:2]==['simctl','launch'] for cmd in commands),1)
            self.assertEqual(sum(cmd[:2]==['simctl','install'] for cmd in commands),1)
            self.assertEqual(sum(cmd[:2]==['simctl','boot'] for cmd in commands),1)
            self.assertTrue((upload/"upload-manifest.json").is_file())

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
