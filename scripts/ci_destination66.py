"""Evidence-based CI simulator selection; production build settings are untouched."""
import argparse
import contextlib
import json
import os
import pathlib
import re
import subprocess
import sys
import tempfile
import uuid

import ci_process66
import ci_simulator66

BUILD_SETTINGS = ["ARCHS=x86_64", "EXCLUDED_ARCHS=", "ONLY_ACTIVE_ARCH=YES"]
SCHEMES = ("Mirsa", "MirsaUI")
# Each probe changes one narrow simulator setting relative to the failed command.
PROFILES = {
    "failed-command": BUILD_SETTINGS,
    "qualified-exclusion": [*BUILD_SETTINGS, "EXCLUDED_ARCHS[sdk=iphonesimulator*]="],
    "explicit-simulator-sdk": ["-sdk", "iphonesimulator", *BUILD_SETTINGS],
    "sdk-and-qualified-exclusion": ["-sdk", "iphonesimulator", *BUILD_SETTINGS,
                                    "EXCLUDED_ARCHS[sdk=iphonesimulator*]="],
}
SETTING_KEYS = (
    "ARCHS", "ARCHS_STANDARD", "VALID_ARCHS", "EXCLUDED_ARCHS", "ONLY_ACTIVE_ARCH",
    "SDKROOT", "SDK_NAME", "PLATFORM_NAME", "EFFECTIVE_PLATFORM_NAME",
    "SUPPORTED_PLATFORMS", "IPHONEOS_DEPLOYMENT_TARGET", "NATIVE_ARCH",
    "NATIVE_ARCH_ACTUAL", "TARGET_NAME", "PRODUCT_TYPE",
)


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


def safe_diagnostics(text):
    for key, value in os.environ.items():
        if value and re.search(r"SECRET|TOKEN|PASSWORD|CREDENTIAL|PRIVATE_KEY|API_KEY", key, re.I):
            text = text.replace(value, "[redacted]")
    return text


def actual_settings(out, scheme, settings):
    args = ["xcodebuild", "-project", "Mirsa.xcodeproj", "-scheme", scheme,
            "-configuration", "Debug", "-showBuildSettings", "-json",
            "-destination", "generic/platform=iOS Simulator", *settings]
    # Full settings can inherit the staging token. Never log or persist unfiltered output.
    with tempfile.TemporaryFile() as stream, tempfile.TemporaryFile() as errors:
        result = ci_process66.bounded_run(args, timeout=300, stdout=stream, stderr=errors)
        stream.seek(0)
        text = stream.read().decode(errors="replace")
        errors.seek(0)
        diagnostic = safe_diagnostics(errors.read().decode(errors="replace"))
    (out / (scheme + "-settings-stderr.log")).write_text(diagnostic)
    if diagnostic:
        print(scheme + " effective settings diagnostics\n" + diagnostic, file=sys.stderr, flush=True)
    if result.returncode:
        # Preserve actual command errors, never the unfiltered build-settings body.
        errors = "\n".join(line for line in text.splitlines()
                           if re.search(r"error:|Unable to|not installed|not supported", line, re.I))
        (out / (scheme + "-settings-error.log")).write_text(safe_diagnostics(errors))
        raise RuntimeError("Cannot obtain effective simulator settings for " + scheme
                           + " (exit " + str(result.returncode) + "); see settings diagnostics")
    values = json.loads(text)
    filtered = []
    for value in values:
        build = value.get("buildSettings", {})
        filtered.append({"target": value.get("target"),
                         "settings": {k: build[k] for k in SETTING_KEYS if k in build}})
    if not filtered or not any(v["target"] == "Mirsa" for v in filtered):
        raise RuntimeError("Effective settings missing actual Mirsa target")
    (out / (scheme + "-effective-settings.json")).write_text(json.dumps(filtered, indent=2) + "\n")
    print(scheme + " effective simulator settings " + json.dumps(filtered), file=sys.stderr, flush=True)
    return filtered


