#!/usr/bin/env python3
"""Real Linux subprocess deadline tests; no simulator/build or remote services."""
import contextlib
import ctypes
import importlib.util
import io
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

SPEC = importlib.util.spec_from_file_location('theme_runner69', Path(__file__).resolve().parents[1] / 'run-theme-uitests69.py')
runner = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(runner)


class RunnerTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='theme-runner69-test-')
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.log = self.root / 'command.log'
        self.silence = contextlib.redirect_stdout(io.StringIO())
        self.silence.__enter__()
        self.addCleanup(self.silence.__exit__, None, None, None)

    def command(self, source, **kwargs):
        return runner.run([sys.executable, '-c', source], self.log, os.environ.copy(), **kwargs)

    def test_permission_denied_probe_still_escalates_and_reaps(self):
        process = mock.Mock(pid=12345)
        def killpg(pid, sig):
            if sig == 0:
                raise PermissionError('Darwin teardown probe')
        with mock.patch.object(runner.os, 'killpg', side_effect=killpg) as kill:
            runner.stop_group(process)
        self.assertIn(mock.call(process.pid, signal.SIGTERM), kill.call_args_list)
        self.assertIn(mock.call(process.pid, signal.SIGKILL), kill.call_args_list)
        process.wait.assert_called_once_with(timeout=runner.TERMINATE_GRACE_SECONDS)

    def test_real_signal_permission_errors_are_not_suppressed(self):
        for denied in (signal.SIGTERM, signal.SIGKILL):
            process = mock.Mock(pid=12345)
            def killpg(pid, sig):
                if sig == denied:
                    raise PermissionError('real termination forbidden')
            with self.subTest(signal=denied):
                with mock.patch.object(runner.os, 'killpg', side_effect=killpg):
                    with self.assertRaises(PermissionError):
                        runner.stop_group(process)

    def test_silent_sleeper_deadline_and_reap(self):
        spawned = []
        original = subprocess.Popen
        def start(*args, **kwargs):
            p = original(*args, **kwargs)
            spawned.append(p)
            return p
        start_time = time.monotonic()
        with mock.patch.object(runner.subprocess, 'Popen', side_effect=start):
            with self.assertRaisesRegex(RuntimeError, 'Deadline exceeded'):
                self.command('import time; time.sleep(3)', timeout=0.20)
        self.assertLess(time.monotonic() - start_time, 2)
        self.assertIsNotNone(spawned[0].returncode)
        with self.assertRaises(ChildProcessError):
            os.waitpid(spawned[0].pid, os.WNOHANG)
        self.assertTrue(self.log.exists())

    def test_noisy_child_deadline_retains_log(self):
        start = time.monotonic()
        with self.assertRaisesRegex(RuntimeError, 'Deadline exceeded'):
            self.command("import os,time\nwhile True:\n os.write(1,b'noise retained\\n'*64); time.sleep(.001)", timeout=0.20)
        self.assertLess(time.monotonic() - start, 2)
        self.assertIn('noise retained', self.log.read_text())

    def test_unterminated_output_retained(self):
        with self.assertRaises(RuntimeError):
            self.command("import os,time; os.write(1,b'no newline'); time.sleep(3)", timeout=0.20)
        self.assertEqual(self.log.read_text(), 'no newline')

    def test_nonzero_preserves_exit_and_stderr(self):
        with self.assertRaises(subprocess.CalledProcessError) as caught:
            self.command("import sys; print('failure detail',file=sys.stderr); sys.exit(7)", timeout=1)
        self.assertEqual(caught.exception.returncode, 7)
        self.assertIn('failure detail', self.log.read_text())

    def test_success(self):
        self.assertIsNone(self.command("print('ok')", timeout=1))
        self.assertEqual(self.log.read_text(), 'ok\n')

    def test_expired_deadline_does_not_spawn(self):
        with mock.patch.object(runner.subprocess, 'Popen') as popen:
            with self.assertRaisesRegex(RuntimeError, 'deadline exceeded'):
                self.command('pass', deadline=time.monotonic() - 1)
            popen.assert_not_called()

    def test_absolute_deadline_is_not_reset_by_commands(self):
        deadline = time.monotonic() + .35
        self.command('import time; time.sleep(.12)', deadline=deadline)
        with self.assertRaises(RuntimeError):
            self.command('import time; time.sleep(3)', timeout=5, deadline=deadline)

    @unittest.skipUnless(sys.platform.startswith('linux'), 'Linux subreaper observes killed grandchildren')
    def test_stubborn_descendants_killed_for_timeout_and_exited_leader(self):
        # Adopt only this fixture's grandchild so container PID 1 need not reap it.
        # This does not help the runner kill anything: it lets the test observe
        # SIGKILL and reap the already-dead grandchild, just as a real init would.
        libc = ctypes.CDLL(None, use_errno=True)
        previous = ctypes.c_int()
        self.assertEqual(libc.prctl(37, ctypes.byref(previous), 0, 0, 0), 0)
        self.assertEqual(libc.prctl(36, 1, 0, 0, 0), 0)
        try:
            for exits in (False, True):
                with self.subTest(leader_exits=exits):
                    pidfile = self.root / ('pid-' + str(exits))
                    child_source = "import os,signal,time; signal.signal(signal.SIGTERM,signal.SIG_IGN); open(%r,'w').write(str(os.getpid())); time.sleep(3)" % str(pidfile)
                    source = "import subprocess,sys,time,signal,pathlib; signal.signal(signal.SIGTERM,signal.SIG_IGN); p=subprocess.Popen([sys.executable,'-c',%r]); f=pathlib.Path(%r)\nwhile not f.exists(): time.sleep(.002)\n" % (child_source, str(pidfile))
                    source += 'sys.exit(0)' if exits else 'time.sleep(3)'
                    if exits:
                        self.command(source, timeout=1)
                    else:
                        with self.assertRaises(RuntimeError):
                            self.command(source, timeout=.30)
                    self.assertTrue(pidfile.exists())
                    pid = int(pidfile.read_text())
                    # waitpid blocks only for an unexpected runner failure, so
                    # use a bounded observation loop and emergency cleanup.
                    end = time.monotonic() + 1
                    status = None
                    while time.monotonic() < end:
                        got, observed = os.waitpid(pid, os.WNOHANG)
                        if got:
                            status = observed
                            break
                        time.sleep(.005)
                    if status is None:
                        os.kill(pid, signal.SIGKILL)
                        os.waitpid(pid, 0)
                        self.fail('descendant survived runner cleanup')
                    self.assertTrue(os.WIFSIGNALED(status))
                    self.assertEqual(os.WTERMSIG(status), signal.SIGKILL)
                    with self.assertRaises(ProcessLookupError):
                        os.kill(pid, 0)
        finally:
            self.assertEqual(libc.prctl(36, previous.value, 0, 0, 0), 0)


