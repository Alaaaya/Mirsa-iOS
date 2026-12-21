"""Exercise actual workflow readiness/provisioning with deterministic simctl fakes."""
import ast
import contextlib
import io
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import textwrap
import time
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
from ci_process66 import bounded_run

WORKFLOW = (ROOT / ".github/workflows/final-bundle25.yml").read_text()
SOURCE = textwrap.dedent(WORKFLOW.split("          python3 - <<'PYPROVISION'\n", 1)[1].split("          PYPROVISION", 1)[0])
TREE = ast.parse(SOURCE)
HELPER = (ROOT / "scripts/ci_simulator66.py").read_text()
HELPER_TREE = ast.parse(HELPER)
UDID = "B0C09429-ABA9-45D7-A43C-9571C6C3EF65"
RUNTIME = "com.apple.CoreSimulator.SimRuntime.iOS-26-5"
INVENTORY = {
    "runtimes": [{"identifier": RUNTIME, "version": "26.5", "isAvailable": True}],
    "devicetypes": [{"name": "iPhone 17 Pro", "identifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro"}],
    "devices": {},
}


class Fake:
    def __init__(self, path, mode="springboard"):
        self.path = path
        self.mode = mode
        self.now = 0
        self.calls = []
        self.sleeps = []
        self.list_count = 0

    def sleep(self, seconds):
        self.sleeps.append(seconds)
        self.now += seconds

    def command(self, args, *, timeout, stdout, stderr):
        assert args[:2] == ["xcrun", "simctl"]
        assert 0 < timeout <= 90, timeout
        self.calls.append((args, timeout, self.now))
        action = args[2]
        if action == "bootstatus":
            raise AssertionError("readiness must never invoke bootstatus")
        if self.mode == "hang-all" or (self.mode == "list-hang" and args[2:4] == ["list", "devices"]):
            self.now += timeout + 4  # Includes the real helper's worst-case cleanup bound.
            raise subprocess.TimeoutExpired(args, timeout)
        code = 0
        value = ""
        if args[2:] == ["list", "-j"]:
            value = json.dumps(INVENTORY)
        elif action == "create":
            value = UDID + "\n"
        elif args[2:4] == ["list", "devices"]:
            self.list_count += 1
            record = {"udid": " \t" + UDID.swapcase() + "\n", "state": "Booted", "isAvailable": True}
            if self.mode == "missing":
                record["udid"] = "50B07378-2716-40F9-AF29-2C271B19E150"
            if self.mode == "unavailable":
                record["isAvailable"] = False
            if self.mode == "delay" and self.list_count == 1:
                record["state"] = "Shutdown"
            value = json.dumps({"devices": {RUNTIME: [record]}})
            if self.mode == "malformed":
                value = "not json"
            if self.mode == "empty":
                value = ""
        elif action == "spawn":
            assert args[3].upper() == UDID
            if self.mode in ("springboard", "delay"):
                value = "system = { services = { com.apple.springboard = enabled } }"
            elif self.mode == "spawn-hang":
                self.now += timeout + 4
                raise subprocess.TimeoutExpired(args, timeout)
            else:
                code = 1
        elif action == "io":
            assert args[3].upper() == UDID
            if self.mode == "shot-hang":
                self.now += timeout + 4
                raise subprocess.TimeoutExpired(args, timeout)
            if self.mode in ("screenshot", "spawn-hang", "failed-shot", "shot-hang"):
                Path(args[-1]).write_bytes(b"PNG")
            else:
                code = 1
            if self.mode in ("failed-shot", "shot-hang"):
                code = 1
        stdout.write(value.encode())
        return subprocess.CompletedProcess(args, code)


