import Foundation
import XCTest
import ApplePackage
#if canImport(MirsaStoreKit)
@testable import MirsaStoreKit
#else
@testable import Mirsa
#endif

private final class SelectionVault: MirsaStoreVault {
    var records: [String: Data] = [:]
    func read(_ key: String) throws -> Data? { records[key] }
    func write(_ data: Data, key: String) throws { records[key] = data }
    func remove(_ key: String) throws { records.removeValue(forKey: key) }
}

private func selectionOwner() -> Account {
    Account(email: "selection@example.invalid", password: "", appleId: "91", store: "143443",
            firstName: "Selection", lastName: "", passwordToken: "selection-token",
            directoryServicesIdentifier: "91", cookie: [])
}

private final class SelectionAuth: MirsaStoreAuthentication {
    var requiresCode = false
    func authenticate(email: String, password: String, code: String) async throws -> Account {
        if requiresCode && code.isEmpty { throw AuthenticationError.verificationCodeRequired }
        return selectionOwner()
    }
}

private final class SelectionEngine: MirsaStoreEngine {
    let auth = SelectionAuth()
    var commerceCalls = 0
    var manifestFailure: Error?
    var beforeManifestFailure: (() async -> Void)?
    private var fixture: Software {
        Software(id: 42, bundleID: "com.example.selection", name: "Selection", version: "1",
                 price: 0, artistName: "", sellerName: "", description: "", averageUserRating: 0,
                 userRatingCount: 0, artworkUrl: "", screenshotUrls: [], minimumOsVersion: "18",
                 releaseDate: "", primaryGenreName: "")
    }
    func configure(guid: String) {}
    func authentication() async throws -> any MirsaStoreAuthentication { auth }
    func search(term: String, country: String, limit: Int) async throws -> [Software] { [] }
    func lookup(bundleID: String, country: String) async throws -> Software {
        commerceCalls += 1
        return fixture
    }
    func acquire(account: inout Account, app: Software) async throws { commerceCalls += 1 }
    func manifest(account: inout Account, app: Software, version: String?) async throws -> DownloadOutput {
        commerceCalls += 1
        await beforeManifestFailure?()
        throw manifestFailure ?? MirsaStoreError.serviceUnavailable
    }
    func versions(account: inout Account, app: Software) async throws -> [String] {
        commerceCalls += 1
        return []
    }
}

private final class SelectionPackages: MirsaStorePackages {
    func cancel() {}
    func fetch(output: DownloadOutput, bundleID: String) async throws -> URL {
        throw MirsaStoreError.serviceUnavailable
    }
}

private actor SelectionGate {
    private var waiter: CheckedContinuation<Bool, Never>?
    private(set) var entered = false
    func wait() async -> Bool {
        entered = true
        return await withCheckedContinuation { waiter = $0 }
    }
    func release() { waiter?.resume(returning: true); waiter = nil }
}

