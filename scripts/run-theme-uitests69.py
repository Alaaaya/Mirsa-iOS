#!/usr/bin/env python3
"""Hark theme (.69) simulator UI test runner. Needs macOS + Xcode + xcodegen. Never a device.

Runs ONLY MirsaUITests/MirsaTheme69UITests (4 tests: picker cycle EN/AR, relaunch persistence EN/AR)
on one disposable iOS Simulator, fails on any failed/skipped/missing test and exports the screenshots.
Usage: python3 scripts/run-theme-uitests69.py [--ar-only]   (ar-only sets MIRSA_UI_LANGUAGE_MODE=ar)
Budget: one monotonic 25-minute deadline for setup, boot, tests, summary and export.
Timeout cleanup adds at most two short process-group termination grace periods.
Command output is retained in artifact logs, not buffered in an unbounded pipe.
"""
import json, os, platform, re, signal, subprocess, sys, tempfile, time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
TESTS = ROOT / "uitests/MirsaTheme69UITests.swift"
CLASS = "MirsaTheme69UITests"
SCHEME = "MirsaUI"
CAP_SECONDS = 25 * 60


def expected_tests():
    names = re.findall(r"^    func (test\w+)\(", TESTS.read_text(), re.MULTILINE)
    if len(names) != 4 or len(set(names)) != 4:
        raise RuntimeError("Expected exactly the four theme UI tests, found %r" % names)
    return names


def pick_simulator(inventory):
    runtimes = {r["identifier"]: r for r in inventory["runtimes"]
                if r.get("isAvailable") is True and r["identifier"].startswith("com.apple.CoreSimulator.SimRuntime.iOS-")}
    found = []
    for runtime, devices in inventory["devices"].items():
        if runtime not in runtimes: continue
        version = tuple(int(v) for v in runtimes[runtime]["version"].split("."))
        for d in devices:
            if d.get("isAvailable") is True and d["name"].startswith("iPhone"):
                found.append((version, d.get("state") == "Booted", d["name"], d["udid"], d))
    if not found: raise RuntimeError("No available iPhone simulator. Install an iOS runtime; tests are never skipped.")
    return max(found)[-1]


TERMINATE_GRACE_SECONDS = 0.25


def remaining(deadline):
    seconds = deadline - time.monotonic()
    if seconds <= 0:
        raise RuntimeError("Theme runner deadline exceeded")
    return seconds


def stop_group(process):
    """Terminate descendants even if the original leader already exited; reap leader."""
    for sig in (signal.SIGTERM, signal.SIGKILL):
        try:
            os.killpg(process.pid, sig)
        except ProcessLookupError:
            break
        if sig == signal.SIGTERM:
            # A leader exiting does not mean its descendants have exited.
            until = time.monotonic() + TERMINATE_GRACE_SECONDS
            while time.monotonic() < until:
                process.poll()
                try:
                    os.killpg(process.pid, 0)
                except ProcessLookupError:
                    break
                except PermissionError:
                    # Darwin may deny a signal-0 group probe during teardown.
                    # This is not proof of exit: retain the bounded grace and
                    # still send SIGKILL. Real signal failures remain fatal.
                    pass
                time.sleep(min(0.01, max(0, until - time.monotonic())))
    process.wait(timeout=TERMINATE_GRACE_SECONDS)


def run(cmd, log, env, timeout=None, *, deadline=None):
    if timeout is not None:
        local_deadline = time.monotonic() + timeout
        deadline = min(deadline, local_deadline) if deadline is not None else local_deadline
    print("+ " + " ".join(map(str, cmd)) + " (log " + str(log) + ")", flush=True)
    if deadline is not None:
        remaining(deadline)
    # A regular file cannot leave the runner blocked reading a silent child or
    # waiting for EOF held open by a descendant. It also bounds Python memory use.
    with log.open("w") as fh:
        process = subprocess.Popen(cmd, cwd=ROOT, env=env, text=True,
                                   stdout=fh, stderr=subprocess.STDOUT,
                                   start_new_session=True)
        try:
            code = process.wait(timeout=remaining(deadline) if deadline is not None else None)
            if deadline is not None:
                remaining(deadline)
        except subprocess.TimeoutExpired as exc:
            raise RuntimeError("Deadline exceeded: %s" % cmd[0]) from exc
        finally:
            # Also remove children left behind by a successful/nonzero leader.
            stop_group(process)
    if code:
        raise subprocess.CalledProcessError(code, cmd)


