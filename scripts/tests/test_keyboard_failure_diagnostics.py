#!/usr/bin/env python3
"""Failure diagnostics stay finite even inside the active aggregate log."""
import importlib.util
import os
from pathlib import Path
import resource
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
HELPER = ROOT / 'scripts/print-keyboard-fixture-diagnostics.py'
RUNNER = ROOT / 'scripts/run-fixture-bounded.py'
spec = importlib.util.spec_from_file_location('diagnostics', HELPER)
diagnostics = importlib.util.module_from_spec(spec)
spec.loader.exec_module(diagnostics)


def limit_output():
    # A broken regression cannot fill the host disk, even before timeout.
    resource.setrlimit(resource.RLIMIT_FSIZE, (512 * 1024, 512 * 1024))


class BoundedFailureDiagnostics(unittest.TestCase):
    def test_failure_branch_uses_only_bounded_helper_and_keeps_gates(self):
        source = (ROOT / 'keyboard-bar/simulator-tests.sh').read_text()
        self.assertIn('python3 scripts/print-keyboard-fixture-diagnostics.py build/keyboard-fixture || true', source)
        self.assertNotIn('cat build/keyboard-fixture/', source)
        self.assertIn("result.get('checks',0) >= 117", source)
        self.assertIn("shots == {'single','double'}", source)
        self.assertIn("stat().st_size > 10000", source)

    def test_actual_failure_output_redirected_to_aggregate(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / 'stdout.log').write_bytes(b'x' * (diagnostics.TAIL_BYTES * 4) + b'END-STDOUT')
            (root / 'stderr.log').write_text('ORIGINAL-UIKIT-ERROR')
            (root / 'progress.json').write_text('{"stage":"failure"}')
            (root / 'not-allowed.log').write_text('NOT-ALLOWED')
            aggregate = root / 'keyboard-fixture.log'
            # Execute the same failure helper under the real process-group runner.
            result = subprocess.run(
                [sys.executable, str(RUNNER), '--seconds', '3', '--log', str(aggregate),
                 '--', 'bash', '-c',
                 'python3 "$1" "$2" || true; exit 1', 'fixture', str(HELPER), str(root)],
                capture_output=True, timeout=6, preexec_fn=limit_output)
            self.assertEqual(result.returncode, 1, result.stderr)
            data = aggregate.read_bytes()
            self.assertLess(len(data), diagnostics.TAIL_BYTES + 4096)
            self.assertEqual(data.count(b'END-STDOUT'), 1)
            self.assertIn(b'ORIGINAL-UIKIT-ERROR', data)
            self.assertIn(b'{"stage":"failure"}', data)
            self.assertNotIn(b'NOT-ALLOWED', data)
            self.assertEqual(data.count(b'END status=1'), 1)

    def test_active_output_aliases_are_skipped_and_growth_is_bounded(self):
        for alias in ('symlink', 'hardlink'):
            with self.subTest(alias=alias), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                aggregate = root / 'keyboard-fixture.log'
                with aggregate.open('wb') as output:
                    output.write(b'ACTIVE-OUTPUT-MUST-NOT-BE-READ\n')
                    output.flush()
                    if alias == 'symlink':
                        (root / 'stdout.log').symlink_to(aggregate)
                    else:
                        os.link(aggregate, root / 'stdout.log')
                    # stderr aliases the active aggregate too, not just stdout.log.
                    os.link(aggregate, root / 'stderr.log')
                    (root / 'result.json').write_text('{"passed":0}')
                    result = subprocess.run([sys.executable, str(HELPER), str(root)],
                                            stdout=output, stderr=output, timeout=3,
                                            preexec_fn=limit_output)
                self.assertEqual(result.returncode, 0)
                data = aggregate.read_bytes()
                self.assertEqual(data.count(b'ACTIVE-OUTPUT-MUST-NOT-BE-READ'), 1)
                self.assertIn(b'{"passed":0}', data)
                self.assertLess(len(data), 1024)

    def test_missing_inputs_and_fifo_do_not_hang(self):
        with tempfile.TemporaryDirectory() as directory:
            os.mkfifo(Path(directory) / 'stdout.log')
            result = subprocess.run([sys.executable, str(HELPER), directory],
                                    capture_output=True, timeout=3, preexec_fn=limit_output)
            self.assertEqual(result.returncode, 0)
            self.assertEqual(result.stdout, b'')


if __name__ == '__main__':
    unittest.main()
