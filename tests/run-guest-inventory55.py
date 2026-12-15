#!/usr/bin/env python3
"""Compile real production Swift, no Foundation or filesystem mocks."""
import os
from pathlib import Path
import subprocess
import tempfile
root = Path(__file__).resolve().parents[1]
compiler = os.environ.get("SWIFTC", "/home/kit/swift62-mirsa-qa/usr/bin/swiftc")
with tempfile.TemporaryDirectory(prefix="inventory55-build-") as tmp:
    exe = str(Path(tmp) / "inventory55-tests")
    subprocess.run([compiler, "-warnings-as-errors", "-D", "MIRSA_INVENTORY55_TESTING",
                    str(root / "ios-app/Apps/MirsaGuestFileInventory55.swift"),
                    str(root / "tests/MirsaGuestFileInventory55Tests.swift"), "-o", exe], check=True)
    subprocess.run([exe], check=True, timeout=45)
print("LIMIT Linux fixtures do not establish native Darwin compilation or device behavior")
