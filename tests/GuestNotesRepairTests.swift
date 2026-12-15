import XCTest
@testable import Mirsa

final class GuestNotesRepairTests: XCTestCase {
    private func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func write(_ path: String, root: URL) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(path.utf8).write(to: url)
    }

    func testSelectionAndQuarantinePreserveProtectedData() throws {
        let root = try fixture()
        let notes = ["Library/Caches/IGUserScopedDiskStorage/account/notes.cache",
                     "Library/IGUserScopedDiskStorage/account/Notes.plist",
                     "Library/Caches/Notes/opaque-record",
                     "Library/Application Support/IGUserScopedDiskStorage/Notes/opaque"]
        let protected = ["Library/Preferences/notes.plist", "Library/Cookies/notes",
                         "Library/Caches/session/notes.cache", "Library/Caches/notes-token.cache",
                         "Library/Caches/auth/notes", "Library/Caches/notes/cookies",
                         "Library/Application Support/Notes/session.dat", "Documents/notes",
                         "Library/Caches/ordinary.cache", "Library/Keychain/notes"]
        for path in notes + protected { try write(path, root: root) }
        let plan = try MirsaGuestNotesRepair.preview(root: root)
        XCTAssertEqual(plan.files, notes.sorted())
        XCTAssertEqual(try MirsaGuestNotesRepair.quarantine(plan), notes.count)
        for path in protected {
            XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(path)), Data(path.utf8))
        }
        for path in notes {
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path))
            let saved = root.appendingPathComponent("Library/MirsaCacheQuarantine/\(plan.id)/\(path)")
            XCTAssertEqual(try Data(contentsOf: saved), Data(path.utf8))
        }
        XCTAssertTrue(try MirsaGuestNotesRepair.preview(root: root).files.isEmpty)
    }

    func testEmptyRepairDoesNothing() throws {
        let root = try fixture()
        try write("Library/Caches/ordinary.cache", root: root)
        let plan = try MirsaGuestNotesRepair.preview(root: root)
        XCTAssertTrue(plan.files.isEmpty)
        XCTAssertEqual(try MirsaGuestNotesRepair.quarantine(plan), 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Library/MirsaCacheQuarantine").path))
    }

    func testSymlinksAreNeverFollowedAndPreviewIsRevalidated() throws {
        let root = try fixture()
        let outside = try fixture()
        try write("notes.cache", root: outside)
        try write("Library/Caches/account/notes.cache", root: root)
        let fm = FileManager.default
        try fm.createSymbolicLink(at: root.appendingPathComponent("Library/Caches/linked"),
                                  withDestinationURL: outside)
        let plan = try MirsaGuestNotesRepair.preview(root: root)
        XCTAssertEqual(plan.files, ["Library/Caches/account/notes.cache"])
        let selected = root.appendingPathComponent(plan.files[0])
        try fm.removeItem(at: selected)
        try fm.createSymbolicLink(at: selected, withDestinationURL: outside.appendingPathComponent("notes.cache"))
        XCTAssertEqual(try MirsaGuestNotesRepair.quarantine(plan), 0)
        XCTAssertEqual(try Data(contentsOf: outside.appendingPathComponent("notes.cache")), Data("notes.cache".utf8))
    }

    func testRejectsCacheDirectorySymlink() throws {
        let root = try fixture()
        let outside = try fixture()
        try write("notes.cache", root: outside)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Library"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Library/Caches"),
                                                  withDestinationURL: outside)
        XCTAssertTrue(try MirsaGuestNotesRepair.preview(root: root).files.isEmpty)
    }
}
