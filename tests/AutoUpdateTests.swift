import XCTest
@testable import Mirsa

final class AutoUpdateTests: XCTestCase {
    private func tmp() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true) }

    func testRecipeAssetsPersistAndDetectTampering() throws {
        let store = AutoUpdateRecipeStore(root: tmp())
        let asset = try store.store(bundleID: "com.x.app", role: "addon", name: "a.dylib", data: Data([1, 2, 3]))
        let r = AutoUpdateRecipe(adamID: "1", storefront: "us", bundleID: "com.x.app", sourceBundleID: "com.x.app", installedBundleID: "com.x.app", displayName: nil, version: "1", certificateSlot: nil, options: Data(), assets: [asset])
        try store.save(r)
        XCTAssertEqual(try store.load(bundleID: "com.x.app"), r)
        try Data([9]).write(to: try store.assetURL(bundleID: "com.x.app", asset))
        XCTAssertThrowsError(try store.validate(r, installedBundleID: "com.x.app", availableSlots: []))
    }

    func testDirectoryDigestIsStableAndContentSensitive() throws {
        let d = tmp(); try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        try Data("a".utf8).write(to: d.appendingPathComponent("f"))
        let h1 = AutoUpdateRecipeStore.treeDigest(d)
        XCTAssertEqual(h1, AutoUpdateRecipeStore.treeDigest(d))
        try Data("b".utf8).write(to: d.appendingPathComponent("f"))
        XCTAssertNotEqual(h1, AutoUpdateRecipeStore.treeDigest(d))
    }

    func testSettingsPerAppOverridesGlobal() {
        var s = AutoUpdateSettings(); s.globalEnabled = true; s.perApp["a"] = false
        XCTAssertFalse(s.enabled("a")); XCTAssertTrue(s.enabled("b"))
        let d = UserDefaults(suiteName: UUID().uuidString)!
        s.save(d); XCTAssertEqual(AutoUpdateSettings.load(d), s)
    }

    func testIdentityLedgerKeepsStoreIdentity() {
        let d = UserDefaults(suiteName: UUID().uuidString)!
        let app = MirsaStoreApp(id: 42, bundleID: "com.x.app", name: "X", version: "1", price: nil, artworkURL: "", requestedCountry: "de")
        AutoUpdateIdentityLedger.record(app: app, country: "DE", d)
        XCTAssertEqual(AutoUpdateIdentityLedger.identity(bundleID: "com.x.app", d)?.storefront, "de")
        XCTAssertEqual(AutoUpdateIdentityLedger.identity(bundleID: "com.x.app", d)?.adamID, 42)
    }
    func testSourceIdentityAndInstalledIdentityRemainDistinct() throws {
        let store = AutoUpdateRecipeStore(root: tmp())
        let r = AutoUpdateRecipe(adamID: "7", storefront: "de", bundleID: "com.renamed",
                                sourceBundleID: "com.original", installedBundleID: "com.renamed.TEAM",
                                displayName: nil, version: "1", certificateSlot: nil, options: Data(), assets: [])
        try store.save(r)
        XCTAssertEqual(try store.load(bundleID: "com.renamed")?.sourceBundleID, "com.original")
        XCTAssertNoThrow(try store.validate(r, installedBundleID: "com.renamed.TEAM", availableSlots: []))
        XCTAssertThrowsError(try store.validate(r, installedBundleID: "com.original", availableSlots: []))
    }

    func testSymlinkTreesAndEscapingRolesAreRejected() throws {
        let root = tmp(), outside = tmp()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data([1]).write(to: outside)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: outside)
        XCTAssertNil(AutoUpdateRecipeStore.treeDigest(root))
        XCTAssertNil(AutoUpdateRecipeStore.treeDigest(root.appendingPathComponent("link")))
        let store = AutoUpdateRecipeStore(root: tmp())
        XCTAssertThrowsError(try store.store(bundleID: "x", role: "../../escape", name: "x", data: Data([1])))
    }

    func testInstallerHandoffIsNotAnActiveRecipe() throws {
        let store = AutoUpdateRecipeStore(root: tmp())
        let r = AutoUpdateRecipe(adamID: "7", storefront: "de", bundleID: "x", sourceBundleID: "original",
                                installedBundleID: "x.TEAM", displayName: nil, version: "2", certificateSlot: "slot",
                                options: Data(), assets: [])
        try store.savePending(.init(recipe: r, requiredArchiveSHA256: "hash", expectedVersion: "2"))
        XCTAssertNil(try store.load(bundleID: "x"))
        XCTAssertEqual(store.pendingIntents().count, 1)
        store.discardPending(bundleID: "x")
        XCTAssertTrue(store.pendingIntents().isEmpty)
    }

}
