import XCTest
@testable import Mirsa

// MARK: - Test doubles for the server-verified owner admin

final class MirsaAIOrderBox {
    var entries: [String] = []
}

@MainActor
final class MirsaAIFakeServerAPI: MirsaAIServerAPI {
    var baseURL: URL?
    var orderBox: MirsaAIOrderBox?
    var session = MirsaAIServerSession(role: .user, deviceId: "test-device", canAccessAdmin: false, canRunTools: false, connected: true)
    var config = MirsaAIServerConfig(enabled: true, killSwitch: false, relayUrl: "", model: nil, updatedAt: nil, updatedBy: nil)
    var tokens: [MirsaAIServerToken] = []
    var audit: [MirsaAIServerAuditEntry] = []
    var errors: [String: MirsaAIServerError] = [:]
    var calls: [String] = []
    var patches: [[String: Any]] = []
    var revokedIDs: [String] = []
    var disconnectCalls: [String] = []
    var createdAccounts: [String?] = []
    var createdSecrets: [String] = []
    var toolResult = "{\"echo\":{\"a\":1}}"
    private var nextTokenNumber = 0

    private func log(_ name: String) throws {
        calls.append(name)
        orderBox?.entries.append(name)
        if let error = errors[name] { throw error }
    }

    func fetchSession(token: String) async throws -> MirsaAIServerSession {
        try log("fetchSession")
        return session
    }

    func fetchConfig(token: String) async throws -> MirsaAIServerConfig {
        try log("fetchConfig")
        return config
    }

    func updateConfig(token: String, patch: [String: Any]) async throws -> MirsaAIServerConfig {
        try log("updateConfig")
        patches.append(patch)
        if let value = patch["enabled"] as? Bool { config.enabled = value }
        if let value = patch["killSwitch"] as? Bool {
            config.killSwitch = value
            if value { config.enabled = false }
        }
        if let value = patch["relayUrl"] as? String { config.relayUrl = value }
        return config
    }

    func listTokens(token: String) async throws -> [MirsaAIServerToken] {
        try log("listTokens")
        return tokens
    }

    func createToken(token: String, accountId: String?, deviceId: String?, label: String) async throws -> (token: MirsaAIServerToken, secret: String) {
        try log("createToken")
        nextTokenNumber += 1
        let id = "tok_test_\(nextTokenNumber)"
        let secret = "mkai_test_secret_\(nextTokenNumber)_abcdefghijklmnopqrstuvwxyz"
        let meta = MirsaAIServerToken(id: id, accountId: accountId ?? "owner-1", accountEmail: nil,
                                      deviceId: deviceId ?? "test-device", label: label,
                                      createdAt: "2026-12-26T12:00:00Z", lastUsedAt: nil, revokedAt: nil, active: true)
        tokens.insert(meta, at: 0)
        createdAccounts.append(accountId)
        createdSecrets.append(secret)
        return (meta, secret)
    }

    func revokeToken(token: String, id: String) async throws {
        try log("revokeToken")
        revokedIDs.append(id)
        tokens = tokens.map { item in
            var copy = item
            if copy.id == id { copy.active = false; copy.revokedAt = "2026-12-26T12:01:00Z" }
            return copy
        }
    }

    func fetchAudit(token: String, limit: Int) async throws -> [MirsaAIServerAuditEntry] {
        try log("fetchAudit")
        return audit
    }

    func adminPing(token: String, nonce: String) async throws -> MirsaAIServerPingReply {
        try log("adminPing")
        return MirsaAIServerPingReply(pong: true, nonce: nonce, serverTimestamp: "2026-12-26T12:00:00Z",
                                      serverTimeMs: 1_795_000_000_000, service: "mirsa-ai-relay",
                                      version: "1.0.0", role: "owner")
    }

    func executeTool(token: String, tool: String, arguments: [String: Any]) async throws -> String {
        try log("executeTool")
        return toolResult
    }

    func disconnectDevice(token: String, deviceId: String) async throws {
        try log("disconnectDevice")
        disconnectCalls.append(deviceId)
    }
}

final class MirsaAIOwnerFakeBiometric: MirsaAIBiometricAuthenticator {
    var result = true
    var calls = 0
    var reasons: [String] = []
    var orderBox: MirsaAIOrderBox?
    func authenticate(reason: String) async -> Bool {
        calls += 1
        reasons.append(reason)
        orderBox?.entries.append("biometric")
        return result
    }
}

// MARK: - Server-verified owner admin tests

