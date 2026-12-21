"""Select and retain a real Xcode-supported destination for disposable Intel CI."""
import argparse
import contextlib
import json
import pathlib
import re
import subprocess
import sys
import uuid

import ci_process66
import ci_simulator66

# Overrides apply only to CI simulator invocations, never project/device settings.
BUILD_SETTINGS = ["ARCHS=x86_64", "EXCLUDED_ARCHS=", "ONLY_ACTIVE_ARCH=YES"]
SCHEMES = ("Mirsa", "MirsaUI")


def destinations(text):
    result = {}
    for block in re.findall(r"\{([^{}]+)\}", text):
        fields = dict(re.findall(r"(?:^|,)\s*([A-Za-z]+):\s*([^,]+)", block))
        if fields.get("platform", "").strip() != "iOS Simulator":
            continue
        if fields.get("arch", "").strip() != "x86_64" or fields.get("error"):
            continue
        try:
            device = str(uuid.UUID(fields.get("id", "").strip())).upper()
        except ValueError:
            continue
        result[device] = {k: v.strip() for k, v in fields.items()}
    return result


def supported(inventory, schemes, preferred=None):
    runtimes = {r["identifier"]: r for r in inventory.get("runtimes", [])
                if r.get("identifier") and ci_simulator66.available(r)
                and str(r.get("identifier", "")).startswith("com.apple.CoreSimulator.SimRuntime.iOS-")
                and re.match(r"^(2[6-9]|[3-9][0-9])(?:\.|$)", str(r.get("version", "")))
                and ("supportedArchitectures" not in r or "x86_64" in r["supportedArchitectures"])}
    common = set.intersection(*(set(schemes[s]) for s in SCHEMES))
    candidates = []
    for runtime, devices in inventory.get("devices", {}).items():
        if runtime not in runtimes:
            continue
        for d in ci_simulator66.records(devices):
            device = str(d.get("udid", "")).strip().upper()
            if device not in common or not ci_simulator66.available(d) or not d.get("name", "").startswith("iPhone"):
                continue
            version = str(runtimes[runtime]["version"])
            if any(schemes[s][device].get("OS") != version for s in SCHEMES):
                continue
            candidates.append((d.get("state") != "Booted", device, runtime))
    if preferred:
        preferred = str(uuid.UUID(preferred)).upper()
        candidates = [c for c in candidates if c[1] == preferred]
    if not candidates:
        raise RuntimeError("No real x86_64 iOS 26+ iPhone destination shared by both Xcode schemes and available runtimes; refusing placeholder/replacement")
    _, device, runtime = sorted(candidates)[0]
    return device, runtime


def capture(out, name, args, seconds):
    path = out / (name + ".log")
    with path.open("wb") as log:
        result = ci_process66.bounded_run(args, timeout=seconds, stdout=log, stderr=subprocess.STDOUT)
    text = path.read_text(errors="replace")
    if result.returncode:
        raise RuntimeError("Destination evidence command failed: " + str(path))
    return text


def verify(out, preferred=None):
    out.mkdir(parents=True, exist_ok=True)
    inventory = json.loads(capture(out, "simctl-inventory", ["xcrun", "simctl", "list", "-j"], 30))
    schemes = {}
    for scheme in SCHEMES:
        text = capture(out, scheme + "-destinations", [
            "xcodebuild", "-project", "Mirsa.xcodeproj", "-scheme", scheme,
            "-configuration", "Debug", "-showdestinations", *BUILD_SETTINGS], 300)
        schemes[scheme] = destinations(text)
    device, runtime = supported(inventory, schemes, preferred)
    (out / "selected.json").write_text(json.dumps({
        "device": device, "runtime": runtime, "arch": "x86_64",
        "settings": BUILD_SETTINGS, "schemes": {s: schemes[s][device] for s in SCHEMES}
    }, indent=2) + "\n")
    return device


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("mode", choices=["select", "retain"])
    parser.add_argument("out", type=pathlib.Path)
    parser.add_argument("device", nargs="?")
    args = parser.parse_args()
    if args.mode == "retain" and not args.device:
        parser.error("retain requires the original device")
    device = verify(args.out, args.device)
    if args.mode == "retain":
        # Never erase/delete/recreate or silently switch after test data exists.
        with contextlib.redirect_stdout(sys.stderr):
            ci_simulator66.out = args.out
            ci_simulator66.command("boot", ["xcrun", "simctl", "boot", device], 45, optional=True)
            ci_simulator66.wait_ready(device, "retained")
    print(device)


if __name__ == "__main__":
    main()
