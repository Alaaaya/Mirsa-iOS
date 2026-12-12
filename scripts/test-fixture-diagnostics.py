#!/usr/bin/env python3
"""Executable negative controls for recursive/unbounded fixture log collection."""
import io
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

from fixture_diagnostics import DIAGNOSTIC_NAMES, TAIL_BYTES, emit_directory, emit_tail

ROOT = Path(__file__).resolve().parents[1]


class FixtureDiagnosticsTests(unittest.TestCase):
    def test_snapshot_is_bounded_and_keeps_failure_tail(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "stderr.log"
            path.write_bytes(b"x" * (TAIL_BYTES * 3) + b"FINAL FAILURE\n")
            output = io.StringIO()
            self.assertTrue(emit_tail(path, output))
            self.assertLess(len(output.getvalue()), TAIL_BYTES + 256)
            self.assertTrue(output.getvalue().endswith("FINAL FAILURE\n\n"))
            # The old read-all collector violates this same output bound.
            self.assertGreater(len(path.read_bytes()), TAIL_BYTES + 256)

    def test_active_stdout_and_hardlink_are_skipped_in_subprocess(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "stdout.log"
            path.write_text("sentinel\n")
            alias = Path(directory) / "stderr.log"
            os.link(path, alias)
            code = (
                "import sys; from fixture_diagnostics import emit_tail; "
                "assert not emit_tail(sys.argv[1]); "
                "assert not emit_tail(sys.argv[2]); print('DONE')"
            )
            with path.open("a") as log:
                result = subprocess.run(
                    [sys.executable, "-c", code, str(path), str(alias)],
                    cwd=ROOT / "scripts", stdout=log, stderr=subprocess.PIPE,
                    timeout=5,
                )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(path.read_text(), "sentinel\nDONE\n")

    def test_fifo_directory_and_symlink_are_never_read(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            os.mkfifo(root / "pipe")
            (root / "regular").write_text("secret")
            (root / "alias").symlink_to(root / "regular")
            for name in ("pipe", "alias", ".", "missing"):
                self.assertFalse(emit_tail(root / name, io.StringIO()))

    def test_directory_allowlist_excludes_wrapper_log_and_wildcards(self):
        self.assertNotIn("keyboard-fixture.log", DIAGNOSTIC_NAMES)
        self.assertTrue(all("*" not in name and "/" not in name for name in DIAGNOSTIC_NAMES))
        source = (ROOT / "keyboard-bar/simulator-tests.sh").read_text()
        self.assertIn("python3 scripts/fixture_diagnostics.py build/keyboard-fixture", source)
        self.assertNotIn("cat build/keyboard-fixture/*.log", source)
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "keyboard-fixture.log"
            path.write_text("must not be read")
            # A glob includes the active wrapper file, the old failure condition.
            self.assertIn(path, list(Path(directory).glob("*.log")))
            from unittest.mock import patch
            with patch("fixture_diagnostics.emit_tail") as emit:
                emit_directory(directory)
            self.assertNotIn(path, [call.args[0] for call in emit.call_args_list])

    def test_wrapper_bounds_large_log_without_changing_result(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "fixture.log"
            result = subprocess.run(
                [sys.executable, str(ROOT / "scripts/run-fixture-bounded.py"),
                 "--seconds", "5", "--log", str(path), "--", sys.executable,
                 "-c", "import sys; print('x'*1000000); print('FAILURE TAIL'); sys.exit(7)"],
                capture_output=True, timeout=10,
            )
            self.assertEqual(result.returncode, 7, result.stderr)
            self.assertLess(len(result.stdout), TAIL_BYTES + 256)
            self.assertIn(b"FAILURE TAIL", result.stdout)
            self.assertIn(b"END status=7", result.stdout)
            self.assertGreater(path.stat().st_size, 1000000)

    def test_wrapper_retains_deadline_failure(self):
        with tempfile.TemporaryDirectory() as directory:
            result = subprocess.run(
                [sys.executable, str(ROOT / "scripts/run-fixture-bounded.py"),
                 "--seconds", "0.1", "--log", str(Path(directory) / "fixture.log"),
                 "--", sys.executable, "-c", "import time; time.sleep(20)"],
                capture_output=True, timeout=5,
            )
            self.assertEqual(result.returncode, 124)
            self.assertIn(b"DEADLINE exceeded", result.stdout)
            self.assertIn(b"END status=124", result.stdout)


if __name__ == "__main__":
    unittest.main(verbosity=2)