@MainActor
final class MirsaAIOwnerAdminTests: XCTestCase {
    private func suite() -> UserDefaults { UserDefaults(suiteName: "mirsa.ai.owner.tests." + UUID().uuidString)! }

    private func makeController(api: MirsaAIFakeServerAPI = MirsaAIFakeServerAPI(),
                                transport: MirsaAIFakeTransport = MirsaAIFakeTransport(),
                                biometric: MirsaAIOwnerFakeBiometric = MirsaAIOwnerFakeBiometric(),
                                credentials: MirsaAIMemoryDeviceCredentialStore = MirsaAIMemoryDeviceCredentialStore(),
                                defaults: UserDefaults? = nil)
        -> (controller: MirsaAIController, memberStore: MirsaAIMemberStore, defaults: UserDefaults, credentials: MirsaAIMemoryDeviceCredentialStore) {
        let suite = defaults ?? self.suite()
        let store = MirsaAIMemberStore(defaults: suite, secrets: MirsaAIMCPMemorySecretStore())
        let prefs = MirsaAIPreferencesMemory(defaults: suite)
        let controller = MirsaAIController(
            memberStore: store, services: MirsaAIFakeServices(), transport: transport, defaults: suite,
            clock: { Date() }, allowInsecureLoopback: true, approvalTimeout: 5, museTimeout: 5,
            heartbeatInterval: 3600, preferences: prefs, biometric: biometric,
            ocr: MirsaAIFakeOCR(), gemini: MirsaAIFakeGemini(),
            serverAPI: api, deviceCredentials: credentials, deviceIDProvider: { "test-device" }
        )
        return (controller, store, suite, credentials)
    }

    private func ownerSession() -> MirsaAIServerSession {
        MirsaAIServerSession(role: .owner, deviceId: "test-device", canAccessAdmin: true, canRunTools: true, connected: true)
    }

    private func userSession() -> MirsaAIServerSession {
        MirsaAIServerSession(role: .user, deviceId: "test-device", canAccessAdmin: false, canRunTools: false, connected: true)
    }

    /// Puts a credential + valid relay URL in place and makes the fake API answer `session`.
    private func prepareOwner(api: MirsaAIFakeServerAPI, biometric: MirsaAIOwnerFakeBiometric,
                              credentials: MirsaAIMemoryDeviceCredentialStore) async -> (MirsaAIController, MirsaAIMemberStore, UserDefaults) {
        let (controller, store, suite, creds) = makeController(api: api, biometric: biometric, credentials: credentials)
        controller.updateRelayURL("wss://relay.example/v1/mirsa-ai/ws")
        XCTAssertTrue(controller.setDeviceCredential("mkai_owner_token_for_tests_0123456789"))
        for _ in 0..<5 { await Task.yield() }
        await controller.refreshServerSession()
        assert(creds === credentials)
        return (controller, store, suite)
    }

    // 1. Fail-closed default -------------------------------------------------

    func testFailClosedDefaultUnknownRoleHidesAdminUI() async {
        let api = MirsaAIFakeServerAPI()
        api.session = ownerSession() // even if the server would say owner, no credential means unknown
        let biometric = MirsaAIOwnerFakeBiometric()
        let (controller, _, _) = makeController(api: api, biometric: biometric)

        XCTAssertEqual(controller.serverRole, .unknown)
        XCTAssertFalse(controller.canShowAdminUI)
        XCTAssertFalse(controller.canRunTools)
        XCTAssertFalse(controller.adminSheetUnlocked)

        // Gate fails closed and never asks for Face ID without a server owner answer.
        let allowed = await controller.verifyOwnerAccessWithBiometrics()
        XCTAssertFalse(allowed)
        XCTAssertFalse(controller.canShowAdminUI)
        XCTAssertFalse(controller.adminSheetUnlocked)
        XCTAssertEqual(biometric.calls, 0)

        // Client-side admin actions are blocked too.
        let relayError = await controller.setRelayURL("wss://relay.example/v1/mirsa-ai/ws")
        XCTAssertNotNil(relayError)
        let enabled = await controller.setAdminEnabled(true)
        XCTAssertFalse(enabled)
        let refreshed = await controller.refreshAdminData()
        XCTAssertFalse(refreshed)
        let created = await controller.createAdminToken(label: "X", accountId: "user-1")
        XCTAssertNil(created)
        let revoked = await controller.revokeServerToken(id: "tok_x")
        XCTAssertFalse(revoked)
        let ping = await controller.runOwnerServerPing()
        XCTAssertNil(ping)
        let tool = await controller.runOwnerAdminTool(name: "echo")
        XCTAssertNil(tool)
        // No admin call reached the server.
        XCTAssertTrue(api.calls.isEmpty)
        XCTAssertEqual(controller.serverRole, .unknown)
    }

