#!/usr/bin/env python3
"""Run every Mirsa Multitask, Motion and Real-Apps search/sort model XCTest on iOS Simulator (portable XCTest on Linux).

Compiles the exact production models ios-app/Apps/MirsaMultitaskCore.swift,
ios-app/Apps/MirsaMotionCore.swift and ios-app/Apps/AppsSearchSort.swift with
tests/MirsaMultitaskTests.swift, tests/MirsaMotionTests.swift and
tests/AppsSearchSortTests.swift. No app host, UIKit or network needed. (The branch-only
Multitask compile check workflow is the repo's simulator test gate for feature
branches, so it runs every model suite listed here.)"""
import json
import os
from pathlib import Path
import platform
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
TESTS = ROOT / "tests/MirsaMultitaskTests.swift"
MODEL = ROOT / "ios-app/Apps/MirsaMultitaskCore.swift"
TARGET = "MirsaMultitaskTests"
MOTION_TESTS = ROOT / "tests/MirsaMotionTests.swift"
MOTION_MODEL = ROOT / "ios-app/Apps/MirsaMotionCore.swift"
MOTION_TARGET = "MirsaMotionTests"
# Real Apps search, sort and signing-expiry buckets (stacked feature). Foundation-only
# model, no ManagedApp: the bridge lives in ExpiryDashboardView.swift.
SEARCH_TESTS = ROOT / "tests/AppsSearchSortTests.swift"
SEARCH_MODEL = ROOT / "ios-app/Apps/AppsSearchSort.swift"
SEARCH_TARGET = "AppsSearchSortTests"


def test_names(path=TESTS):
    return re.findall(r"^    func (test\w+)\(", path.read_text(), re.MULTILINE)


def test_inventory():
    """(test class, test name) for every Multitask model XCTest and, when present, Motion and search/sort XCTest."""
    pairs = [(TARGET, name) for name in test_names(TESTS)]
    if MOTION_TESTS.is_file() and MOTION_MODEL.is_file():
        pairs += [(MOTION_TARGET, name) for name in test_names(MOTION_TESTS)]
    if SEARCH_TESTS.is_file() and SEARCH_MODEL.is_file():
        pairs += [(SEARCH_TARGET, name) for name in test_names(SEARCH_TESTS)]
    names = [name for _, name in pairs]
    if not names or len(names) != len(set(names)):
        raise RuntimeError("Expected unique, nonempty multitask/motion/search XCTest inventory")
    return pairs


def model_sources():
    sources = [MODEL, TESTS]
    if MOTION_TESTS.is_file() and MOTION_MODEL.is_file():
        sources += [MOTION_MODEL, MOTION_TESTS]
    if SEARCH_TESTS.is_file() and SEARCH_MODEL.is_file():
        sources += [SEARCH_MODEL, SEARCH_TESTS]
    return sources


def simulator(inventory):
    """Select an installed, available iPhone on the newest available iOS runtime."""
    runtimes = {r["identifier"]: r for r in inventory["runtimes"]
                if r.get("isAvailable") is True and
                r["identifier"].startswith("com.apple.CoreSimulator.SimRuntime.iOS-")}
    candidates = []
    for runtime, devices in inventory["devices"].items():
        if runtime not in runtimes:
            continue
        version = tuple(int(v) for v in runtimes[runtime]["version"].split("."))
        for device in devices:
            if device.get("isAvailable") is True and device["name"].startswith("iPhone"):
                candidates.append((version, device.get("state") == "Booted",
                                   device["name"], device["udid"], runtime, device))
    if not candidates:
        raise RuntimeError("No available installed iPhone/iOS Simulator. Install a runtime; tests cannot be skipped.")
    chosen = max(candidates)
    return {**chosen[-1], "runtime": chosen[-2]}


def project_spec():
    # Compile the exact production model and complete existing XCTest source.
    # No app host, app dependencies, generated fixtures or device SDK needed.
    return {
        "name": "MirsaMultitask",
        "settings": {"base": {"SWIFT_VERSION": "5.0", "CODE_SIGNING_ALLOWED": "NO"}},
        "targets": {TARGET: {
            "type": "bundle.unit-test", "platform": "iOS", "deploymentTarget": "18.0",
            "sources": [{"path": str(source)} for source in model_sources()],
            "settings": {"base": {
                "PRODUCT_BUNDLE_IDENTIFIER": "com.alaa.mirsa.multitask-tests",
                "GENERATE_INFOPLIST_FILE": "YES", "TEST_HOST": "", "BUNDLE_LOADER": "",
            }},
        }},
        "schemes": {TARGET: {
            "build": {"targets": {TARGET: ["test"]}},
            "test": {"config": "Debug", "targets": [TARGET]},
        }},
    }