def settings_allow(settings, runtime):
    def version(text):
        if not re.fullmatch(r"\d+(?:\.\d+)*", str(text)):
            raise ValueError("Missing/invalid effective deployment target")
        return tuple(int(x) for x in str(text).split(".")) + (0,) * (4 - len(str(text).split(".")))
    found = False
    for item in settings:
        if item["target"] not in {"Mirsa", "MirsaLiveActivity", "MirsaTests", "MirsaUITests"}:
            continue
        found = True
        s = item["settings"]
        if ("x86_64" not in s.get("ARCHS", "").split()
                or "x86_64" in s.get("EXCLUDED_ARCHS", "").split()
                or ("VALID_ARCHS" in s and "x86_64" not in s["VALID_ARCHS"].split())
                or s.get("PLATFORM_NAME") != "iphonesimulator"
                or "iphonesimulator" not in s.get("SUPPORTED_PLATFORMS", "").split()
                or version(s.get("IPHONEOS_DEPLOYMENT_TARGET", "")) > version(runtime)):
            raise ValueError("Resolved simulator architecture/platform/deployment rejects " + item["target"])
    if not found:
        raise ValueError("No app target settings")


def inspect_profile(out, settings, inventory, preferred):
    out.mkdir(parents=True, exist_ok=True)
    schemes, effective, errors = {}, {}, []
    for scheme in SCHEMES:
        try:
            text = capture(out, scheme + "-destinations", [
                "xcodebuild", "-project", "Mirsa.xcodeproj", "-scheme", scheme,
                "-configuration", "Debug", "-showdestinations", *settings], 300)
            print(scheme + " showdestinations\n" + text, file=sys.stderr, flush=True)
            schemes[scheme] = destinations(text)
        except (RuntimeError, ValueError, subprocess.TimeoutExpired) as error:
            errors.append(scheme + " destination evidence: " + str(error))
        try:
            effective[scheme] = actual_settings(out, scheme, settings)
        except (RuntimeError, ValueError, subprocess.TimeoutExpired) as error:
            errors.append(scheme + " effective settings: " + str(error))
    (out / "profile-evidence.json").write_text(json.dumps({
        "schemes": schemes, "effectiveSettings": effective, "errors": errors}, indent=2) + "\n")
    if errors:
        raise RuntimeError("; ".join(errors))
    device, runtime = supported(inventory, schemes, preferred)
    version = next(r["version"] for r in inventory["runtimes"] if r["identifier"] == runtime)
    for values in effective.values():
        settings_allow(values, version)
    return {"device": device, "runtime": runtime, "runtimeVersion": version,
            "arch": "x86_64", "settings": settings,
            "schemes": {s: schemes[s][device] for s in SCHEMES},
            "effectiveSettings": effective}