    // 2. Spoofed / non-owner server answer ------------------------------------

    func testNonOwnerResponseKeepsAdminUIHiddenEvenIfFlagsAreSpoofed() async {
        let api = MirsaAIFakeServerAPI()
        // Server says "user" but the flags claim admin + tools (spoofed/buggy answer).
        api.session = MirsaAIServerSession(role: .user, deviceId: "test-device", canAccessAdmin: true, canRunTools: true, connected: true)
        let biometric = MirsaAIOwnerFakeBiometric()
        let creds = MirsaAIMemoryDeviceCredentialStore()
        let (controller, _, _, _) = makeController(api: api, biometric: biometric, credentials: creds)
        controller.updateRelayURL("wss://relay.example/v1/mirsa-ai/ws")
        XCTAssertTrue(controller.setDeviceCredential("mkai_user_token_for_tests_0123456789"))
        await controller.refreshServerSession()

        XCTAssertEqual(controller.serverRole, .user)
        XCTAssertFalse(controller.canShowAdminUI)
        XCTAssertFalse(controller.canRunTools)
        XCTAssertFalse(controller.adminSheetUnlocked)

        let allowed = await controller.verifyOwnerAccessWithBiometrics()
        XCTAssertFalse(allowed)
        XCTAssertEqual(biometric.calls, 0)

        // Even raw admin actions stay blocked client-side.
        let before = api.calls.count
        _ = await controller.setRelayURL("wss://relay.example/v1/mirsa-ai/ws")
        _ = await controller.refreshAdminData()
        let created = await controller.createAdminToken(label: "X", accountId: "u")
        let tool = await controller.runOwnerAdminTool(name: "echo")
        XCTAssertNil(created)
        XCTAssertNil(tool)
        XCTAssertEqual(api.calls.count, before)
    }

    func testOwnerRoleWithFalseCanAccessAdminIsStillLocked() async {
        let api = MirsaAIFakeServerAPI()
        api.session = MirsaAIServerSession(role: .owner, deviceId: "test-device", canAccessAdmin: false, canRunTools: false, connected: true)
        let biometric = MirsaAIOwnerFakeBiometric()
        let creds = MirsaAIMemoryDeviceCredentialStore()
        let (controller, _, _, _) = makeController(api: api, biometric: biometric, credentials: creds)
        controller.updateRelayURL("wss://relay.example/v1/mirsa-ai/ws")
        XCTAssertTrue(controller.setDeviceCredential("mkai_token_0123456789abcdefghijklmnop"))
        await controller.refreshServerSession()
        XCTAssertEqual(controller.serverRole, .owner)
        XCTAssertFalse(controller.canShowAdminUI)
        let allowed = await controller.verifyOwnerAccessWithBiometrics()
        XCTAssertFalse(allowed)
        XCTAssertEqual(biometric.calls, 0)
    }

    // 3. 401/403 demotes and closes the admin sheet ---------------------------

    func testForbiddenAdminCallDemotesRoleClosesSheetAndRecordsNotice() async {
        let api = MirsaAIFakeServerAPI()
        api.session = ownerSession()
        let biometric = MirsaAIOwnerFakeBiometric()
        let (controller, _, _) = await prepareOwner(api: api, biometric: biometric, credentials: MirsaAIMemoryDeviceCredentialStore())

        let unlocked = await controller.verifyOwnerAccessWithBiometrics()
        XCTAssertTrue(unlocked)
        XCTAssertTrue(controller.canShowAdminUI)
        XCTAssertTrue(controller.adminSheetUnlocked)

        api.errors["fetchConfig"] = .forbidden
        let refreshed = await controller.refreshAdminData()
        XCTAssertFalse(refreshed)
        XCTAssertNotEqual(controller.serverRole, .owner)
        XCTAssertFalse(controller.canShowAdminUI)
        XCTAssertFalse(controller.canRunTools)
        XCTAssertFalse(controller.adminSheetUnlocked)
        XCTAssertNotNil(controller.adminNotice)
        XCTAssertNil(controller.serverConfig)
        XCTAssertEqual(controller.auditLog.first?.result, .denied)
        XCTAssertEqual(controller.auditLog.first?.tool, "admin.refresh")
        XCTAssertEqual(biometric.calls, 1) // already counted the gate call; no second Face ID prompt
    }

