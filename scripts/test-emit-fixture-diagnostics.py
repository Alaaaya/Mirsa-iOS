#!/usr/bin/env python3
"""Test diagnostic output and failure propagation without running Apple code."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
EMITTER = ROOT / "scripts/emit-fixture-diagnostics.py"


class EmitterTests(unittest.TestCase):
    def emit(self, root):
        output = root / "keyboard-fixture.log"
        with output.open("wb") as stream:
            return subprocess.run(
                [sys.executable, str(EMITTER), str(root)],
                stdout=stream, stderr=subprocess.PIPE, timeout=2)

    def test_fifo_and_symlink_are_not_followed(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            os.mkfifo(root / "blocked.log")
            (root / "link.log").symlink_to("/etc/passwd")
            self.assertEqual(self.emit(root).returncode, 0)
            self.assertEqual((root / "keyboard-fixture.log").read_text(), "")

    def test_hardlink_to_own_output_is_not_read(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            (root / "keyboard-fixture.log").touch()
            os.link(root / "keyboard-fixture.log", root / "alias.log")
            self.assertEqual(self.emit(root).returncode, 0)
            self.assertEqual((root / "keyboard-fixture.log").read_text(), "")

    def test_output_caps_and_retains_error(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            for index in range(20):
                (root / ("%02d.log" % index)).write_text("x" * 100000 + " useful failure\n")
            self.assertEqual(self.emit(root).returncode, 0)
            text = (root / "keyboard-fixture.log").read_text()
            self.assertEqual(text.count("FILE "), 16)
            self.assertEqual(text.count("useful failure"), 16)
            self.assertLess(len(text), 265000)

    def test_json_failures_preserved(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            failure = '{"stage":"fixture-stage","checks":21,"failures":["actual failure"]}'
            (root / "progress.json").write_text(failure)
            self.assertEqual(self.emit(root).returncode, 0)
            self.assertIn(failure, (root / "keyboard-fixture.log").read_text())

    def test_non_diagnostic_and_nested_files_ignored(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            (root / "secret.txt").write_text("not diagnostic")
            (root / "nested.log").mkdir()
            (root / "nested.log/file.log").write_text("nested")
            self.assertEqual(self.emit(root).returncode, 0)
            self.assertEqual((root / "keyboard-fixture.log").read_text(), "")

    def test_whole_shell_failure_path_preserves_failed_result(self):
        # Test doubles only. This does not execute or simulate UIKit semantics.
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            for directory in ("keyboard-bar", "scripts", "bin", "container/Documents", "home"):
                (root / directory).mkdir(parents=True)
            for name in ("keyboard-bar/simulator-tests.sh",
                         "scripts/run-fixture-bounded.py",
                         "scripts/emit-fixture-diagnostics.py"):
                (root / name).write_bytes((ROOT / name).read_bytes())
            fake = root / "bin/xcrun"
            fake.write_text("""#!/usr/bin/env python3
import json,os,sys
from pathlib import Path
args=sys.argv[1:]
if args[:3]==['--sdk','iphonesimulator','--show-sdk-path']: print('/test-sdk')
elif 'clang' in args: Path(args[args.index('-o')+1]).touch()
elif args[:2]==['simctl','get_app_container']: print(os.environ['TEST_CONTAINER'])
elif args[:2]==['simctl','launch']:
 docs=Path(os.environ['TEST_CONTAINER'])/'Documents'
 (docs/'KeyboardBarTests.json').write_text(json.dumps({'passed':False,'checks':117,'failures':['injected shell-path failure']}))
 (docs/'KeyboardBarProgress.json').write_text(json.dumps({'stage':'injected-checkpoint','checks':117,'failures':['injected shell-path failure']}))
 print('com.alaa.mirsa.keyboard.fixture: '+str(os.getppid()))
elif args[:2]==['simctl','spawn']: print('test double, not real simulator output')
""")
            fake.chmod(0o755)
            for name in ("codesign", "defaults"):
                path = root / "bin" / name
                path.write_text("#!/bin/sh\nexit 0\n")
                path.chmod(0o755)
            env = dict(os.environ, PATH=str(root / "bin") + os.pathsep + os.environ["PATH"],
                       HOME=str(root / "home"), TEST_CONTAINER=str(root / "container"))
            result = subprocess.run(
                [sys.executable, "scripts/run-fixture-bounded.py", "--seconds", "4",
                 "--log", "build/keyboard-fixture/keyboard-fixture.log",
                 "--", "bash", "keyboard-bar/simulator-tests.sh"],
                cwd=root, env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=8)
            text = result.stdout.decode()
            self.assertEqual(result.returncode, 1, (text, result.stderr))
            self.assertIn("END status=1", text)
            self.assertIn("AssertionError", text)
            self.assertIn("injected shell-path failure", text)
            self.assertIn("injected-checkpoint", text)
            self.assertNotIn("DEADLINE exceeded", text)
            self.assertLess(len(text), 50000)
            self.assertTrue((root / "build/keyboard-fixture/progress.json").is_file())


if __name__ == "__main__":
    unittest.main()
