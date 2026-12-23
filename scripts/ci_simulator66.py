"""Shared readiness polling for disposable CI simulators, never a user device."""
import json
import pathlib
import subprocess
import sys
import time

import ci_process66

out = pathlib.Path("build/keyboard-fixture")

def command(label, args, seconds, optional=False, result=False):
    path = out / (label + ".log")
    output = out / (label + ".stdout.log")
    with path.open("w", buffering=1) as log, output.open("wb") as stream:
        log.write("START " + repr(args) + "\n")
        try:
            code = ci_process66.bounded_run(args, stdout=stream, stderr=subprocess.STDOUT, timeout=seconds).returncode
        except subprocess.TimeoutExpired:
            log.write("DEADLINE exceeded after %ss (bounded group cleanup)\n" % seconds)
            code = 124
        log.write("END status=%s\n" % code)
    # stdout can be exactly empty on successful shutdown, erase, boot and readiness.
    text = output.read_text(errors="replace")
    print(label, "status", code, "\n" + "\n".join(text.splitlines()[-15:]), flush=True)
    if code and not optional: raise RuntimeError("%s failed (%s), see %s" % (label, code, path))
    return (code, text.strip()) if result else text.strip()


def records(value):
    return [v for v in value if isinstance(v, dict)] if isinstance(value, list) else []


def available(record):
    return record.get("isAvailable") is not False and not record.get("availabilityError") and "unavailable" not in str(record.get("availability", "")).lower()


def wait_ready(device, prefix, timeout=300):
    # One wall-clock deadline includes all per-call timeouts and cleanup.
    deadline = time.monotonic() + timeout
    count = 0
    last = "device not yet Booted"
    def poll(label, args):
        remaining = deadline - time.monotonic()
        # Timeout cleanup can consume at most 4 additional seconds.
        if remaining <= 4:
            return 124, ""
        return command(label, args, min(15, remaining - 4), optional=True, result=True)
    while time.monotonic() < deadline:
        count += 1
        label = "%s-ready-%03d" % (prefix, count)
        status, text = poll(label + "-devices", ["xcrun", "simctl", "list", "devices", "-j"])
        try:
            value = json.loads(text) if status == 0 else {}
        except (ValueError, TypeError):
            value = {}
        devices = value.get("devices") if isinstance(value, dict) else None
        groups = devices.values() if isinstance(devices, dict) else ()
        if not any(str(d.get("udid", "")).upper().strip() == device.upper().strip() and d.get("state") == "Booted" and available(d)
                   for group in groups for d in records(group)):
            last = "target missing, unavailable or not Booted"
        else:
            status, text = poll(label + "-springboard", ["xcrun", "simctl", "spawn", device, "launchctl", "print", "system"])
            if status == 0 and "com.apple.springboard" in text.lower():
                return "springboard"
            shot = (out / (label + "-screen.png")).resolve()
            status, _ = poll(label + "-screenshot", ["xcrun", "simctl", "io", device, "screenshot", str(shot)])
            # A stale/partial PNG from a failing command never establishes readiness.
            if status == 0 and shot.is_file() and shot.stat().st_size > 0:
                return "screenshot"
            last = "target Booted but SpringBoard and screenshot are not ready"
        remaining = deadline - time.monotonic()
        if remaining <= 4:
            break
        time.sleep(min(5, remaining))
    raise RuntimeError("Simulator %s readiness deadline (%ss): %s" % (device, timeout, last))


if __name__ == "__main__":
    device = str(__import__("uuid").UUID(sys.argv[1]))
    out = pathlib.Path(sys.argv[2])
    out.mkdir(parents=True, exist_ok=True)
    print("Simulator ready via " + wait_ready(device, "simulator", timeout=900), flush=True)