    func testUnauthorizedAdminCallAlsoDemotesAndClearsAdminData() async {
        let api = MirsaAIFakeServerAPI()
        api.session = ownerSession()
        let biometric = MirsaAIOwnerFakeBiometric()
        let (controller, _, _) = await prepareOwner(api: api, biometric: biometric, credentials: MirsaAIMemoryDeviceCredentialStore())
        _ = await controller.refreshAdminData()
        _ = await controller.verifyOwnerAccessWithBiometrics()
        XCTAssertTrue(controller.adminSheetUnlocked)

        api.errors["updateConfig"] = .unauthorized
        let error = await controller.setRelayURL("wss://relay2.example/v1/mirsa-ai/ws")
        XCTAssertNotNil(error)
        XCTAssertEqual(controller.serverRole, .unknown)
        XCTAssertFalse(controller.canShowAdminUI)
        XCTAssertFalse(controller.adminSheetUnlocked)
        XCTAssertNotNil(controller.adminNotice)
        XCTAssertTrue(controller.serverTokens.isEmpty)
        XCTAssertTrue(controller.serverAuditEntries.isEmpty)
    }

    // 4. Face ID gate after server verification --------------------------------

    func testOwnerGateRequiresServerVerificationThenFaceID() async {
        let api = MirsaAIFakeServerAPI()
        api.session = ownerSession()
        let order = MirsaAIOrderBox()
        api.orderBox = order
        let biometric = MirsaAIOwnerFakeBiometric()
        biometric.orderBox = order
        let (controller, _, _) = await prepareOwner(api: api, biometric: biometric, credentials: MirsaAIMemoryDeviceCredentialStore())
        order.entries.removeAll()

        let allowed = await controller.verifyOwnerAccessWithBiometrics()
        XCTAssertTrue(allowed)
        XCTAssertTrue(controller.adminSheetUnlocked)
        XCTAssertEqual(Array(order.entries.prefix(2)), ["fetchSession", "biometric"])
        XCTAssertEqual(biometric.calls, 1)
        XCTAssertFalse(biometric.reasons.first?.isEmpty ?? true)
    }

    func testFaceIDFailureKeepsOwnerSheetLocked() async {
        let api = MirsaAIFakeServerAPI()
        api.session = ownerSession()
        let biometric = MirsaAIOwnerFakeBiometric()
        biometric.result = false
        let (controller, _, _) = await prepareOwner(api: api, biometric: biometric, credentials: MirsaAIMemoryDeviceCredentialStore())

        let allowed = await controller.verifyOwnerAccessWithBiometrics()
        XCTAssertFalse(allowed)
        XCTAssertTrue(controller.canShowAdminUI) // server still says owner...
        XCTAssertFalse(controller.adminSheetUnlocked) // ...but Face ID failed so the sheet stays closed
        XCTAssertEqual(biometric.calls, 1)
        XCTAssertNotNil(controller.adminNotice)
    }

    func testServerVerificationFailureNeverPromptsFaceID() async {
        let api = MirsaAIFakeServerAPI()
        api.session = userSession()
        let biometric = MirsaAIOwnerFakeBiometric()
        let (controller, _, _) = await prepareOwner(api: api, biometric: biometric, credentials: MirsaAIMemoryDeviceCredentialStore())

        let allowed = await controller.verifyOwnerAccessWithBiometrics()
        XCTAssertFalse(allowed)
        XCTAssertFalse(controller.adminSheetUnlocked)
        XCTAssertEqual(biometric.calls, 0)
        XCTAssertEqual(api.calls.last, "fetchSession")
    }

    // 5. Owner admin flows over the fake server --------------------------------

