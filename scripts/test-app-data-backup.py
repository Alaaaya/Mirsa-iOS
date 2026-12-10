#!/usr/bin/env python3
"""Execute the production local backup merge with Foundation-only platform stubs.
The SwiftUI sheet and paired native bridge require the Apple build/device tests.
"""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
compiler = os.environ.get("SWIFTC") or shutil.which("swiftc")
if not compiler:
    raise SystemExit("Swift compiler unavailable; set SWIFTC")
source = (ROOT / "ios-app/Apps/Backups.swift").read_text().split("// MARK: - View")[0]
source = source.replace("import SwiftUI", "#if canImport(Glibc)\nimport Glibc\n#else\nimport Darwin\n#endif")
for name in ("localItems", "validateLocalTree", "mergeLocalData"):
    source = source.replace(f"private static func {name}", f"static func {name}")
with tempfile.TemporaryDirectory(prefix="app-data-backup-test-") as tmp:
    tmp = Path(tmp)
    (tmp / "Production.swift").write_text(source)
    fixtures = ROOT / "tests/AppDataBackupFixtures"
    subprocess.run([compiler, "-swift-version", "5", str(fixtures / "Stubs.swift"),
                    str(tmp / "Production.swift"), str(fixtures / "Tests.swift"),
                    "-o", str(tmp / "tests")], check=True)
    subprocess.run([str(tmp / "tests")], check=True)