class Provisioning(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.out = Path(self.temp.name)

    def scope(self, fake):
        scope = {"__name__": "workflow", "json": json, "os": os, "pathlib": __import__("pathlib"),
                 "re": __import__("re"), "subprocess": subprocess, "time": __import__("time"),
                 "uuid": __import__("uuid"), "ci_process66": __import__("types").SimpleNamespace(bounded_run=fake.command), "out": self.out}
        for node in HELPER_TREE.body:
            if isinstance(node, ast.FunctionDef):
                exec(compile(ast.Module(body=[node], type_ignores=[]), "production-workflow", "exec"), scope)
        return scope

    def wait(self, mode, success=True):
        fake = Fake(self.out, mode)
        scope = self.scope(fake)
        with patch("time.monotonic", side_effect=lambda: fake.now), patch("time.sleep", side_effect=fake.sleep), contextlib.redirect_stdout(io.StringIO()):
            if success:
                result = scope["wait_ready"](UDID.lower(), "test")
            else:
                with self.assertRaisesRegex(RuntimeError, "readiness deadline"):
                    scope["wait_ready"](UDID.lower(), "test")
                result = None
        self.assertLessEqual(fake.now, 300)
        self.assertTrue(all(0 < value <= 5 for value in fake.sleeps))
        return result, fake

    def test_booted_case_variation_then_springboard(self):
        result, fake = self.wait("springboard")
        self.assertEqual(result, "springboard")
        self.assertFalse(any(args[2] == "io" for args, _, _ in fake.calls))

    def test_screenshot_fallback(self):
        self.assertEqual(self.wait("screenshot")[0], "screenshot")

    def test_spawn_hang_is_bounded_and_screenshot_can_succeed(self):
        self.assertEqual(self.wait("spawn-hang")[0], "screenshot")

    def test_shutdown_then_booted_polls_every_five_seconds(self):
        result, fake = self.wait("delay")
        self.assertEqual(result, "springboard")
        self.assertEqual(fake.sleeps, [5])

    def test_missing_target_never_uses_another_booted_device(self):
        _, fake = self.wait("missing", False)
        self.assertTrue(all(args[2] == "list" for args, _, _ in fake.calls))

    def test_unavailable_target_never_reaches_readiness(self):
        self.wait("unavailable", False)

    def test_malformed_json_fails_closed(self):
        self.wait("malformed", False)

    def test_empty_json_fails_closed(self):
        self.wait("empty", False)

    def test_list_hang_cannot_exceed_total_deadline(self):
        self.wait("list-hang", False)

    def test_screenshot_hang_cannot_exceed_total_deadline(self):
        self.wait("shot-hang", False)

    def test_failed_screenshot_with_partial_png_is_not_readiness(self):
        self.wait("failed-shot", False)

    def test_full_provisioning_empty_success_output_and_receipt(self):
        fake = Fake(self.out, "screenshot")
        (self.out / "build/keyboard-fixture").mkdir(parents=True)
        env = {"GITHUB_ACTIONS": "true", "RUNNER_ENVIRONMENT": "github-hosted", "GITHUB_RUN_ID": "123", "GITHUB_RUN_ATTEMPT": "1"}
        cwd = os.getcwd()
        try:
            os.chdir(self.out)
            with patch.dict(os.environ, env), patch("ci_process66.bounded_run", side_effect=fake.command), contextlib.redirect_stdout(io.StringIO()):
                exec(compile(SOURCE, "production-provisioning", "exec"), {})
            receipt = json.loads((self.out / "build/keyboard-fixture/provisioning-ready.json").read_text())
            self.assertEqual(receipt["readiness"], "screenshot")
            self.assertEqual(receipt["device"].upper(), UDID)
            self.assertEqual(receipt["runtime"], RUNTIME)
            self.assertEqual(receipt["attempt"], 1)
            self.assertTrue(any(args[2] == "boot" for args, _, _ in fake.calls))
        finally:
            os.chdir(cwd)

    def test_provisioning_retry_is_bounded_and_keeps_readiness_error(self):
        fake = Fake(self.out, "missing")
        (self.out / "build/keyboard-fixture").mkdir(parents=True)
        env = {"GITHUB_ACTIONS": "true", "RUNNER_ENVIRONMENT": "github-hosted", "GITHUB_RUN_ID": "123", "GITHUB_RUN_ATTEMPT": "1"}
        original = fake.command
        def command(args, **kwargs):
            result = original(args, **kwargs)
            if args[2] in ("shutdown", "erase") and args[3] != "all":
                return subprocess.CompletedProcess(args, 149)
            return result
        cwd = os.getcwd()
        try:
            os.chdir(self.out)
            with patch.dict(os.environ, env), patch("ci_process66.bounded_run", side_effect=command), patch("time.monotonic", side_effect=lambda: fake.now), patch("time.sleep", side_effect=fake.sleep), contextlib.redirect_stdout(io.StringIO()):
                with self.assertRaisesRegex(RuntimeError, "readiness deadline"):
                    exec(compile(SOURCE, "production-provisioning", "exec"), {})
            self.assertEqual(sum(args[2] == "create" for args, _, _ in fake.calls), 2)
            self.assertLessEqual(fake.now, 600)
            self.assertFalse((self.out / "build/keyboard-fixture/provisioning-ready.json").exists())
        finally:
            os.chdir(cwd)

    def test_no_bootstatus_in_workflow_or_keyboard_runner(self):
        self.assertNotIn("simctl bootstatus", WORKFLOW)
        self.assertNotIn('"bootstatus"', HELPER)
        self.assertNotIn("simctl bootstatus", (ROOT / "keyboard-bar/simulator-tests.sh").read_text())

    def test_all_provisioning_simctl_calls_use_bounded_command(self):
        for node in ast.walk(ast.Module(body=TREE.body + HELPER_TREE.body, type_ignores=[])):
            if isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute):
                self.assertFalse(node.func.attr in ("Popen", "run", "check_output"), ast.unparse(node))


