import XCTest
@testable import Mirsa

final class GuestProvenanceDiagnosticTests: XCTestCase {
    func fixture() throws -> URL {
        let url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
    func put(_ path: String, _ bytes: String, root: URL) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(bytes.utf8).write(to: url)
    }
    func serialized(_ report: [String: Any]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]), as: UTF8.self)
    }
    func testSelectedIdentityPrivacyAndDuplicates() throws {
        let root = try fixture()
        let records: [[String: Any]] = [
            ["id": "com.burbn.instagram", "version": "1", "signedSerial": "SECRET_SERIAL", "token": "SECRET_TOKEN"],
            ["id": "com.burbn.instagram", "version": "2"],
            ["id": "unrelated.secret", "version": "3"]]
        try put("apps.json", String(decoding: JSONSerialization.data(withJSONObject: records), as: UTF8.self), root: root)
        let report = GuestProvenanceDiagnostic.collect(root: root, documents: root)
        let text = try serialized(report)
        XCTAssertFalse(text.contains("SECRET_"))
        XCTAssertFalse(text.contains("unrelated.secret"))
        let included = report["included"] as! [String: Any]
        let identities = included["identities"] as! [String: Any]
        XCTAssertEqual((identities["included"] as! [[String: Any]]).count, 2)
    }
    func testRuntimeHashAndSymlinkAreBounded() throws {
        let root = try fixture()
        let app = "Container/Applications/com.burbn.instagram.app"
        let plist: [String: String] = ["CFBundleIdentifier": "com.burbn.instagram", "CFBundleExecutable": "Instagram"]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try put(app + "/Info.plist", String(decoding: data, as: UTF8.self), root: root)
        try put(app + "/Instagram", "abc", root: root)
        try put(app + "/Frameworks/RyukGram.dylib", "abc", root: root)
        try put(app + "/Frameworks/Unrelated.dylib", "DO_NOT_HASH", root: root)
        try put("outside/secret", "SECRET_OUTSIDE", root: root)
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent(app + "/Frameworks/zxPluginsInject.dylib").path,
                                                 withDestinationPath: root.appendingPathComponent("outside/secret").path)
        let text = try serialized(GuestProvenanceDiagnostic.collect(root: root, documents: root))
        XCTAssertTrue(text.contains("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"))
        XCTAssertFalse(text.contains("Unrelated.dylib"))
        XCTAssertFalse(text.contains("SECRET_OUTSIDE"))
        XCTAssertTrue(text.contains("errno="))
        XCTAssertTrue(text.contains("ownedAncestors"))
        XCTAssertTrue(text.contains("ino"))
    }
    func testActualQuarantineAndDocumentsBackupsMetadata() throws {
        let root = try fixture(), docs = try fixture()
        try put("Container/Data/com.burbn.instagram/Library/Application Support/123/Notes/direct_note_tray_items.plist.mirsa-quarantine-123", "SECRET_NOTES", root: root)
        try put("Backups/com.burbn.instagram/archive.zip", "SECRET_ARCHIVE", root: docs)
        let text = try serialized(GuestProvenanceDiagnostic.collect(root: root, documents: docs))
        XCTAssertTrue(text.contains("direct_note_tray_items.plist.mirsa-quarantine-123"))
        XCTAssertTrue(text.contains("archive.zip"))
        XCTAssertFalse(text.contains("SECRET_"))
        XCTAssertFalse(text.contains("MirsaCacheQuarantine"))
    }
    func testExportRejectsSymlinkDestinationAndDoesNotCreateSource() throws {
        let root = try fixture(), docs = try fixture(), outside = try fixture()
        let absent = root.appendingPathComponent("absent")
        try FileManager.default.createSymbolicLink(atPath: docs.appendingPathComponent("Diagnostics").path,
                                                 withDestinationPath: outside.path)
        XCTAssertThrowsError(try GuestProvenanceDiagnostic.export(root: absent, documents: docs))
        XCTAssertFalse(FileManager.default.fileExists(atPath: absent.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outside.path), [])
    }
    func testSourceSymlinkNeverReadAndNormalOutputWorks() throws {
        let root = try fixture(), docs = try fixture(), outside = try fixture()
        try put("apps.json", "[{\"id\":\"com.burbn.instagram\",\"version\":\"SECRET_SYMLINK\"}]", root: outside)
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("apps.json").path,
                                                 withDestinationPath: outside.appendingPathComponent("apps.json").path)
        let url = try GuestProvenanceDiagnostic.export(root: root, documents: docs)
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(text.contains("SECRET_SYMLINK"))
        XCTAssertEqual(url.deletingLastPathComponent().lastPathComponent, "Diagnostics")
    }
    func testAllInstalledContainerTargetsIncludingBeegram() throws {
        let root = try fixture(), docs = try fixture()
        let beegram = "com.beegram.app"
        let app = "Container/Applications/\(beegram).app"
        let plist: [String: String] = ["CFBundleIdentifier": beegram, "CFBundleExecutable": "Beegram"]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try put(app + "/Info.plist", String(decoding: data, as: UTF8.self), root: root)
        try put(app + "/Beegram", "bee", root: root)
        try put("Backups/\(beegram)/backup.zip", "BACKUP", root: docs)
        let report = GuestProvenanceDiagnostic.collect(root: root, documents: docs, targets: [beegram])
        let text = try serialized(report)
        XCTAssertTrue(text.contains(beegram))
        XCTAssertTrue(text.contains("Container/Applications/\(beegram).app"))
        XCTAssertTrue(text.contains("backup.zip"))
    }
}
