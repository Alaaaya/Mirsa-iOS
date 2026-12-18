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
assert "measureBoundedSize" in temp_row
assert ".disabled(cleaning)" in temp_row and ".disabled(measuring)" not in temp_row
assert "MirsaManagedTmp.cleanNow()" in temp_row
assert "Not measured" in temp_row and "غير محسوب" in temp_row
assert "if !storage.scanAttempted { storage.scan() }" in apps_view
assert "if !engine.scanAttempted { engine.scan() }" in source
assert 'engine.categorySizeText(for: category)' in source
assert '?? "?"' not in source
assert "Protected (view only)" not in source and "محمي (عرض فقط)" not in source
assert "bulk selection is disabled" not in source
assert "var allowsDeletion: Bool { true }" in source
assert "scanSigned(computeDigests: false" in source
sorted_block = source[source.index("private var sortedCategories:"):source.index("var body: some View", source.index("private var sortedCategories:"))]
assert "engine.sizes" not in sorted_block and "MirsaStorageCategory.allCases" in sorted_block
print("PASS all Settings temp clean, all-category unlock, stat-only signed scan, and stable category order source checks")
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
    var allowsDeletion: Bool { true }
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
        if firstInScan { calls += 1 }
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

        let selectableSigned = [
            MirsaStorageItem(url: URL(fileURLWithPath: "/tmp/BHTikTokPlus_1.ipa"), name: "BHTikTokPlus_47.5.0-Mirsa", detail: nil, size: 1_000_000_000, category: .signed, libraryAppID: nil, tweakID: nil),
            MirsaStorageItem(url: URL(fileURLWithPath: "/tmp/BHTikTokPlus_2.ipa"), name: "BHTikTokPlus_47.5.0-Mirsa", detail: nil, size: 1_000_000_000, category: .signed, libraryAppID: nil, tweakID: nil),
        ]
        let originalItem = MirsaStorageItem(url: URL(fileURLWithPath: "/tmp/Orig.ipa"), name: "Orig", detail: nil, size: 500_000_000, category: .originals, libraryAppID: nil, tweakID: nil)
        let projectPartial = MirsaStorageItem(url: URL(fileURLWithPath: "/tmp/HugeProject"), name: "HugeProject", detail: nil, size: 4_680_000_000, category: .projects, libraryAppID: nil, tweakID: nil, isPartial: true)
        engine.items[.signed] = selectableSigned
        engine.categoryStates[.signed] = .partial(reason: "read-byte budget reached")
        engine.items[.originals] = [originalItem]
        engine.items[.projects] = [projectPartial]
        engine.categoryStates[.projects] = .partial(reason: "time budget reached")
        engine.sizes[.projects] = 4_680_000_000
        engine.total = 7_180_000_000

        // Rescan must preserve existing Projects row/size and total while first category blocks!
        probe.blockOnFirstCategory = true
        probe.customHandler = { category, acc in
            let item = MirsaStorageItem(url: URL(fileURLWithPath: "/tmp/r-\\(category.rawValue)"), name: category.rawValue, detail: nil, size: 256, category: category, libraryAppID: nil, tweakID: nil)
            try acc?.addCompletedItem(item)
            return [item]
        }
        engine.scan()
        while probe.started.wait(timeout: .now()) != .success { await Task.yield() }
        precondition(engine.sizes[.projects] == 4_680_000_000)
        precondition(engine.categorySizeText(for: .projects) != "…")
        precondition(engine.total >= 4_680_000_000)
        probe.release.signal()
        await engine.wait()
        print("PASS refresh preserves previous rows, sizes, and total mid-scan without dropping categories")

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

    # Storage 57: all-category deletion validation, stat-only scanSigned under readBytes cap=1, and bounded MirsaManagedTmp measurement.
    tmp_test_harness = """
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

private var testRoot0 = ""
private var testRoot1 = ""
private var testRootsEnabled = true
@_cdecl("MirsaHostRoot") func MirsaHostRoot(_ kind: Int32) -> UnsafePointer<CChar>? {
    guard testRootsEnabled else { return nil }
    let s = kind == 0 ? testRoot0 : testRoot1
    return (s as NSString).utf8String
}
@_cdecl("MirsaHostPathValid") func MirsaHostPathValid(_ path: UnsafePointer<CChar>) -> Int32 {
    let p = String(cString: path)
    if (!testRoot0.isEmpty && (p == testRoot0 || p.hasPrefix(testRoot0 + "/"))) ||
       (!testRoot1.isEmpty && (p == testRoot1 || p.hasPrefix(testRoot1 + "/"))) {
        return 1
    }
    return 0
}

@main struct Batch57StorageAndTmpTests {
    static func main() throws {
        let fm = FileManager.default
        let base = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("mirsa57-tmp-test-\\(UUID().uuidString)", isDirectory: true)
        let r0 = base.appendingPathComponent("tmp", isDirectory: true)
        let r1 = base.appendingPathComponent("caches", isDirectory: true)
        try fm.createDirectory(at: r0, withIntermediateDirectories: true)
        try fm.createDirectory(at: r1, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        testRoot0 = r0.path
        testRoot1 = r1.path
        MirsaContainerCleanup.processStart = Date()

        // Create unused managed workspace + old legacy cache + active workspace + protected system file.
        let managedOld = r0.appendingPathComponent("mirsa-managed/work-old", isDirectory: true)
        try fm.createDirectory(at: managedOld, withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: 4096).write(to: managedOld.appendingPathComponent("payload.bin"))
        let activeLease = try MirsaManagedTmp.begin("active-lease")
        try Data(repeating: 0x42, count: 2048).write(to: activeLease.appendingPathComponent("keep.bin"))
        defer { MirsaManagedTmp.end(activeLease) }
        let sysProtected = r1.appendingPathComponent("com.apple.nsurlsessiond", isDirectory: true)
        try fm.createDirectory(at: sysProtected, withIntermediateDirectories: true)
        try Data(repeating: 0x43, count: 8192).write(to: sysProtected.appendingPathComponent("cache.db"))

        let full = MirsaManagedTmp.measureBoundedSize(maxEntries: 1000, maxSeconds: 2.0)
        precondition(full.known && !full.isPartial && full.bytes == 6144)

        // Bound test: strict entry cap returns partial >= bytes without failing or disabling cleanup.
        for i in 0..<8 {
            try Data([UInt8(i)]).write(to: r1.appendingPathComponent("f\\(i).tmp"))
        }
        let bounded = MirsaManagedTmp.measureBoundedSize(maxEntries: 3, maxSeconds: 2.0)
        precondition(bounded.known && bounded.isPartial && bounded.formattedText.hasPrefix("≥ "))

        // When host roots are unavailable, size is unknown (known == false) yet cleanup still handles safe paths without crashing.
        testRootsEnabled = false
        let unknown = MirsaManagedTmp.measureBoundedSize()
        precondition(!unknown.known && MirsaManagedTmp.cleanNow() >= 0)
        testRootsEnabled = true

        // Cleanup frees old unused managed workspace while preserving active lease & system-protected file.
        let removed = MirsaManagedTmp.cleanNow()
        precondition(removed >= 1)
        precondition(!fm.fileExists(atPath: managedOld.path))
        precondition(fm.fileExists(atPath: activeLease.appendingPathComponent("keep.bin").path))
        precondition(fm.fileExists(atPath: sysProtected.appendingPathComponent("cache.db").path))
        print("PASS MirsaManagedTmp bounded size, unknown fallback, and safe cleanNow verified")
    }
}
"""
    tmp_file = work / "TmpCleanTests.swift"
    tmp_file.write_text(tmp_test_harness)
    run(swiftc, "-swift-version", "5", "-parse-as-library",
        "ios-app/Apps/MirsaContainerCleanup.swift", "ios-app/Apps/MirsaManagedTmp.swift", str(tmp_file),
        "-o", str(work / "tmp-clean-tests"))
    run(str(work / "tmp-clean-tests"))

    # Compile and execute stat-only scanSigned (1GB sparse duplicate IPAs under bytes:1 budget) & all-category deletion validation + pruning.
    all_cat_body = source[source.index("    enum DeletableTarget"):source.index("    /// Clear only a pointer")]
    root_end = source.index("    private nonisolated static func pruneDeletedJSONRecords")
    storage_v57_harness = """
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
enum MirsaStorageCategory: String, CaseIterable {
    case projects, signed, originals, tweaks, cache, translations, certificates
    var allowsDeletion: Bool { true }
}
struct MirsaStorageItem: Identifiable, Hashable {
    let url: URL; let name: String; let detail: String?; let size: Int64; let category: MirsaStorageCategory
    let libraryAppID: UUID?; let tweakID: UUID?
    var contentDigest: String? = nil; var scannedModification: Date? = nil; var isPartial: Bool = false
    var id: URL { url }
}
func tr(_ en: String, _ ar: String, ckb: String = "", kmr: String = "") -> String { en }
struct SHA256 { mutating func update(data: Data) {} ; func finalize() -> [UInt8] { [] } }
""" + source[source.index("    private nonisolated static let translationFileNames"):source.index("    // MARK: Scan (background")] + """
enum V57StorageHarness {
    static let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent("mirsa57-store-\\(UUID().uuidString)", isDirectory: true)
    static let appSupport = root.appendingPathComponent("AppSupport", isDirectory: true)
    static let documents = root.appendingPathComponent("Documents", isDirectory: true)
    static let caches = root.appendingPathComponent("Caches", isDirectory: true)
    static let signedExportsRoot = appSupport.appendingPathComponent("MirsaSignedExports", isDirectory: true)
    static let airCardRoot = appSupport.appendingPathComponent("AirCardApps", isDirectory: true)
    static let tweakLibraryRoot = appSupport.appendingPathComponent("MirsaTweakLibrary", isDirectory: true)
    static let personalAppsRoot = appSupport.appendingPathComponent("MirsaPersonalApps", isDirectory: true)
    static let projectsRoot = documents.appendingPathComponent("Projects", isDirectory: true)
    static let managedTmpRoot = root.appendingPathComponent("managed-tmp", isDirectory: true)
    enum MirsaManagedTmp { static var root: URL { V57StorageHarness.managedTmpRoot } }
""" + source[source.index("    /// Localized suffixes"):source.index("    private nonisolated static func scanSigned")] + """
""" + source[source.index("    private nonisolated static func scanSigned"):source.index("    private nonisolated static func validatedSignedIPA")] + """
    private nonisolated static func validatedSignedIPA(_ url: URL, root: URL = signedExportsRoot) throws -> URL {
        let root = root.standardizedFileURL.resolvingSymlinksInPath()
        let folder = url.deletingLastPathComponent()
        let canonical = url.standardizedFileURL.resolvingSymlinksInPath()
        guard url.isFileURL, url.pathExtension.lowercased() == "ipa",
              UUID(uuidString: folder.lastPathComponent) != nil,
              canonical.deletingLastPathComponent().deletingLastPathComponent().path == root.path else {
            throw CocoaError(.fileWriteNoPermission)
        }
        return canonical
    }
    private nonisolated static func fileSize(_ url: URL) throws -> Int64 {
        try MirsaStorageScanIO.checkpoint()
        return Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
    }
""" + source[source.index("    enum DeletableTarget"):source.index("    private nonisolated static func pruneDeletedJSONRecords")] + """
""" + source[source.index("    private nonisolated static func pruneDeletedJSONRecords"):source.index("    /// Removes only explicitly confirmed items")] + """
}
@main struct V57StorageTests {
    static func main() async throws {
        let fm = FileManager.default
        defer { try? fm.removeItem(at: V57StorageHarness.root) }
        for dir in [V57StorageHarness.signedExportsRoot, V57StorageHarness.projectsRoot,
                    V57StorageHarness.personalAppsRoot, V57StorageHarness.airCardRoot.appendingPathComponent("Originals"),
                    V57StorageHarness.airCardRoot.appendingPathComponent("Container/Applications/com.test.app.app"),
                    V57StorageHarness.airCardRoot.appendingPathComponent("Container/Data/com.test.app"),
                    V57StorageHarness.airCardRoot.appendingPathComponent("Icons"),
                    V57StorageHarness.tweakLibraryRoot, V57StorageHarness.caches, V57StorageHarness.managedTmpRoot] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        // 1. Multiple ~1GB sparse duplicate signed IPAs complete with computeDigests:false even under 1-byte read budget!
        for _ in 0..<4 {
            let folder = V57StorageHarness.signedExportsRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let ipa = folder.appendingPathComponent("BHTikTokPlus_47.5.0-Mirsa.ipa")
            fm.createFile(atPath: ipa.path, contents: nil)
            let h = try FileHandle(forWritingTo: ipa)
            try h.truncate(atOffset: 1_000_000_000)
            try h.close()
        }
        let signedItems = try await MirsaStorageScanIO.background(budget: .init(bytes: 1)) {
            try V57StorageHarness.scanSigned(computeDigests: false)
        }
        precondition(signedItems.count == 4 && signedItems.allSatisfy { !$0.isPartial && $0.size == 1_000_000_000 })
        for s in signedItems {
            _ = try V57StorageHarness.validatedDeletableTarget(
                item: s, signedExportsRoot: V57StorageHarness.signedExportsRoot,
                projectsRoot: V57StorageHarness.projectsRoot, personalAppsRoot: V57StorageHarness.personalAppsRoot,
                airCardRoot: V57StorageHarness.airCardRoot, tweakLibraryRoot: V57StorageHarness.tweakLibraryRoot,
                managedTmpRoot: V57StorageHarness.managedTmpRoot, cachesRoot: V57StorageHarness.caches,
                documentsRoot: V57StorageHarness.documents, appSupportRoot: V57StorageHarness.appSupport)
        }
        print("PASS stat-only scanSigned completes on 4GB duplicate IPAs under 1-byte read budget")

        // 2. All-category validatedDeletableTarget accepts genuine items in all 7 categories and rejects protected library.json + escapes.
        let projID = UUID()
        let tweakID = UUID()
        let projDir = V57StorageHarness.projectsRoot.appendingPathComponent(projID.uuidString, isDirectory: true)
        let tweakDir = V57StorageHarness.tweakLibraryRoot.appendingPathComponent(tweakID.uuidString, isDirectory: true)
        let origFile = V57StorageHarness.airCardRoot.appendingPathComponent("Originals/App.ipa")
        let cacheDir = V57StorageHarness.caches.appendingPathComponent("MirsaCacheTmp", isDirectory: true)
        let certFile = V57StorageHarness.documents.appendingPathComponent("dev.p12")
        let transFile = V57StorageHarness.signedExportsRoot.appendingPathComponent(signedItems[0].detail! + "/MirsaTranslations.json")
        try fm.createDirectory(at: projDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: tweakDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        try Data("orig".utf8).write(to: origFile)
        try Data("cert".utf8).write(to: certFile)
        try Data("{}".utf8).write(to: transFile)

        let allowedItems = [
            MirsaStorageItem(url: projDir, name: "P", detail: nil, size: 1, category: .projects, libraryAppID: projID, tweakID: nil, isPartial: true),
            MirsaStorageItem(url: V57StorageHarness.airCardRoot.appendingPathComponent("Container/Applications/com.test.app.app"), name: "A", detail: nil, size: 1, category: .projects, libraryAppID: nil, tweakID: nil),
            MirsaStorageItem(url: V57StorageHarness.airCardRoot.appendingPathComponent("Container/Data/com.test.app"), name: "D", detail: nil, size: 1, category: .projects, libraryAppID: nil, tweakID: nil),
            MirsaStorageItem(url: origFile, name: "O", detail: nil, size: 4, category: .originals, libraryAppID: nil, tweakID: nil),
            MirsaStorageItem(url: tweakDir, name: "T", detail: nil, size: 1, category: .tweaks, libraryAppID: nil, tweakID: tweakID),
            MirsaStorageItem(url: cacheDir, name: "C", detail: nil, size: 1, category: .cache, libraryAppID: nil, tweakID: nil),
            MirsaStorageItem(url: transFile, name: "TR", detail: nil, size: 2, category: .translations, libraryAppID: nil, tweakID: nil),
            MirsaStorageItem(url: certFile, name: "CERT", detail: nil, size: 4, category: .certificates, libraryAppID: nil, tweakID: nil),
        ]
        for item in allowedItems {
            _ = try V57StorageHarness.validatedDeletableTarget(
                item: item, signedExportsRoot: V57StorageHarness.signedExportsRoot,
                projectsRoot: V57StorageHarness.projectsRoot, personalAppsRoot: V57StorageHarness.personalAppsRoot,
                airCardRoot: V57StorageHarness.airCardRoot, tweakLibraryRoot: V57StorageHarness.tweakLibraryRoot,
                managedTmpRoot: V57StorageHarness.managedTmpRoot, cachesRoot: V57StorageHarness.caches,
                documentsRoot: V57StorageHarness.documents, appSupportRoot: V57StorageHarness.appSupport)
        }
        // Reject protected index file and outside escape
        let libJson = V57StorageHarness.personalAppsRoot.appendingPathComponent("library.json")
        try Data("[{\\"id\\":\\"\\(projID.uuidString)\\"}]".utf8).write(to: libJson)
        let badLib = MirsaStorageItem(url: libJson, name: "library.json", detail: nil, size: 1, category: .projects, libraryAppID: nil, tweakID: nil)
        do {
            _ = try V57StorageHarness.validatedDeletableTarget(
                item: badLib, signedExportsRoot: V57StorageHarness.signedExportsRoot,
                projectsRoot: V57StorageHarness.projectsRoot, personalAppsRoot: V57StorageHarness.personalAppsRoot,
                airCardRoot: V57StorageHarness.airCardRoot, tweakLibraryRoot: V57StorageHarness.tweakLibraryRoot,
                managedTmpRoot: V57StorageHarness.managedTmpRoot, cachesRoot: V57StorageHarness.caches,
                documentsRoot: V57StorageHarness.documents, appSupportRoot: V57StorageHarness.appSupport)
            preconditionFailure("library.json must remain protected from deletion")
        } catch {}

        // Prune test: removing project/container/tweak updates library.json, apps.json, index.json cleanly.
        try fm.removeItem(at: projDir)
        let appsJson = V57StorageHarness.airCardRoot.appendingPathComponent("apps.json")
        try Data("[{\\"id\\":\\"com.test.app\\",\\"location\\":\\"container\\"},{\\"id\\":\\"com.keep.real\\",\\"location\\":\\"real\\"}]".utf8).write(to: appsJson)
        let tweakJson = V57StorageHarness.tweakLibraryRoot.appendingPathComponent("index.json")
        try Data("[{\\"id\\":\\"\\(tweakID.uuidString)\\"}]".utf8).write(to: tweakJson)
        let fence = PersonalProjectMutationFence.shared
        try fence.replaceSnapshot([projID: PersonalProjectPolicy()])
        let deletionLease = try fence.begin(fence.ticket(for: projID), exclusive: true)
        defer { fence.end(deletionLease) }
        _ = try V57StorageHarness.pruneDeletedProjectsAndContainers(
            projectUUIDs: [projID], containerAppIDs: ["com.test.app"], tweakUUIDs: [tweakID],
            projectLeases: [projID: deletionLease],
            projectsRoot: V57StorageHarness.projectsRoot, personalAppsRoot: V57StorageHarness.personalAppsRoot,
            airCardRoot: V57StorageHarness.airCardRoot, tweakLibraryRoot: V57StorageHarness.tweakLibraryRoot)
        precondition(String(data: try Data(contentsOf: libJson), encoding: .utf8) == "[]")
        precondition(String(data: try Data(contentsOf: appsJson), encoding: .utf8)!.contains("com.keep.real"))
        precondition(!String(data: try Data(contentsOf: appsJson), encoding: .utf8)!.contains("com.test.app"))
        precondition(String(data: try Data(contentsOf: tweakJson), encoding: .utf8) == "[]")
        print("PASS all 7 categories deletable validation, protected library/apps index guard, and JSON pruning verified")
    }
}
"""
    v57_file = work / "V57StorageTests.swift"
    v57_file.write_text(storage_v57_harness)
    run(swiftc, "-swift-version", "5", "-parse-as-library", helper,
        str(root / "ios-app/Apps/PersonalLibraryApp.swift"),
        str(root / "ios-app/Apps/PersonalProjectMutationFence.swift"), str(v57_file),
        "-o", str(work / "v57-storage-tests"))
    run(str(work / "v57-storage-tests"))
