#!/usr/bin/env python3
"""Portable regression runner. Compiles actual storage scanner and scan lifecycle.
UI/app types are stubs, not an iOS build. Only temporary fixtures are removed.
Usage: SWIFTC=/path/to/swiftc python3 tests/run-storage-scan-regression.py
"""
import os
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
swiftc = os.environ.get("SWIFTC", "swiftc")
source = (root / "ios-app/Apps/MirsaStorageView.swift").read_text()
helper = str(root / "ios-app/Apps/MirsaStorageScanIO.swift")

def run(*args):
    subprocess.run(args, check=True, cwd=root)

with tempfile.TemporaryDirectory(prefix="mirsa-storage-compile-") as work:
    work = Path(work)
    run(swiftc, "-parse", helper, "ios-app/Apps/MirsaStorageView.swift")
    run(swiftc, "-swift-version", "5", "-D", "MIRSA_STORAGE_SCAN_REGRESSION",
        helper, "tests/MirsaStorageScanRegression.swift", "-o", str(work / "io-tests"))
    run(str(work / "io-tests"))
    # Exact scanner methods, with only unavailable app/CryptoKit data types stubbed.
    body = source[source.index("    // MARK: Roots"):source.index("    // MARK: In-use guard")]
    body = body[:body.index("    func scan(")] + body[body.index("    /// Localized suffixes"):]
    body = body.replace("private nonisolated static", "static").replace("private struct ScanLabels", "struct ScanLabels")
    stub = """
import Foundation
enum MirsaStorageCategory: CaseIterable { case projects, signed, originals, tweaks, cache, translations, certificates }
struct PersonalLibraryApp { var id: UUID; var name: String; var bundleID: String }
struct IPATweak { var id: UUID; var name: String; var roots: [String] }
struct MirsaStorageItem {
let url: URL; let name: String; let detail: String?; let size: Int64; let category: MirsaStorageCategory
let libraryAppID: UUID?; let tweakID: UUID?
var contentDigest: String? = nil; var scannedModification: Date? = nil
}
enum MirsaManagedTmp { static let root = URL(fileURLWithPath: "/tmp") }
struct SHA256 { mutating func update(data: Data) {} ; func finalize() -> [UInt8] { [] } }
enum ExtractedScanner {
"""
    extracted = work / "Scanner.swift"
    extracted.write_text(stub + body + "\n}")
    run(swiftc, "-swift-version", "5", "-typecheck", helper, str(extracted))
    print("PASS all actual synchronous scanner methods typecheck (app types/CryptoKit stubbed)", flush=True)
    # Actual MainActor lifecycle, including guard, snapshots, publication, error path.
    lifecycle = source[source.index("    func scan("):source.index("    /// Localized suffixes")]
    props = source[source.index("    @Published private(set) var sizes"):source.index("    // MARK: Roots")]
    labels = source[source.index("    private struct ScanLabels"):source.index("    private nonisolated static func scanCategory")]
    harness = """
import Foundation
@propertyWrapper struct Published<T> { var wrappedValue: T }
enum MirsaStorageCategory: CaseIterable { case signed; var preselected: Bool { false } }
struct MirsaStorageItem { let url: URL; let size: Int64 }
@MainActor enum PersonalAppsLibrary { static let shared = PersonalAppsLibrary(); var apps: [Int] { [] } }
@MainActor enum IPATweakLibrary { static let shared = IPATweakLibrary(); var items: [Int] { [] } }
func tr(_ en: String, _ ar: String, ckb: String, kmr: String) -> String { en }
final class Probe: @unchecked Sendable {
    let started = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let lock = NSLock()
    var active = 0
    var peak = 0
    var calls = 0
    func work() throws {
        precondition(!Thread.isMainThread)
        lock.lock(); active += 1; calls += 1; peak = max(peak, active); lock.unlock()
        defer { lock.lock(); active -= 1; lock.unlock() }
        started.signal(); release.wait()
        try Task.checkCancellation()
    }
}
let probe = Probe()
@MainActor final class MirsaStorageEngine {
"""
    # Enum stubs above cannot be instantiated, use struct namespaces.
    harness = harness.replace("@MainActor enum PersonalAppsLibrary", "@MainActor struct PersonalAppsLibrary")
    harness = harness.replace("@MainActor enum IPATweakLibrary", "@MainActor struct IPATweakLibrary")
    harness += props + lifecycle + labels + """
    func isInUse(_ item: MirsaStorageItem) -> Bool { false }
    private nonisolated static func scanCategory(_ category: MirsaStorageCategory, libraryApps: [Int], tweakItems: [Int], labels: ScanLabels) throws -> [MirsaStorageItem] {
        try probe.work()
        return []
    }
    func wait() async { await scanTask?.value }
}
@main struct LifecycleRegression {
    @MainActor static func main() async throws {
        let engine = MirsaStorageEngine()
        for _ in 0..<200 { engine.scan() }
        while probe.started.wait(timeout: .now()) != .success { await Task.yield() }
        engine.cancelScan()
        for _ in 0..<200 { engine.scan() }
        precondition(engine.scanning)
        probe.release.signal()
        await engine.wait()
        precondition(!engine.scanning && engine.scannedAt == nil && probe.active == 0)
        engine.scan()
        while probe.started.wait(timeout: .now()) != .success { await Task.yield() }
        probe.release.signal()
        await engine.wait()
        precondition(!engine.scanning && engine.scannedAt != nil && probe.active == 0)
        precondition(probe.calls == 2 && probe.peak == 1)
        print("PASS 400 repeated appear/refresh calls, cancel/restart, peak workers 1, no orphan")
    }
}
"""
    lifecycle_file = work / "Lifecycle.swift"
    lifecycle_file.write_text(harness)
    run(swiftc, "-swift-version", "5", "-parse-as-library", helper, str(lifecycle_file),
        "-o", str(work / "lifecycle-tests"))
    run(str(work / "lifecycle-tests"))
