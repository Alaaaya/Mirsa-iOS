import XCTest
import CryptoKit
@testable import Mirsa

final class MirsaTokenHandoffWireTests: XCTestCase {
    let identity = MirsaTokenHandoffWire.Identity(bundleID: "com.alaa.mirsa", teamID: "ABCDEFGHIJ",
        applicationIdentifier: "ABCDEFGHIJ.com.alaa.mirsa", keychainGroup: "ABCDEFGHIJ.com.alaa.mirsa")

    // Producer's PUBLIC SYNTHETIC vector copied verbatim, not recomputed by the consumer.
    let requestJSON = #"{"application_identifier":"ABCDEFGHIJ.com.alaa.mirsa","bootstrap_id":"1212121212121212121212121212121212121212121212121212121212121212","bundle_id":"com.alaa.mirsa","created_at":1000,"device_id_sha256":"f0a2fb80ac0699075fb6c7b0ee2bcc204a1d909ee3149571216ec9cc1d4b9f8e","expires_at":1600,"keychain_group":"ABCDEFGHIJ.com.alaa.mirsa","recipient_public_key":"j0DFrbaPJWJK5bIU6nZ6bslNgp09e14a0bpvPiE4KF8=","request_id":"3434343434343434343434343434343434343434343434343434343434343434","team_id":"ABCDEFGHIJ","v":3}"#
    let inboxJSON = #"{"ciphertext":"Wi+HTGY5whbIxcGaXnEQ0NYBe0UfFJafcIYlDjXGR9Thy6ymIhlmpxYhXA==","nonce":"AAECAwQFBgcICQoL","request_id":"3434343434343434343434343434343434343434343434343434343434343434","sender_public_key":"NYBy1jZYgNGu6jKa35EhODhR7SGijjt16WXQ0s0WYlQ=","tag":"lfkinJrx5MN+GFfg2423Og==","v":3}"#
    var request: MirsaTokenHandoffWire.Request { .init(json: Data(requestJSON.utf8)) }
    var privateKey: Data { Data(0..<32) }
    func open(_ inbox: Data? = nil, request: MirsaTokenHandoffWire.Request? = nil, now: UInt64 = 1100) throws -> MirsaTokenHandoffWire.Opened {
        try MirsaTokenHandoffWire.open(inbox: inbox ?? Data(inboxJSON.utf8), request: request ?? self.request,
            recipientKey: privateKey, identity: identity, now: now)
    }
    func testProducerVectorDecryptAndFullTranscript() throws {
        let result = try open()
        XCTAssertEqual(String(data: result.plaintext, encoding: .utf8), #"{"synthetic":"cross-language fixture only"}"#)
        XCTAssertEqual(result.fingerprint, "9b90dd625ce919e5b6f26baa8aa5a146c33b6708e3186f3f0969b44bb4152f74")
        XCTAssertEqual(result.expiresAt, 1600)
    }
    func testTamperedEveryAuthenticatedEnvelopeFieldRejected() throws {
        for key in ["nonce", "ciphertext", "tag", "sender_public_key"] {
            var o = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(inboxJSON.utf8)) as? [String: Any])
            var d = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(o[key] as? String)))
            d[0] ^= 1; o[key] = d.base64EncodedString()
            XCTAssertThrowsError(try open(MirsaTokenHandoffWire.canonicalData(o)), key)
        }
    }
    func testEveryBoundRequestFieldChangesAuthentication() throws {
        for key in ["bootstrap_id", "device_id_sha256", "request_id"] {
            var o = try request.object; o[key] = String(repeating: "a", count: 64)
            XCTAssertThrowsError(try open(request: .init(json: MirsaTokenHandoffWire.canonicalData(o))), key)
        }
        for key in ["bundle_id", "team_id", "application_identifier", "keychain_group"] {
            var o = try request.object; o[key] = "FOREIGN"
            XCTAssertThrowsError(try open(request: .init(json: MirsaTokenHandoffWire.canonicalData(o))), key)
        }
    }
    func testExpiryFutureClockAndTTL() throws {
        XCTAssertThrowsError(try open(now: 1600))
        XCTAssertThrowsError(try open(now: 969))
        XCTAssertNoThrow(try request.validate(identity: identity, now: 970))
        var o = try request.object; o["expires_at"] = 1601
        XCTAssertThrowsError(try MirsaTokenHandoffWire.Request(json: MirsaTokenHandoffWire.canonicalData(o)).validate(identity: identity, now: 1100))
    }
    func testCanonicalRejectsDuplicatesBooleansFloatUnknownAndTrailingLF() throws {
        for bad in [requestJSON + "\n", requestJSON.replacingOccurrences(of: "\"v\":3", with: "\"v\":3,\"v\":3"),
                    requestJSON.replacingOccurrences(of: "\"v\":3", with: "\"v\":true"),
                    requestJSON.replacingOccurrences(of: "\"v\":3", with: "\"v\":3.0")] {
            XCTAssertThrowsError(try MirsaTokenHandoffWire.Request(json: Data(bad.utf8)).validate(identity: identity, now: 1100))
        }
        var o = try request.object; o["password"] = "forbidden"
        XCTAssertThrowsError(try MirsaTokenHandoffWire.Request(json: MirsaTokenHandoffWire.canonicalData(o)).validate(identity: identity, now: 1100))
    }
    func testBase64NoncanonicalAndZeroSenderRejected() throws {
        var o = try MirsaTokenHandoffWire.canonicalObject(Data(inboxJSON.utf8), limit: 524288)
        o["sender_public_key"] = Data(repeating: 0, count: 32).base64EncodedString()
        XCTAssertThrowsError(try open(MirsaTokenHandoffWire.canonicalData(o)))
        o["sender_public_key"] = "NYBy1jZYgNGu6jKa35EhODhR7SGijjt16WXQ0s0WYlQ"
        XCTAssertThrowsError(try open(MirsaTokenHandoffWire.canonicalData(o)))
    }
    func testOversizeAndWrongPrivateKeyRejected() throws {
        XCTAssertThrowsError(try open(Data(repeating: 32, count: 524289)))
        XCTAssertThrowsError(try MirsaTokenHandoffWire.open(inbox: Data(inboxJSON.utf8), request: request,
            recipientKey: Data(repeating: 1, count: 32), identity: identity, now: 1100))
    }
}