class SummaryTests(unittest.TestCase):
    def good(self):
        return dict(result='Passed', totalTestCount=4, passedTests=4,
                    failedTests=0, skippedTests=0, expectedFailures=0)

    def test_exact_summary(self):
        self.assertEqual(len(runner.verify_summary(self.good())), 5)

    def test_every_field_required(self):
        for key in self.good():
            with self.subTest(key=key):
                summary = self.good()
                del summary[key]
                with self.assertRaises(RuntimeError):
                    runner.verify_summary(summary)

    def test_every_count_strict_integer_not_bool(self):
        for key in self.good().keys() - {'result'}:
            for value in (None, False, True, '0', '4', 0.0, 4.0, [], {}):
                with self.subTest(key=key, value=value):
                    summary = self.good()
                    summary[key] = value
                    with self.assertRaises(RuntimeError):
                        runner.verify_summary(summary)

    def test_every_count_mismatch(self):
        for key in self.good().keys() - {'result'}:
            for value in (-1, 1, 3, 5):
                with self.subTest(key=key, value=value):
                    summary = self.good()
                    summary[key] = value
                    with self.assertRaises(RuntimeError):
                        runner.verify_summary(summary)

    def test_nonpassing_or_nonobject_summary(self):
        for value in (None, [], {}, dict(self.good(), result='Failed')):
            with self.subTest(value=value), self.assertRaises(RuntimeError):
                runner.verify_summary(value)
        with self.assertRaises(RuntimeError):
            runner.verify_summary(self.good(), 3)


class MainTests(unittest.TestCase):
    def fixture(self, export_fails=False, cap=10, empty_export=False):
        root = Path(self.tmp.name)
        (root / 'build').mkdir(exist_ok=True)
        seen = []
        runtime = 'com.apple.CoreSimulator.SimRuntime.iOS-26-0'
        inventory = dict(runtimes=[dict(identifier=runtime, isAvailable=True, version='26.0')],
                         devices={runtime: [dict(name='iPhone Test', udid='TEST', state='Shutdown', isAvailable=True)]})
        def command(cmd, log, env, timeout=None, *, deadline=None):
            seen.append((log.name, deadline))
            if log.name == 'inventory.json':
                log.write_text(json.dumps(inventory))
            elif log.name == 'summary-command.json':
                log.write_text(json.dumps(SummaryTests().good()))
            elif log.name == 'screens-export.log' and export_fails:
                log.write_text('export failed')
                raise subprocess.CalledProcessError(9, cmd)
            else:
                log.write_text('ok')
                if log.name == 'screens-export.log':
                    screens = log.parent / 'screens'
                    screens.mkdir()
                    (screens / 'fixture.png').write_bytes(b'' if empty_export else b'fixture screenshot')
        with contextlib.ExitStack() as stack:
            stack.enter_context(mock.patch.object(runner, 'ROOT', root))
            stack.enter_context(mock.patch.object(runner, 'CAP_SECONDS', cap))
            stack.enter_context(mock.patch.object(runner, 'expected_tests', return_value=['a','b','c','d']))
            stack.enter_context(mock.patch.object(runner.platform, 'system', return_value='Darwin'))
            stack.enter_context(mock.patch.object(runner, 'run', side_effect=command))
            stack.enter_context(contextlib.redirect_stdout(io.StringIO()))
            runner.main()
        return seen

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='theme-main69-test-')
        self.addCleanup(self.tmp.cleanup)

    def test_shared_deadline_includes_inventory_setup_boot_build_summary_export(self):
        seen = self.fixture()
        self.assertEqual([name for name, _ in seen], ['inventory.json', 'sdk.log', 'xcodegen.log', 'boot.log', 'bootstatus.log', 'xcodebuild.log', 'summary-command.json', 'screens-export.log'])
        self.assertEqual(len({deadline for _, deadline in seen}), 1)
        self.assertIsInstance(seen[0][1], float)

    def test_export_nonzero_fails_closed_and_retains_log(self):
        with self.assertRaises(subprocess.CalledProcessError) as caught:
            self.fixture(export_fails=True)
        self.assertEqual(caught.exception.returncode, 9)
        self.assertEqual(next(Path(self.tmp.name).rglob('screens-export.log')).read_text(), 'export failed')

    def test_empty_screenshot_export_fails_closed(self):
        with self.assertRaisesRegex(RuntimeError, 'no nonempty screenshot'):
            self.fixture(empty_export=True)

    def test_exhausted_whole_budget_stops_after_command(self):
        with self.assertRaisesRegex(RuntimeError, 'deadline exceeded'):
            self.fixture(cap=-1)


if __name__ == '__main__':
    unittest.main()
