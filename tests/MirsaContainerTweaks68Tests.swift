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

    func testDarwinContainerSpellingAndSpacesAreNotTraversal() throws {
        let suffix = "/mobile/Containers/Data/Application/ABC/Library/Application Support/AirCardApps/Container/Data/com.iosdump.Debs.Debs/Tweaks"
        let canonical = "/private/var" + suffix
        XCTAssertEqual(try MirsaContainerTweaks.validationPath(URL(fileURLWithPath: canonical), darwinAliases: true), canonical)
        XCTAssertEqual(try MirsaContainerTweaks.validationPath(URL(fileURLWithPath: "/var" + suffix), darwinAliases: true), canonical)
        XCTAssertEqual(try MirsaContainerTweaks.validationPath(URL(fileURLWithPath: "/variable/test"), darwinAliases: true), "/variable/test")
        #if canImport(Darwin)
        // Real OS alias, not a test-only exception to the no-follow policy.
        try MirsaContainerTweaks.validate(URL(fileURLWithPath: "/private/var"))
        try MirsaContainerTweaks.validate(URL(fileURLWithPath: "/var"))
        #endif
    }

    func testTraversalAndNonFileURLsRejected() throws {
        for path in [base.path + "/../Escape", base.path + "/./Tweaks"] {
            XCTAssertThrowsError(try MirsaContainerTweaks.validate(URL(fileURLWithPath: path)))
        }
        XCTAssertThrowsError(try MirsaContainerTweaks.validate(try XCTUnwrap(URL(string: "https://example.org/Tweaks"))))
    }

    func testCanonicalRootBehindAliasImportsDebsTweakAndRejectsEscape() throws {
        let real = base.appendingPathComponent("Real")
        let alias = base.appendingPathComponent("Alias")
        try fm.createDirectory(at: real, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: alias, withDestinationURL: real)
        let relative = "Library/Application Support/AirCardApps/Container/Data/com.iosdump.Debs.Debs/Tweaks"
        let linkedRoot = alias.appendingPathComponent(relative)
        // Arbitrary symlinks are never trusted, even when their target is local.
        XCTAssertThrowsError(try MirsaContainerTweaks.folder(linkedRoot, create: true))
        let canonicalRoot = real.appendingPathComponent(relative)
        try MirsaContainerTweaks.publish(frameworks: frameworks(), name: "MirsaLiveEdit.dylib", root: canonicalRoot)
        let item = try XCTUnwrap(MirsaContainerTweaks.items(at: canonicalRoot).first)
        XCTAssertEqual(item.name, "MirsaLiveEdit.dylib")
        try MirsaContainerTweaks.setEnabled(true, item: item, root: canonicalRoot)
        try MirsaContainerTweaks.setEnabled(false, item: item, root: canonicalRoot)
        let outside = base.appendingPathComponent("Outside")
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        let package = canonicalRoot.appendingPathComponent(item.id.uuidString)
        let code = package.appendingPathComponent("Frameworks/Tweak.dylib.disabled")
        try fm.removeItem(at: code)
        try fm.createSymbolicLink(at: code, withDestinationURL: outside)
        XCTAssertNotNil(try MirsaContainerTweaks.items(at: canonicalRoot).first?.issue)
        XCTAssertThrowsError(try MirsaContainerTweaks.setEnabled(true, item: item, root: canonicalRoot))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: outside.path), [])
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
