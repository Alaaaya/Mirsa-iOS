#!/usr/bin/env python3
"""Run real error-boundary setters with Combine, without AppsStore startup I/O."""
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
store = (root / "ios-app/Apps/AppsStore.swift").read_text()
boundary = store[store.index("    @Published var errorOffersReimport"):store.index("    private var renewals:")]
sanitizer = (root / "ios-app/Apps/InstallErrorText.swift").read_text()
tests = (root / "tests/InstallErrorTextTests.swift").read_text().replace("@testable import Mirsa", "")
swiftc = shutil.which("swiftc")
if not swiftc:
    raise SystemExit("Swift and Combine on macOS are required; tests were not run.")

harness = r"""
import Combine
import XCTest

enum L {
    enum Language: String { case ar, en, de, kmr, ckb }
    static var lang: Language = .en
    static var isArabic: Bool { lang == .ar }
}
final class ErrorBoundary: ObservableObject {
BOUNDARY
}
final class AppsErrorBoundaryTests: XCTestCase {
    func testAccountErrorSanitizesOnceAndPublishesOnce() {
        let store = ErrorBoundary()
        var changes = 0
        let token = store.objectWillChange.sink { changes += 1 }
        let raw = "Session expired at /private/var/mobile/account/session.json"
        store.error = raw
        XCTAssertEqual(store.error, "Session expired at …/account/session.json")
        XCTAssertEqual(changes, 1, "An error write must not recursively publish")
        withExtendedLifetime(token) {}
    }
    func testRepeatedRawAndRedactedWritesStayBoundedInAllLanguages() {
        for language in [L.Language.ar, .en, .de, .kmr, .ckb] {
            L.lang = language
            let store = ErrorBoundary()
            let raw = "Session expired at /private/var/mobile/account/session.json"
            let expected = InstallErrorText.sanitize(raw, arabic: L.isArabic, languageCode: language.rawValue)
            for _ in 0..<1000 {
                store.error = raw
                XCTAssertEqual(store.error, expected)
                store.error = store.error
                XCTAssertEqual(store.error, expected)
            }
        }
        L.lang = .en
    }
    func testClearingErrorClearsRecoveryActionsAndNotifies() {
        let store = ErrorBoundary()
        store.errorOffersReimport = true
        store.errorOffersSettings = true
        store.errorOffersLocalDevVPN = true
        store.error = "No session"
        XCTAssertTrue(store.errorOffersReimport)
        XCTAssertTrue(store.errorOffersSettings)
        XCTAssertTrue(store.errorOffersLocalDevVPN)
        var changes = 0
        let token = store.objectWillChange.sink { changes += 1 }
        store.error = nil
        XCTAssertNil(store.error)
        XCTAssertFalse(store.errorOffersReimport)
        XCTAssertFalse(store.errorOffersSettings)
        XCTAssertFalse(store.errorOffersLocalDevVPN)
        XCTAssertGreaterThan(changes, 0)
        withExtendedLifetime(token) {}
    }
}
"""
harness = harness.replace("BOUNDARY", boundary)
classes = [("InstallErrorTextTests", tests), ("AppsErrorBoundaryTests", harness)]
entries = []
for name, source in classes:
    methods = re.findall(r"func (test\w+)\(\)", source)
    entries.append("testCase([" + ", ".join(f'("{method}", {name}.{method})' for method in methods) + "])")
source = sanitizer + "\n" + tests + "\n" + harness + "\nXCTMain([" + ", ".join(entries) + "])\n"
with tempfile.TemporaryDirectory(prefix="mirsa-error-tests-") as folder:
    main = Path(folder) / "main.swift"
    binary = Path(folder) / "error-tests"
    main.write_text(source)
    developer = Path(subprocess.check_output(["xcode-select", "-p"], text=True).strip())
    frameworks = developer / "Platforms/MacOSX.platform/Developer/Library/Frameworks"
    subprocess.run([swiftc, "-swift-version", "5", "-F", str(frameworks),
                    "-Xlinker", "-rpath", "-Xlinker", str(frameworks),
                    str(main), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True, timeout=45)
