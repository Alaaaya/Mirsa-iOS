#!/usr/bin/env python3
"""Foundation/XCTest-only real sanitizer regression suite (Linux or macOS Swift)."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
files = ["ios-app/Apps/InstallErrorText.swift", "ios-app/MirsaDiagnosticPrivacy.swift",
         "tests/InstallErrorTextTests.swift", "tests/InstallIdentityDiagnostics43Tests.swift"]
source = "\n".join((root / file).read_text().replace("@testable import Mirsa", "") for file in files)
privacy_tests = (root / "tests/MirsaDiagnosticPrivacyTests.swift").read_text().split("@MainActor final class MirsaDiagnosticAccessTests")[0].replace("@testable import Mirsa", "")
# The evidence persistence integration requires Darwin and the wallpaper store.
start = privacy_tests.index("    func testHistoricalEvidence")
end = privacy_tests.index("    func testLegacyInstallBreadcrumbs", start)
source += "\n" + privacy_tests[:start] + privacy_tests[end:]
with tempfile.TemporaryDirectory(prefix="identity43-") as tmp:
    folder = Path(tmp)
    (folder / "Tests").mkdir()
    (folder / "Package.swift").write_text('''// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "Identity43", targets: [.testTarget(name: "Identity43Tests", path: "Tests")])
''')
    (folder / "Tests/Tests.swift").write_text(source)
    subprocess.run(["swift", "test", "--package-path", str(folder)], check=True, timeout=180)