final class StoreActiveSelectionTests: XCTestCase {
    private func registry(_ vault: SelectionVault, ids: [String], selected: String?) throws {
        var value: [String: Any] = ["ids": ids]
        if let selected { value["selected"] = selected }
        try vault.write(try JSONSerialization.data(withJSONObject: value), key: "native.accounts.registry")
    }
    private func saved(_ vault: SelectionVault, id: String, engine: SelectionEngine = SelectionEngine()) throws -> MirsaStoreClient {
        let scoped = MirsaStoreAccountVault(base: vault, id: id)
        try scoped.write(try JSONEncoder().encode(selectionOwner()), key: "account")
        return MirsaStoreClient(vault: scoped, engine: engine, packages: SelectionPackages())
    }
    func testMissingSessionClearsLegacySelectionAndPersistsNil() async throws {
        let vault = SelectionVault()
        let local = MirsaStoreClient(vault: SelectionVault(), engine: SelectionEngine(), packages: SelectionPackages())
        let wrapper = MirsaStoreOnDeviceClient(local: local, gate: { true }, vault: vault)
        let selected = try await wrapper.selectedAccountID()
        let account = try await wrapper.currentAccount()
        XCTAssertNil(selected)
        XCTAssertNil(account)
        let stored = try XCTUnwrap(vault.records["native.accounts.registry"])
        let value = try XCTUnwrap(JSONSerialization.jsonObject(with: stored) as? [String: Any])
        XCTAssertNil(value["selected"])
    }
    func testInvalidSessionDoesNotActivateAnotherSavedAccount() async throws {
        let vault = SelectionVault(), secondID = UUID().uuidString
        try registry(vault, ids: ["legacy", secondID], selected: "legacy")
        try MirsaStoreAccountVault(base: vault, id: "legacy").write(Data("invalid".utf8), key: "account")
        let second = try saved(vault, id: secondID)
        let empty = MirsaStoreClient(vault: MirsaStoreAccountVault(base: vault, id: "legacy"),
                                    engine: SelectionEngine(), packages: SelectionPackages())
        let wrapper = MirsaStoreOnDeviceClient(gate: { true }, vault: vault,
                                              factory: { $0 == secondID ? second : empty })
        let before = vault.records["native.accounts.registry"]
        do { _ = try await wrapper.selectedAccountID(); XCTFail("Malformed account accepted") }
        catch is DecodingError {}
        do { _ = try await wrapper.listAccounts(); XCTFail("Malformed account listed") }
        catch is DecodingError {}
        do { try await wrapper.selectAccount(id: "legacy"); XCTFail("Malformed account selected") }
        catch is DecodingError {}
        XCTAssertEqual(vault.records["native.accounts.registry"], before)
        let untouched = try await second.currentAccount()
        XCTAssertNotNil(untouched)
    }
    func testRemovingActiveLeavesSavedAccountUnselectedAcrossRecreation() async throws {
        let vault = SelectionVault(), secondID = UUID().uuidString
        try registry(vault, ids: ["legacy", secondID], selected: "legacy")
        let first = try saved(vault, id: "legacy")
        let second = try saved(vault, id: secondID)
        let wrapper = MirsaStoreOnDeviceClient(gate: { true }, vault: vault,
                                              factory: { $0 == "legacy" ? first : second })
        try await wrapper.removeAccount(id: "legacy")
        let active = try await wrapper.selectedAccountID()
        XCTAssertNil(active)
        let restored = MirsaStoreOnDeviceClient(gate: { true }, vault: vault, factory: { _ in second })
        let restoredID = try await restored.selectedAccountID()
        let accounts = try await restored.listAccounts()
        XCTAssertNil(restoredID)
        XCTAssertEqual(accounts.map(\.id), [secondID])
    }
    func testDanglingRegistrySelectionDoesNotChooseSavedSession() async throws {
        let vault = SelectionVault()
        try registry(vault, ids: ["legacy"], selected: UUID().uuidString)
        let local = try saved(vault, id: "legacy")
        let wrapper = MirsaStoreOnDeviceClient(gate: { true }, vault: vault, factory: { _ in local })
        let active = try await wrapper.selectedAccountID()
        let current = try await wrapper.currentAccount()
        let savedAccounts = try await wrapper.listAccounts()
        XCTAssertNil(active)
        XCTAssertNil(current)
        XCTAssertEqual(savedAccounts.map(\.id), ["legacy"])
    }
    func testPendingSlotDoesNotBecomeActiveAfterRecreation() async throws {
        let vault = SelectionVault()
        let local = MirsaStoreClient(vault: SelectionVault(), engine: SelectionEngine(), packages: SelectionPackages())
        let wrapper = MirsaStoreOnDeviceClient(gate: { true }, vault: vault, factory: { _ in local })
        _ = try await wrapper.beginAddAccount()
        let restored = MirsaStoreOnDeviceClient(gate: { true }, vault: vault, factory: { _ in local })
        let active = try await restored.selectedAccountID()
        let current = try await restored.currentAccount()
        XCTAssertNil(active)
        XCTAssertNil(current)
    }
    func testPendingAccountRemainsInactiveUntilVerificationCompletes() async throws {
        let vault = SelectionVault(), engine = SelectionEngine()
        engine.auth.requiresCode = true
        let local = MirsaStoreClient(vault: SelectionVault(), engine: engine, packages: SelectionPackages())
        let wrapper = MirsaStoreOnDeviceClient(gate: { true }, vault: vault, factory: { _ in local })
        let pendingID = try await wrapper.beginAddAccount()
        let before = try await wrapper.selectedAccountID()
        XCTAssertNil(before)
        let login = try await wrapper.signIn(email: "selection@example.invalid", password: "test-password")
        XCTAssertEqual(login, .verificationRequired)
        let during = try await wrapper.selectedAccountID()
        let account = try await wrapper.currentAccount()
        XCTAssertNil(during)
        XCTAssertNil(account)
        guard case .signedIn = try await wrapper.verify(code: "123456") else { return XCTFail("Expected completed login") }
        let after = try await wrapper.selectedAccountID()
        XCTAssertEqual(after, pendingID)
    }
    func testSwitchDuringGateAbortsCurrentAccountRatherThanReturningStaleAccount() async throws {
        let vault = SelectionVault(), gate = SelectionGate()
        let local = try saved(vault, id: "legacy")
        let wrapper = MirsaStoreOnDeviceClient(local: local, gate: { await gate.wait() }, vault: vault)
        let task = Task { try await wrapper.currentAccount() }
        while !(await gate.entered) { await Task.yield() }
        _ = try await wrapper.beginAddAccount()
        await gate.release()
        do {
            _ = try await task.value
            XCTFail("Stale account returned")
        } catch { XCTAssertEqual(error as? MirsaStoreError, .operationCancelled) }
    }
    func testSwitchAwayAndBackDuringGateStillCancelsOriginalRequest() async throws {
        let vault = SelectionVault(), gate = SelectionGate(), engine = SelectionEngine()
        let local = try saved(vault, id: "legacy", engine: engine)
        let wrapper = MirsaStoreOnDeviceClient(local: local, gate: { await gate.wait() }, vault: vault)
        let app = MirsaStoreApp(id: 42, bundleID: "com.example.selection", name: "Selection",
                                version: "1", price: 0, artworkURL: "")
        let task = Task { try await wrapper.acquireFreeApp(app, expectedAccountID: "legacy") }
        while !(await gate.entered) { await Task.yield() }
        _ = try await wrapper.beginAddAccount()
        try await wrapper.selectAccount(id: "legacy")
        await gate.release()
        do {
            try await task.value
            XCTFail("Old generation acquired a license")
        } catch { XCTAssertEqual(error as? MirsaStoreError, .operationCancelled) }
        XCTAssertEqual(engine.commerceCalls, 0)
    }
    func testDownloadChallengeKeepsOriginalContextWithTwoSavedAccounts() async throws {
        for acquire in [false, true] {
            let vault = SelectionVault(), firstID = UUID().uuidString, secondID = UUID().uuidString
            try registry(vault, ids: [firstID, secondID], selected: firstID)
            let engine = SelectionEngine()
            let first = try saved(vault, id: firstID, engine: engine)
            let second = try saved(vault, id: secondID)
            // Supply a real bounded challenge, then inject its session error at the wrapper boundary.
            engine.auth.requiresCode = true
            let challenge = try await first.signIn(email: "selection@example.invalid", password: "test-password")
            XCTAssertEqual(challenge, .verificationRequired)
            engine.manifestFailure = MirsaStoreSessionError.verificationRequired
            var requestedIDs: [String] = []
            let wrapper = MirsaStoreOnDeviceClient(gate: { true }, vault: vault, factory: {
                requestedIDs.append($0)
                return $0 == firstID ? first : second
            })
            let app = MirsaStoreApp(id: 42, bundleID: "com.example.selection", name: "Selection",
                                    version: "1", price: 0, artworkURL: "")
            do {
                if acquire { _ = try await wrapper.acquireFreeAppAndDownload(app) }
                else { _ = try await wrapper.downloadOwnedApp(app) }
                XCTFail("Expected verification requirement")
            } catch { XCTAssertEqual(error as? MirsaStoreSessionError, .verificationRequired) }
            let active = try await wrapper.selectedAccountID()
            let current = try await wrapper.currentAccount()
            XCTAssertEqual(active, firstID)
            XCTAssertNotNil(current)
            guard case .signedIn = try await wrapper.verify(code: "123456") else {
                return XCTFail("Original challenge lost")
            }
            let restored = try await wrapper.selectedAccountID()
            XCTAssertEqual(restored, firstID)
            XCTAssertEqual(requestedIDs, [firstID])
            let untouched = try await second.currentAccount()
            XCTAssertNotNil(untouched)
        }
    }
    func testExpiredDownloadPreservesSelectionAndOtherSavedAccount() async throws {
        for acquire in [false, true] {
            let vault = SelectionVault(), secondID = UUID().uuidString, engine = SelectionEngine()
            try registry(vault, ids: ["legacy", secondID], selected: "legacy")
            let first = try saved(vault, id: "legacy", engine: engine)
            let second = try saved(vault, id: secondID)
            engine.manifestFailure = MirsaStoreSessionError.sessionExpired
            let wrapper = MirsaStoreOnDeviceClient(gate: { true }, vault: vault,
                                                  factory: { $0 == "legacy" ? first : second })
            let app = MirsaStoreApp(id: 42, bundleID: "com.example.selection", name: "Selection",
                                    version: "1", price: 0, artworkURL: "")
            do {
                if acquire { _ = try await wrapper.acquireFreeAppAndDownload(app) }
                else { _ = try await wrapper.downloadOwnedApp(app) }
                XCTFail("Expired session accepted")
            } catch { XCTAssertEqual(error as? MirsaStoreSessionError, .sessionExpired) }
            let active = try await wrapper.selectedAccountID()
            XCTAssertEqual(active, "legacy")
            let recreated = MirsaStoreOnDeviceClient(gate: { true }, vault: vault,
                                                    factory: { $0 == "legacy" ? first : second })
            let persisted = try await recreated.selectedAccountID()
            XCTAssertEqual(persisted, "legacy")
        }
    }
    func testLateDownloadFailureDoesNotClearNewSelection() async throws {
        let vault = SelectionVault(), secondID = UUID().uuidString, engine = SelectionEngine(), pause = SelectionGate()
        try registry(vault, ids: ["legacy", secondID], selected: "legacy")
        let first = try saved(vault, id: "legacy", engine: engine)
        let second = try saved(vault, id: secondID)
        engine.manifestFailure = MirsaStoreSessionError.sessionExpired
        engine.beforeManifestFailure = { _ = await pause.wait() }
        let wrapper = MirsaStoreOnDeviceClient(gate: { true }, vault: vault,
                                              factory: { $0 == "legacy" ? first : second })
        let app = MirsaStoreApp(id: 42, bundleID: "com.example.selection", name: "Selection",
                                version: "1", price: 0, artworkURL: "")
        let task = Task { try await wrapper.downloadOwnedApp(app) }
        while !(await pause.entered) { await Task.yield() }
        try await wrapper.selectAccount(id: secondID)
        await pause.release()
        do {
            _ = try await task.value
            XCTFail("Stale download survived")
        } catch { XCTAssertEqual(error as? MirsaStoreError, .operationCancelled) }
        let active = try await wrapper.selectedAccountID()
        XCTAssertEqual(active, secondID)
    }

