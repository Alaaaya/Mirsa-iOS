#!/usr/bin/env python3
"""The simulator boot service may survive only a successful bounded command."""
import pathlib
import subprocess
import sys
import tempfile
import time
import unittest

RUNNER = pathlib.Path(__file__).resolve().parents[1] / 'run-fixture-bounded.py'


class DeadlineServices(unittest.TestCase):
    def exercise(self, keep, mode):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            marker = root / 'child-survived'
            child = root / 'child.py'
            child.write_text('import pathlib,time;time.sleep(0.6);pathlib.Path(' +
                             repr(str(marker)) + ').write_text("alive")')
            parent = root / 'parent.py'
            tail = {'success': '', 'failure': ';sys.exit(2)', 'timeout': ';time.sleep(5)'}[mode]
            parent.write_text('import subprocess,sys,time;subprocess.Popen([sys.executable,' +
                              repr(str(child)) + '])' + tail)
            command = [sys.executable, str(RUNNER), '--seconds', '0.2' if mode == 'timeout' else '5',
                       '--log', str(root / 'run.log')]
            if keep:
                command.append('--keep-success-descendants')
            result = subprocess.run(command + ['--', sys.executable, str(parent)],
                                    capture_output=True, text=True, timeout=8)
            time.sleep(0.8)
            self.assertEqual(result.returncode, {'success': 0, 'failure': 2, 'timeout': 124}[mode])
            self.assertEqual(marker.exists(), keep and mode == 'success', result.stdout + result.stderr)

    def test_boot_service_survives_success(self):
        self.exercise(True, 'success')

    def test_default_fixture_reaps_descendants(self):
        self.exercise(False, 'success')

    def test_service_exception_does_not_bypass_failure_cleanup(self):
        self.exercise(True, 'failure')

    def test_service_exception_does_not_bypass_deadline(self):
        self.exercise(True, 'timeout')


class FixtureCommandCapture(unittest.TestCase):
    def test_fixture_compiles_before_simulator_boot(self):
        root = RUNNER.parents[1]
        source = (root / 'keyboard-bar/simulator-tests.sh').read_text()
        self.assertLess(source.index('to 300 xcrun --sdk iphonesimulator clang'),
                        source.index('to 45 xcrun simctl boot'))
        workflow = (root / '.github/workflows/final-bundle25.yml').read_text()
        self.assertIn('MIRSA_FIXTURE_DEVICE="$DEVICE"', workflow)
        self.assertIn('--seconds 1330', workflow)
        self.assertNotIn('--log build/keyboard-fixture/bootstatus.log', workflow)
        self.assertIn("result.get('checks',0) >= 117", source)
        self.assertIn("shots == {'single','double'}", source)

    def test_stage_logging_preserves_command_substitution_stdout(self):
        source = (RUNNER.parents[1] / 'keyboard-bar/simulator-tests.sh').read_text()
        helper = 'to(){' + source.split('to(){', 1)[1].split('\n}\n', 1)[0] + '\n}\n'
        script = helper + "captured=$(to 2 printf '/fixture/container'); printf '%s' \"$captured\""
        result = subprocess.run(['bash', '-c', script], capture_output=True, text=True, timeout=5)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, '/fixture/container')
        self.assertIn('STAGE timeout=', result.stderr)


if __name__ == '__main__':
    unittest.main()
