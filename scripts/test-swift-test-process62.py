#!/usr/bin/env python3
"""Test phase deadlines and fail-closed teardown, without replacing native XCTest."""
import signal
import subprocess
import unittest
from pathlib import Path
from unittest.mock import Mock, call, patch
import swift_test_process62 as runner


class SwiftTestProcessTests(unittest.TestCase):
    def test_build_and_every_discovered_test_have_separate_deadlines(self):
        with patch.object(runner, "run_checked") as run:
            runner.run_swift_tests(Path("/tmp/package with space"))
        self.assertEqual(run.call_args_list, [
            call(["swift", "build", "--build-tests", "--jobs", "2",
                  "--package-path", "/tmp/package with space"], timeout=600),
            call(["swift", "test", "--skip-build",
                  "--package-path", "/tmp/package with space"], timeout=180),
        ])

    def test_compile_failure_never_runs_tests(self):
        error = subprocess.CalledProcessError(1, ["swift", "build"])
        with patch.object(runner, "run_checked", side_effect=error) as run:
            with self.assertRaises(subprocess.CalledProcessError) as raised:
                runner.run_swift_tests("/tmp/package")
        self.assertIs(raised.exception, error)
        self.assertEqual(run.call_count, 1)

    def test_test_failure_is_not_hidden(self):
        error = subprocess.CalledProcessError(1, ["swift", "test"])
        with patch.object(runner, "run_checked", side_effect=[None, error]):
            with self.assertRaises(subprocess.CalledProcessError) as raised:
                runner.run_swift_tests("/tmp/package")
        self.assertIs(raised.exception, error)

    def test_success_uses_argv_without_shell_and_new_process_session(self):
        process = Mock(pid=123, **{"wait.return_value": 0})
        with patch.object(runner.subprocess, "Popen", return_value=process) as popen:
            runner.run_checked(["swift", "test"], timeout=180)
        popen.assert_called_once_with(["swift", "test"], start_new_session=True)
        process.wait.assert_called_once_with(timeout=180)

    def test_nonzero_status_fails_closed(self):
        process = Mock(pid=123, **{"wait.return_value": 7})
        with patch.object(runner.subprocess, "Popen", return_value=process):
            with self.assertRaises(subprocess.CalledProcessError) as raised:
                runner.run_checked(["swift", "test"], timeout=180)
        self.assertEqual(raised.exception.returncode, 7)

    def test_timeout_or_interruption_kills_group_and_reaps_before_raising(self):
        for error in (subprocess.TimeoutExpired(["swift"], 180), KeyboardInterrupt()):
            for already_gone in (False, True):
                with self.subTest(error=type(error), already_gone=already_gone):
                    process = Mock(pid=123)
                    process.wait.side_effect = [error, -9]
                    effects = Mock()
                    effects.attach_mock(process.wait, "wait")
                    with patch.object(runner.subprocess, "Popen", return_value=process):
                        with patch.object(runner.os, "killpg",
                                          side_effect=ProcessLookupError() if already_gone else None) as kill:
                            effects.attach_mock(kill, "kill")
                            with self.assertRaises(type(error)) as raised:
                                runner.run_checked(["swift"], timeout=180)
                    self.assertIs(raised.exception, error)
                    self.assertEqual(effects.mock_calls, [
                        call.wait(timeout=180), call.kill(123, signal.SIGKILL), call.wait()])


if __name__ == "__main__":
    unittest.main()
