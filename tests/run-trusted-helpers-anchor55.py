#!/usr/bin/env python3
"""Compile all three actual helpers with the actual shared C anchor and pinned ZIPFoundation."""
import os
from pathlib import Path
import subprocess
import tempfile
import argparse
p = argparse.ArgumentParser()
p.add_argument("--zip-root", required=True, type=Path)
args = p.parse_args()
root = Path(__file__).resolve().parents[1]
z = args.zip_root.resolve()
def run(command, **kw):
    return subprocess.check_output(command, text=True, **kw).strip()
assert run(["git", "describe", "--tags", "--exact-match", "HEAD"], cwd=z) == "0.9.21"
assert not run(["git", "status", "--porcelain", "--untracked-files=no"], cwd=z)
compiler = os.environ.get("SWIFTC", "/home/kit/swift62-mirsa-qa/usr/bin/swiftc")
swift = str(Path(compiler).with_name("swift"))
subprocess.run([swift, "build", "--package-path", str(z)], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
build = Path(run([swift, "build", "--package-path", str(z), "--show-bin-path"]))
with tempfile.TemporaryDirectory(prefix="trusted55-") as temp:
    obj = str(Path(temp) / "anchor.o")
    exe = str(Path(temp) / "fixture")
    subprocess.run(["clang", "-Wall", "-Wextra", "-Werror", "-c", str(root / "tests/MirsaTrustedHelpersAnchor55.c"), "-o", obj], check=True)
    command = [compiler, "-warnings-as-errors", "-D", "MIRSA_HOST_ANCHOR_CONTRACT",
        "-I", str(build / "Modules"), "-I", str(z / "Sources/CZLib")]
    command += [str(root / "ios-app/Apps" / x) for x in
        ["GuestBackup55.swift", "MirsaGuestFileInventory55.swift", "MirsaIGQuarantine.swift"]]
    command += [str(root / "tests/MirsaTrustedHelpersAnchor55.swift"), obj]
    command += [str(x) for x in sorted((build / "ZIPFoundation.build").glob("*.swift.o"))]
    command += ["-Xlinker", "--wrap=open", "-lz", "-o", exe]
    subprocess.run(command, check=True)
    for args in [[], ["invalid"]]:
        subprocess.run([exe] + args, check=True, timeout=45)
print("LIMIT native Darwin typecheck and descriptor-device ZIP update require native build/device validation")