def verify(out, preferred=None, selected_settings=None):
    out.mkdir(parents=True, exist_ok=True)
    for name, command in [
        ("xcode-select", ["xcode-select", "-p"]),
        ("xcode-version", ["xcodebuild", "-version"]),
        ("sdks", ["xcodebuild", "-showsdks"]),
        ("host-arch", ["uname", "-m"]),
    ]:
        text = capture(out, name, command, 30)
        print(name + "\n" + text, file=sys.stderr, flush=True)
    inventory = json.loads(capture(out, "simctl-inventory", ["xcrun", "simctl", "list", "-j"], 30))
    profiles = PROFILES if selected_settings is None else {"retained-profile": selected_settings}
    if selected_settings is not None and selected_settings not in PROFILES.values():
        raise ValueError("Unrecognized CI simulator setting profile")
    outcomes, selection = {}, None
    for name, settings in profiles.items():
        try:
            proof = inspect_profile(out / name, settings, inventory, preferred)
            outcomes[name] = {"eligible": True, "device": proof["device"]}
            if selection is None:
                selection = dict(proof, profile=name)
        except (RuntimeError, ValueError, subprocess.TimeoutExpired) as error:
            outcomes[name] = {"eligible": False, "error": str(error)}
        # Retention must use the same exact validated settings, never probe alternatives.
    diagnosis = {"profiles": outcomes, "selected": selection["profile"] if selection else None,
                 "rootCauseEstablished": False}
    if selection:
        old_failed = not outcomes.get("failed-command", {"eligible": True})["eligible"]
        diagnosis["narrowCausalDifference"] = selection["profile"] if old_failed else None
        # Eligibility alone does not prove why Xcode omitted a device. Preserve
        # resolved settings and independently replay the old command as a control.
        if old_failed:
            try:
                inspect_profile(out / "failed-command-control", BUILD_SETTINGS, inventory, preferred)
                diagnosis["failedCommandReproduced"] = False
            except (RuntimeError, ValueError, subprocess.TimeoutExpired) as error:
                diagnosis["failedCommandReproduced"] = True
                diagnosis["controlError"] = str(error)
            path = out / "failed-command" / "profile-evidence.json"
            baseline = json.loads(path.read_text()) if path.exists() else {}
            if (baseline and not baseline.get("errors") and diagnosis["failedCommandReproduced"]
                    and all(s in baseline.get("effectiveSettings", {}) for s in SCHEMES)):
                previous = baseline["effectiveSettings"]
                changes = {}
                for scheme in SCHEMES:
                    before = next(v["settings"] for v in previous[scheme] if v["target"] == "Mirsa")
                    after = next(v["settings"] for v in selection["effectiveSettings"][scheme] if v["target"] == "Mirsa")
                    changes[scheme] = {k: {"before": before.get(k), "after": after.get(k)}
                                       for k in SETTING_KEYS if before.get(k) != after.get(k)}
                diagnosis["effectiveSettingDifferences"] = changes
                diagnosis["rootCauseEstablished"] = all(
                    "EXCLUDED_ARCHS" in changes[s]
                    and "x86_64" in str(changes[s]["EXCLUDED_ARCHS"]["before"] or "").split()
                    and "x86_64" not in str(changes[s]["EXCLUDED_ARCHS"]["after"] or "").split()
                    for s in SCHEMES)
                if diagnosis["rootCauseEstablished"]:
                    diagnosis["rootCause"] = "Effective SDK-conditional architecture exclusion rejected Intel simulator"
        (out / "selected.json").write_text(json.dumps(selection, indent=2) + "\n")
        (out / "settings.args").write_text("".join(s + "\n" for s in selection["settings"]))
    (out / "diagnosis.json").write_text(json.dumps(diagnosis, indent=2) + "\n")
    print("CI destination diagnosis " + json.dumps(diagnosis), file=sys.stderr, flush=True)
    if selection is None:
        raise RuntimeError("No evidence-backed simulator profile; inspect all effective settings/destinations. Root cause remains unproven.")
    return selection["device"]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("mode", choices=["select", "retain"])
    parser.add_argument("out", type=pathlib.Path)
    parser.add_argument("device", nargs="?")
    parser.add_argument("--settings-file", type=pathlib.Path)
    args = parser.parse_args()
    if args.mode == "retain" and (not args.device or not args.settings_file):
        parser.error("retain requires original device and exact selected settings")
    settings = None
    if args.settings_file:
        original = json.loads(args.settings_file.read_text())
        if original["device"] != str(uuid.UUID(args.device)).upper():
            raise ValueError("Selected original device mismatch")
        settings = original["settings"]
    device = verify(args.out, args.device, settings)
    if args.mode == "retain":
        with contextlib.redirect_stdout(sys.stderr):
            ci_simulator66.out = args.out
            ci_simulator66.command("boot", ["xcrun", "simctl", "boot", device], 45, optional=True)
            ci_simulator66.wait_ready(device, "retained")
    print(device)


if __name__ == "__main__":
    main()