def verify_summary(summary, want=4):
    keys = ("totalTestCount", "passedTests", "failedTests", "skippedTests", "expectedFailures")
    got = {k: summary.get(k) for k in keys} if isinstance(summary, dict) else {}
    expected = dict(zip(keys, (4, 4, 0, 0, 0)))
    if (want != 4 or not isinstance(summary, dict) or summary.get("result") != "Passed"
            or any(type(got.get(k)) is not int or got[k] != value for k, value in expected.items())):
        raise RuntimeError("Theme UI tests must all pass, none skipped (expected 4): %s" % got)
    return got


def main():
    deadline = time.monotonic() + CAP_SECONDS
    if platform.system() != "Darwin":
        sys.exit("Needs macOS with Xcode (no Swift toolchain here). Linux-safe gates: scripts/tests/test_theme_*69*.py")
    names = expected_tests()
    out = Path(tempfile.mkdtemp(prefix="run-", dir=ROOT / "build")) if (ROOT / "build").exists() else Path(tempfile.mkdtemp(prefix="theme69-"))
    env = os.environ.copy()
    for k in ("SDKROOT", "IPHONEOS_DEPLOYMENT_TARGET", "MACOSX_DEPLOYMENT_TARGET"): env.pop(k, None)
    if "--ar-only" in sys.argv: env["MIRSA_UI_LANGUAGE_MODE"] = "ar"
    def command(cmd, name):
        log = out / name
        run(cmd, log, env, deadline=deadline)
        remaining(deadline)
        return log

    inventory_log = command(["xcrun", "simctl", "list", "--json"], "inventory.json")
    inv = json.loads(inventory_log.read_text())
    dev = pick_simulator(inv)
    (out / "selection.json").write_text(json.dumps({"device": dev, "tests": names}, indent=2))
    print("Theme UI tests on %s (%s), artifacts %s" % (dev["name"], dev["udid"], out), flush=True)
    command(["bash", "scripts/prepare-privatekits-sdk.sh", "iphonesimulator"], "sdk.log")
    command(["xcodegen", "generate"], "xcodegen.log")
    if dev["state"] != "Booted": command(["xcrun", "simctl", "boot", dev["udid"]], "boot.log")
    command(["xcrun", "simctl", "bootstatus", dev["udid"], "-b"], "bootstatus.log")
    # Deterministic locale/animation state for screenshots; harmless on a disposable simulator.
    result = out / "Tests.xcresult"
    only = ["-only-testing:MirsaUITests/%s/%s" % (CLASS, n) for n in names]
    command(["xcodebuild", "test", "-project", "Mirsa.xcodeproj", "-scheme", SCHEME, "-configuration", "Debug",
         "-sdk", "iphonesimulator", "-destination", "platform=iOS Simulator,id=" + dev["udid"],
         "-destination-timeout", "180", "-derivedDataPath", str(out / "DerivedData"),
         "-resultBundlePath", str(result), "-parallel-testing-enabled", "NO",
         "-test-timeouts-enabled", "YES", "-maximum-test-execution-time-allowance", "420",
         "CODE_SIGNING_ALLOWED=NO", *only], "xcodebuild.log")
    summary_log = command(["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(result)], "summary-command.json")
    summary = json.loads(summary_log.read_text())
    (out / "summary.json").write_text(json.dumps(summary, indent=2))
    got = verify_summary(summary, len(names))
    # A failed attachment export fails the entire runner; retain its diagnostics.
    command(["xcrun", "xcresulttool", "export", "attachments", "--path", str(result),
             "--output-path", str(out / "screens")], "screens-export.log")
    screens = out / "screens"
    if not screens.is_dir() or not any(
            p.is_file() and p.suffix.lower() in {".png", ".jpg", ".jpeg", ".heic"} and p.stat().st_size > 0
            for p in screens.rglob("*")):
        raise RuntimeError("Screenshot export produced no nonempty screenshot files")
    remaining(deadline)
    print("Theme UI tests verified: " + json.dumps(got, sort_keys=True), flush=True)
    print("Screenshots: %s" % (out / "screens"))


if __name__ == "__main__":
    main()
