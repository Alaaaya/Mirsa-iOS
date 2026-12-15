import XCTest
import Darwin
@testable import Mirsa

final class MirsaContainerCleanupTests: XCTestCase {
    private let fm = FileManager.default
    private var base: URL!
    private var tmp: URL!
    private var cache: URL!
    private var hostTmp: URL!
    private var hostCache: URL!
    private var baselineBytes: [String: Int64] = [:]
    override func setUpWithError() throws {
        // The scanner intentionally accepts only exact captured roots. Keep fixture files
        // in unique children, protect every unrelated sibling, and subtract the read-only
        // pre-fixture byte baseline when retaining the original fixture-size assertions.
        // No recapture, mutable production override, or arbitrary-root test exemption.
        hostTmp = try XCTUnwrap(MirsaContainerCleanup.hostRoot(0), "Missing startup host capture")
        hostCache = try XCTUnwrap(MirsaContainerCleanup.hostRoot(1), "Missing startup cache capture")
        for (host, scope) in [(hostTmp!, MirsaContainerCleanup.Scope.temporary), (hostCache!, .caches)] {
            baselineBytes[host.path] = MirsaContainerCleanup.scan(root: host, scope: scope,
                delete: false, cutoff: .distantPast, protectedPaths: []).bytes
        }
        let id = "container-clean-" + UUID().uuidString
        base = hostTmp.deletingLastPathComponent().appendingPathComponent("Documents").appendingPathComponent(id)
        tmp = hostTmp.appendingPathComponent(id)
        cache = hostCache.appendingPathComponent(id)
        for dir in [base!, tmp!, cache!] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
    }
    override func tearDown() {
        for dir in [base, tmp, cache].compactMap({ $0 }) { try? fm.removeItem(at: dir) }
    }
    @discardableResult private func file(_ relative: String, under root: URL? = nil, bytes: Int = 31) throws -> URL {
        let url = (root ?? tmp!).appendingPathComponent(relative)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: bytes).write(to: url)
        return url
    }
    private func scan(_ root: URL? = nil, scope: MirsaContainerCleanup.Scope = .temporary,
                      delete: Bool = true, protected: Set<String> = [],
                      cutoff: Date = Date().addingTimeInterval(60),
                      race: ((URL) -> Void)? = nil) -> MirsaContainerCleanup.Result {
        let requested = root ?? tmp!
        let host: URL
        let fixture: URL
        if requested == tmp { host = hostTmp; fixture = tmp }
        else if requested == cache { host = hostCache; fixture = cache }
        else {
            // Invalid roots and symlink cases still exercise production rejection directly.
            return MirsaContainerCleanup.scan(root: requested, scope: scope, delete: delete,
                cutoff: cutoff, protectedPaths: protected, now: Date().addingTimeInterval(120), beforeDelete: race)
        }
        let siblings = (try? fm.contentsOfDirectory(at: host, includingPropertiesForKeys: nil)) ?? []
        let unrelated = Set(siblings.filter { $0 != fixture }.map { $0.path })
        var result = MirsaContainerCleanup.scan(root: host, scope: scope, delete: delete,
            cutoff: cutoff, protectedPaths: protected.union(unrelated),
            now: Date().addingTimeInterval(120), beforeDelete: race)
        result.bytes -= baselineBytes[host.path] ?? 0
        return result
    }

    func testOSProvidedTmpRootCountsRealContainerFile() throws {
        let marker = hostTmp.appendingPathComponent("cleaner-root-" + UUID().uuidString + ".ipa")
        try Data(count: 4096).write(to: marker)
        defer { try? fm.removeItem(at: marker) }
        let measured = MirsaContainerCleanup.scan(root: hostTmp, scope: .temporary,
            delete: false, cutoff: Date.distantPast, protectedPaths: [])
        XCTAssertGreaterThanOrEqual(measured.bytes, 4096)
    }
    func testWholeTmpCountsRootHiddenIPAsAndNestedUnzipSigningLeftovers() throws {
        let files = try [file("old.ipa", bytes: 101), file(".abandoned.zip", bytes: 102),
                         file("unzip/Payload/App.app/executable", bytes: 103),
                         file("sign-previous/out.ipa", bytes: 104)]
        XCTAssertEqual(scan(delete: false).bytes, 410)
        XCTAssertEqual(scan().removed, 4)
        files.forEach { XCTAssertFalse(fm.fileExists(atPath: $0.path)) }
        XCTAssertEqual(scan(delete: false).bytes, 0)
    }
    func testAllDisposableCachesIncludingUnknownProducerAndNoSystemDatabases() throws {
        let ipa = try file("old.ipa", under: cache, bytes: 100)
        let extracted = try file("unzip-old/Payload/App.app/bin", under: cache, bytes: 200)
        let saved = try file("com.apple.URLSession/Cache.db", under: cache)
        let wal = try file("Cache.db-wal", under: cache)
        let unknown = try file("unknown-service/file", under: cache)
        let webkit = try file("WebKit/data", under: cache)
        XCTAssertEqual(scan(cache, scope: .caches, delete: false).bytes, 331)
        XCTAssertEqual(scan(cache, scope: .caches).removed, 3)
        for url in [saved, wal, webkit] { XCTAssertTrue(fm.fileExists(atPath: url.path)) }
        for url in [ipa, extracted, unknown] { XCTAssertFalse(fm.fileExists(atPath: url.path)) }
    }
    func testPersistentLibraryProjectsSavedIPAsAndColdLaunchInboxSurvive() throws {
        var protectedFiles: [URL] = []
        for name in ["Library", "Documents", "Projects", "SavedIPAs", "Downloads", "Originals",
                     "MirsaSignedExports", "com.alaa.mirsa-Inbox", "Backups", "AirCardApps",
                     "CFNetworkDownload_pending.tmp", "NSIRD_pending", "MirsaPersonalApps", "MirsaTweakLibrary"] {
            protectedFiles.append(try file(name + "/keep.ipa"))
        }
        let actualLibrary = try file("Library/Application Support/MirsaProjects/project.ipa", under: base)
        XCTAssertEqual(scan(delete: false).bytes, 0)
        XCTAssertEqual(scan().removed, 0)
        for url in protectedFiles + [actualLibrary] { XCTAssertEqual(try Data(contentsOf: url).count, 31) }
    }
    func testActiveAndConsumerLeasesProtectWholeSubtree() throws {
        let active = try file("job/nested/file.ipa")
        let other = try file("inactive.ipa")
        let lease = active.deletingLastPathComponent().deletingLastPathComponent().path
        XCTAssertEqual(scan(protected: [lease]).removed, 1)
        XCTAssertTrue(fm.fileExists(atPath: active.path)); XCTAssertFalse(fm.fileExists(atPath: other.path))
        XCTAssertEqual(scan(protected: [active.path]).removed, 0)
        XCTAssertEqual(scan().removed, 1)
    }
    func testKnownDarwinAliasesUseTheSameLeaseAndWalkerPath() throws {
        for (alias, canonical) in [("/var/leases/job", "/private/var/leases/job"),
                                    ("/tmp/job", "/private/tmp/job")] {
            XCTAssertEqual(MirsaContainerCleanup.canonicalDarwinPath(URL(fileURLWithPath: alias)), canonical)
            XCTAssertEqual(MirsaContainerCleanup.canonicalDarwinPath(URL(fileURLWithPath: canonical)), canonical)
        }
        XCTAssertEqual(MirsaContainerCleanup.canonicalDarwinPath(URL(fileURLWithPath: "/some/var/job")), "/some/var/job")
        let active = try file("leased/nested/file.ipa")
        let canonical = MirsaContainerCleanup.canonicalDarwinPath(active.deletingLastPathComponent())
        let alias = canonical.hasPrefix("/private/") ? String(canonical.dropFirst("/private".count)) : canonical
        XCTAssertEqual(scan(protected: [canonical]).removed, 0)
        XCTAssertEqual(scan(protected: [alias]).removed, 0)
        XCTAssertTrue(fm.fileExists(atPath: active.path))
        XCTAssertEqual(scan().removed, 1)
    }
    func testUnregisteredCurrentProcessFilesFailClosedDespiteOldMtime() throws {
        let new = try file("legacy-operation/out.ipa")
        try fm.setAttributes([.modificationDate: Date.distantPast], ofItemAtPath: new.path)
        XCTAssertEqual(scan(cutoff: Date.distantPast).removed, 0)
        XCTAssertTrue(fm.fileExists(atPath: new.path))
    }
    func testOpenInUseFileIsNotUnlinked() throws {
        let inUse = try file("active-download.ipa")
        let descriptor = open(inUse.path, O_RDONLY)
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        defer { close(descriptor) }
        XCTAssertEqual(scan().removed, 0)
        XCTAssertTrue(fm.fileExists(atPath: inUse.path))
    }
    func testOutsideSymlinkTargetsAndAncestorLinksFailClosed() throws {
        let outside = try file("outside/keep.ipa", under: base, bytes: 1_000)
        try fm.createSymbolicLink(at: tmp.appendingPathComponent("escape"), withDestinationURL: outside.deletingLastPathComponent())
        let own = try file("real.ipa", bytes: 10)
        XCTAssertEqual(scan(delete: false).bytes, 10)
        XCTAssertEqual(scan().removed, 1)
        XCTAssertFalse(fm.fileExists(atPath: own.path))
        XCTAssertEqual(try Data(contentsOf: outside).count, 1_000)
        XCTAssertEqual(scan(tmp.appendingPathComponent("escape")).removed, 0)
        XCTAssertEqual(scan(tmp.appendingPathComponent("escape")).bytes, 0)
    }
    func testFileReplacementRaceDoesNotDeleteSymlinkOrOutsideTarget() throws {
        let victim = try file("stale.ipa")
        let outside = try file("outside.ipa", under: base, bytes: 99)
        var raced = false
        XCTAssertEqual(scan(race: { url in
            guard MirsaContainerCleanup.canonicalDarwinPath(url) == MirsaContainerCleanup.canonicalDarwinPath(victim) else { return }
            try! self.fm.removeItem(at: url)
            try! self.fm.createSymbolicLink(at: url, withDestinationURL: outside)
            raced = true
        }).removed, 0)
        XCTAssertTrue(raced)
        XCTAssertEqual(try Data(contentsOf: outside).count, 99)
    }
    func testModifiedFileRaceFailsClosed() throws {
        let victim = try file("stale.ipa")
        XCTAssertEqual(scan(race: { url in
            if MirsaContainerCleanup.canonicalDarwinPath(url) == MirsaContainerCleanup.canonicalDarwinPath(victim) { try! Data(count: 42).write(to: url) }
        }).removed, 0)
        XCTAssertEqual(try Data(contentsOf: victim).count, 42)
    }
    func testMovedAncestorRaceDoesNotSweepDetachedTree() throws {
        let victim = try file("extract/file.ipa")
        let parent = victim.deletingLastPathComponent()
        let moved = base.appendingPathComponent("moved")
        XCTAssertEqual(scan(race: { url in
            if MirsaContainerCleanup.canonicalDarwinPath(url) == MirsaContainerCleanup.canonicalDarwinPath(victim) { try! self.fm.moveItem(at: parent, to: moved) }
        }).removed, 0)
        XCTAssertTrue(fm.fileExists(atPath: moved.appendingPathComponent("file.ipa").path))
    }
    func testClockRollbackAndRootSymlinkAreNeverCleaned() throws {
        let original = try file("old.ipa")
        let rootLink = base.appendingPathComponent("tmp-link")
        try fm.createSymbolicLink(at: rootLink, withDestinationURL: tmp)
        XCTAssertEqual(scan(rootLink).removed, 0)
        let result = MirsaContainerCleanup.scan(root: hostTmp, scope: .temporary, delete: true,
            cutoff: Date().addingTimeInterval(60), protectedPaths: [], now: Date.distantPast)
        XCTAssertEqual(result.removed, 0)
        XCTAssertTrue(fm.fileExists(atPath: original.path))
    }
}
