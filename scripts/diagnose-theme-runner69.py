#!/usr/bin/env python3
"""Measurement only. Never edits deadlines, tests or runner; collection is not test clearance."""
import argparse
import contextlib
import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import platform
import signal
import subprocess
import sys
import time
import traceback
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
TARGETS = ("test_absolute_deadline_is_not_reset_by_commands", "test_noisy_child_deadline_retains_log")
NOW = time.monotonic_ns


def write(path, data):
    path.write_text(json.dumps(data, indent=2, default=str) + "\n")


def worker(args):
    out = args.output.resolve()
    out.mkdir(parents=True, exist_ok=True)
    spec = importlib.util.spec_from_file_location("diagnostic_original_tests", ROOT / "scripts/tests/test_theme_runner69.py")
    tests = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(tests)
    runner = tests.runner
    events = []
    def event(kind, **fields):
        events.append(dict(ns=NOW(), kind=kind, **fields))
    original_popen = subprocess.Popen
    original_stop = runner.stop_group
    original_run = runner.run
    original_killpg = os.killpg
    def popen(*pos, **kw):
        event("spawn_enter", argv=pos[0])
        p = original_popen(*pos, **kw)
        event("spawn_return", pid=p.pid)
        original_wait = p.wait
        def wait(timeout=None):
            event("wait_enter", pid=p.pid, timeout=timeout)
            try:
                result = original_wait(timeout=timeout)
                event("wait_return", pid=p.pid, returncode=result)
                return result
            except BaseException as exc:
                event("wait_raise", pid=p.pid, error=type(exc).__name__, detail=str(exc))
                raise
        p.wait = wait
        return p
    def stop(p):
        event("teardown_enter", pid=p.pid, returncode=p.returncode)
        try:
            return original_stop(p)
        finally:
            event("teardown_exit", pid=p.pid, returncode=p.returncode)
    def killpg(pid, sig):
        event("signal_enter", pid=pid, signal=int(sig))
        try:
            return original_killpg(pid, sig)
        except BaseException as exc:
            event("signal_raise", pid=pid, signal=int(sig), error=type(exc).__name__)
            raise

    def observed_run(cmd, log, env, timeout=None, *, deadline=None):
        event("run_enter", deadline=deadline, timeout=timeout)
        try:
            return original_run(cmd, log, env, timeout=timeout, deadline=deadline)
        finally:
            event("run_exit")
            if Path(log).is_file():
                raw = Path(log).read_bytes()
                saved = out / ("retained-%03d.log" % len(list(out.glob("retained-*.log"))))
                saved.write_bytes(raw)
                event("log_snapshot", bytes=len(raw), file=saved.name, sha256=hashlib.sha256(raw).hexdigest())

    status = "UNKNOWN"
    error = None
    test_output = io.StringIO()
    event("measurement_start", mode=args.worker, optimize=sys.flags.optimize)
    with mock.patch.object(runner.subprocess, "Popen", side_effect=popen), \
         mock.patch.object(runner, "run", side_effect=observed_run), \
         mock.patch.object(runner, "stop_group", side_effect=stop), \
         mock.patch.object(runner.os, "killpg", side_effect=killpg):
        if args.worker in ("suite", "target"):
            class Result(unittest.TextTestResult):
                def startTest(self, test):
                    event("test_start", test=test.id())
                    super().startTest(test)
                def stopTest(self, test):
                    event("test_stop", test=test.id())
                    super().stopTest(test)
            suite = (unittest.defaultTestLoader.loadTestsFromModule(tests) if args.worker == "suite"
                     else unittest.TestSuite([tests.RunnerTests(args.target)]))
            result = unittest.TextTestRunner(stream=test_output, verbosity=2, resultclass=Result).run(suite)
            status = "PASS" if result.wasSuccessful() else "FAIL"
            summary = dict(testsRun=result.testsRun, errors=len(result.errors), failures=len(result.failures),
                           skipped=len(result.skipped))
        else:
            sleep_case = args.worker == "marked-sleep"
            start_marker = out / "child-start.ns"
            ready_marker = out / "child-ready.ns"
            exit_marker = out / "child-exit.ns"
            source = ("import time,os\n"
                      "stamp=time.monotonic_ns()\n"
                      f"with open({str(start_marker)!r},'w') as f: f.write(str(stamp))\n"
                      "os.write(1, ('START %d\\n' % stamp).encode())\n"
                      f"with open({str(ready_marker)!r},'w') as f: f.write(str(time.monotonic_ns()))\n")
            source += ("time.sleep(.12)\n"
                       "with open(%r,'w') as f: f.write(str(time.monotonic_ns()))\n" % str(exit_marker)
                       if sleep_case else
                       "while True:\n os.write(1,b'noise retained\\n'*64); time.sleep(.001)\n")
            try:
                with contextlib.redirect_stdout(test_output):
                    runner.run([sys.executable, "-c", source], out / "command.log", os.environ.copy(),
                               **({"deadline": time.monotonic() + .35} if sleep_case else {"timeout": .20}))
                status = "RETURNED"
            except BaseException as exc:
                status = "RAISED"
                error = dict(type=type(exc).__name__, detail=str(exc), traceback=traceback.format_exc())
            summary = dict(markers={p.name: int(p.read_text()) for p in
                                   (start_marker, ready_marker, exit_marker) if p.exists()})
    event("measurement_end", status=status)
    (out / "test-output.log").write_text(test_output.getvalue())
    write(out / "measurement.json", dict(status=status, error=error, summary=summary, events=events,
          python=sys.version, executable=sys.executable, optimize=sys.flags.optimize,
          clock=time.get_clock_info("monotonic")._asdict() if hasattr(time.get_clock_info("monotonic"), "_asdict")
          else str(time.get_clock_info("monotonic"))))
    # This exit code distinguishes collection health from measured test outcome.
    return 0


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", type=Path, default=ROOT / "build/runner-diagnostic69")
    parser.add_argument("--worker", choices=["suite", "target", "marked-sleep", "marked-noise"])
    parser.add_argument("--target", choices=TARGETS)
    parser.add_argument("--repeats", type=int, default=8)
    args = parser.parse_args()
    if args.worker:
        return worker(args)
    out = args.output.resolve()
    out.mkdir(parents=True, exist_ok=True)
    if not 1 <= args.repeats <= 12:
        raise ValueError("Bounded measurement only")
    sources = {p: hashlib.sha256((ROOT / p).read_bytes()).hexdigest() for p in (
        "scripts/run-theme-uitests69.py", "scripts/tests/test_theme_runner69.py", "scripts/diagnose-theme-runner69.py")}
    host = dict(system=platform.system(), machine=platform.machine(), python=sys.version,
                executable=sys.executable, pid=os.getpid(), sourceSHA256=sources,
                head=subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip())
    write(out / "host.json", host)
    collected = []
    for optimized in (False, True):
        # Uninstrumented controls retain the original module entry point and subprocess path.
        control_start = NOW()
        control = subprocess.run([sys.executable, *(["-O"] if optimized else []),
                                  str(ROOT / "scripts/tests/test_theme_runner69.py")],
                                 stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=60)
        control_ns = NOW() - control_start
        control_name = "O" if optimized else "normal"
        (out / (control_name + "-uninstrumented-suite.log")).write_text(control.stdout)
        write(out / (control_name + "-uninstrumented-suite.json"),
              dict(returncode=control.returncode, elapsedNs=control_ns))
        cases = [("suite", None, 0)]
        for i in range(args.repeats):
            cases += [("target", t, i) for t in TARGETS]
            cases += [("marked-sleep", None, i), ("marked-noise", None, i)]
        for mode, target, i in cases:
            folder = out / ("%s-%s-%s-%02d" % ("O" if optimized else "normal", mode, target or "all", i))
            command = [sys.executable, *(["-O"] if optimized else []), __file__, "--worker", mode, "--output", str(folder)]
            if target:
                command += ["--target", target]
            proc = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=60)
            folder.mkdir(parents=True, exist_ok=True)
            (folder / "worker.log").write_text(proc.stdout)
            if proc.returncode:
                raise RuntimeError("Diagnostic worker failed, see " + str(folder))
            data = json.loads((folder / "measurement.json").read_text())
            record = dict(folder=folder.name, status=data["status"], summary=data["summary"])
            events = data["events"]
            spawn = next((e["ns"] for e in events if e["kind"] == "spawn_enter"), None)
            returned = next((e["ns"] for e in events if e["kind"] == "spawn_return"), None)
            waits = [e for e in events if e["kind"] in ("wait_enter", "wait_return", "wait_raise")]
            teardown_start = next((e["ns"] for e in events if e["kind"] == "teardown_enter"), None)
            teardown_end = next((e["ns"] for e in events if e["kind"] == "teardown_exit"), None)
            if spawn and returned:
                record["spawnMs"] = (returned - spawn) / 1e6
            if teardown_start and teardown_end:
                record["teardownMs"] = (teardown_end - teardown_start) / 1e6
            record["waits"] = waits
            record["markerFromSpawnMs"] = {name: (stamp - spawn) / 1e6 for name, stamp in
                                         data["summary"].get("markers", {}).items()} if spawn else {}
            log = folder / "command.log"
            record["logBytes"] = log.stat().st_size if log.exists() else None
            collected.append(record)
            print(json.dumps(record), flush=True)
    write(out / "collection.json", dict(status="COLLECTED-NOT-TEST-CLEARANCE", host=host, measurements=collected,
          caveats=["Wrappers timestamp parent spawn/wait/signal/teardown without clock mocking.",
                   "Marked children are separate diagnostic variants, not original tests.",
                   "Child start marker is first observed timestamp after importing time and os.",
                   "No production/test deadline or assertion changed; original full suites and individual tests retained.",
                   "These runs cannot retrospectively measure the failed job's child startup."]))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
