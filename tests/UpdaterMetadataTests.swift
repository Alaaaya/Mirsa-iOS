import XCTest
@testable import Mirsa

final class UpdaterMetadataTests: XCTestCase {
    func testStrictNumericBuilds() {
        XCTAssertFalse(UpdaterMetadata.isNewer(remote: "1.3.2", installed: "1.3.2"))
        XCTAssertFalse(UpdaterMetadata.isNewer(remote: "1.3.1", installed: "1.3.2"))
        XCTAssertTrue(UpdaterMetadata.isNewer(remote: "1.3.10", installed: "1.3.9"))
        XCTAssertTrue(UpdaterMetadata.isNewer(remote: "2.89.1", installed: "1.3.2"))
        XCTAssertFalse(UpdaterMetadata.isNewer(remote: "1.3.2", installed: "2.89.1"))
        XCTAssertFalse(UpdaterMetadata.isNewer(remote: "2.0", installed: "2"))
        for invalid in ["build-100", "1.3.99-beta", "test123", "", "1..2", "1.2.3.4", "18446744073709551616"] {
            XCTAssertFalse(UpdaterMetadata.isNewer(remote: invalid, installed: "1"))
            XCTAssertFalse(UpdaterMetadata.isNewer(remote: "9", installed: invalid))
        }
        XCTAssertFalse(UpdaterMetadata.isNewer(remote: nil, installed: "1"))
        XCTAssertTrue(UpdaterMetadata.isNewer(remote: "18446744073709551615", installed: "2"))
    }
    func testShippedMirsaBuildOrderNeverUsesFloatOrLexicalOrder() {
        XCTAssertTrue(UpdaterMetadata.isNewer(remote: "8.544.45", installed: "8.544.2"))
        XCTAssertFalse(UpdaterMetadata.isNewer(remote: "8.544.2", installed: "8.544.45"))
        XCTAssertTrue(UpdaterMetadata.isNewer(remote: "8.544.100", installed: "8.544.99"))
        XCTAssertTrue(UpdaterMetadata.isNewer(remote: "8.545.1", installed: "8.544.100"))
        XCTAssertFalse(UpdaterMetadata.isNewer(remote: "2.9.8", installed: "8.544.45"))
        XCTAssertFalse(UpdaterMetadata.isNewer(remote: "8.544.45", installed: "8.544.45"))
    }
    func testOnlyCuratedLocaleNotes() {
        let body = #"{"releaseNotes":{"en":"Better installation progress.","ar":"تحسين عرض تقدّم التثبيت."}}"#
        XCTAssertEqual(UpdaterMetadata.notes(body: body, language: "ar-DE"), "تحسين عرض تقدّم التثبيت.")
        XCTAssertEqual(UpdaterMetadata.notes(body: body, language: "en"), "Better installation progress.")
        XCTAssertNil(UpdaterMetadata.notes(body: body, language: "de"))
        XCTAssertNil(UpdaterMetadata.notes(body: "Make actual software keyboard snapshots...", language: "en"))
        XCTAssertNil(UpdaterMetadata.notes(body: nil, language: "ar"))
        XCTAssertNil(UpdaterMetadata.notes(body: #"{"releaseNotes":{"en":"English only"}}"#, language: "ar"))
        XCTAssertNil(UpdaterMetadata.notes(body: #"{"releaseNotes":{"ar":" "}}"#, language: "ar"))
    }

    func testDowngradeGuardUsesBuildAndMarketingVersion() {
        XCTAssertEqual(UpdaterMetadata.decision(remoteBuild: "8.544.46", installedBuild: "8.544.44",
            remoteVersion: "2.9.8", installedVersion: "2.9.7"), .newer)
        XCTAssertEqual(UpdaterMetadata.decision(remoteBuild: "8.544.46", installedBuild: "8.544.44",
            remoteVersion: "2.3", installedVersion: "2.9.8"), .older)
        XCTAssertEqual(UpdaterMetadata.decision(remoteBuild: "8.544.44", installedBuild: "8.544.44"), .same)
        XCTAssertEqual(UpdaterMetadata.decision(remoteBuild: "8.544.2", installedBuild: "8.544.44"), .older)
        let invalidBuilds: [String?] = [nil, "", "build-99", "8..46", "18446744073709551616"]
        for invalid in invalidBuilds {
            XCTAssertEqual(UpdaterMetadata.decision(remoteBuild: invalid, installedBuild: "8.544.44"), .invalid)
            XCTAssertFalse(UpdaterMetadata.acceptsUpdate(remoteBuild: "8.544.46", installedBuild: invalid))
        }
        XCTAssertFalse(UpdaterMetadata.acceptsUpdate(remoteBuild: "8.544.99", installedBuild: "8.544.44",
            remoteVersion: "2.3", installedVersion: "2.9.8"))
        XCTAssertFalse(UpdaterMetadata.acceptsUpdate(remoteBuild: "8.544.44", installedBuild: "8.544.44"))
    }

    func testMalformedSuppliedMarketingVersionsAreInvalid() {
        for invalid in ["", "release-2.9.8", "2..8", "2.9.8-beta", "18446744073709551616"] {
            XCTAssertEqual(UpdaterMetadata.decision(remoteBuild: "8.544.46", installedBuild: "8.544.44",
                remoteVersion: invalid, installedVersion: "2.9.8"), .invalid)
            XCTAssertEqual(UpdaterMetadata.decision(remoteBuild: "8.544.46", installedBuild: "8.544.44",
                remoteVersion: "2.9.8", installedVersion: invalid), .invalid)
            XCTAssertFalse(UpdaterMetadata.acceptsUpdate(remoteBuild: "8.544.46", installedBuild: "8.544.44",
                remoteVersion: invalid, installedVersion: nil))
        }
        XCTAssertTrue(UpdaterMetadata.acceptsUpdate(remoteBuild: "8.544.46", installedBuild: "8.544.44"))
        XCTAssertTrue(UpdaterMetadata.acceptsUpdate(remoteBuild: "8.544.46", installedBuild: "8.544.44",
            remoteVersion: "2.9.8", installedVersion: nil))
    }

    private func manifestData(_ overrides: [String: Any] = [:]) throws -> Data {
        var object: [String: Any] = ["schema": 1, "bundle_id": "com.alaa.mirsa", "version": "2.9.8",
            "build": "8.544.46", "ipa_url": "https://updates.example.invalid/Mirsa.ipa",
            "sha256": String(repeating: "a", count: 64)]
        object.merge(overrides) { _, replacement in replacement }
        return try JSONSerialization.data(withJSONObject: object)
    }

    func testManifestRejectsCredentialsAndInvalidShape() throws {
        XCTAssertNotNil(MirsaUpdateSource.decode(try manifestData()))
        for url in ["http://updates.example.invalid/Mirsa.ipa", "file:///tmp/Mirsa.ipa",
                    "https://user@updates.example.invalid/Mirsa.ipa",
                    "https://user:secret@updates.example.invalid/Mirsa.ipa",
                    "https://:secret@updates.example.invalid/Mirsa.ipa"] {
            XCTAssertNil(MirsaUpdateSource.decode(try manifestData(["ipa_url": url])), url)
        }
        let malformedFields: [[String: Any]] = [["schema": 2], ["bundle_id": "com.other.app"], ["build": "8..46"],
            ["version": "2.9.8-beta"], ["version": ""],
            ["sha256": String(repeating: "A", count: 64)], ["sha256": "abcd"]]
        for fields in malformedFields {
            XCTAssertNil(MirsaUpdateSource.decode(try manifestData(fields)))
        }
        XCTAssertNil(MirsaUpdateSource.decode(Data(repeating: 32, count: 65_537)))
        XCTAssertNil(MirsaUpdateSource.decode(Data("not json".utf8)))
        for raw in ["", "http://updates.example.invalid/feed.json", "$(MIRSA_UPDATE_MANIFEST_URL)",
                    "https://REPLACE.invalid/feed.json", "https://user:secret@updates.example.invalid/feed.json"] {
            XCTAssertNil(MirsaUpdateSource.manifestURL(raw))
        }
        XCTAssertNotNil(MirsaUpdateSource.manifestURL(" https://updates.example.invalid/feed.json "))
    }

    func testManifestFetchFailsClosedWithoutReusingPreviousSuccess() async throws {
        let url = try XCTUnwrap(URL(string: "https://updates.example.invalid/feed.json"))
        let good = try manifestData()
        let ok = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        let first = await MirsaUpdateSource.fetch(from: url) { request in
            XCTAssertEqual(request.url, url)
            XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalCacheData)
            XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "Mirsa")
            return (good, ok)
        }
        XCTAssertNotNil(first)
        let unavailable = await MirsaUpdateSource.fetch(from: url) { _ in throw URLError(.notConnectedToInternet) }
        XCTAssertNil(unavailable)
        let rejected = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 503, httpVersion: nil, headerFields: nil))
        let errorStatus = await MirsaUpdateSource.fetch(from: url) { _ in (good, rejected) }
        XCTAssertNil(errorStatus)
        let malformed = await MirsaUpdateSource.fetch(from: url) { _ in (Data("{}".utf8), ok) }
        XCTAssertNil(malformed)
        let badIPA = try manifestData(["ipa_url": "https://user:secret@updates.example.invalid/Mirsa.ipa"])
        let credentials = await MirsaUpdateSource.fetch(from: url) { _ in (badIPA, ok) }
        XCTAssertNil(credentials)
    }

    func testManifestChecksumRequiresExactDownloadedBytes() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".ipa")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("abc".utf8).write(to: file)
        let digest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        XCTAssertEqual(try MirsaUpdateSource.sha256(of: file), digest)
        let source = try XCTUnwrap(URL(string: "https://updates.example.invalid/" + UUID().uuidString + ".ipa"))
        MirsaUpdateSource.expect(digest, for: source)
        XCTAssertNoThrow(try MirsaUpdateSource.verifyDigest(file, source: source))
        try Data("abcd".utf8).write(to: file)
        XCTAssertThrowsError(try MirsaUpdateSource.verifyDigest(file, source: source)) { error in
            XCTAssertEqual((error as NSError).domain, "Mirsa")
            XCTAssertEqual((error as NSError).code, 3)
        }
        XCTAssertThrowsError(try MirsaUpdateSource.verifyDigest(file.appendingPathExtension("missing"), source: source))
    }

}
