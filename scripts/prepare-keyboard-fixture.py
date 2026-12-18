#!/usr/bin/env python3
"""Compile before simulator boot, then verify exact local inputs before installation."""
import argparse
import hashlib
import json
from pathlib import Path
import platform
import plistlib
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
SOURCES = ("keyboard-bar/Tests.m", "keyboard-bar/KeyboardBar.m", "keyboard-bar/RowGeometry.h",
           "scripts/prepare-keyboard-fixture.py")


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def inputs(root, sdk, arch):
    return {"sdk": sdk, "arch": arch, "sources": {p: digest(root / p) for p in SOURCES}}


def prepare(root, app, logs, sdk, arch):
    app.mkdir(parents=True, exist_ok=True)
    logs.mkdir(parents=True, exist_ok=True)
    receipt = app.with_suffix(".inputs.json")
    # Invalidate an old receipt before attempting a replacement compile.
    receipt.write_text("{}\n")
    started = inputs(root, sdk, arch)
    command = ["xcrun", "--sdk", "iphonesimulator", "clang",
               "-target", arch + "-apple-ios15.0-simulator", "-isysroot", sdk,
               "-fobjc-arc", "-fblocks", "-O1", "-Wall", "-Wextra", "-Werror",
               "-Wno-deprecated-declarations", "-Wno-unused-function", "-ftime-report",
               "keyboard-bar/Tests.m", "-framework", "UIKit", "-framework", "CoreGraphics",
               "-framework", "QuartzCore", "-framework", "Foundation",
               "-o", str(app / "KeyboardBarTests")]
    subprocess.run([sys.executable, str(root / "scripts/run-fixture-bounded.py"),
                    "--seconds", "120", "--log", str(logs / "compile.log"), "--"] + command,
                   cwd=root, check=True, timeout=130)
    info = dict(CFBundleExecutable="KeyboardBarTests",
                CFBundleIdentifier="com.alaa.mirsa.keyboard.fixture",
                CFBundleName="KeyboardBarTests", CFBundlePackageType="APPL",
                CFBundleShortVersionString="1.0", CFBundleVersion="1",
                MinimumOSVersion="15.0", UIDeviceFamily=[1, 2], UILaunchScreen={})
    (app / "Info.plist").write_bytes(plistlib.dumps(info))
    subprocess.run(["codesign", "--force", "--sign", "-", str(app)], check=True, timeout=8)
    data = inputs(root, sdk, arch)
    if data != started:
        raise ValueError("Keyboard fixture inputs changed during compilation")
    data["outputs"] = {p: digest(app / p) for p in ("KeyboardBarTests", "Info.plist")}
    receipt.write_text(json.dumps(data, sort_keys=True) + "\n")


def verify(root, app, sdk, arch):
    data = json.loads(app.with_suffix(".inputs.json").read_text())
    expected = inputs(root, sdk, arch)
    expected["outputs"] = {p: digest(app / p) for p in ("KeyboardBarTests", "Info.plist")}
    if data != expected:
        raise ValueError("Keyboard fixture is stale or changed; recompile before installation")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", required=True, type=Path)
    parser.add_argument("--verify-only", action="store_true")
    args = parser.parse_args()
    app = args.app.resolve()
    sdk = subprocess.check_output(["xcrun", "--sdk", "iphonesimulator", "--show-sdk-path"],
                                  text=True, timeout=10).strip()
    arch = platform.machine()
    if not args.verify_only:
        prepare(ROOT, app, ROOT / "build/keyboard-fixture", sdk, arch)
    verify(ROOT, app, sdk, arch)
    print("PASS keyboard fixture source/SDK/architecture/binary receipt")


if __name__ == "__main__":
    main()