@MainActor
final class MirsaTokenHandoffReceiverTests: XCTestCase {
    final class Store: MirsaTokenHandoffStateStore {
        var state = MirsaTokenHandoffState(); var failSave = false; var saves = 0; var onSave: (() -> Void)?
        func load() throws -> MirsaTokenHandoffState { state }
        func save(_ value: MirsaTokenHandoffState) throws {
            if failSave { throw MirsaTokenHandoffWire.Failure.storage }; saves += 1; state = value; onSave?()
        }
    }
    final class Files: MirsaTokenHandoffFileStore {
        var items: [String: Data] = [:]
        func read(_ name: String, limit: Int) throws -> Data? {
            guard let data = items[name] else { return nil }
            guard data.count <= limit else { throw MirsaTokenHandoffWire.Failure.invalid }; return data
        }
        func writeRequest(_ data: Data) throws { items["request.json"] = data }
        func removeInbox(ifUnchanged expected: Data) throws { if items["inbox.json"] == expected { items["inbox.json"] = nil } }
    }
    final class Bridge: MirsaTokenHandoffBridge {
        var commits = 0; var discards = 0; var validated = 0; var failCommit = false
        var onValidate: (() -> Void)?
        var delayed = false; var failValidation = false
        var validationStarted: CheckedContinuation<Void, Never>?
        var validationGate: CheckedContinuation<Void, Never>?
        func waitForValidation() async {
            if validationGate != nil { return }
            await withCheckedContinuation { validationStarted = $0 }
        }
        func releaseValidation() { validationGate?.resume(); validationGate = nil }
        var account: [String: Any] { ["team_id": "ABCDEFGHIJ", "session_validated": true, "certificate_loaded": false, "email_verified": false] }
        var operations: UInt64 = 0
        var receivedLease: UInt64?
        func beginAccountOperation() throws -> UInt64 { operations += 1; return operations }
        func validateDeveloperSession(_ stateJSON: String, activationLease: UInt64) async throws -> [String: Any] {
            receivedLease = activationLease
            validated += 1; onValidate?()
            if delayed {
                await withCheckedContinuation { gate in
                    validationGate = gate
                    validationStarted?.resume(); validationStarted = nil
                }
            }
            if failValidation { throw MirsaTokenHandoffWire.Failure.unavailable }
            return ["validation_handle": "opaque-test-handle", "token_expiry": 0, "account": account]
        }
        func commitDeveloperSession(_ handle: String) throws -> [String: Any] {
            if failCommit { throw MirsaTokenHandoffWire.Failure.expired }; commits += 1; return account
        }
        func discardDeveloperSession(_ handle: String) { discards += 1 }
    }
    let identity = MirsaTokenHandoffWire.Identity(bundleID: "com.alaa.mirsa", teamID: "ABCDEFGHIJ",
        applicationIdentifier: "ABCDEFGHIJ.com.alaa.mirsa", keychainGroup: "ABCDEFGHIJ.com.alaa.mirsa")
    var store: Store!; var files: Files!; var bridge: Bridge!; var receiver: MirsaTokenHandoff!
    var now: UInt64 = 1100; var active = true; var published = 0
    var lease = UUID(); var leaseValid = true; var allowLease = true
    override func setUp() async throws {
        store = Store(); files = Files(); bridge = Bridge()
        receiver = MirsaTokenHandoff(identity: { self.identity }, store: { _ in self.store }, files: { _ in self.files },
            protectedData: { true }, sessionActive: { self.bridge.commits > 0 }, publish: { _, _ in self.published += 1 },
            acquireLease: { _ in self.allowLease ? self.lease : nil },
            ownsLease: { self.leaseValid && $0 == self.lease }, foreground: { self.active }, clock: { self.now })
        receiver.bridge = bridge
        let base = MirsaTokenHandoffWireTests()
        let request = base.request
        store.state.pending = .init(request: request, recipientKey: base.privateKey)
        let payload: [String: Any] = ["schema_version": 1, "email": "hint@example.invalid", "adsid": "123", "xcode_auth_token": "synthetic",
            "token_duration": 3600, "token_expiry": 0, "team_id": identity.teamID,
            "anisette_url": "https://ani.sidestore.io", "anisette_state": Data("synthetic-validated-by-mock-only".utf8).base64EncodedString()]
        let plaintext = try MirsaTokenHandoffWire.canonicalData(payload)
        let sender = Curve25519.KeyAgreement.PrivateKey()
        let senderPublic = sender.publicKey.rawRepresentation.base64EncodedString()
        let aad = try MirsaTokenHandoffWire.aad(request, senderPublicKey: senderPublic)
        let shared = try sender.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: Curve25519.KeyAgreement.PrivateKey(rawRepresentation: base.privateKey).publicKey.rawRepresentation))
        var info = Data((MirsaTokenHandoffWire.domain + "/key\0").utf8); info.append(contentsOf: SHA256.hash(data: aad))
        let key = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(repeating: 0x34, count: 32), sharedInfo: info, outputByteCount: 32)
        let box = try AES.GCM.seal(plaintext, using: key, authenticating: aad)
        files.items["inbox.json"] = try MirsaTokenHandoffWire.canonicalData(["v": 3, "request_id": try request.field("request_id"),
            "sender_public_key": senderPublic, "nonce": box.nonce.withUnsafeBytes { Data($0).base64EncodedString() },
            "ciphertext": box.ciphertext.base64EncodedString(), "tag": box.tag.base64EncodedString()])
    }
    func testPreviewNeverCommitsOrPublishes() async {
        await receiver.foregrounded()
        XCTAssertNotNil(receiver.fingerprint); XCTAssertEqual(bridge.validated, 1)
        XCTAssertEqual(bridge.receivedLease, 1); XCTAssertEqual(bridge.operations, 1)
        XCTAssertEqual(bridge.commits, 0); XCTAssertEqual(published, 0); XCTAssertNil(store.state.active)
    }
    func testCheckedPersistenceBeforeCommitAndNoReplay() async {
        await receiver.foregrounded(); receiver.approveExactTranscript()
        XCTAssertEqual(bridge.commits, 1); XCTAssertEqual(published, 1)
        XCTAssertNil(store.state.pending); XCTAssertNotNil(store.state.lastConsumedID)
        XCTAssertEqual(store.state.active?.tokenExpiry, 0) // NOT the request's 1600 expiry.
        receiver.approveExactTranscript(); XCTAssertEqual(bridge.commits, 1)
    }
    func testKeychainFailureDiscardsWithoutCommitOrPublication() async {
        await receiver.foregrounded(); let original = store.state; store.failSave = true
        receiver.approveExactTranscript()
        XCTAssertEqual(store.state, original); XCTAssertEqual(bridge.commits, 0); XCTAssertEqual(published, 0); XCTAssertEqual(bridge.discards, 1)
    }
    func testCommitFailureRollsBackCheckedState() async {
        await receiver.foregrounded(); let original = store.state; bridge.failCommit = true
        receiver.approveExactTranscript()
        XCTAssertEqual(store.state, original); XCTAssertEqual(published, 0); XCTAssertEqual(bridge.discards, 1)
    }
    func testExpiryDuringPersistenceRollsBackBeforeCommit() async {
        await receiver.foregrounded(); let original = store.state
        store.onSave = { self.now = 1600 }
        receiver.approveExactTranscript()
        XCTAssertEqual(store.state, original); XCTAssertEqual(bridge.commits, 0)
        XCTAssertEqual(published, 0); XCTAssertEqual(bridge.discards, 1)
    }
    func testInboxChangedDuringValidationNeverShowsApproval() async {
        bridge.onValidate = { self.files.items["inbox.json"] = Data("changed".utf8) }
        await receiver.foregrounded()
        XCTAssertNil(receiver.fingerprint); XCTAssertEqual(bridge.discards, 1)
    }
    func testExpiryAtApprovalAndBackgroundRequireNewComparison() async {
        await receiver.foregrounded(); now = 1600; receiver.approveExactTranscript()
        XCTAssertEqual(bridge.commits, 0); XCTAssertNil(receiver.fingerprint)
    }
    func testSceneChangeWhileValidatingCannotPublishApproval() async {
        bridge.onValidate = { self.receiver.backgrounded() }
        await receiver.foregrounded()
        XCTAssertNil(receiver.fingerprint); XCTAssertEqual(bridge.discards, 1); XCTAssertEqual(published, 0)
    }
    func testChangedInboxInvalidatesComparison() async {
        await receiver.foregrounded(); files.items["inbox.json"] = Data("changed".utf8)
        receiver.approveExactTranscript(); XCTAssertEqual(bridge.commits, 0); XCTAssertEqual(published, 0)
    }
    func testRejectPreservesExistingActiveAndRemovesRecipientKey() async {
        store.state.active = .init(stateJSON: Data("old-state".utf8), tokenExpiry: 9000, identity: identity)
        await receiver.foregrounded(); receiver.reject()
        XCTAssertNil(store.state.pending); XCTAssertEqual(store.state.active?.stateJSON, Data("old-state".utf8))
        XCTAssertEqual(bridge.commits, 0)
    }
    func testNewManualLoginDuringValidationDiscardsCandidate() async {
        bridge.onValidate = { self.leaseValid = false }
        await receiver.foregrounded()
        XCTAssertNil(receiver.fingerprint); XCTAssertEqual(bridge.commits, 0)
        XCTAssertEqual(bridge.discards, 1); XCTAssertEqual(published, 0)
    }
    func testNewManualLoginAfterPreviewPreventsPersistenceAndCommit() async {
        await receiver.foregrounded(); let original = store.state
        leaseValid = false; receiver.approveExactTranscript()
        XCTAssertEqual(store.state, original); XCTAssertEqual(bridge.commits, 0)
        XCTAssertEqual(published, 0)
    }
    func testNewManualLoginDuringPersistenceRollsBackBeforeCommit() async {
        await receiver.foregrounded(); let original = store.state
        store.onSave = { self.leaseValid = false }
        receiver.approveExactTranscript()
        XCTAssertEqual(store.state, original); XCTAssertEqual(bridge.commits, 0)
        XCTAssertEqual(published, 0)
    }
    func testExistingManualAccountRefusesTokenValidation() async {
        allowLease = false; await receiver.foregrounded()
        XCTAssertEqual(bridge.validated, 0); XCTAssertEqual(bridge.commits, 0)
        XCTAssertEqual(published, 0)
    }
    private func ownRestoreJSON(expiry: UInt64 = 9000, adsid: String = "123") throws -> String {
        let o: [String: Any] = ["schema_version": 1, "email": "hint@example.invalid", "adsid": adsid,
            "xcode_auth_token": "synthetic-own-session", "token_duration": 3600, "token_expiry": expiry,
            "team_id": identity.teamID, "anisette_url": "https://ani.sidestore.io",
            "anisette_state": Data("synthetic-ADI-no-real-secrets".utf8).base64EncodedString()]
        return String(data: try MirsaTokenHandoffWire.canonicalData(o), encoding: .utf8)!
    }
    func testBackgroundRestoresApprovedSessionWhileLockedWithoutTransferUI() async throws {
        try receiver.persistOwnDeveloperSession(ownRestoreJSON())
        let original = store.state
        let fresh = MirsaTokenHandoff(identity: { self.identity }, store: { _ in self.store }, files: { _ in self.files },
            protectedData: { false }, sessionActive: { self.bridge.commits > 0 },
            publish: { _, _ in self.published += 1 }, acquireLease: { _ in self.lease },
            ownsLease: { self.leaseValid && $0 == self.lease }, foreground: { false }, clock: { self.now })
        fresh.bridge = bridge
        let restored = await fresh.restoreForBackgroundRenewal()
        XCTAssertTrue(restored)
        XCTAssertEqual(bridge.validated, 1); XCTAssertEqual(bridge.commits, 1)
        XCTAssertEqual(store.state, original); XCTAssertFalse(fresh.showing)
    }

    func testBackgroundDoesNotAcceptPendingTransfer() async {
        let restored = await receiver.restoreForBackgroundRenewal()
        XCTAssertFalse(restored); XCTAssertEqual(bridge.validated, 0)
        XCTAssertEqual(bridge.commits, 0); XCTAssertFalse(receiver.showing)
    }

    func testBackgroundPreservesLeaseAndRemoteValidationChecks() async throws {
        try receiver.persistOwnDeveloperSession(ownRestoreJSON())
        let original = store.state
        bridge.onValidate = { self.leaseValid = false }
        let restored = await receiver.restoreForBackgroundRenewal()
        XCTAssertFalse(restored); XCTAssertEqual(bridge.commits, 0)
        XCTAssertEqual(bridge.discards, 1); XCTAssertEqual(store.state, original)
    }

    func testBackgroundRejectsExpiredTokenWithoutPortalOrCommit() async throws {
        try receiver.persistOwnDeveloperSession(ownRestoreJSON(expiry: 1200))
        now = 1201
        let original = store.state
        let restored = await receiver.restoreForBackgroundRenewal()
        XCTAssertFalse(restored); XCTAssertEqual(bridge.validated, 0)
        XCTAssertEqual(bridge.commits, 0); XCTAssertEqual(store.state, original)
    }

    func testOpaqueADSIDShapeAndPersistencePreserveExactBytes() throws {
        for adsid in ["12345", "0123", "000191-10-12345678-1234-1234-1234-123456789abc",
                      "AbC-09", String(repeating: "a", count: 128)] {
            let json = try ownRestoreJSON(adsid: adsid)
            try MirsaTokenHandoff.checkTokenShape(Data(json.utf8), expectedTeam: identity.teamID)
            try receiver.persistOwnDeveloperSession(json)
            XCTAssertEqual(store.state.active?.stateJSON, Data(json.utf8))
            let saved = try JSONSerialization.jsonObject(with: XCTUnwrap(store.state.active?.stateJSON)) as! [String: Any]
            XCTAssertEqual(saved["adsid"] as? String, adsid)
        }
    }
    func testOpaqueADSIDInvalidValuesNeverOverwritePersistedState() throws {
        try receiver.persistOwnDeveloperSession(ownRestoreJSON(adsid: "0123"))
        let original = store.state
        for adsid in ["", " ", " 123", "123 ", "12\t3", "12\r\nX-Test: yes", "12\0",
                      "12/3", "12_3", "é", "１２３", String(repeating: "a", count: 129)] {
            let json = try ownRestoreJSON(adsid: adsid)
            XCTAssertThrowsError(try MirsaTokenHandoff.checkTokenShape(Data(json.utf8), expectedTeam: identity.teamID))
            XCTAssertThrowsError(try receiver.persistOwnDeveloperSession(json))
            XCTAssertEqual(store.state, original)
        }
    }
    func testOwnLoginPersistsTokenAndADIInCheckedSameIdentityEnvelope() throws {
        let json = try ownRestoreJSON()
        try receiver.persistOwnDeveloperSession(json)
        XCTAssertEqual(store.state.active?.stateJSON, Data(json.utf8))
        XCTAssertEqual(store.state.active?.identity, identity)
        XCTAssertEqual(store.state.active?.tokenExpiry, 9000)
        XCTAssertNil(store.state.pending); XCTAssertEqual(bridge.validated, 0)
        XCTAssertEqual(bridge.commits, 0); XCTAssertEqual(published, 0)
    }
    func testOwnLoginSnapshotRestoresOnNewReceiverWithoutPasswordOrNewIdentity() async throws {
        try receiver.persistOwnDeveloperSession(ownRestoreJSON(expiry: 0, adsid: "000191-10-12345678-1234-1234-1234-123456789abc"))
        let original = store.state
        // Fresh receiver models process-local receiver/session reset. Only fake checked storage survives.
        let fresh = MirsaTokenHandoff(identity: { self.identity }, store: { _ in self.store }, files: { _ in self.files },
            protectedData: { true }, sessionActive: { self.bridge.commits > 0 },
            publish: { _, _ in self.published += 1 },
            acquireLease: { _ in self.lease }, ownsLease: { self.leaseValid && $0 == self.lease },
            foreground: { true }, clock: { self.now })
        fresh.bridge = bridge
        await fresh.foregrounded()
        XCTAssertEqual(bridge.validated, 1); XCTAssertEqual(bridge.commits, 1)
        XCTAssertEqual(published, 1); XCTAssertEqual(store.state, original)
        XCTAssertEqual(store.state.active?.identity.keychainGroup, identity.keychainGroup)
        XCTAssertEqual(store.state.active?.tokenExpiry, 0)
    }
    func testOwnPersistenceFailurePreservesPriorEnvelope() throws {
        store.state.active = .init(stateJSON: Data("old".utf8), tokenExpiry: 9000, identity: identity)
        let original = store.state; store.failSave = true
        XCTAssertThrowsError(try receiver.persistOwnDeveloperSession(ownRestoreJSON()))
        XCTAssertEqual(store.state, original)
    }
    func testOwnPersistenceRejectsExpiredAndPasswordPayloads() throws {
        let original = store.state
        XCTAssertThrowsError(try receiver.persistOwnDeveloperSession(ownRestoreJSON(expiry: 1000)))
        XCTAssertThrowsError(try receiver.persistOwnDeveloperSession("{\"password\":\"forbidden\"}"))
        XCTAssertEqual(store.state, original)
    }
    func testRuntimeWildcardCoverageRejectsForeignAndMalformedGrants() {
        let app = identity.applicationIdentifier, team = identity.teamID
        XCTAssertTrue(MirsaTokenHandoff.keychainGroupsCover([app], appID: app, team: team))
        XCTAssertTrue(MirsaTokenHandoff.keychainGroupsCover([team + ".*"], appID: app, team: team))
        for group in ["FOREIGN.*", "*", ".*", team + "..*", team + ".nested.*", team + ".**", team + ".*.extra"] {
            XCTAssertFalse(MirsaTokenHandoff.keychainGroupsCover([group], appID: app, team: team), group)
        }
        XCTAssertFalse(MirsaTokenHandoff.keychainGroupsCover([team + ".*"], appID: "FOREIGN.com.example.app", team: team))
    }
    func testWildcardSessionRestoreKeepsConcreteIdentityAcrossReceiverRelaunch() async throws {
        // Adapter-level proof only. Real wildcard entitlement acceptance still requires an iOS signed run.
        var queriedGroups: [String] = []
        func makeReceiver(_ grants: [String]) -> MirsaTokenHandoff {
            MirsaTokenHandoff(identity: {
                guard MirsaTokenHandoff.keychainGroupsCover(grants, appID: self.identity.applicationIdentifier,
                    team: self.identity.teamID) else { throw MirsaTokenHandoffWire.Failure.identity }
                return self.identity
            }, store: { group in queriedGroups.append(group); return self.store },
                files: { _ in self.files }, protectedData: { true }, sessionActive: { self.bridge.commits > 0 },
                publish: { _, _ in self.published += 1 }, acquireLease: { _ in self.lease },
                ownsLease: { self.leaseValid && $0 == self.lease }, foreground: { true }, clock: { self.now })
        }
        let first = makeReceiver([identity.teamID + ".*"]); first.bridge = bridge
        try first.persistOwnDeveloperSession(ownRestoreJSON(expiry: 0))
        let original = store.state
        let fresh = makeReceiver([identity.applicationIdentifier]); fresh.bridge = bridge
        await fresh.foregrounded()
        XCTAssertEqual(bridge.validated, 1); XCTAssertEqual(bridge.commits, 1)
        XCTAssertEqual(published, 1); XCTAssertEqual(store.state, original)
        XCTAssertFalse(queriedGroups.isEmpty)
        XCTAssertTrue(queriedGroups.allSatisfy { $0 == identity.applicationIdentifier })
        XCTAssertEqual(store.state.active?.identity, identity)
    }
    /// The actor reaches the shared task's await before this helper returns.
    private func startRestoreJoiner() async -> Task<Bool, Never> {
        var task: Task<Bool, Never>!
        await withCheckedContinuation { (started: CheckedContinuation<Void, Never>) in
            task = Task { @MainActor in
                started.resume()
                return await self.receiver.restoreForEnsureSession()
            }
        }
        return task
    }
    func testDelayedForegroundRefreshAndRenewShareValidationAndLease() async throws {
        try receiver.persistOwnDeveloperSession(ownRestoreJSON())
        bridge.delayed = true
        let launch = Task { @MainActor in await self.receiver.foregrounded() }
        await bridge.waitForValidation()
        let refresh = await startRestoreJoiner()
        let userRenew = await startRestoreJoiner()
        XCTAssertEqual(bridge.validated, 1); XCTAssertEqual(bridge.operations, 1)
        bridge.releaseValidation()
        await launch.value
        let refreshOK = await refresh.value, renewOK = await userRenew.value
        XCTAssertTrue(refreshOK); XCTAssertTrue(renewOK)
        XCTAssertEqual(bridge.commits, 1); XCTAssertEqual(published, 1)
        XCTAssertFalse(receiver.working)
        let later = await receiver.restoreForEnsureSession()
        XCTAssertTrue(later); XCTAssertEqual(bridge.operations, 1)
    }
    func testExplicitSignInOrSignOutInvalidatesAllDelayedWaiters() async throws {
        for signOut in [false, true] {
            try await setUp()
            try receiver.persistOwnDeveloperSession(ownRestoreJSON())
            bridge.delayed = true
            let launch = Task { @MainActor in await self.receiver.foregrounded() }
            await bridge.waitForValidation()
            let refresh = await startRestoreJoiner()
            // The actual AppsStore signIn/signOut paths call backgrounded and replace generation.
            receiver.backgrounded(); leaseValid = false
            _ = try bridge.beginAccountOperation()
            if signOut { try receiver.clearImportedSession() }
            bridge.releaseValidation()
            await launch.value
            let result = await refresh.value
            XCTAssertFalse(result); XCTAssertEqual(bridge.commits, 0)
            XCTAssertEqual(published, 0); XCTAssertEqual(bridge.discards, 1)
            XCTAssertFalse(receiver.working)
        }
    }
    func testFailedValidationReleasesTaskAndAllowsFreshRetry() async throws {
        try receiver.persistOwnDeveloperSession(ownRestoreJSON())
        bridge.failValidation = true
        let failed = await receiver.restoreForEnsureSession()
        XCTAssertFalse(failed); XCTAssertFalse(receiver.working)
        XCTAssertNotNil(receiver.restoreError)
        bridge.failValidation = false
        let retried = await receiver.restoreForEnsureSession()
        XCTAssertTrue(retried); XCTAssertNil(receiver.restoreError)
        XCTAssertEqual(bridge.validated, 2); XCTAssertEqual(bridge.operations, 2)
    }
    func testExpiryDuringDelayedRestoreCannotCommit() async throws {
        try receiver.persistOwnDeveloperSession(ownRestoreJSON(expiry: 1200))
        bridge.delayed = true
        let refresh = Task { @MainActor in await self.receiver.restoreForEnsureSession() }
        await bridge.waitForValidation()
        now = 1200; bridge.releaseValidation()
        let result = await refresh.value
        XCTAssertFalse(result); XCTAssertEqual(bridge.commits, 0)
        XCTAssertEqual(bridge.discards, 1); XCTAssertFalse(receiver.working)
    }
    func testCancelledWaiterDoesNotCancelSharedForegroundRestore() async throws {
        try receiver.persistOwnDeveloperSession(ownRestoreJSON())
        bridge.delayed = true
        let launch = Task { @MainActor in await self.receiver.foregrounded() }
        await bridge.waitForValidation()
        let cancelled = await startRestoreJoiner()
        let renewal = await startRestoreJoiner()
        cancelled.cancel(); bridge.releaseValidation()
        await launch.value
        let cancelledResult = await cancelled.value, renewalResult = await renewal.value
        XCTAssertFalse(cancelledResult); XCTAssertTrue(renewalResult)
        XCTAssertEqual(bridge.validated, 1); XCTAssertEqual(bridge.commits, 1)
    }
    func testBackgroundInvalidatesDelayedRestoreAndForegroundCanRetry() async throws {
        try receiver.persistOwnDeveloperSession(ownRestoreJSON())
        bridge.delayed = true
        let launch = Task { @MainActor in await self.receiver.foregrounded() }
        await bridge.waitForValidation()
        active = false; receiver.backgrounded()
        bridge.releaseValidation(); await launch.value
        XCTAssertEqual(bridge.commits, 0); XCTAssertFalse(receiver.working)
        active = true; bridge.delayed = false
        let retried = await receiver.restoreForEnsureSession()
        XCTAssertTrue(retried); XCTAssertEqual(bridge.validated, 2)
    }
    func testPendingTransferIsJoinedWithoutRestoringOrReplacingPreview() async {
        bridge.delayed = true
        let launch = Task { @MainActor in await self.receiver.foregrounded() }
        await bridge.waitForValidation()
        let refresh = await startRestoreJoiner()
        bridge.releaseValidation(); await launch.value
        let result = await refresh.value
        XCTAssertFalse(result); XCTAssertNotNil(receiver.fingerprint)
        XCTAssertEqual(bridge.validated, 1); XCTAssertEqual(bridge.operations, 1)
        XCTAssertEqual(bridge.commits, 0)
        let next = await receiver.restoreForEnsureSession()
        XCTAssertFalse(next); XCTAssertEqual(bridge.validated, 1)
        XCTAssertNotNil(receiver.fingerprint)
    }
    func testOnlyParameterlessExactURLAccepted() {
        for url in ["mirsa://token-handoff?token=secret", "mirsa://token-handoff#secret", "mirsa://x@token-handoff", "mirsa://token-handoff/extra"] {
            XCTAssertFalse(MirsaTokenHandoff.accepts(URL(string: url)!))
        }
        XCTAssertTrue(MirsaTokenHandoff.accepts(URL(string: "mirsa://token-handoff")!))
    }
}