def verify_summary(summary, expected):
    wanted = {"totalTestCount": expected, "passedTests": expected,
              "failedTests": 0, "skippedTests": 0, "expectedFailures": 0}
    if summary.get("result") != "Passed" or any(summary.get(k) != v for k, v in wanted.items()):
        raise RuntimeError(f"All {expected} XCTest cases must pass, none skipped: {summary}")
    return wanted


def logged(command, directory, name, env):
    print("+ " + " ".join(map(str, command)), flush=True)
    with (directory / name).open("w") as log:
        process = subprocess.Popen(command, cwd=ROOT, env=env, text=True,
                                   stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        with process.stdout:
            for line in process.stdout:
                print(line, end="", flush=True)
                log.write(line)
                log.flush()
        status = process.wait()
    if status:
        raise subprocess.CalledProcessError(status, command)


def run_simulator(names):
    base = ROOT / "build/xctest-multitask"
    base.mkdir(parents=True, exist_ok=True)
    directory = Path(tempfile.mkdtemp(prefix="run-", dir=base))
    print(f"XCTest logs, inventory and result bundle retained at {directory}", flush=True)
    # Prevent inherited device SDK/deployment settings contaminating test tools.
    env = os.environ.copy()
    for key in ("SDKROOT", "IPHONEOS_DEPLOYMENT_TARGET", "MACOSX_DEPLOYMENT_TARGET",
                "SWIFT_EXEC", "SWIFT_DRIVER_SWIFT_FRONTEND_EXEC"):
        env.pop(key, None)
    inventory = json.loads(subprocess.check_output(
        ["xcrun", "simctl", "list", "--json"], env=env, text=True))
    (directory / "simulators.json").write_text(json.dumps(inventory, indent=2) + "\n")
    device = simulator(inventory)
    (directory / "selection.json").write_text(
        json.dumps({"device": device, "expectedTests": names}, indent=2) + "\n")
    print(f"Running ALL {len(names)} XCTest cases on {device['name']} ({device['runtime']}, {device['udid']})", flush=True)
    spec = directory / "project.json"
    spec.write_text(json.dumps(project_spec(), indent=2) + "\n")
    logged(["xcodegen", "generate", "--spec", str(spec), "--project", str(directory)],
           directory, "xcodegen.log", env)
    if device["state"] != "Booted":
        logged(["xcrun", "simctl", "boot", device["udid"]], directory, "boot.log", env)
    logged(["xcrun", "simctl", "bootstatus", device["udid"], "-b"],
           directory, "bootstatus.log", env)
    result = directory / "Tests.xcresult"
    logged(["xcodebuild", "test",
            "-project", str(directory / "MirsaMultitask.xcodeproj"),
            "-scheme", TARGET, "-configuration", "Debug", "-sdk", "iphonesimulator",
            "-destination", f"platform=iOS Simulator,id={device['udid']}",
            "-destination-timeout", "180", "-derivedDataPath", str(directory / "DerivedData"),
            "-resultBundlePath", str(result), "-parallel-testing-enabled", "NO",
            "-test-timeouts-enabled", "YES", "-maximum-test-execution-time-allowance", "120",
            "CODE_SIGNING_ALLOWED=NO"],
           directory, "xcodebuild.log", env)
    summary = json.loads(subprocess.check_output(
        ["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(result)],
        env=env, text=True))
    (directory / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
    counts = verify_summary(summary, len(names))
    print("Simulator XCTest verified: " + json.dumps(counts, sort_keys=True), flush=True)


def run_portable(names):
    with tempfile.TemporaryDirectory(prefix="mirsa-multitask-") as temp:
        directory = Path(temp)
        registrations = ",\n".join(f'("{name}", {cls}.{name})' for cls, name in test_inventory())
        main = directory / "main.swift"
        main.write_text("import XCTest\nXCTMain([testCase([\n" + registrations + "\n])])\n")
        executable = directory / "tests"
        extra = os.environ.get("SWIFTC_FLAGS", "").split()
        subprocess.run([os.environ.get("SWIFTC", "swiftc"), *extra, *map(str, model_sources()),
                        str(main), "-o", str(executable)], cwd=ROOT, check=True)
        print(f"Portable XCTest: all {len(names)} multitask/motion/search cases compiled and run", flush=True)
        subprocess.run([str(executable)], cwd=ROOT, check=True)


if __name__ == "__main__":
    names = [name for _, name in test_inventory()]
    if platform.system() == "Darwin":
        run_simulator(names)
    else:
        run_portable(names)
