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
assert "PersonalAppsLibrary.shared" not in source
assert "IPATweakLibrary.shared" not in source
temp_row = (root / "ios-app/Apps/MirsaTempCleanRow.swift").read_text()
apps_view = (root / "ios-app/Apps/AppsView.swift").read_text()
assert ".onAppear" not in temp_row
assert temp_row.count("MirsaManagedTmp.sizeText") == 1  # Explicit cleanup only.
assert temp_row.index("MirsaManagedTmp.cleanNow()") < temp_row.index("MirsaManagedTmp.sizeText")
assert "if !storage.scanAttempted { storage.scan() }" in apps_view
assert "if !engine.scanAttempted { engine.scan() }" in source
assert 'engine.categorySizeText(for: category)' in source
assert '?? "?"' not in source
print("PASS both Settings row chains: no automatic legacy temp scan, one-attempt storage gate, honest category sizing")
io_source = Path(helper).read_text()
index_reader = io_source[io_source.index("    static func optionalIndex"):io_source.index("    /// Fixed-size POSIX buffer")]
assert index_reader.index("guard info.st_size >= 0") < index_reader.index("var data = Data()")
assert index_reader.index("guard count <= indexByteLimit - data.count") < index_reader.index("data.append")
assert index_reader.index("data.append") < index_reader.index("JSONDecoder().decode")
assert "createDirectory" not in index_reader and ".write(" not in index_reader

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
    body = body.replace("private nonisolated static", "static").replace("private struct ScanLabels", "struct ScanLabels").replace("private struct ScanMetadata", "struct ScanMetadata")
    stub = """
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
enum MirsaStorageCategory: CaseIterable { case projects, signed, originals, tweaks, cache, translations, certificates }
struct MirsaStorageItem {
let url: URL; let name: String; let detail: String?; let size: Int64; let category: MirsaStorageCategory
let libraryAppID: UUID?; let tweakID: UUID?
var contentDigest: String? = nil; var scannedModification: Date? = nil; var isPartial: Bool = false
}
enum MirsaManagedTmp { static let root = URL(fileURLWithPath: "/tmp") }
struct SHA256 { mutating func update(data: Data) {} ; func finalize() -> [UInt8] { [] } }
enum ExtractedScanner {
"""
    extracted = work / "Scanner.swift"
    extracted.write_text(stub + body + "\n}")
    run(swiftc, "-swift-version", "5", "-typecheck", helper, str(extracted))
    print("PASS all actual synchronous scanner methods typecheck (app types/CryptoKit stubbed)", flush=True)
    # Actual MainActor lifecycle, fairness, partial accumulation, cancellation, error paths.
    category_state = source[source.index("enum MirsaStorageCategoryState:"):source.index("struct MirsaStorageItem:")]
    scan_policy = source[source.index("    struct ScanPolicy:"):source.index("    func scan(")]
    lifecycle = source[source.index("    func scan("):source.index("    /// Localized suffixes")]
    props = source[source.index("    @Published private(set) var sizes"):source.index("    // MARK: Roots")]
    labels = source[source.index("    private struct ScanLabels"):source.index("    private nonisolated static func scanCategory")]
    assert "PersonalAppsLibrary.shared" not in lifecycle
    assert "IPATweakLibrary.shared" not in lifecycle
    harness = """
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@propertyWrapper struct Published<T> { var wrappedValue: T }
enum MirsaStorageCategory: String, CaseIterable {
    case projects, signed, originals, tweaks, cache, translations, certificates
    static let scanOrder: [MirsaStorageCategory] = [.certificates, .originals, .tweaks, .signed, .cache, .translations, .projects]
    var name: String { rawValue }
    var preselected: Bool { self == .signed }
}
""" + category_state + """
struct MirsaStorageItem: Identifiable, Hashable {
    let url: URL; let name: String; let detail: String?; let size: Int64; let category: MirsaStorageCategory
    let libraryAppID: UUID?; let tweakID: UUID?
    var contentDigest: String? = nil; var scannedModification: Date? = nil; var isPartial: Bool = false
    var id: URL { url }
}
@MainActor enum PersonalAppsLibrary { static var shared: PersonalAppsLibrary { fatalError("Cold singleton accessed") }; var apps: [MirsaStorageAppMetadata] { fatalError() } }
@MainActor enum IPATweakLibrary { static var shared: IPATweakLibrary { fatalError("Cold singleton accessed") }; var items: [MirsaStorageTweakMetadata] { fatalError() } }
func tr(_ en: String, _ ar: String, ckb: String, kmr: String) -> String { en }
final class Probe: @unchecked Sendable {
    let started = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let lock = NSLock()
    var active = 0
    var peak = 0
    var calls = 0
    var blockOnFirstCategory = true
    var customHandler: ((MirsaStorageCategory, MirsaStorageEngine.CategoryAccumulator?) throws -> [MirsaStorageItem])?
    func work(category: MirsaStorageCategory, accumulator: MirsaStorageEngine.CategoryAccumulator?) throws -> [MirsaStorageItem] {
        precondition(!Thread.isMainThread)
        lock.lock()
        let firstInScan = (category == MirsaStorageCategory.scanOrder.first)
        if firstInScan || customHandler == nil { calls += 1 }
        active += 1; peak = max(peak, active)
        let shouldBlock = blockOnFirstCategory && firstInScan
        let handler = customHandler
        lock.unlock()
        defer { lock.lock(); active -= 1; lock.unlock() }
        if shouldBlock {
            started.signal(); release.wait()
        }
        try MirsaStorageScanIO.checkpoint()
        if let handler {
            return try handler(category, accumulator)
        }
        return []
    }
}
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    var nowNs: UInt64 = 10_000_000_000
    func read() -> UInt64 { lock.lock(); defer { lock.unlock() }; return nowNs }
    func advance(seconds: Double) {
        lock.lock(); nowNs &+= UInt64(seconds * 1_000_000_000.0); lock.unlock()
    }
}
let probe = Probe()
let fixtureBase: URL = {
    var template = Array((NSHomeDirectory() + "/.mirsa-storage-lifecycle-XXXXXX").utf8CString)
    guard let created = mkdtemp(&template) else {
        fatalError("mkdtemp failed: \\(errno)")
    }
    return URL(fileURLWithPath: String(cString: created), isDirectory: true)
}()
let fixtureRoot = fixtureBase.appendingPathComponent("cold")
@MainActor final class MirsaStorageEngine {
"""
    harness += props + scan_policy + lifecycle + labels + """
    private nonisolated static let personalAppsRoot = fixtureRoot.appendingPathComponent("apps")
    private nonisolated static let tweakLibraryRoot = fixtureRoot.appendingPathComponent("tweaks")

    func isInUse(_ item: MirsaStorageItem) -> Bool { false }
    private nonisolated static func scanCategory(_ category: MirsaStorageCategory, libraryApps: [MirsaStorageAppMetadata], tweakItems: [MirsaStorageTweakMetadata], labels: ScanLabels, accumulator: CategoryAccumulator? = nil) throws -> [MirsaStorageItem] {
        try probe.work(category: category, accumulator: accumulator)
    }
    func wait() async { await scanTask?.value }
}
@main struct LifecycleRegression {
    @MainActor static func main() async throws {
        defer { try? FileManager.default.removeItem(at: fixtureBase) }
        let engine = MirsaStorageEngine()
        for _ in 0..<200 { engine.scan() }
        while probe.started.wait(timeout: .now()) != .success { await Task.yield() }
        engine.cancelScan()
        for _ in 0..<200 { engine.scan() }
        precondition(engine.scanning)
        probe.release.signal()
        await engine.wait()
        precondition(!engine.scanning && engine.scannedAt == nil && probe.active == 0)
        precondition(engine.categoryStates[.certificates] == .cancelled && engine.categorySizeText(for: .certificates) == "?")
        engine.scan()
        while probe.started.wait(timeout: .now()) != .success { await Task.yield() }
        probe.release.signal()
        await engine.wait()
        precondition(!engine.scanning && engine.scannedAt != nil && probe.active == 0)
        precondition(engine.allCategoriesComplete && !engine.totalText.hasPrefix("≥"))
        precondition(probe.calls == 2 && probe.peak == 1)
        print("PASS 400 repeated appear/refresh calls, cancel/restart, peak workers 1, no orphan")
        precondition(!FileManager.default.fileExists(atPath: fixtureRoot.path))
        print("PASS cold scan never initialized singleton or created missing metadata directories")
        let fm = FileManager.default
        let apps = fixtureRoot.appendingPathComponent("apps")
        try fm.createDirectory(at: apps, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: fixtureRoot) }
        let index = apps.appendingPathComponent("library.json")
        let malformed = Data("invalid json".utf8)
        try malformed.write(to: index)
        engine.scan()
        while probe.started.wait(timeout: .now()) != .success { await Task.yield() }
        probe.release.signal()
        await engine.wait()
        precondition(engine.scannedAt != nil && engine.items[.signed] != nil)
        precondition(engine.lastResult?.contains("library.json") == true)
        let unchanged = try Data(contentsOf: index)
        precondition(unchanged == malformed)
        precondition(!fm.fileExists(atPath: fixtureRoot.appendingPathComponent("tweaks").path))
        print("PASS malformed metadata publishes warning on MainActor, inventory completes, index unchanged")
        let oversized = try FileHandle(forWritingTo: index)
        try oversized.truncate(atOffset: UInt64(MirsaStorageScanIO.indexByteLimit + 1))
        try oversized.close()
        engine.scan()
        while probe.started.wait(timeout: .now()) != .success { await Task.yield() }
        probe.release.signal()
        await engine.wait()
        precondition(engine.scannedAt != nil && engine.lastResult?.contains("16 MiB") == true)
        print("PASS oversized optional metadata warns without suppressing filesystem inventory")

        // Fairness test: huge Projects exhausts its budget inside a single tree while all small categories remain exact;
        // partial bytes inside huge tree are retained; UI text is lower-bound, never '?', and partial items are not preselected.
        probe.blockOnFirstCategory = false
        let clock = TestClock()
        var orderSeen: [MirsaStorageCategory] = []
        let orderLock = NSLock()
        probe.customHandler = { category, acc in
            orderLock.lock(); orderSeen.append(category); orderLock.unlock()
            if category == .projects {
                let pURL = URL(fileURLWithPath: "/tmp/HugeProject")
                acc?.beginItem(url: pURL, name: "HugeProject", detail: nil, libraryAppID: UUID())
                try acc?.addActiveBytes(4_680_000_000)
                clock.advance(seconds: 9.0)
                try MirsaStorageScanIO.checkpoint()
                return []
            }
            let url = URL(fileURLWithPath: "/tmp/cat-\\(category.rawValue)-item")
            let bytes: Int64 = (category == .signed) ? 2048 : 1024
            let item = MirsaStorageItem(url: url, name: category.rawValue, detail: nil, size: bytes, category: category, libraryAppID: nil, tweakID: nil)
            try acc?.addCompletedItem(item)
            return [item]
        }
        let fairnessPolicy = MirsaStorageEngine.ScanPolicy(
            clock: { clock.read() },
            wholeEntries: 50_000, wholeBytes: 100_000_000, wholeSeconds: 20.0,
            wholeRetainedRows: 5_000, wholeRetainedBytes: 4_000_000, wholeAggregateRetainedBytes: 16_000_000,
            metadataEntries: 1_000, metadataBytes: 1_000_000, metadataSeconds: 1.0, metadataAggregateRetainedBytes: 2_000_000,
            categoryReserve: .init(entries: 100, bytes: 10_000, seconds: 1.0, retainedRows: 50, retainedBytes: 64_000),
            categoryCap: .init(entries: 10_000, bytes: 1_000_000, seconds: 4.0, retainedRows: 500, retainedBytes: 1_000_000),
            projectsCap: .init(entries: 10_000, bytes: 1_000_000, seconds: 5.0, retainedRows: 500, retainedBytes: 1_000_000)
        )
        engine.scan(policy: fairnessPolicy)
        await engine.wait()
        precondition(orderSeen == MirsaStorageCategory.scanOrder)
        for small in MirsaStorageCategory.allCases where small != .projects {
            precondition(engine.categoryStates[small] == .complete)
            precondition(!engine.categorySizeText(for: small).hasPrefix("≥"))
            precondition(engine.categorySizeText(for: small) != "?")
        }
        if case .partial(let reason)? = engine.categoryStates[.projects] {
            precondition(reason.contains("time budget"))
        } else {
            preconditionFailure("Projects must report partial with time budget reason")
        }
        precondition(engine.sizes[.projects] == 4_680_000_000)
        precondition(engine.categorySizeText(for: .projects).hasPrefix("≥"))
        precondition(engine.items[.projects]?.first?.isPartial == true)
        precondition(engine.totalText.hasPrefix("≥") && !engine.allCategoriesComplete)
        precondition(!engine.selection.contains(URL(fileURLWithPath: "/tmp/HugeProject")))
        precondition(engine.selection.contains(URL(fileURLWithPath: "/tmp/cat-signed-item")))
        print("PASS fairness order, poisoned metadata isolation, small exact categories, partial Projects bytes retained")

        // Global deadline test: tight wholeSeconds forces unstarted categories to partial >= 0, never '?'
        orderSeen.removeAll()
        probe.customHandler = { category, acc in
            orderLock.lock(); orderSeen.append(category); orderLock.unlock()
            clock.advance(seconds: 0.7)
            let item = MirsaStorageItem(url: URL(fileURLWithPath: "/tmp/g-\\(category.rawValue)"), name: category.rawValue, detail: nil, size: 512, category: category, libraryAppID: nil, tweakID: nil)
            try acc?.addCompletedItem(item)
            return [item]
        }
        let tightGlobalPolicy = MirsaStorageEngine.ScanPolicy(
            clock: { clock.read() },
            wholeEntries: 50_000, wholeBytes: 100_000_000, wholeSeconds: 1.8,
            wholeRetainedRows: 5_000, wholeRetainedBytes: 4_000_000, wholeAggregateRetainedBytes: 16_000_000,
            metadataEntries: 1_000, metadataBytes: 1_000_000, metadataSeconds: 1.0, metadataAggregateRetainedBytes: 2_000_000,
            categoryReserve: .init(entries: 100, bytes: 10_000, seconds: 0.6, retainedRows: 50, retainedBytes: 64_000),
            categoryCap: .init(entries: 10_000, bytes: 1_000_000, seconds: 1.0, retainedRows: 500, retainedBytes: 1_000_000),
            projectsCap: .init(entries: 10_000, bytes: 1_000_000, seconds: 1.0, retainedRows: 500, retainedBytes: 1_000_000)
        )
        engine.scan(policy: tightGlobalPolicy)
        await engine.wait()
        for cat in MirsaStorageCategory.allCases {
            precondition(engine.categorySizeText(for: cat) != "?")
            precondition(engine.sizes[cat] != nil)
        }
        if case .partial? = engine.categoryStates[.projects] { } else {
            preconditionFailure("Projects unstarted under global deadline must finalize as partial >= 0")
        }
        precondition(engine.categorySizeText(for: .projects).hasPrefix("≥"))
        print("PASS global deadline finalizes remaining categories >= 0 with lower-bound indicator, never '?'")
    }
}
"""
    lifecycle_file = work / "Lifecycle.swift"
    lifecycle_file.write_text(harness)
    run(swiftc, "-swift-version", "5", "-parse-as-library", helper, str(lifecycle_file),
        "-o", str(work / "lifecycle-tests"))
    run(str(work / "lifecycle-tests"))