    func testOwnerAdminConfigPingToolsAndTokensFlow() async {
        let api = MirsaAIFakeServerAPI()
        api.session = ownerSession()
        let biometric = MirsaAIOwnerFakeBiometric()
        let (controller, store, _) = await prepareOwner(api: api, biometric: biometric, credentials: MirsaAIMemoryDeviceCredentialStore())
        let gate = await controller.verifyOwnerAccessWithBiometrics()
        XCTAssertTrue(gate)

        // Relay URL validate & save -> PUT /admin/config
        let relayError = await controller.setRelayURL("wss://relay.example/v1/mirsa-ai/ws")
        XCTAssertNil(relayError)
        XCTAssertEqual(api.patches.last?["relayUrl"] as? String, "wss://relay.example/v1/mirsa-ai/ws")
        XCTAssertEqual(controller.relayURLString, "wss://relay.example/v1/mirsa-ai/ws")
        let badRelay = await controller.setRelayURL("http://insecure.example/v1/mirsa-ai/ws")
        XCTAssertNotNil(badRelay)
        XCTAssertEqual(controller.relayURLString, "wss://relay.example/v1/mirsa-ai/ws")

        // Connection toggle -> server first, then local socket.
        let turnedOn = await controller.setAdminEnabled(true)
        XCTAssertTrue(turnedOn)
        XCTAssertTrue(controller.enabled)
        XCTAssertEqual(api.patches.last?["enabled"] as? Bool, true)

        // Ping/Echo
        let serverPing = await controller.runOwnerServerPing()
        XCTAssertNotNil(serverPing)
        XCTAssertEqual(serverPing?.reply.pong, true)
        XCTAssertEqual(serverPing?.reply.role, "owner")
        XCTAssertEqual(controller.lastOwnerServerPing?.reply.nonce, serverPing?.reply.nonce)

        // Tool execution (owner only)
        let toolOutput = await controller.runOwnerAdminTool(name: "echo")
        XCTAssertEqual(toolOutput, api.toolResult)

        // Create token -> server returns secret once, local Keychain keeps it, regular account by default.
        let created = await controller.createAdminToken(label: "Ahmed iPhone", accountId: "")
        XCTAssertNotNil(created)
        XCTAssertNotNil(created?.secret)
        XCTAssertNotEqual(created?.secret, "mkai_owner_token_for_tests_0123456789")
        XCTAssertEqual(api.createdAccounts.count, 1)
        let account: String? = api.createdAccounts.last.flatMap { $0 }
        XCTAssertTrue((account ?? "").hasPrefix("member-"), "blank account must never become the owner account")
        XCTAssertEqual(store.members.count, 1)
        XCTAssertEqual(store.members.first?.serverTokenID, "tok_test_1")
        XCTAssertEqual(store.members.first?.name, "Ahmed iPhone")
        XCTAssertEqual(store.secretCount(), 1)
        XCTAssertEqual(controller.ownerTokenRows.first?.isServerBacked, true)
        XCTAssertEqual(controller.ownerTokenRows.first?.label, "Ahmed iPhone")

        // Revoke token -> Face ID then DELETE /admin/tokens/:id + local revoke.
        let biometricCallsBefore = biometric.calls
        let revoked = await controller.revokeServerToken(id: "tok_test_1")
        XCTAssertTrue(revoked)
        XCTAssertEqual(biometric.calls, biometricCallsBefore + 1)
        XCTAssertEqual(api.revokedIDs, ["tok_test_1"])
        XCTAssertEqual(store.members.first?.isActive, false)
        XCTAssertEqual(store.secretCount(), 0)
        XCTAssertEqual(controller.ownerTokenRows.first?.active, false)

        // Kill switch -> server killSwitch + local kill switch.
        let killed = await controller.adminKillSwitch()
        XCTAssertTrue(killed)
        XCTAssertEqual(api.patches.last?["killSwitch"] as? Bool, true)
        XCTAssertFalse(controller.enabled)
        XCTAssertEqual(controller.serverConfig?.killSwitch, true)

        // Refresh loads audit entries from the server.
        api.audit = [MirsaAIServerAuditEntry(numericId: 1, timestamp: "2026-12-26T12:00:00Z", accountId: "user-9",
                                             deviceId: "other", role: "user", method: "GET",
                                             route: "/v1/mirsa-ai/admin/config", action: "get /v1/mirsa-ai/admin/config",
                                             result: "denied", status: 403, detail: "owner only")]
        let refreshed = await controller.refreshAdminData()
        XCTAssertTrue(refreshed)
        XCTAssertEqual(controller.serverAuditEntries.count, 1)
        XCTAssertEqual(controller.serverAuditEntries.first?.status, 403)
    }

    func testRevokeTokenWrongBiometricRevokesNothing() async {
        let api = MirsaAIFakeServerAPI()
        api.session = ownerSession()
        let biometric = MirsaAIOwnerFakeBiometric()
        let (controller, _, _) = await prepareOwner(api: api, biometric: biometric, credentials: MirsaAIMemoryDeviceCredentialStore())
        _ = await controller.verifyOwnerAccessWithBiometrics()
        biometric.result = false
        let revoked = await controller.revokeServerToken(id: "tok_x")
        XCTAssertFalse(revoked)
        XCTAssertTrue(api.revokedIDs.isEmpty)
    }

