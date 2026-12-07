import XCTest
@testable import Mirsa

final class ProjectDirectoryScanTests: XCTestCase {
    private func sandbox() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("scan-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
    private func touch(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url)
    }

    func testCountAndListingComeFromTheSameRoot() throws {
        let root = try sandbox()
        try touch(root.appendingPathComponent("Info.plist"))
        try touch(root.appendingPathComponent("Frameworks/A.framework/A"))
        try touch(root.appendingPathComponent("Frameworks/B.framework/B"))
        try touch(root.appendingPathComponent(".hidden"))
        XCTAssertEqual(try ProjectDirectoryScan.recursiveFileCount(root), 3)
        XCTAssertEqual(try ProjectDirectoryScan.list(root).entries.map(\.lastPathComponent), ["Frameworks", "Info.plist"])
        XCTAssertGreaterThan(try ProjectDirectoryScan.recursiveFileCount(root), 0)
        XCTAssertFalse(try ProjectDirectoryScan.list(root).entries.isEmpty)
    }

    func testRealEmptyIsEmptyButMissingDirectoryThrows() throws {
        let root = try sandbox()
        XCTAssertTrue(try ProjectDirectoryScan.list(root).entries.isEmpty)
        XCTAssertEqual(try ProjectDirectoryScan.recursiveFileCount(root), 0)
        let missing = root.appendingPathComponent("nope")
        XCTAssertThrowsError(try ProjectDirectoryScan.list(missing))
        XCTAssertThrowsError(try ProjectDirectoryScan.recursiveFileCount(missing))
        XCTAssertThrowsError(try ProjectDirectoryScan.childCount(missing))
    }

    func testSymlinksAreReportedNotFollowedAndNothingIsDeleted() throws {
        let root = try sandbox(), outside = try sandbox()
        try touch(outside.appendingPathComponent("secret"))
        try touch(root.appendingPathComponent("real"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: outside)
        let listing = try ProjectDirectoryScan.list(root)
        XCTAssertEqual(listing.entries.map(\.lastPathComponent), ["real"])
        XCTAssertEqual(listing.skippedLinks, 1)
        XCTAssertEqual(try ProjectDirectoryScan.recursiveFileCount(root), 1)
        XCTAssertThrowsError(try ProjectDirectoryScan.list(root.appendingPathComponent("link")))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.appendingPathComponent("secret").path))
    }

    func testDisplayFileNameNeverInvented() {
        let stored = URL(fileURLWithPath: "/tmp/\(UUID().uuidString).ipa")
        XCTAssertNil(ProjectDisplayFormat.displayFileName(stored: stored, original: nil))
        XCTAssertNil(ProjectDisplayFormat.displayFileName(stored: stored, original: "  "))
        XCTAssertNil(ProjectDisplayFormat.displayFileName(stored: stored, original: "../x/y.ipa"))
        XCTAssertEqual(ProjectDisplayFormat.displayFileName(stored: stored, original: "Real App.ipa"), "Real App.ipa")
        XCTAssertEqual(ProjectDisplayFormat.displayFileName(stored: URL(fileURLWithPath: "/tmp/Real.ipa"), original: nil), "Real.ipa")
    }

    func testImportNameMetadata() {
        XCTAssertEqual(ProjectDisplayFormat.cleanImportName("MAWAQIT.ipa"), "MAWAQIT.ipa")
        XCTAssertNil(ProjectDisplayFormat.cleanImportName("\(UUID().uuidString).ipa"))
        XCTAssertNil(ProjectDisplayFormat.cleanImportName("notes.txt"))
        XCTAssertNil(ProjectDisplayFormat.cleanImportName("../private.ipa"))
        XCTAssertNil(ProjectDisplayFormat.cleanImportName("misleading\u{202E}.ipa"))
        let old = try? JSONDecoder().decode(PersonalLibraryApp.self, from: Data("{\"id\":\"\(UUID().uuidString)\",\"name\":\"A\",\"bundleID\":\"a.b\",\"version\":\"1\",\"signed\":false,\"date\":0}".utf8))
        XCTAssertNotNil(old)
        XCTAssertNil(old?.originalFileName)
    }

    func testSizeAndCountFormattingUseWesternDigitsAndIsolates() {
        let s = ProjectDisplayFormat.size(98_500_000)
        XCTAssertEqual(s, "\u{2066}98.5 MB\u{2069}")
        XCTAssertEqual(ProjectDisplayFormat.size(512), "\u{2066}512 B\u{2069}")
        XCTAssertEqual(ProjectDisplayFormat.size(8_000), "\u{2066}8 KB\u{2069}")
        XCTAssertEqual(ProjectDisplayFormat.decimal(2300), "2,300")
        XCTAssertFalse(s.unicodeScalars.contains { (0x0660...0x0669).contains($0.value) })
        XCTAssertEqual(ProjectDisplayFormat.joined(["a", nil, "", "b"]), "a · b")
    }
}