    func testRememberedPasswordDefaultsOnAndSignOutDeletesIt() async throws {
        let vault = SelectionVault()
        let local = MirsaStoreClient(vault: vault, engine: SelectionEngine(), packages: SelectionPackages())
        _ = try await local.signIn(email: "selection@example.invalid", password: "offline-secret")
        XCTAssertNotNil(vault.records["reauth"])
        let account = try JSONDecoder().decode(Account.self, from: XCTUnwrap(vault.records["account"]))
        XCTAssertEqual(account.password, "")
        try await local.signOut()
        XCTAssertNil(vault.records["reauth"])
    }
    func testRememberPasswordOffNeverStoresCredential() async throws {
        let vault = SelectionVault()
        let local = MirsaStoreClient(vault: vault, engine: SelectionEngine(), packages: SelectionPackages())
        _ = try await local.signIn(email: "selection@example.invalid", password: "offline-secret", rememberPassword: false)
        XCTAssertNil(vault.records["reauth"])
        let account = try JSONDecoder().decode(Account.self, from: XCTUnwrap(vault.records["account"]))
        XCTAssertEqual(account.password, "")
    }
    func testOptOutImmediatelyDeletesExistingPassword() async throws {
        let vault = SelectionVault()
        let local = MirsaStoreClient(vault: vault, engine: SelectionEngine(), packages: SelectionPackages())
        _ = try await local.signIn(email: "selection@example.invalid", password: "offline-secret")
        XCTAssertNotNil(vault.records["reauth"])
        try await local.setRememberPassword(false)
        XCTAssertNil(vault.records["reauth"])
    }
    func testOptOutDuringVerificationCannotResavePassword() async throws {
        let vault = SelectionVault(), engine = SelectionEngine()
        engine.auth.requiresCode = true
        let local = MirsaStoreClient(vault: vault, engine: engine, packages: SelectionPackages())
        let challenge = try await local.signIn(email: "selection@example.invalid", password: "offline-secret")
        XCTAssertEqual(challenge, .verificationRequired)
        try await local.setRememberPassword(false)
        _ = try await local.verify(code: "123456")
        XCTAssertNil(vault.records["reauth"])
    }
    func testWrapperOptOutDoesNotNeedNetworkAuthorization() async throws {
        let vault = SelectionVault(), registryVault = SelectionVault()
        let local = MirsaStoreClient(vault: vault, engine: SelectionEngine(), packages: SelectionPackages())
        _ = try await local.signIn(email: "selection@example.invalid", password: "offline-secret")
        let wrapper = MirsaStoreOnDeviceClient(local: local, gate: { false }, vault: registryVault)
        try await wrapper.setRememberPassword(false)
        XCTAssertNil(vault.records["reauth"])
    }
    func testWrapperForwardsRememberPasswordOffAcrossVerification() async throws {
        let vault = SelectionVault(), engine = SelectionEngine()
        engine.auth.requiresCode = true
        let local = MirsaStoreClient(vault: vault, engine: engine, packages: SelectionPackages())
        let wrapper = MirsaStoreOnDeviceClient(local: local, gate: { true }, vault: SelectionVault())
        _ = try await wrapper.signIn(email: "selection@example.invalid", password: "offline-secret", rememberPassword: false)
        _ = try await wrapper.verify(code: "123456")
        XCTAssertNil(vault.records["reauth"])
    }

}
