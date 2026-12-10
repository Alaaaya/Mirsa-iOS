import Foundation
import XCTest
#if canImport(Mirsa)
@testable import Mirsa
#endif

final class SourceLibraryUpdatesTests: XCTestCase {
    private func source(_ url: String = "https://one.example/repo.json", bundle: String = "com.example.app") -> SourceAppProvenance {
        SourceAppProvenance(sourceURL: url, bundleID: bundle, importedVersion: "1.0",
                            downloadURL: URL(string: "https://one.example/old.ipa")!)!
    }
    private func entry(_ source: SourceAppProvenance, _ version: String) -> SourceLibraryCandidate {
        SourceLibraryCandidate(provenance: source, version: version, downloadURL: URL(string: "https://one.example/new.ipa")!)
    }
    func testNumericVersionsAndNoDowngrades() {
        for (new, old) in [("1.10", "1.9"), ("2", "1.99"), ("1.0.1", "1"),
                           ("1.0", "1.0-beta.4"), ("1.0-beta.10", "1.0-beta.2"),
                           ("999999999999999999999999", "99999999999999999999998")] {
            XCTAssertTrue(SourceLibraryVersion.isNewer(new, than: old), new)
            XCTAssertFalse(SourceLibraryVersion.isNewer(old, than: new), old)
        }
        for (a, b) in [("1", "1.0.0"), ("v1.2", "1.2.0"), ("1.0+15", "1+16"), ("01.02", "1.2")] {
            XCTAssertFalse(SourceLibraryVersion.isNewer(a, than: b))
            XCTAssertFalse(SourceLibraryVersion.isNewer(b, than: a))
            XCTAssertTrue(SourceLibraryVersion.matches(a, b))
        }
        for label in ["", "latest", "one", "1..2", "1.2b3", "1.0-"] {
            XCTAssertFalse(SourceLibraryVersion.isNewer(label, than: "1"))
            XCTAssertFalse(SourceLibraryVersion.isNewer("2", than: label))
        }
    }
    func testExactSourceNotBundleGuess() {
        let original = source(), other = source("https://two.example/repo.json")
        XCTAssertNil(SourceLibraryCandidate.select(origin: original, currentVersion: "1", entries: [entry(other, "99")]))
        XCTAssertNil(SourceLibraryCandidate.select(origin: original, currentVersion: "2", entries: [entry(original, "1")]))
        XCTAssertNil(SourceLibraryCandidate.select(origin: original, currentVersion: "2", entries: [entry(original, "2")]))
        XCTAssertEqual(SourceLibraryCandidate.select(origin: original, currentVersion: "1", entries: [entry(original, "2")])?.version, "2")
        let differentApp = source(bundle: "com.example.other")
        XCTAssertNil(SourceLibraryCandidate.select(origin: original, currentVersion: "1", entries: [entry(differentApp, "2")]))
    }
    func testAmbiguousAndRemovedSourceFailClosed() {
        let original = source()
        XCTAssertNil(SourceLibraryCandidate.select(origin: original, currentVersion: "1", entries: []))
        XCTAssertNil(SourceLibraryCandidate.select(origin: original, currentVersion: "1", entries: [entry(original, "2"), entry(original, "3")]))
        XCTAssertNotEqual(source("https://one.example/repo.json?a=1").key, source("https://one.example/repo.json?a=2").key)
    }
    func testDownloadedIdentityAndVersionAreValidatedBeforeEditing() {
        let candidate = entry(source(), "2.0")
        XCTAssertTrue(candidate.validatesDownloaded(bundleID: "com.example.app", version: "2.0"))
        XCTAssertTrue(candidate.validatesDownloaded(bundleID: "com.example.app", version: "v2.0.0"))
        XCTAssertFalse(candidate.validatesDownloaded(bundleID: "com.example.other", version: "2.0"))
        XCTAssertFalse(candidate.validatesDownloaded(bundleID: "com.example.app", version: "1.0"))
        XCTAssertFalse(candidate.validatesDownloaded(bundleID: nil, version: "2.0"))
        XCTAssertFalse(candidate.validatesDownloaded(bundleID: "com.example.app", version: nil))
    }
    func testProvenanceRoundTripPreservesExactURLs() throws {
        let original = source("https://one.example/repo.json?channel=stable")
        let restored = try JSONDecoder().decode(SourceAppProvenance.self, from: JSONEncoder().encode(original))
        XCTAssertEqual(restored, original)
        XCTAssertEqual(restored.sourceURL, "https://one.example/repo.json?channel=stable")
        XCTAssertNil(SourceAppProvenance(sourceURL: "file:///tmp/feed", bundleID: "a", importedVersion: "1", downloadURL: original.downloadURL))
        XCTAssertNil(SourceAppProvenance(sourceURL: original.sourceURL, bundleID: "a", importedVersion: "1", downloadURL: URL(string: "http://one.example/a.ipa")!))
    }
    func testLegacyManagedLibraryUnknownAndIdentityUnchanged() throws {
        let legacy = """
        {"id":"com.example.original","name":"App","version":"1","sizeBytes":12,"location":"real","installedBundleID":"com.example.exact.TEAM","wantsNotifications":false,"hasExtensions":false,"addedAt":0}
        """.data(using: .utf8)!
        var app = try JSONDecoder().decode(ManagedApp.self, from: legacy)
        XCTAssertNil(app.sourceProvenance)
        app.sourceProvenance = source()
        let restored = try JSONDecoder().decode(ManagedApp.self, from: JSONEncoder().encode(app))
        XCTAssertEqual(restored.sourceProvenance, source())
        XCTAssertEqual(restored.installedBundleID, "com.example.exact.TEAM")
        XCTAssertEqual(restored.id, "com.example.original")
    }
    func testPersonalLibraryMigrationAndRoundTrip() throws {
        let legacy = """
        {"id":"00000000-0000-0000-0000-000000000001","name":"App","bundleID":"com.example.app","version":"1","signed":false,"date":0}
        """.data(using: .utf8)!
        var project = try JSONDecoder().decode(PersonalLibraryApp.self, from: legacy)
        XCTAssertNil(project.sourceProvenance)
        project.sourceProvenance = source()
        let restored = try JSONDecoder().decode(PersonalLibraryApp.self, from: JSONEncoder().encode(project))
        XCTAssertEqual(restored.sourceProvenance, source())
        XCTAssertEqual(restored.id, project.id)
    }
}
