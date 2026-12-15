#!/usr/bin/env python3
"""Compile actual production backup helper against unmodified ZIPFoundation 0.9.21.
Pass an existing checkout with --zip-root. No source substitutions or fake ZIP APIs.
Linux results do not substitute for native iOS integration/typechecking.
"""
import argparse
import pathlib
import subprocess
import os
import tempfile

p = argparse.ArgumentParser(description=__doc__)
p.add_argument("--zip-root", required=True, type=pathlib.Path)
args = p.parse_args()
root = pathlib.Path(__file__).resolve().parents[1]
z = args.zip_root.resolve()
def run(cmd, **kwargs):
    return subprocess.check_output(cmd, text=True, **kwargs)
assert run(["git", "describe", "--tags", "--exact-match", "HEAD"], cwd=z).strip() == "0.9.21"
assert not run(["git", "status", "--porcelain", "--untracked-files=no"], cwd=z).strip(), "ZIPFoundation modified"
swiftc = os.environ.get("SWIFTC", "swiftc")
swift = str(pathlib.Path(swiftc).with_name("swift")) if "/" in swiftc else "swift"
subprocess.run([swift, "build", "--package-path", str(z)], check=True)
build = pathlib.Path(run([swift, "build", "--package-path", str(z), "--show-bin-path"]).strip())
with tempfile.TemporaryDirectory(prefix="backup55-compiled-") as temp:
    binary = pathlib.Path(temp) / "test"
    command = [swiftc, "-D", "MIRSA_BACKUP55_FIXTURE", "-I", str(build / "Modules"), "-I", str(z / "Sources/CZLib"),
               str(root / "ios-app/Apps/GuestBackup55.swift"),
               str(root / "tests/GuestBackup55Tests.swift")]
    command += [str(x) for x in sorted((build / "ZIPFoundation.build").glob("*.swift.o"))]
    command += ["-lz", "-o", str(binary)]
    subprocess.run(command, check=True)
    subprocess.run([str(binary)], check=True)
print("PASS production helper fixtures; native app integration remains separate")
