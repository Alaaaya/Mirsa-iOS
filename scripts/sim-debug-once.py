#!/usr/bin/env python3
"""One simulator fixture run, with independent bounded diagnostics."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import importlib.util
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("capture", ROOT / "scripts/sim-debug-capture.py")
capture = importlib.util.module_from_spec(spec)
spec.loader.exec_module(capture)
RAW = ROOT / "build/keyboard-fixture"
EVIDENCE = ROOT / "sim-debug-evidence"
LIMITS = dict(boot_seconds=30, bootstatus_seconds=180, fixture_seconds=300,
              capture_seconds=48, file_bytes=524288, artifact_bytes=8388608,
              watchdog_seconds=650)


def save(name, value):
    EVIDENCE.mkdir(exist_ok=True)
    (EVIDENCE / name).write_text(json.dumps(value, indent=2) + "\n")


def command(name, argv, seconds):
    path = EVIDENCE / (name + ".log")
    reason = capture.record(argv, path, seconds, maximum=524288)
    return reason == "complete" and re.search(r"CAPTURE reason=complete exit=0\b", path.read_text(errors="replace")) is not None


def snapshot():
    marker = RAW / "container-path.txt"
    if not marker.is_file():
        return
    source = Path(marker.read_text().strip())
    # Never read another simulator or arbitrary host files.
    allowed = Path.home() / "Library/Developer/CoreSimulator/Devices"
    if not source.is_absolute() or not source.is_relative_to(allowed):
        return
    for name in ("KeyboardBarProgress.json", "KeyboardBarTests.json", "FileProtectionObservation.json"):
        path = source / "Documents" / name
        if path.is_file() and not path.is_symlink() and path.stat().st_size < 131072:
            data = path.read_bytes()
            (EVIDENCE / name).write_bytes(data)
            if name == "KeyboardBarProgress.json":
                history = EVIDENCE / "checkpoint-history.jsonl"
                old = getattr(snapshot, "last", None)
                if data != old:
                    with history.open("ab") as output:
                        if output.tell() < 262144:
                            output.write(data + b"\n")
                    snapshot.last = data


def pack():
    EVIDENCE.mkdir(exist_ok=True)
    total = sum(p.stat().st_size for p in EVIDENCE.rglob("*") if p.is_file())
    manifest = []
    for path in sorted(RAW.glob("*")):
        if not path.is_file() or path.is_symlink():
            continue
        if path.suffix not in (".json", ".log", ".txt", ".png"):
            continue
        size = path.stat().st_size
        maximum = min(LIMITS["file_bytes"], max(0, LIMITS["artifact_bytes"] - total - 65536))
        if not maximum:
            break
        # Full checkpoint and result JSON are always small. Large logs keep tails.
        with path.open("rb") as source:
            source.seek(max(0, size - maximum))
            data = source.read(maximum)
        target = EVIDENCE / ("raw-" + path.name)
        target.write_bytes(data)
        total += len(data)
        manifest.append(dict(name=path.name, original_bytes=size, retained_bytes=len(data), truncated=size > len(data)))
    save("file-manifest.json", manifest)
    # Independent immutable upload snapshot. Never upload active writer files.
    destination = ROOT / "sim-debug-upload"
    if destination.exists():
        shutil.rmtree(destination)
    destination.mkdir()
    files = [p for p in EVIDENCE.rglob("*") if p.is_file() and not p.is_symlink()]
    files.sort(key=lambda p: (p.suffix != ".json", "stderr" not in p.name, "sample" not in p.name, str(p)))
    remaining = LIMITS["artifact_bytes"] - 65536
    packaged = []
    for path in files[:96]:
        size = path.stat().st_size
        maximum = min(LIMITS["file_bytes"], remaining)
        if maximum <= 0:
            break
        target = destination / path.relative_to(EVIDENCE)
        target.parent.mkdir(parents=True, exist_ok=True)
        with path.open("rb") as source:
            source.seek(max(0, size-maximum))
            data = source.read(maximum)
        target.write_bytes(data)
        remaining -= len(data)
        packaged.append(dict(name=str(path.relative_to(EVIDENCE)), original_bytes=size, retained_bytes=len(data)))
    (destination / "upload-manifest.json").write_text(json.dumps(packaged, indent=2)+"\n")
    assert sum(p.stat().st_size for p in destination.rglob("*") if p.is_file()) <= LIMITS["artifact_bytes"]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--pack-only", action="store_true")
    args = parser.parse_args()
    EVIDENCE.mkdir(exist_ok=True)
    if args.pack_only:
        pack()
        return 0
    started = time.monotonic()
    def alarm(signum, frame):
        raise TimeoutError("650-second independent diagnostic watchdog")
    signal.signal(signal.SIGALRM, alarm)
    signal.alarm(LIMITS["watchdog_seconds"])
    save("run-contract.json", dict(head=subprocess.check_output(["git", "rev-parse", "HEAD"]).decode().strip(),
                                  limits=LIMITS, assertions=117, ipa=False, inspector=False))
    device = None
    try:
        applications = sorted(Path("/Applications").glob("Xcode_26*.app"))
        if applications and not command("select-xcode", ["sudo", "xcode-select", "-s", str(applications[-1])], 15):
            raise RuntimeError("bounded Xcode selection failed")
        if not command("sdk-version", ["xcrun", "--sdk", "iphonesimulator", "--show-sdk-version"], 15):
            raise RuntimeError("SDK version command failed")
        version = (EVIDENCE / "sdk-version.log").read_text().splitlines()[1]
        if int(version.split(".")[0]) < 26:
            raise RuntimeError("SDK26 required, not weakening native glass coverage")
        if not command("devices", ["xcrun", "simctl", "list", "devices", "available", "-j"], 15):
            raise RuntimeError("device enumeration failed")
        text = (EVIDENCE / "devices.log").read_text()
        devices = json.loads(text[text.index("{"):text.rindex("}") + 1])
        device = next(d["udid"] for group in devices["devices"].values() for d in group if d["name"].startswith("iPhone"))
        # Fresh hosted runner, do not touch any other simulator.
        command("boot", ["xcrun", "simctl", "boot", device], LIMITS["boot_seconds"])
        if not command("bootstatus", ["xcrun", "simctl", "bootstatus", device, "-b"], LIMITS["bootstatus_seconds"]):
            raise RuntimeError("bounded bootstatus failed")
        fixture_started = time.monotonic()
        tasks = []
        next_capture = 20
        with ThreadPoolExecutor(max_workers=2) as executor:
            future = executor.submit(
                command, "fixture-wrapper",
                [sys.executable, "scripts/run-fixture-bounded.py", "--seconds", "300",
                 "--log", str(RAW / "keyboard-fixture.log"), "--", "bash", "keyboard-bar/simulator-tests.sh"],
                310)
            while not future.done():
                snapshot()
                elapsed = time.monotonic() - fixture_started
                if elapsed >= next_capture and (not tasks or tasks[-1].done()):
                    batch = EVIDENCE / ("capture-%03d" % int(elapsed))
                    tasks.append(executor.submit(command, "capture-%03d-driver" % int(elapsed),
                        [sys.executable, "scripts/sim-debug-capture.py", str(batch)], LIMITS["capture_seconds"]))
                    next_capture += 100
                time.sleep(0.5)
            success = future.result()
            for task in tasks:
                task.result()
        snapshot()
        save("outcome.json", dict(passed=success, elapsed_seconds=time.monotonic() - started,
                                 evidence_scope="One real UIKit fixture, no device application build or inspector"))
        return 0 if success else 1
    except Exception as error:
        save("blocker.json", dict(error=repr(error), elapsed_seconds=time.monotonic() - started))
        return 1
    finally:
        snapshot()
        pack()
        if device:
            command("shutdown", ["xcrun", "simctl", "shutdown", device], 8)
        signal.alarm(0)


if __name__ == "__main__":
    sys.exit(main())