    // 6. Disconnect-this-device stays local / own-device only ------------------

    func testDisconnectThisDeviceDoesNotTouchGlobalConfigOrKillSwitch() async {
        let api = MirsaAIFakeServerAPI()
        api.session = ownerSession()
        let transport = MirsaAIFakeTransport()
        let biometric = MirsaAIOwnerFakeBiometric()
        let creds = MirsaAIMemoryDeviceCredentialStore()
        let (controller, _, _) = makeController(api: api, transport: transport, biometric: biometric, credentials: creds)
        controller.updateRelayURL("wss://relay.example/v1/mirsa-ai/ws")
        XCTAssertTrue(controller.setDeviceCredential("mkai_token_0123456789abcdefghijklmnop"))
        await controller.refreshServerSession()
        _ = await controller.verifyOwnerAccessWithBiometrics()
        _ = await controller.setAdminEnabled(true)
        XCTAssertTrue(controller.enabled)
        transport.isConnected = true
        let patchesBefore = api.patches.count

        let ok = await controller.disconnectThisDevice()
        XCTAssertTrue(ok)
        // Own device id only, no config mutation, no kill switch, local socket closed.
        XCTAssertEqual(api.disconnectCalls, ["test-device"])
        XCTAssertEqual(api.patches.count, patchesBefore)
        XCTAssertTrue(controller.enabled)
        XCTAssertEqual(api.config.killSwitch, false)
        XCTAssertEqual(api.config.enabled, true)
        XCTAssertEqual(transport.disconnectCalls, 1)
        XCTAssertFalse(transport.isConnected)
        XCTAssertEqual(controller.connectionState, .idle)
        XCTAssertFalse(controller.serverConnected)
        // Admin state was not revoked by a plain disconnect.
        XCTAssertTrue(controller.canShowAdminUI)
    }

    // 7. Device credential stays in Keychain abstraction, never UserDefaults ----

    func testDeviceCredentialIsNotPersistedInUserDefaults() async {
        let api = MirsaAIFakeServerAPI()
        api.session = userSession()
        let creds = MirsaAIMemoryDeviceCredentialStore()
        let (controller, _, suite, _) = makeController(api: api, credentials: creds)
        controller.updateRelayURL("wss://relay.example/v1/mirsa-ai/ws")
        let secret = "mkai_secret_that_must_not_touch_defaults_0123456789"
        XCTAssertTrue(controller.setDeviceCredential(secret))
        XCTAssertEqual(creds.load(), secret)
        XCTAssertTrue(controller.hasDeviceCredential)
        for (key, value) in suite.dictionaryRepresentation() {
            let text = String(describing: value)
            XCTAssertFalse(text.contains(secret), "credential leaked into defaults key \(key)")
        }
        controller.clearDeviceCredential()
        await controller.refreshServerSession()
        XCTAssertNil(creds.load())
        XCTAssertFalse(controller.hasDeviceCredential)
        XCTAssertEqual(controller.serverRole, .unknown)
        XCTAssertFalse(controller.canShowAdminUI)
    }

    // 8. Session refresh is server-verified on demand ---------------------------

    func testRefreshServerSessionPromotesOnlyWhenServerSaysOwner() async {
        let api = MirsaAIFakeServerAPI()
        api.session = userSession()
        let creds = MirsaAIMemoryDeviceCredentialStore()
        let (controller, _, _, _) = makeController(api: api, credentials: creds)
        controller.updateRelayURL("wss://relay.example/v1/mirsa-ai/ws")
        XCTAssertTrue(controller.setDeviceCredential("mkai_token_0123456789abcdefghijklmnop"))
        for _ in 0..<5 { await Task.yield() }
        await controller.refreshServerSession()
        XCTAssertEqual(controller.serverRole, .user)
        XCTAssertFalse(controller.canShowAdminUI)

        api.session = ownerSession()
        await controller.refreshServerSession()
        XCTAssertEqual(controller.serverRole, .owner)
        XCTAssertTrue(controller.canShowAdminUI)
        XCTAssertTrue(controller.canRunTools)
        XCTAssertEqual(controller.serverDeviceId, "test-device")
        XCTAssertTrue(controller.serverConnected)

        // Server revokes (401) -> demoted again.
        api.errors["fetchSession"] = .unauthorized
        await controller.refreshServerSession()
        XCTAssertEqual(controller.serverRole, .unknown)
        XCTAssertFalse(controller.canShowAdminUI)
        XCTAssertFalse(controller.canRunTools)
    }
}
