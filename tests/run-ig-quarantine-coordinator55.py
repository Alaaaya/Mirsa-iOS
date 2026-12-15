#!/usr/bin/env python3
"""Compile actual production coordinator, metadata discovery and backend."""
import os
from pathlib import Path
import subprocess
import tempfile
root = Path(__file__).resolve().parents[1]
swift = os.environ.get("SWIFTC", "/home/kit/swift62-mirsa-qa/usr/bin/swiftc")
with tempfile.TemporaryDirectory(prefix="igq-ui55-") as tmp:
    exe = str(Path(tmp) / "tests")
    subprocess.run([swift, "-warnings-as-errors", "-D", "MIRSA_IGQ_TESTING",
                    "-D", "MIRSA_HOST_ANCHOR_CONTRACT",
                    str(root / "ios-app/Apps/MirsaIGQuarantine.swift"),
                    str(root / "ios-app/Apps/MirsaIGQuarantineCoordinator55.swift"),
                    str(root / "tests/MirsaIGQuarantineCoordinator55Tests.swift"),
                    "-o", exe], check=True)
    subprocess.run([exe], check=True)
subprocess.run([swift, "-frontend", "-parse"] +
               [str(p) for p in (root / "ios-app").rglob("*.swift")], check=True)
print("PASS all app Swift syntax parsed; native SwiftUI typecheck remains a CI gate")