class ProcessBounds(unittest.TestCase):
    def test_success_with_empty_output_and_no_cleanup(self):
        with patch("ci_process66.os.killpg") as kill:
            result = bounded_run([sys.executable, "-c", "pass"], timeout=2)
        self.assertEqual(result.returncode, 0)
        kill.assert_not_called()

    def test_nonzero_is_not_success(self):
        with self.assertRaises(subprocess.CalledProcessError):
            bounded_run([sys.executable, "-c", "raise SystemExit(7)"], timeout=2, check=True)

    def test_real_hang_and_term_ignoring_descendant_are_killed(self):
        with tempfile.TemporaryDirectory() as tmp:
            pidfile = Path(tmp) / "pid"
            child = "import signal,time;signal.signal(signal.SIGTERM,signal.SIG_IGN);time.sleep(60)"
            parent = "import subprocess,sys,time,pathlib; p=subprocess.Popen([sys.executable,'-c',sys.argv[2]]);pathlib.Path(sys.argv[1]).write_text(str(p.pid));time.sleep(60)"
            started = time.monotonic()
            with self.assertRaises(subprocess.TimeoutExpired):
                bounded_run([sys.executable, "-c", parent, str(pidfile), child], timeout=2, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            self.assertLess(time.monotonic() - started, 7)
            pid = int(pidfile.read_text())
            # A zombie has exited and cannot keep simulator resources/stdio alive.
            state = subprocess.run(["ps", "-p", str(pid), "-o", "stat="], capture_output=True, text=True, timeout=2).stdout.strip()
            self.assertTrue(not state or state.startswith("Z"), state)

    def test_permission_denial_does_not_mask_original_timeout(self):
        process = __import__("unittest.mock", fromlist=["Mock"]).Mock()
        process.pid = 123
        process.wait.side_effect = subprocess.TimeoutExpired("fake", 1)
        with patch("ci_process66.subprocess.Popen", return_value=process), patch("ci_process66.os.killpg", side_effect=PermissionError("denied")) as kill:
            with self.assertRaises(subprocess.TimeoutExpired):
                bounded_run(["fake"], timeout=1)
        self.assertEqual([c.args[1] for c in kill.call_args_list], [signal.SIGTERM, signal.SIGKILL])


if __name__ == "__main__":
    unittest.main(verbosity=2)
