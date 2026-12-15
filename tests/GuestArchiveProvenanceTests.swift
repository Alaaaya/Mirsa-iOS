import XCTest
@testable import ZIPFoundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@testable import Mirsa

final class GuestArchiveProvenanceTests: XCTestCase {
    func fixture() throws -> URL {
        let url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func makeArchive(_ url: URL, id: String, padding: Int = 0) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let archive = try Archive(url: url, accessMode: .create)
        let info = try PropertyListSerialization.data(fromPropertyList:
            ["CFBundleIdentifier": id, "CFBundleExecutable": "Instagram", "CFBundleVersion": "123",
             "privateUnrelatedField": "SECRET_VALUE", "padding": String(repeating: "x", count: padding)],
            format: .xml, options: 0)
        for (path, data) in [("Payload/Target.app/Info.plist", info),
                             ("Payload/Target.app/Instagram", Data("abc".utf8)),
                             ("Payload/Target.app/Frameworks/RyukGram.dylib", Data("tweak".utf8))] {
            try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count),
                                 compressionMethod: .deflate, provider: { offset, size in
                data.subdata(in: Int(offset)..<(Int(offset) + size))
            })
        }
    }

    func testPinnedDescriptorSurvivesPathReplacement() throws {
        let root = try fixture()
        let path = root.appendingPathComponent("target.ipa")
        try makeArchive(path, id: "com.burbn.instagram")
        let fd = open(path.path, O_RDONLY | O_NOFOLLOW)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { close(fd) }
        try FileManager.default.moveItem(at: path, to: root.appendingPathComponent("old.ipa"))
        try makeArchive(path, id: "not.the.target")
        let result = try GuestArchiveProvenance.inspect(fd: fd, remainingHashBytes: 1024 * 1024)
        XCTAssertEqual(result.match?["bundleID"] as? String, "com.burbn.instagram")
        XCTAssertEqual((result.match?["sha256"] as? String)?.count, 64)
        XCTAssertEqual((result.match?["runtimeEntries"] as? [[String: Any]])?.count, 2)
        let bytes = try JSONSerialization.data(withJSONObject: result.match!)
        XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains("SECRET_VALUE"))
    }

    func testTargetNonTargetMalformedAndOversizePlist() throws {
        let root = try fixture()
        for (name, id, padding) in [("target", "com.atebits.Tweetie2", 0),
                                   ("other", "unrelated.private.id", 0),
                                   ("large", "com.burbn.instagram", GuestArchiveProvenance.infoLimit + 1)] {
            try makeArchive(root.appendingPathComponent(name + ".ipa"), id: id, padding: padding)
        }
        try Data("not a zip".utf8).write(to: root.appendingPathComponent("broken.ipa"))
        for name in ["target", "other", "large", "broken"] {
            let fd = open(root.appendingPathComponent(name + ".ipa").path, O_RDONLY | O_NOFOLLOW)
            defer { close(fd) }
            if ["large", "broken"].contains(name) {
                XCTAssertThrowsError(try GuestArchiveProvenance.inspect(fd: fd, remainingHashBytes: 10_000_000))
            } else {
                let result = try GuestArchiveProvenance.inspect(fd: fd, remainingHashBytes: 10_000_000)
                XCTAssertEqual(result.match == nil, name == "other")
            }
        }
    }

    func testUUIDArchiveDiscoveryRejectsSymlinkAndDoesNotDumpOtherIdentity() throws {
        let root = try fixture(), docs = try fixture(), tmp = try fixture(), outside = try fixture()
        try makeArchive(root.appendingPathComponent("MirsaVersionArchive/UUID.ipa"), id: "com.burbn.instagram")
        try makeArchive(root.appendingPathComponent("MirsaVersionArchive/OTHER.ipa"), id: "unrelated.private.id")
        try makeArchive(outside.appendingPathComponent("secret.ipa"), id: "com.atebits.Tweetie2")
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("MirsaVersionArchive/LINK.ipa").path,
                                                 withDestinationPath: outside.appendingPathComponent("secret.ipa").path)
        let report = GuestArchiveProvenance.collect(applicationSupport: root, documents: docs, temporary: tmp)
        XCTAssertEqual((report["included"] as! [[String: Any]]).count, 1)
        XCTAssertEqual(report["ignoredNonTargetArchives"] as? Int, 1)
        let text = String(decoding: try JSONSerialization.data(withJSONObject: report), as: UTF8.self)
        XCTAssertFalse(text.contains("unrelated.private.id"))
        XCTAssertFalse(text.contains("SECRET_VALUE"))
        XCTAssertTrue(text.contains("UUID.ipa"))
    }

    func testStaleIndexNeverOverridesArchiveIdentity() throws {
        let root = try fixture(), docs = try fixture(), tmp = try fixture()
        let uuid = UUID().uuidString
        try makeArchive(root.appendingPathComponent("MirsaVersionArchive/" + uuid + ".ipa"), id: "unrelated.private.id")
        let index: [[String: String]] = [["id": uuid, "bundleID": "com.burbn.instagram", "privateField": "SECRET_INDEX"]]
        try JSONSerialization.data(withJSONObject: index).write(to: root.appendingPathComponent("MirsaVersionArchive/index.json"))
        let report = GuestArchiveProvenance.collect(applicationSupport: root, documents: docs, temporary: tmp)
        XCTAssertTrue((report["included"] as! [[String: Any]]).isEmpty)
        XCTAssertEqual(report["ignoredNonTargetArchives"] as? Int, 1)
        let text = String(decoding: try JSONSerialization.data(withJSONObject: report), as: UTF8.self)
        XCTAssertFalse(text.contains("SECRET_INDEX"))
        XCTAssertFalse(text.contains("unrelated.private.id"))
    }

    func testHashBudgetDoesNotInventDigest() throws {
        let root = try fixture()
        let path = root.appendingPathComponent("target.ipa")
        try makeArchive(path, id: "com.burbn.instagram")
        let fd = open(path.path, O_RDONLY | O_NOFOLLOW)
        defer { close(fd) }
        let result = try GuestArchiveProvenance.inspect(fd: fd, remainingHashBytes: 0)
        XCTAssertNil(result.match?["sha256"])
        XCTAssertNotNil(result.match?["sha256Unavailable"])
        XCTAssertEqual(result.hashedBytes, 0)
    }
    // Upstream 0.9.21 ZIP64 overflow regression resource, embedded for reproducibility.
    // These malformed inputs must never be run in-process against 0.9.20.
    func testZIP64DescriptorOffsetOverflowRegression() throws {
        let root = try fixture()
        let path = root.appendingPathComponent("overflow.ipa")
        try XCTUnwrap(Data(base64Encoded: "UEsDBC0ACAAAAAAAAAAAAAAAAAAAAAAAAAABAAAAYVBLAQItAC0ACAAAAAAAAAAAAAAA//////////8BABQAAAAAAAAAAAAAAAAAAABhAQAQAP////////////////////9QSwUGAAAAAAEAAQBDAAAAHwAAAAAA")).write(to: path)
        let archive = try Archive(url: path, accessMode: .read)
        XCTAssertEqual(archive.map { $0.path }, ["a"])
        let fd = open(path.path, O_RDONLY | O_NOFOLLOW)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { close(fd) }
        XCTAssertThrowsError(try GuestArchiveProvenance.inspect(fd: fd, remainingHashBytes: 1024)) { error in
            XCTAssertTrue(String(describing: error).contains("root Info.plist absent"))
        }
    }

    func testTruncatedDeflateTerminatesWithCorruption() throws {
#if os(Linux)
        // Nonfinal stored deflate block followed by premature provider EOF.
        let truncated = Data([0x00, 0x03, 0x00, 0xfc, 0xff, 0x41, 0x42, 0x43])
        var calls = 0
        XCTAssertThrowsError(try Data.decode(bufferSize: 32768, skipCRC32: true,
            provider: { _, _ in
                calls += 1
                return calls == 1 ? truncated : Data()
            }, consumer: { _ in })) { error in
                XCTAssertEqual(error as? Data.CompressionError, .corruptedData)
            }
        XCTAssertEqual(calls, 2)
#endif
    }

    func testLibraryAndApplicationSupportAliasesDoNotReadExternalBytes() throws {
        for alias in ["Library", "Library/Application Support"] {
            let home = try fixture(), external = try fixture()
            let externalSupport = alias == "Library" ? external.appendingPathComponent("Application Support") : external
            try FileManager.default.createDirectory(at: externalSupport, withIntermediateDirectories: true)
            try makeArchive(externalSupport.appendingPathComponent("MirsaVersionArchive/EXTERNAL.ipa"), id: "com.burbn.instagram")
            let runtime = externalSupport.appendingPathComponent("AirCardApps/Container/Applications/com.burbn.instagram.app/Instagram")
            try FileManager.default.createDirectory(at: runtime.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("EXTERNAL_RUNTIME_SECRET".utf8).write(to: runtime)
            try Data("EXTERNAL_INDEX_SECRET".utf8).write(to: externalSupport.appendingPathComponent("MirsaVersionArchive/index.json"))
            let link = home.appendingPathComponent(alias)
            try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: external.path)
            let support = home.appendingPathComponent("Library/Application Support")
            for anchor: URL? in [home, nil] {
                let reader = GuestProvenanceDiagnostic.Reader(root: support, trustedHome: anchor)
                XCTAssertLessThan(reader.fd, 0)
                XCTAssertThrowsError(try reader.data("MirsaVersionArchive/index.json", limit: 1024))
                XCTAssertEqual(reader.total, 0)
                let runtimeReader = GuestProvenanceDiagnostic.Reader(root: support.appendingPathComponent("AirCardApps"), trustedHome: anchor)
                XCTAssertLessThan(runtimeReader.fd, 0)
                XCTAssertThrowsError(try runtimeReader.data("Container/Applications/com.burbn.instagram.app/Instagram", limit: 1024))
                XCTAssertEqual(runtimeReader.total, 0)
                let report = GuestArchiveProvenance.collect(applicationSupport: support,
                    documents: home.appendingPathComponent("Documents"), temporary: home.appendingPathComponent("tmp"), trustedHome: anchor)
                XCTAssertTrue((report["included"] as! [[String: Any]]).isEmpty)
                let text = String(decoding: try JSONSerialization.data(withJSONObject: report), as: UTF8.self)
                XCTAssertFalse(text.contains("EXTERNAL_RUNTIME_SECRET"))
                XCTAssertFalse(text.contains("EXTERNAL_INDEX_SECRET"))
            }
        }
    }

    func testTrustedHomeAliasAllowedButDescendantsRemainConfined() throws {
        let parent = try fixture(), realHome = try fixture()
        let aliasHome = parent.appendingPathComponent("home-alias")
        try FileManager.default.createSymbolicLink(atPath: aliasHome.path, withDestinationPath: realHome.path)
        let support = realHome.appendingPathComponent("Library/Application Support")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try Data("inside".utf8).write(to: support.appendingPathComponent("marker"))
        let reader = GuestProvenanceDiagnostic.Reader(root: aliasHome.appendingPathComponent("Library/Application Support"), trustedHome: aliasHome)
        XCTAssertEqual(try reader.data("marker", limit: 10), Data("inside".utf8))
        let outside = GuestProvenanceDiagnostic.Reader(root: parent, trustedHome: aliasHome)
        XCTAssertLessThan(outside.fd, 0)
    }

}
