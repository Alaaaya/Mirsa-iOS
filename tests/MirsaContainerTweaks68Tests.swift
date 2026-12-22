import Foundation
import XCTest
#if canImport(Mirsa)
@testable import Mirsa
#endif

final class MirsaContainerTweaks68Tests: XCTestCase {
    private var base: URL!
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        base = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("tweak-fixture-" + UUID().uuidString)
        root = base.appendingPathComponent("Tweaks")
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try fm.removeItem(at: base) }

    private func frameworks(_ name: String = "Signing") throws -> URL {
        let dir = base.appendingPathComponent(name).appendingPathComponent("Frameworks")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data([0xcf, 0xfa, 0xed, 0xfe]).write(to: dir.appendingPathComponent("Tweak.dylib"))
        return dir
    }

    func testImportStartsDisabledAndRetainsDependencies() throws {
        let source = try frameworks()
        let dep = source.appendingPathComponent("Runtime.framework")
        try fm.createDirectory(at: dep, withIntermediateDirectories: false)
        try Data("runtime".utf8).write(to: dep.appendingPathComponent("Runtime"))
        try MirsaContainerTweaks.publish(frameworks: source, name: "Example.dylib", root: root)
        let items = try MirsaContainerTweaks.items(at: root)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?.name, "Example.dylib")
        XCTAssertEqual(items.first?.enabled, false)
        let package = root.appendingPathComponent(try XCTUnwrap(items.first).id.uuidString)
        XCTAssertEqual(try Data(contentsOf: package.appendingPathComponent("Frameworks/Runtime.framework/Runtime")), Data("runtime".utf8))
        XCTAssertTrue(fm.fileExists(atPath: source.appendingPathComponent("Tweak.dylib").path))
    }

    func testToggleNeedsNoGuestReinstallAndIsIdempotent() throws {
        let guest = base.appendingPathComponent("Guest.app")
        try Data("unchanged signed guest".utf8).write(to: guest)
        try MirsaContainerTweaks.publish(frameworks: frameworks(), name: "Example", root: root)
        let item = try XCTUnwrap(MirsaContainerTweaks.items(at: root).first)
        try MirsaContainerTweaks.setEnabled(true, item: item, root: root)
        try MirsaContainerTweaks.setEnabled(true, item: item, root: root)
        XCTAssertEqual(try MirsaContainerTweaks.items(at: root).first?.enabled, true)
        try MirsaContainerTweaks.setEnabled(false, item: item, root: root)
        XCTAssertEqual(try MirsaContainerTweaks.items(at: root).first?.enabled, false)
        XCTAssertEqual(try Data(contentsOf: guest), Data("unchanged signed guest".utf8))
    }

    func testScopesAreIndependent() throws {
        let global = base.appendingPathComponent("Global")
        try MirsaContainerTweaks.publish(frameworks: frameworks(), name: "Per container", root: root)
        XCTAssertEqual(try MirsaContainerTweaks.items(at: global), [])
        try MirsaContainerTweaks.publish(frameworks: frameworks("Second"), name: "Global", root: global)
        let item = try XCTUnwrap(MirsaContainerTweaks.items(at: global).first)
        try MirsaContainerTweaks.setEnabled(true, item: item, root: global)
        XCTAssertEqual(try MirsaContainerTweaks.items(at: root).first?.enabled, false)
    }

    func testSymlinkRootAndAncestorRejected() throws {
        let outside = base.appendingPathComponent("Outside")
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: root, withDestinationURL: outside)
        XCTAssertThrowsError(try MirsaContainerTweaks.folder(root, create: true))
        XCTAssertThrowsError(try MirsaContainerTweaks.items(at: root))
        XCTAssertThrowsError(try MirsaContainerTweaks.folder(root.appendingPathComponent("Child"), create: true))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: outside.path), [])
    }

    func testSymlinkDependencyRejectedWithoutPublication() throws {
        let source = try frameworks()
        let target = base.appendingPathComponent("outside.dylib")
        try Data("outside".utf8).write(to: target)
        try fm.createSymbolicLink(at: source.appendingPathComponent("unsafe.dylib"), withDestinationURL: target)
        XCTAssertThrowsError(try MirsaContainerTweaks.publish(frameworks: source, name: "Unsafe", root: root))
        XCTAssertEqual(try MirsaContainerTweaks.items(at: root), [])
    }

    func testAmbiguousEnabledAndDisabledFilesRejected() throws {
        try MirsaContainerTweaks.publish(frameworks: frameworks(), name: "Ambiguous", root: root)
        let item = try XCTUnwrap(MirsaContainerTweaks.items(at: root).first)
        let folder = root.appendingPathComponent(item.id.uuidString).appendingPathComponent("Frameworks")
        try Data("duplicate".utf8).write(to: folder.appendingPathComponent("Tweak.dylib"))
        XCTAssertNotNil(try MirsaContainerTweaks.items(at: root).first?.issue)
        XCTAssertThrowsError(try MirsaContainerTweaks.setEnabled(true, item: item, root: root))
        try MirsaContainerTweaks.remove(item, root: root)
        XCTAssertEqual(try MirsaContainerTweaks.items(at: root), [])
    }

    func testHiddenStagingFoldersAreNotPublished() throws {
        let pending = root.appendingPathComponent(".pending-" + UUID().uuidString)
        try fm.createDirectory(at: pending, withIntermediateDirectories: true)
        XCTAssertEqual(try MirsaContainerTweaks.items(at: root), [])
        XCTAssertTrue(MirsaContainerTweaks.isEnabledName("Example.dylib"))
        XCTAssertFalse(MirsaContainerTweaks.isEnabledName("Example.dylib.disabled"))
        XCTAssertFalse(MirsaContainerTweaks.isEnabledName(".hidden.dylib"))
    }

    func testRemovalDoesNotTouchOtherPackagesOrSource() throws {
        let source = try frameworks()
        try MirsaContainerTweaks.publish(frameworks: source, name: "First", root: root)
        try MirsaContainerTweaks.publish(frameworks: frameworks("Second"), name: "Second", root: root)
        let item = try XCTUnwrap(MirsaContainerTweaks.items(at: root).first)
        try MirsaContainerTweaks.remove(item, root: root)
        XCTAssertEqual(try MirsaContainerTweaks.items(at: root).count, 1)
        XCTAssertTrue(fm.fileExists(atPath: source.appendingPathComponent("Tweak.dylib").path))
        XCTAssertThrowsError(try MirsaContainerTweaks.remove(item, root: root))
    }

    func testOversizedMetadataRejected() throws {
        try MirsaContainerTweaks.publish(frameworks: frameworks(), name: "Example", root: root)
        let item = try XCTUnwrap(MirsaContainerTweaks.items(at: root).first)
        let metadata = root.appendingPathComponent(item.id.uuidString).appendingPathComponent("metadata.json")
        try Data(repeating: 32, count: 4097).write(to: metadata)
        XCTAssertNotNil(try MirsaContainerTweaks.items(at: root).first?.issue)
        try MirsaContainerTweaks.remove(item, root: root)
        XCTAssertEqual(try MirsaContainerTweaks.items(at: root), [])
    }
}
