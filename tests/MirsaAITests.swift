import XCTest
@testable import Mirsa

// MARK: - Test doubles

@MainActor
final class MirsaAIFakeTransport: MirsaAITransport {
    var onOpen: (() -> Void)?
    var onClose: ((String?) -> Void)?
    var onMessage: ((Data) -> Void)?
    var isConnected = false
    var connectCalls: [URL] = []
    var sent: [Data] = []
    var disconnectCalls = 0

    func connect(to url: URL) { connectCalls.append(url) }
    func send(_ data: Data) { sent.append(data) }
    func disconnect() { disconnectCalls += 1; isConnected = false }
    func simulateOpen() { isConnected = true; onOpen?() }
    func simulateClose(_ reason: String? = nil) { isConnected = false; onClose?(reason) }
    func sentObjects() -> [[String: Any]] { sent.compactMap { MirsaAIRelayFrame.decode($0) } }
}

@MainActor
final class MirsaAIFakeServices: MirsaAIHostServices {
    var renewCalls: [MirsaAIRenewTarget] = []
    var installCalls: [(URL, Bool, String?)] = []
    var deleteCalls: [String] = []
    var backupCalls: [String] = []
    var restoreCalls: [(String, String)] = []
    var cleanupCalls: [String] = []
    var transferCalls: [String] = []
    var preChangeBackupCalls: [String] = []
    var discardTrashCalls: [(String, String)] = []
    var preChangeTargets: [String: String] = [:]
    var gateResult = MirsaAIBackupGateResult(ok: true, summary: "Pre-change backup completed")
    var renewOutcome = MirsaAIToolOutcome.success("renew all: 1/1 completed", payload: ["completed": 1])
    var installOutcome = MirsaAIToolOutcome.success("Installed", payload: ["installed": true])
    var restoreOutcome = MirsaAIToolOutcome.success("Restored", payload: ["restored": true])
    var expiry: [MirsaAIExpiryItem] = []
    var crashes: [MirsaAICrashLogEntry] = []
    var backups: [MirsaAIBackupSummary] = []
    var sourceAlerts: [MirsaAISourceWatchItem] = []

    func listContainers() async -> MirsaAIToolOutcome {
        MirsaAIToolOutcome.success("2 apps (1 installed, 1 containers)", payload: ["apps": [["name": "App", "bundleID": "com.example.app", "version": "1.0"]]])
    }
    func renew(_ target: MirsaAIRenewTarget) async -> MirsaAIToolOutcome {
        renewCalls.append(target)
        return renewOutcome
    }
    func installIPA(url: URL, asReal: Bool, replaceAppID: String?) async -> MirsaAIToolOutcome {
        installCalls.append((url, asReal, replaceAppID))
        return installOutcome
    }
    func backupContainer(appID: String) async -> MirsaAIToolOutcome {
        backupCalls.append(appID)
        return .success("Backup completed", payload: ["complete": true])
    }
    func automaticPreChangeBackup(appID: String) async -> MirsaAIBackupGateResult {
        preChangeBackupCalls.append(appID)
        return gateResult
    }
    func restoreBackup(appID: String, fileName: String) async -> MirsaAIToolOutcome {
        restoreCalls.append((appID, fileName))
        return restoreOutcome
    }
    func xrayIPA(url: URL) async -> MirsaAIToolOutcome {
        .success("X-Ray: clean", payload: ["tweakStatus": "clean"])
    }
    func diffIPA(oldURL: URL, newURL: URL) async -> MirsaAIToolOutcome {
        .success("1.0 → 1.1", payload: ["hasChanges": true])
    }
    func deleteContainer(appID: String) async -> MirsaAIToolOutcome {
        deleteCalls.append(appID)
        return .success("Deleted", payload: ["deleted": true])
    }
    func storageReport(appID: String) async -> MirsaAIToolOutcome {
        .success("storage", payload: ["totalBytes": 100, "cleanableBytes": 10])
    }
    func cleanupCaches(appID: String) async -> MirsaAIToolOutcome {
        cleanupCalls.append(appID)
        return .success("Cleaned", payload: ["freedBytes": 10])
    }
    func transferContainer(appID: String) async -> MirsaAIToolOutcome {
        transferCalls.append(appID)
        return .success("Encrypted transfer package created", payload: ["encrypted": true])
    }
    func crashLogs() async -> [MirsaAICrashLogEntry] { crashes }
    func crashLogText(id: String) async -> String? { crashes.first(where: { $0.id == id })?.redactedText }
    func expiryItems() async -> [MirsaAIExpiryItem] { expiry }
    func backupList() async -> [MirsaAIBackupSummary] { backups }
    func preChangeBackupTarget(tool: String, args: [String: String]) async -> String? {
        if let direct = preChangeTargets[tool] { return direct }
        return args["app"]
    }
    func sourceUpdateAlerts() async -> [MirsaAISourceWatchItem] { sourceAlerts }
    func discardTrashBackup(appID: String, fileName: String) async { discardTrashCalls.append((appID, fileName)) }
}

final class MirsaAIFakeBiometric: MirsaAIBiometricAuthenticator {
    var result = true
    var calls = 0
    func authenticate(reason: String) async -> Bool { calls += 1; return result }
}

final class MirsaAIFakeOCR: MirsaAIOCREngine {
    var text = ""
    func recognizeText(in imageData: Data) async -> String { text }
}

final class MirsaAIFakeGemini: MirsaAIGeminiAdapter {
    var isConfigured = true
    var prompts: [String] = []
    var answer: String? = "Fallback answer"
    func explain(prompt: String) async -> String? { prompts.append(prompt); return answer }
}

// MARK: - Core tests

@MainActor
final class MirsaAITests: XCTestCase {
    private func suite() -> UserDefaults { UserDefaults(suiteName: "mirsa.ai.tests." + UUID().uuidString)! }

    private func makeController(transport: MirsaAIFakeTransport,
                                services: MirsaAIFakeServices = MirsaAIFakeServices(),
                                defaults: UserDefaults? = nil,
                                memberStore: MirsaAIMemberStore? = nil,
                                biometric: MirsaAIFakeBiometric = MirsaAIFakeBiometric(),
                                ocr: MirsaAIFakeOCR = MirsaAIFakeOCR(),
                                gemini: MirsaAIFakeGemini = MirsaAIFakeGemini(),
                                approvalTimeout: TimeInterval = 5,
                                museTimeout: TimeInterval = 5) -> (MirsaAIController, MirsaAIMemberStore, UserDefaults) {
        let suite = defaults ?? self.suite()
        let store = memberStore ?? MirsaAIMemberStore(defaults: suite, secrets: MirsaAIMCPMemorySecretStore())
        let prefs = MirsaAIPreferencesMemory(defaults: suite)
        let controller = MirsaAIController(
            memberStore: store, services: services, transport: transport, defaults: suite,
            clock: { Date() }, allowInsecureLoopback: true, approvalTimeout: approvalTimeout,
            museTimeout: museTimeout, heartbeatInterval: 3600, preferences: prefs,
            biometric: biometric, ocr: ocr, gemini: gemini
        )
        return (controller, store, suite)
    }

    private func settle(_ rounds: Int = 10) async {
        for _ in 0..<rounds { await Task.yield() }
    }

    private func connect(_ controller: MirsaAIController, _ transport: MirsaAIFakeTransport) async {
        XCTAssertTrue(controller.setEnabled(true))
        transport.simulateOpen()
        await settle()
    }

    private func requestFrame(id: String = "f1", token: String, method: String, params: [String: Any] = [:], rpcID: Int = 1) -> Data {
        let body: [String: Any] = ["jsonrpc": "2.0", "id": rpcID, "method": method, "params": params]
        let frame = MirsaAIRelayFrame.request(id: id, authorization: "Bearer \(token)", body: body)
        return MirsaAIRelayFrame.encode(frame)!
    }

    private func responses(_ transport: MirsaAIFakeTransport) -> [[String: Any]] {
        transport.sentObjects().filter { ($0["type"] as? String) == "response" }
    }

    private func resultFrames(_ transport: MirsaAIFakeTransport) -> [[String: Any]] {
        transport.sentObjects().filter { ($0["type"] as? String) == "result" }
    }

    // MARK: Transport / TLS

    func testOutboundTLSPolicyAndNoListeningPort() {
        XCTAssertThrowsError(try MirsaAIRelayURL.validate("ws://relay.example/mcp"))
        XCTAssertThrowsError(try MirsaAIRelayURL.validate("http://relay.example/mcp"))
        XCTAssertThrowsError(try MirsaAIRelayURL.validate("ftp://relay.example/mcp"))
        XCTAssertThrowsError(try MirsaAIRelayURL.validate("wss://user:pass@relay.example/mcp"))
        XCTAssertNoThrow(try MirsaAIRelayURL.validate("wss://relay.example/mcp"))
        XCTAssertNoThrow(try MirsaAIRelayURL.validate("https://relay.example/mcp"))
        // Plain localhost only in tests (allowInsecureLoopback).
        XCTAssertThrowsError(try MirsaAIRelayURL.validate("ws://localhost:8080/mcp"))
        XCTAssertNoThrow(try MirsaAIRelayURL.validate("ws://localhost:8080/mcp", allowInsecureLoopback: true))
        XCTAssertEqual(MirsaAIRelayURL.isTLS(URL(string: "wss://relay.example/mcp")!), true)

        let transport = MirsaAIFakeTransport()
        let (controller, _, _) = makeController(transport: transport)
        XCTAssertNotEqual(controller.updateRelayURL("ws://relay.example/mcp"), nil)
        XCTAssertFalse(controller.setEnabled(true))
        XCTAssertFalse(controller.enabled)
        XCTAssertNil(controller.updateRelayURL("wss://relay.example/mcp"))
        XCTAssertTrue(controller.setEnabled(true))
        XCTAssertEqual(transport.connectCalls.first?.scheme, "wss")
    }

    // MARK: Members / tokens / roles / revoke

    func testMemberTokensKeychainOnlyIndividualRevokeAndRoleGating() async {
        let transport = MirsaAIFakeTransport()
        let services = MirsaAIFakeServices()
        let (controller, store, _) = makeController(transport: transport)
        guard let readMember = controller.addMember(name: "Reader", role: .readOnly),
              let renewMember = controller.addMember(name: "Renewer", role: .readAndRenew),
              let fullMember = controller.addMember(name: "Full", role: .full) else { return XCTFail("member creation failed") }
        XCTAssertTrue(readMember.token.hasPrefix("mmcp_"))
        XCTAssertEqual(readMember.token.count, "mmcp_".count + 43)
        XCTAssertEqual(store.secretCount(), 3)

        XCTAssertNil(controller.updateRelayURL("wss://relay.example/mcp"))
        await connect(controller, transport)

        // Read-only tools list never exposes mutating tools.
        await controller.processFrame(requestFrame(id: "list1", token: readMember.token, method: "tools/list"))
        let listBody = responses(transport).last?["body"] as? [String: Any]
        let result = listBody?["result"] as? [String: Any]
        let tools = (result?["tools"] as? [[String: Any]]) ?? []
        let names = Set(tools.compactMap { $0["name"] as? String })
        XCTAssertTrue(names.contains(MirsaAITools.listContainers))
        XCTAssertTrue(names.contains(MirsaAITools.xrayIPA))
        XCTAssertFalse(names.contains(MirsaAITools.renewApps))
        XCTAssertFalse(names.contains(MirsaAITools.installIPA))

        // Read-only token cannot renew (permission error, zero side effects).
        await controller.processFrame(requestFrame(id: "renew1", token: readMember.token, method: "tools/call",
                                                   params: ["name": MirsaAITools.renewApps, "arguments": ["target": "all"]]))
        XCTAssertTrue(services.renewCalls.isEmpty)
        let renewResponse = responses(transport).last?["body"] as? [String: Any]
        XCTAssertNotNil(renewResponse?["error"])
        XCTAssertTrue(controller.pendingApprovals.isEmpty)
        XCTAssertEqual(controller.auditLog.first?.result, .denied)

        // Read-only can run a read-only tool directly.
        await controller.processFrame(requestFrame(id: "list2", token: readMember.token, method: "tools/call",
                                                   params: ["name": MirsaAITools.listContainers, "arguments": [:]]))
        let readResult = (responses(transport).last?["body"] as? [String: Any])?["result"] as? [String: Any]
        XCTAssertEqual(readResult?["isError"] as? Bool, false)

        // readAndRenew cannot install.
        await controller.processFrame(requestFrame(id: "inst1", token: renewMember.token, method: "tools/call",
                                                   params: ["name": MirsaAITools.installIPA, "arguments": ["url": "https://example.com/a.ipa"]]))
        XCTAssertNil((responses(transport).last?["body"] as? [String: Any])?["result"])
        XCTAssertTrue(services.installCalls.isEmpty)

        // Individual revoke: revoked token rejected immediately, other members still work.
        XCTAssertNotNil(controller.revokeMember(id: readMember.member.id))
        XCTAssertEqual(store.secretCount(), 2)
        let before = responses(transport).count
        await controller.processFrame(requestFrame(id: "after1", token: readMember.token, method: "tools/list"))
        let revokedBody = responses(transport).last?["body"] as? [String: Any]
        XCTAssertNotNil(revokedBody?["error"])
        XCTAssertEqual(responses(transport).count, before + 1)
        XCTAssertTrue(controller.auditLog.contains { $0.result == .revokedToken })
        await controller.processFrame(requestFrame(id: "after2", token: fullMember.token, method: "tools/list"))
        let okBody = responses(transport).last?["body"] as? [String: Any]
        XCTAssertNotNil(okBody?["result"])
        if case .revoked(let revokedMember) = store.authenticate(token: readMember.token) {
            XCTAssertEqual(revokedMember.id, readMember.member.id)
        } else {
            XCTFail("revoked token should identify the revoked member")
        }
    }

    // MARK: Approval flow

    func testWriteToolRequiresApprovalAndRunsOnlyAfterApprove() async {
        let transport = MirsaAIFakeTransport()
        let services = MirsaAIFakeServices()
        let (controller, _, _) = makeController(transport: transport, services: services)
        guard let full = controller.addMember(name: "Full", role: .full) else { return XCTFail() }
        controller.updateRelayURL("wss://relay.example/mcp")
        await connect(controller, transport)

        await controller.processFrame(requestFrame(id: "b1", token: full.token, method: "tools/call",
                                                   params: ["name": MirsaAITools.backupContainer, "arguments": ["app": "com.example.app"]]))
        XCTAssertTrue(services.backupCalls.isEmpty)
        XCTAssertEqual(controller.pendingApprovals.count, 1)
        let pendingBody = (responses(transport).last?["body"] as? [String: Any])?["result"] as? [String: Any]
        XCTAssertEqual(pendingBody?["status"] as? String, "pending_owner_approval")
        XCTAssertEqual(controller.auditLog.first?.result, .pendingApproval)

        let id = controller.pendingApprovals[0].id
        await controller.approve(pendingID: id)
        XCTAssertEqual(services.backupCalls, ["com.example.app"])
        XCTAssertTrue(controller.pendingApprovals.isEmpty)
        XCTAssertEqual(controller.auditLog.first?.result, .succeeded)
        XCTAssertEqual(resultFrames(transport).last?["status"] as? String, "succeeded")
    }

    func testApprovalDenialExecutesNothingAndLogs() async {
        let transport = MirsaAIFakeTransport()
        let services = MirsaAIFakeServices()
        let (controller, _, _) = makeController(transport: transport, services: services)
        guard let full = controller.addMember(name: "Full", role: .full) else { return XCTFail() }
        controller.updateRelayURL("wss://relay.example/mcp")
        await connect(controller, transport)

        await controller.processFrame(requestFrame(id: "d1", token: full.token, method: "tools/call",
                                                   params: ["name": MirsaAITools.deleteContainer, "arguments": ["app": "com.example.app"]]))
        XCTAssertEqual(controller.pendingApprovals.count, 1)
        controller.deny(pendingID: controller.pendingApprovals[0].id)
        XCTAssertTrue(services.deleteCalls.isEmpty)
        XCTAssertTrue(services.preChangeBackupCalls.isEmpty)
        XCTAssertEqual(controller.auditLog.first?.result, .denied)
        XCTAssertEqual(resultFrames(transport).last?["status"] as? String, "denied")
        XCTAssertEqual(resultFrames(transport).last?["reason"] as? String, "denied_by_owner")
        XCTAssertTrue(controller.pendingApprovals.isEmpty)
    }

    func testApprovalTimeoutDeniesWithoutExecuting() async {
        let transport = MirsaAIFakeTransport()
        let services = MirsaAIFakeServices()
        let (controller, _, _) = makeController(transport: transport, services: services, approvalTimeout: 0.05)
        guard let full = controller.addMember(name: "Full", role: .full) else { return XCTFail() }
        controller.updateRelayURL("wss://relay.example/mcp")
        await connect(controller, transport)

        await controller.processFrame(requestFrame(id: "t1", token: full.token, method: "tools/call",
                                                   params: ["name": MirsaAITools.renewApps, "arguments": ["target": "all"]]))
        XCTAssertEqual(controller.pendingApprovals.count, 1)
        try? await Task.sleep(nanoseconds: 250_000_000)
        await settle()
        XCTAssertTrue(controller.pendingApprovals.isEmpty)
        XCTAssertTrue(services.renewCalls.isEmpty)
        XCTAssertTrue(controller.auditLog.contains { $0.result == .timedOut })
        XCTAssertEqual(resultFrames(transport).last?["reason"] as? String, "timed_out")
    }

    func testKillSwitchDisconnectsRejectsAndStopsReconnect() async {
        let transport = MirsaAIFakeTransport()
        let services = MirsaAIFakeServices()
        let (controller, _, _) = makeController(transport: transport, services: services)
        guard let full = controller.addMember(name: "Full", role: .full) else { return XCTFail() }
        controller.updateRelayURL("wss://relay.example/mcp")
        await connect(controller, transport)
        await controller.processFrame(requestFrame(id: "k1", token: full.token, method: "tools/call",
                                                   params: ["name": MirsaAITools.backupContainer, "arguments": ["app": "com.example.app"]]))
        XCTAssertEqual(controller.pendingApprovals.count, 1)

        controller.killSwitch()
        XCTAssertFalse(controller.enabled)
        XCTAssertEqual(controller.connectionState, .disabled)
        XCTAssertTrue(controller.pendingApprovals.isEmpty)
        XCTAssertGreaterThanOrEqual(transport.disconnectCalls, 1)
        XCTAssertTrue(services.backupCalls.isEmpty)
        XCTAssertTrue(controller.auditLog.contains { $0.result == .disabled })
        XCTAssertEqual(resultFrames(transport).last?["reason"] as? String, "disabled")

        // Requests are ignored until re-enabled.
        let sentBefore = transport.sent.count
        await controller.processFrame(requestFrame(id: "k2", token: full.token, method: "tools/list"))
        XCTAssertEqual(transport.sent.count, sentBefore)

        // Kill Switch stops reconnect immediately: no new connect after the backoff window.
        let connects = transport.connectCalls.count
        try? await Task.sleep(nanoseconds: 2_300_000_000)
        await settle()
        XCTAssertEqual(transport.connectCalls.count, connects)
    }

    // MARK: Pre-change backup gate + restore

    func testPreChangeBackupFailureAbortsOperation() async {
        let transport = MirsaAIFakeTransport()
        let services = MirsaAIFakeServices()
        services.gateResult = MirsaAIBackupGateResult(ok: false, summary: "disk full")
        let (controller, _, _) = makeController(transport: transport, services: services)
        guard let full = controller.addMember(name: "Full", role: .full) else { return XCTFail() }
        controller.updateRelayURL("wss://relay.example/mcp")
        await connect(controller, transport)

        await controller.processFrame(requestFrame(id: "i1", token: full.token, method: "tools/call",
                                                   params: ["name": MirsaAITools.installIPA, "arguments": ["url": "https://example.com/a.ipa", "app": "com.example.app"]]))
        await controller.approve(pendingID: controller.pendingApprovals[0].id)
        XCTAssertEqual(services.preChangeBackupCalls, ["com.example.app"])
        XCTAssertTrue(services.installCalls.isEmpty, "install handler must never run when the automatic backup fails")
        XCTAssertEqual(controller.auditLog.first?.result, .failed)
        XCTAssertEqual(resultFrames(transport).last?["status"] as? String, "failed")
        XCTAssertTrue((resultFrames(transport).last?["summary"] as? String ?? "").contains("backup"))
    }

    func testRestoreBackupApprovedAndLogged() async {
        let transport = MirsaAIFakeTransport()
        let services = MirsaAIFakeServices()
        let (controller, _, _) = makeController(transport: transport, services: services)
        guard let full = controller.addMember(name: "Full", role: .full) else { return XCTFail() }
        controller.updateRelayURL("wss://relay.example/mcp")
        await connect(controller, transport)
        await controller.processFrame(requestFrame(id: "r1", token: full.token, method: "tools/call",
                                                   params: ["name": MirsaAITools.restoreBackup, "arguments": ["app": "com.example.app", "file": "manual-1.zip"]]))
        XCTAssertEqual(controller.pendingApprovals.count, 1)
        await controller.approve(pendingID: controller.pendingApprovals[0].id)
        XCTAssertEqual(services.restoreCalls.count, 1)
        XCTAssertEqual(services.restoreCalls.first?.1, "manual-1.zip")
        XCTAssertEqual(controller.auditLog.first?.result, .succeeded)
    }

    func testBiometricLockGatesSensitiveTools() async {
        let transport = MirsaAIFakeTransport()
        let services = MirsaAIFakeServices()
        let biometric = MirsaAIFakeBiometric()
        biometric.result = false
        let (controller, _, _) = makeController(transport: transport, services: services, biometric: biometric)
        guard let full = controller.addMember(name: "Full", role: .full) else { return XCTFail() }
        controller.updateRelayURL("wss://relay.example/mcp")
        await connect(controller, transport)
        await controller.processFrame(requestFrame(id: "bio1", token: full.token, method: "tools/call",
                                                   params: ["name": MirsaAITools.deleteContainer, "arguments": ["app": "com.example.app"]]))
        await controller.approve(pendingID: controller.pendingApprovals[0].id)
        XCTAssertEqual(biometric.calls, 1)
        XCTAssertTrue(services.deleteCalls.isEmpty)
        XCTAssertTrue(controller.auditLog.contains { $0.result == .denied && $0.summary.contains("biometric") })
        XCTAssertEqual(resultFrames(transport).last?["reason"] as? String, "biometric_failed")

        biometric.result = true
        await controller.processFrame(requestFrame(id: "bio2", token: full.token, method: "tools/call",
                                                   params: ["name": MirsaAITools.deleteContainer, "arguments": ["app": "com.example.app"]]))
        await controller.approve(pendingID: controller.pendingApprovals[0].id)
        XCTAssertEqual(services.deleteCalls, ["com.example.app"])
    }

    // MARK: Expiry alert / crash logs

    func testExpiryAlertFiresWithin48hSilentBeyondAndNeverRenews() async {
        let transport = MirsaAIFakeTransport()
        let services = MirsaAIFakeServices()
        let (controller, _, _) = makeController(transport: transport, services: services)
        controller.updateRelayURL("wss://relay.example/mcp")
        await connect(controller, transport)
        let now = Date()
        services.expiry = [
            MirsaAIExpiryItem(name: "Soon", bundleID: "com.example.soon", kind: "app", expiresAt: now.addingTimeInterval(24 * 3600)),
            MirsaAIExpiryItem(name: "Later", bundleID: "com.example.later", kind: "app", expiresAt: now.addingTimeInterval(72 * 3600)),
        ]
        await controller.checkExpiryAlerts(now: now)
        let alerts = transport.sentObjects().filter { ($0["event"] as? String) == "expiry_alert" }
        XCTAssertEqual(alerts.count, 1)
        let payload = alerts[0]["payload"] as? [String: Any]
        XCTAssertEqual(payload?["autoRenew"] as? Bool, false)
        let items = (payload?["items"] as? [[String: Any]]) ?? []
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0]["name"] as? String, "Soon")
        XCTAssertTrue(services.renewCalls.isEmpty, "expiry alerts never trigger renewal")

        // Same fingerprint is deduplicated; >48h only stays silent.
        await controller.checkExpiryAlerts(now: now)
        XCTAssertEqual(transport.sentObjects().filter { ($0["event"] as? String) == "expiry_alert" }.count, 1)
        services.expiry = [MirsaAIExpiryItem(name: "Later", bundleID: "com.example.later", kind: "app", expiresAt: now.addingTimeInterval(72 * 3600))]
        await controller.checkExpiryAlerts(now: now)
        XCTAssertEqual(transport.sentObjects().filter { ($0["event"] as? String) == "expiry_alert" }.count, 1)
    }

    func testCrashLogSendRequiresApprovalAndDenialLeavesDevice() async {
        let transport = MirsaAIFakeTransport()
        let services = MirsaAIFakeServices()
        services.crashes = [MirsaAICrashLogEntry(id: "crash-1", bundleID: "com.example.app", appName: "App", date: Date(),
                                                 reason: "EXC_BAD_ACCESS", redactedText: "App: App\nReason: EXC_BAD_ACCESS email: <email>",
                                                 diagnosis: ["Invalid memory access"], offendingImage: nil)]
        let (controller, _, _) = makeController(transport: transport, services: services)
        controller.updateRelayURL("wss://relay.example/mcp")
        await connect(controller, transport)

        let pending = await controller.requestCrashLogSend(crashID: "crash-1")
        XCTAssertNotNil(pending)
        controller.deny(pendingID: pending!.id)
        XCTAssertTrue(transport.sentObjects().filter { ($0["event"] as? String) == "crash_log" }.isEmpty)
        XCTAssertTrue(controller.auditLog.contains { $0.result == .denied && $0.tool == "crash.send" })

        let pending2 = await controller.requestCrashLogSend(crashID: "crash-1")
        await controller.approve(pendingID: pending2!.id)
        let sent = transport.sentObjects().filter { ($0["event"] as? String) == "crash_log" }
        XCTAssertEqual(sent.count, 1)
        let payload = sent[0]["payload"] as? [String: Any]
        XCTAssertEqual(payload?["crashID"] as? String, "crash-1")
    }

    // MARK: Schedule + preferences

    func testScheduledRenewalRulesAndAudit() async {
        let transport = MirsaAIFakeTransport()
        let services = MirsaAIFakeServices()
        let (controller, _, _) = makeController(transport: transport, services: services)
        controller.updateRelayURL("wss://relay.example/mcp")
        await connect(controller, transport)
        let calendar = Calendar(identifier: .gregorian)
        func date(hour: Int, day: Int = 10) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: 30))!
        }
        // Default OFF → idle.
        XCTAssertEqual(MirsaAISchedulePolicy.evaluate(settings: controller.schedule, aiEnabled: true, now: date(hour: 3), network: .wifi), .idle)

        var settings = MirsaAIScheduleSettings()
        settings.enabled = true
        settings.frequency = .weekly
        settings.quietStartHour = 2
        settings.quietEndHour = 5
        settings.wifiOnly = true
        settings.requiresOwnerApproval = false
        controller.updateSchedule(settings)

        // Outside window → skipped (audited).
        XCTAssertEqual(await controller.runScheduledRenewalIfDue(now: date(hour: 12), network: .wifi), .skip(.outsideWindow))
        XCTAssertEqual(controller.auditLog.first?.result, .skipped)
        XCTAssertTrue(services.renewCalls.isEmpty)

        // Cellular → skipped not_wifi.
        XCTAssertEqual(await controller.runScheduledRenewalIfDue(now: date(hour: 3), network: .cellular), .skip(.notWifi))
        XCTAssertTrue((controller.auditLog.first?.summary ?? "").contains("Wi-Fi"))
        XCTAssertTrue(services.renewCalls.isEmpty)

        // Inside window on Wi-Fi → due and fired through the renewal adapter.
        XCTAssertEqual(await controller.runScheduledRenewalIfDue(now: date(hour: 3), network: .wifi), .due)
        XCTAssertEqual(services.renewCalls, [.all])
        XCTAssertEqual(controller.auditLog.first?.result, .succeeded)
        // Weekly: not due again 3 days later, due after 7 days.
        XCTAssertTrue(MirsaAISchedulePolicy.isDue(now: date(hour: 3, day: 13), lastRunAt: controller.schedule.lastRunAt, settings: controller.schedule) == false)
        XCTAssertTrue(MirsaAISchedulePolicy.isDue(now: date(hour: 3, day: 18), lastRunAt: controller.schedule.lastRunAt, settings: controller.schedule))

        // Kill switch / disabled → skip disabled.
        controller.killSwitch()
        let afterKill = await controller.runScheduledRenewalIfDue(now: date(hour: 3, day: 25), network: .wifi)
        XCTAssertEqual(afterKill, .skip(.disabled))
        XCTAssertEqual(controller.auditLog.first?.result, .disabled)
        XCTAssertEqual(services.renewCalls.count, 1)
    }

    func testOwnerApprovalScheduleQueuesInsteadOfRenewing() async {
        let transport = MirsaAIFakeTransport()
        let services = MirsaAIFakeServices()
        let (controller, _, _) = makeController(transport: transport, services: services)
        controller.updateRelayURL("wss://relay.example/mcp")
        await connect(controller, transport)
        var settings = MirsaAIScheduleSettings()
        settings.enabled = true
        settings.frequency = .daily
        settings.quietStartHour = 2
        settings.quietEndHour = 5
        settings.wifiOnly = false
        settings.requiresOwnerApproval = true
        controller.updateSchedule(settings)
        let calendar = Calendar(identifier: .gregorian)
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 3))!
        XCTAssertEqual(await controller.runScheduledRenewalIfDue(now: now, network: .cellular), .due)
        XCTAssertTrue(services.renewCalls.isEmpty)
        XCTAssertEqual(controller.pendingApprovals.count, 1)
        XCTAssertEqual(controller.auditLog.first?.result, .pendingApproval)
    }

    func testPreferencesMemoryWifiOnlyPersistsAndEnforces() async {
        let suite = suite()
        let memory = MirsaAIPreferencesMemory(defaults: suite)
        XCTAssertTrue(memory.applyCommand("جدد عالواي فاي بس"))
        XCTAssertTrue(memory.preferences.wifiOnlyRenewal)
        let reloaded = MirsaAIPreferencesMemory(defaults: suite)
        XCTAssertTrue(reloaded.preferences.wifiOnlyRenewal)

        let transport = MirsaAIFakeTransport()
        let services = MirsaAIFakeServices()
        // Schedule says Wi-Fi optional, but the persisted memory enforces Wi-Fi only.
        let (controller, _, _) = makeController(transport: transport, services: services, defaults: suite)
        controller.updateRelayURL("wss://relay.example/mcp")
        await connect(controller, transport)
        var settings = MirsaAIScheduleSettings()
        settings.enabled = true
        settings.frequency = .daily
        settings.quietStartHour = 2
        settings.quietEndHour = 5
        settings.wifiOnly = false
        settings.requiresOwnerApproval = false
        controller.updateSchedule(settings)
        let calendar = Calendar(identifier: .gregorian)
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 3))!
        XCTAssertEqual(await controller.runScheduledRenewalIfDue(now: now, network: .cellular), .skip(.notWifi))
        XCTAssertTrue(services.renewCalls.isEmpty)
        XCTAssertEqual(await controller.runScheduledRenewalIfDue(now: now, network: .wifi), .due)
        XCTAssertEqual(services.renewCalls, [.all])
    }

    // MARK: Trash

    func testContainerTrashSoftDeleteRestoreAndPurge() {
        let suite = suite()
        let store = MirsaAITrashStore(defaults: suite)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let entry = store.softDelete(appID: "com.example.app", appName: "App", backupFileName: "manual-1.zip", now: now)
        XCTAssertEqual(entry.expiresAt.timeIntervalSince(entry.deletedAt), 7 * 86_400, accuracy: 1)
        XCTAssertEqual(store.activeEntries(now: now).count, 1)
        let restored = store.restore(id: entry.id, now: now.addingTimeInterval(3600))
        XCTAssertEqual(restored?.appID, "com.example.app")
        XCTAssertTrue(store.entries.isEmpty)
        // After expiry restore is refused and purge removes it.
        let expired = store.softDelete(appID: "com.example.app", appName: "App", backupFileName: "manual-2.zip", now: now)
        XCTAssertNil(store.restore(id: expired.id, now: now.addingTimeInterval(8 * 86_400)))
        let purged = store.purgeExpired(now: now.addingTimeInterval(8 * 86_400))
        XCTAssertEqual(purged.count, 1)
        XCTAssertEqual(purged.first?.backupFileName, "manual-2.zip")
        XCTAssertTrue(store.entries.isEmpty)
    }

    // MARK: Muse coordinator, least privilege, Liwan sync, fallback

    private func makeTeam(_ controller: MirsaAIController) -> (muse: String, kat: String, dirgham: String)? {
        guard let muse = controller.ensureMuseMember(),
              let kat = controller.addMember(name: "كات", role: .readAndRenew),
              let dirgham = controller.addMember(name: "درغام", role: .full) else { return nil }
        return (muse.token ?? "", kat.token, dirgham.token)
    }

    func testMuseDelegationResultSummaryAndBranding() async {
        let transport = MirsaAIFakeTransport()
        let services = MirsaAIFakeServices()
        let (controller, _, _) = makeController(transport: transport, services: services)
        controller.updateRelayURL("wss://relay.example/mcp")
        await connect(controller, transport)
        guard let team = makeTeam(controller) else { return XCTFail("team") }
        XCTAssertFalse(team.muse.isEmpty)

        let notice = await controller.handleOwnerChatRequest("جدد كلشي ومساحة")
        let assignments = transport.sentObjects().filter { ($0["event"] as? String) == "task_assign" }
        XCTAssertEqual(assignments.count, 2)
        let assignees = assignments.compactMap { ($0["payload"] as? [String: Any])?["assignee"] as? String }
        XCTAssertTrue(assignees.contains("درغام"))
        XCTAssertTrue(assignees.contains("كات"))
        XCTAssertTrue(controller.museTasks.count == 2)
        XCTAssertFalse(MirsaAIBranding.containsForbidden(notice))
        XCTAssertTrue(notice.contains("Mirsa AI") || notice.contains("مرسى AI"))

        // Results come back → clean Arabic/English summary in the chat stream (brand only).
        for task in controller.museTasks {
            let payload: [String: Any] = ["taskId": task.taskId, "assigneeId": task.assigneeID ?? "", "status": "succeeded",
                                          "summary": "done by \(task.assigneeName)"]  // hostile summary with a member name must be scrubbed
            let frame = MirsaAIRelayFrame.event("task_result", payload: payload)
            await controller.processFrame(MirsaAIRelayFrame.encode(frame)!)
        }
        let summaryLine = controller.chatLines.last { !$0.fromOwner }?.text ?? ""
        XCTAssertTrue(summaryLine.contains("✓"))
        XCTAssertFalse(MirsaAIBranding.containsForbidden(summaryLine), "summary must not leak member names: \(summaryLine)")
        XCTAssertTrue(summaryLine.contains("Mirsa AI") || summaryLine.contains("مرسى AI"))
        XCTAssertTrue(controller.auditLog.contains { $0.tool == "muse.summary" && $0.summary.contains("tier=relay_coordinator") })
        XCTAssertTrue(services.renewCalls.isEmpty, "delegation itself never renews without approval")
        _ = team
    }

    func testMuseUnavailableAndTimeoutFallback() async {
        let transport = MirsaAIFakeTransport()
        let services = MirsaAIFakeServices()
        let (controller, store, _) = makeController(transport: transport, services: services, museTimeout: 0.08)
        controller.updateRelayURL("wss://relay.example/mcp")
        await connect(controller, transport)
        guard let muse = controller.ensureMuseMember() else { return XCTFail() }
        _ = controller.addMember(name: "كات", role: .readAndRenew)

        // Revoked Muse → unavailable notice, chat stays usable directly with the team.
        controller.revokeMember(id: muse.member.id)
        XCTAssertFalse(controller.museIsAvailable())
        let reply = await controller.handleOwnerChatRequest("جدد كلشي")
        XCTAssertTrue(reply.contains(MirsaAIMuseText.unavailableNotice))
        XCTAssertFalse(MirsaAIBranding.containsForbidden(reply))
        XCTAssertEqual(controller.pendingApprovals.count, 1)   // direct fallback queues approval, never executes
        XCTAssertTrue(services.renewCalls.isEmpty)
        XCTAssertNotNil(store.member(id: muse.member.id))

        // Muse available but times out → timeout notice + direct fallback.
        controller.deny(pendingID: controller.pendingApprovals[0].id)
        guard let muse2 = controller.ensureMuseMember() else { return XCTFail() }
        XCTAssertTrue(muse2.member.isActive)
        let timeoutReply = await controller.handleOwnerChatRequest("جدد كلشي")
        XCTAssertFalse(MirsaAIBranding.containsForbidden(timeoutReply))
        try? await Task.sleep(nanoseconds: 250_000_000)
        await settle()
        XCTAssertTrue(controller.auditLog.contains { $0.result == .timedOut })
        XCTAssertTrue(controller.chatLines.contains { $0.text.contains(MirsaAIMuseText.timeoutNotice) })
    }

    func testCoordinatorLeastPrivilege() async {
        let transport = MirsaAIFakeTransport()
        let services = MirsaAIFakeServices()
        let (controller, _, _) = makeController(transport: transport, services: services)
        controller.updateRelayURL("wss://relay.example/mcp")
        await connect(controller, transport)
        guard let team = makeTeam(controller) else { return XCTFail() }

        // Coordinator token cannot directly execute sensitive/mutating tools.
        await controller.processFrame(requestFrame(id: "c1", token: team.muse, method: "tools/call",
                                                   params: ["name": MirsaAITools.renewApps, "arguments": ["target": "all"]]))
        let denied = (responses(transport).last?["body"] as? [String: Any])?["error"] as? [String: Any]
        XCTAssertEqual(denied?["code"] as? Int, -32003)
        XCTAssertTrue(services.renewCalls.isEmpty)
        XCTAssertTrue(controller.pendingApprovals.isEmpty)
        XCTAssertTrue(controller.auditLog.contains { $0.result == .denied && $0.summary.contains("coordinator") })

        // tools/list exposes orchestration, never mutating tools.
        await controller.processFrame(requestFrame(id: "c2", token: team.muse, method: "tools/list"))
        let tools = (((responses(transport).last?["body"] as? [String: Any])?["result"] as? [String: Any])?["tools"] as? [[String: Any]]) ?? []
        let names = Set(tools.compactMap { $0["name"] as? String })
        XCTAssertTrue(names.contains(MirsaAITools.coordinate))
        XCTAssertFalse(names.contains(MirsaAITools.renewApps))
        XCTAssertFalse(names.contains(MirsaAITools.installIPA))

        // Delegation works and emits task_assign frames with taskId/assignee.
        await controller.processFrame(requestFrame(id: "c3", token: team.muse, method: "tools/call",
                                                   params: ["name": MirsaAITools.coordinate, "arguments": ["request": "جدد كلشي"]]))
        let result = (responses(transport).last?["body"] as? [String: Any])?["result"] as? [String: Any]
        XCTAssertEqual(result?["isError"] as? Bool, false)
        XCTAssertEqual(transport.sentObjects().filter { ($0["event"] as? String) == "task_assign" }.count, 1)
    }

    func testLiwanTwoWaySyncDedupeAndRedaction() async {
        let transport = MirsaAIFakeTransport()
        let services = MirsaAIFakeServices()
        let (controller, _, _) = makeController(transport: transport, services: services)
        controller.updateRelayURL("wss://relay.example/mcp")
        await connect(controller, transport)
        controller.setLiwanRoom("room-42")

        // Outbound mirror is redacted.
        controller.mirrorLiwanOutbound(text: "token mmcp_abcdefghijklmnopqrstuvwxyz012345 secret password: hunter2 email a@b.com path /private/var/mobile/x")
        let outbound = transport.sentObjects().filter { ($0["event"] as? String) == "liwan.message" }
        XCTAssertEqual(outbound.count, 1)
        let outPayload = outbound[0]["payload"] as? [String: Any]
        let outText = (outPayload?["text"] as? String) ?? ""
        XCTAssertFalse(outText.contains("mmcp_"))
        XCTAssertFalse(outText.contains("a@b.com"))
        XCTAssertFalse(outText.contains("/private/var"))
        let outID = (outPayload?["id"] as? String) ?? ""
        XCTAssertFalse(outID.isEmpty)

        // Echo of our own outbound message is ignored (no loop).
        let echo = MirsaAIRelayFrame.event("liwan.message", payload: ["id": outID, "room": "room-42", "sender": "mirsa-ai", "text": "echo"])
        await controller.processFrame(MirsaAIRelayFrame.encode(echo)!)
        let linesAfterEcho = controller.chatLines.count

        // Inbound message mirrored back into chat (redacted) once; duplicate ID ignored.
        let inbound = MirsaAIRelayFrame.event("liwan.message", payload: ["id": "L-1", "room": "room-42", "sender": "LiwanUser", "text": "hello token mmcp_secretsecretsecret /var/mobile/Containers/Data/x"])
        await controller.processFrame(MirsaAIRelayFrame.encode(inbound)!)
        XCTAssertEqual(controller.chatLines.count, linesAfterEcho + 1)
        let line = controller.chatLines.last?.text ?? ""
        XCTAssertTrue(line.contains("hello"))
        XCTAssertFalse(line.contains("mmcp_"))
        XCTAssertFalse(line.contains("/var/mobile"))
        XCTAssertTrue(line.contains("Mirsa AI") || line.contains("مرسى AI"))
        XCTAssertFalse(MirsaAIBranding.containsForbidden(line))
        await controller.processFrame(MirsaAIRelayFrame.encode(inbound)!)
        XCTAssertEqual(controller.chatLines.count, linesAfterEcho + 1, "duplicate message ID must not loop")
    }

    func testNotificationActionsAndCleanPayloads() async {
        let transport = MirsaAIFakeTransport()
        let services = MirsaAIFakeServices()
        let (controller, _, _) = makeController(transport: transport, services: services)
        controller.updateRelayURL("wss://relay.example/mcp")
        await connect(controller, transport)
        guard let team = makeTeam(controller) else { return XCTFail() }

        await controller.processFrame(requestFrame(id: "n1", token: team.dirgham, method: "tools/call",
                                                   params: ["name": MirsaAITools.backupContainer, "arguments": ["app": "com.example.app"]]))
        let pending = controller.pendingApprovals[0]
        let content = MirsaAIApprovalNotifications.content(for: pending)
        XCTAssertTrue(content.title.contains("Mirsa AI") || content.title.contains("مرسى AI"))
        XCTAssertFalse(MirsaAIBranding.containsForbidden(content.title + " " + content.body))
        XCTAssertFalse(content.body.contains("درغام"))

        // Deny action from the notification leaves everything unexecuted and audited.
        await controller.handleNotificationAction(actionIdentifier: MirsaAIApprovalNotifications.actionDeny,
                                                  requestIdentifier: MirsaAIApprovalNotifications.requestIdentifier(for: pending.id.uuidString))
        XCTAssertTrue(services.backupCalls.isEmpty)
        XCTAssertTrue(controller.auditLog.contains { $0.result == .denied })
        XCTAssertTrue(controller.auditLog.contains { $0.memberName == "درغام" }, "who stays in the private audit log")

        // Approve action executes.
        await controller.processFrame(requestFrame(id: "n2", token: team.dirgham, method: "tools/call",
                                                   params: ["name": MirsaAITools.backupContainer, "arguments": ["app": "com.example.app"]]))
        let second = controller.pendingApprovals[0]
        await controller.handleNotificationAction(actionIdentifier: MirsaAIApprovalNotifications.actionApprove,
                                                  requestIdentifier: MirsaAIApprovalNotifications.requestIdentifier(for: second.id.uuidString))
        XCTAssertEqual(services.backupCalls, ["com.example.app"])
    }

    // MARK: Reliability: durable queue, ACK, backoff, ping

    func testDurableQueueAckAcrossDisconnectAndReload() async {
        let suite = suite()
        let transport = MirsaAIFakeTransport()
        let services = MirsaAIFakeServices()
        let (controller, store, _) = makeController(transport: transport, services: services, defaults: suite)
        guard let full = controller.addMember(name: "Full", role: .full) else { return XCTFail() }
        controller.updateRelayURL("wss://relay.example/mcp")
        XCTAssertTrue(controller.setEnabled(true))
        // Not opened yet: frames queue durably.
        await controller.processFrame(requestFrame(id: "q1", token: full.token, method: "tools/call",
                                                   params: ["name": MirsaAITools.backupContainer, "arguments": ["app": "com.example.app"]]))
        XCTAssertTrue(transport.sent.isEmpty)
        controller.deny(pendingID: controller.pendingApprovals[0].id)
        XCTAssertTrue(transport.sent.isEmpty, "result frame is queued while disconnected")

        // Reload from the same durable store with a fresh transport/controller.
        let transport2 = MirsaAIFakeTransport()
        let controller2 = MirsaAIController(
            memberStore: store, services: services, transport: transport2, defaults: suite,
            clock: { Date() }, allowInsecureLoopback: true, approvalTimeout: 5, museTimeout: 5,
            heartbeatInterval: 3600, preferences: MirsaAIPreferencesMemory(defaults: suite),
            biometric: MirsaAIFakeBiometric(), ocr: MirsaAIFakeOCR(), gemini: MirsaAIFakeGemini()
        )
        XCTAssertTrue(controller2.enabled)
        transport2.simulateOpen()
        await settle()
        let results = transport2.sentObjects().filter { ($0["type"] as? String) == "result" }
        XCTAssertEqual(results.count, 1)
        let messageId = results[0]["messageId"] as? String
        XCTAssertNotNil(messageId)

        // Delivered then acked → removed from the durable queue; duplicate ACK is a no-op.
        let delivered = MirsaAIRelayFrame.encode(["type": "delivered", "messageId": messageId!])!
        let ack = MirsaAIRelayFrame.encode(["type": "ack", "messageId": messageId!])!
        await controller2.processFrame(delivered)
        await controller2.processFrame(ack)
        await controller2.processFrame(ack)
        transport2.simulateClose("drop")
        await settle()
        // Simulate a reconnect open; an acked message must not be resent.
        transport2.simulateOpen()
        await settle()
        let resent = transport2.sentObjects().filter { ($0["type"] as? String) == "result" && ($0["messageId"] as? String) == messageId }
        XCTAssertEqual(resent.count, 1, "acked message must not be resent")
    }

    func testReconnectBackoffAndKillSwitchStopsReconnect() async {
        XCTAssertLessThan(MirsaAIRelayBackoff.delay(attempt: 1, jitter: 0), MirsaAIRelayBackoff.delay(attempt: 2, jitter: 0))
        XCTAssertLessThan(MirsaAIRelayBackoff.delay(attempt: 2, jitter: 0), MirsaAIRelayBackoff.delay(attempt: 3, jitter: 0))
        XCTAssertLessThanOrEqual(MirsaAIRelayBackoff.delay(attempt: 10, jitter: 1), MirsaAIRelayBackoff.maximum + MirsaAIRelayBackoff.base)

        let transport = MirsaAIFakeTransport()
        let (controller, _, _) = makeController(transport: transport)
        controller.updateRelayURL("wss://relay.example/mcp")
        XCTAssertTrue(controller.setEnabled(true))
        transport.simulateOpen()
        await settle()
        transport.simulateClose("network lost")
        await settle()
        XCTAssertEqual(controller.connectionState, .reconnecting)
        controller.killSwitch()
        XCTAssertEqual(controller.connectionState, .disabled)
        let connects = transport.connectCalls.count
        try? await Task.sleep(nanoseconds: 2_400_000_000)
        await settle()
        XCTAssertEqual(transport.connectCalls.count, connects, "kill switch must stop reconnect")
    }

    func testRelayPingTestMeasuresLatencyWithZeroSideEffects() async {
        let transport = MirsaAIFakeTransport()
        let services = MirsaAIFakeServices()
        let (controller, _, _) = makeController(transport: transport, services: services)
        controller.updateRelayURL("wss://relay.example/mcp")
        await connect(controller, transport)
        let task = Task { await controller.runRelayPingTest(nonce: "nonce-1", timeout: 1.0) }
        await settle()
        let ping = transport.sentObjects().first { ($0["type"] as? String) == "ping" && ($0["id"] as? String) == "nonce-1" }
        XCTAssertNotNil(ping)
        XCTAssertEqual(ping?["kind"] as? String, "mirsa_ping_test")
        await controller.processFrame(MirsaAIRelayFrame.encode(["type": "pong", "id": "nonce-1", "messageId": "nonce-1"])!)
        await controller.processFrame(MirsaAIRelayFrame.encode(["type": "ack", "messageId": "nonce-1"])!)
        let result = await task.value
        XCTAssertTrue(result.ok)
        XCTAssertNotNil(result.latencyMs)
        XCTAssertEqual(result.ackStatus, "acked")
        XCTAssertTrue(services.renewCalls.isEmpty)
        XCTAssertTrue(services.installCalls.isEmpty)
        XCTAssertTrue(services.deleteCalls.isEmpty)
    }

    // MARK: Screenshot diagnostics + Gemini tier

    func testScreenshotDiagnosticsOnDeviceAndGeminiTierRedaction() async {
        let ocr = MirsaAIFakeOCR()
        ocr.text = "dyld: terminated no free header space for LC_ID_DYLIB"
        let transport = MirsaAIFakeTransport()
        let services = MirsaAIFakeServices()
        let (controller, _, _) = makeController(transport: transport, services: services, ocr: ocr)
        let reply = await controller.handleScreenshotDiagnostics(imageData: Data([1, 2, 3]))
        XCTAssertTrue(reply.contains("LC_ID_DYLIB"))
        XCTAssertTrue(controller.auditLog.contains { $0.tool == "diagnostics.screenshot" && $0.summary == "lc_id_dylib_header_space" })
        XCTAssertTrue(MirsaAIDiagnostics.diagnose(errorText: "The provisioning profile has expired")?.code == "expired_profile_or_certificate")
        XCTAssertNil(MirsaAIDiagnostics.diagnose(errorText: "hello world"))
        XCTAssertTrue(MirsaAIDiagnostics.diagnose(errorText: "dyld: symbol not found")?.code == "unresolved_dependency")

        // Gemini Tier-2 only when configured; prompt is strictly redacted.
        let gemini = MirsaAIFakeGemini()
        gemini.isConfigured = true
        let transport2 = MirsaAIFakeTransport()
        let (controller2, _, _) = makeController(transport: transport2, services: services, gemini: gemini)
        controller2.updateRelayURL("wss://relay.example/mcp")
        await connect(controller2, transport2)
        let answer = await controller2.handleOwnerChatRequest("what is the weather درغام mmcp_abcdefghijklmnopqrstuvwxyz012345 /private/var/mobile/x")
        XCTAssertTrue(answer.contains("Fallback answer"))
        let prompt = gemini.prompts.last ?? ""
        XCTAssertFalse(prompt.contains("درغام"))
        XCTAssertFalse(prompt.contains("mmcp_"))
        XCTAssertFalse(prompt.contains("/private/var"))
        XCTAssertTrue(controller2.auditLog.contains { $0.summary.contains("tier=gemini_free_fallback") })

        // Without Gemini configured → local tier only.
        gemini.isConfigured = false
        let local = await controller2.answerWithFallbackChain("unrecognised gibberish request", reason: "unavailable")
        XCTAssertTrue(local.contains(MirsaAIBranding.sanitizeUserFacing(MirsaAICommandRouter.describe(.unknown))))
        XCTAssertTrue(controller2.auditLog.contains { $0.summary.contains("tier=local_fallback") })
    }

    // MARK: Settings export/import

    func testSettingsExportImportNeverContainsSecrets() async {
        let suite = suite()
        let transport = MirsaAIFakeTransport()
        let (controller, _, _) = makeController(transport: transport, defaults: suite)
        guard let full = controller.addMember(name: "Full", role: .full) else { return XCTFail() }
        controller.setLiwanRoom("room-1")
        var settings = MirsaAIScheduleSettings()
        settings.enabled = true
        settings.frequency = .everyNDays
        settings.intervalDays = 3
        controller.updateSchedule(settings)
        controller.preferences.applyCommand("جدد عالواي فاي بس")

        guard let data = controller.exportSettingsJSON(), let text = String(data: data, encoding: .utf8) else { return XCTFail("export nil") }
        XCTAssertFalse(text.contains(full.token))
        XCTAssertFalse(text.contains("mmcp_"))
        XCTAssertFalse(text.lowercased().contains("\"token\""))
        XCTAssertFalse(text.lowercased().contains("password"))

        // Round trip into a fresh controller.
        let transport2 = MirsaAIFakeTransport()
        let (controller2, _, _) = makeController(transport: transport2)
        XCTAssertNil(controller2.importSettingsJSON(data))
        XCTAssertEqual(controller2.schedule.intervalDays, 3)
        XCTAssertEqual(controller2.schedule.frequency, .everyNDays)
        XCTAssertTrue(controller2.preferences.preferences.wifiOnlyRenewal)
        XCTAssertEqual(controller2.liwanRoomID, "room-1")

        // Tampered file with secret material is rejected.
        let tampered = Data((text.replacingOccurrences(of: "\"schema\":1", with: "\"schema\":1,\"token\":\"mmcp_leak\"")).utf8)
        XCTAssertNotNil(controller2.importSettingsJSON(tampered))
        XCTAssertTrue(controller2.auditLog.contains { $0.tool == "settings.import" && $0.result == .denied })
    }

    // MARK: Widget + Siri

    func testWidgetSnapshotStoreAndApprovalGatedRenewURL() async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mirsa-widget-" + UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let now = Date()
        let snapshot = MirsaExpiryWidgetSnapshot(generatedAt: now, items: [
            MirsaExpiryWidgetItem(name: "Later", bundleID: "com.b", kind: "app", expiresAt: now.addingTimeInterval(9 * 86_400)),
            MirsaExpiryWidgetItem(name: "Soon", bundleID: "com.a", kind: "app", expiresAt: now.addingTimeInterval(30 * 3600)),
        ])
        XCTAssertTrue(MirsaExpiryWidgetStore.save(snapshot, to: dir))
        let loaded = MirsaExpiryWidgetStore.load(from: dir)
        XCTAssertEqual(loaded?.items.first?.name, "Soon")
        XCTAssertEqual(loaded?.items.count, 2)

        let url = MirsaExpiryWidgetStore.renewURL(appID: "com.a")!
        XCTAssertTrue(MirsaExpiryWidgetStore.isRenewURL(url))
        XCTAssertEqual(MirsaExpiryWidgetStore.renewAppID(from: url), "com.a")

        // Tapping the widget Renew only queues an owner approval; it never renews silently.
        let transport = MirsaAIFakeTransport()
        let services = MirsaAIFakeServices()
        let (controller, _, _) = makeController(transport: transport, services: services)
        _ = await controller.enqueueWidgetRenewApproval(appID: "com.a")
        XCTAssertEqual(controller.pendingApprovals.count, 1)
        XCTAssertTrue(services.renewCalls.isEmpty)
        await controller.approve(pendingID: controller.pendingApprovals[0].id)
        XCTAssertEqual(services.renewCalls, [.app("com.a")])
    }

    func testSiriShortcutsReuseExistingRenewIntents() {
        XCTAssertGreaterThanOrEqual(MirsaAppShortcuts.appShortcuts.count, 6)
        _ = RenewMirsaIntent()
        _ = RefreshAllAppsIntent()
        _ = RefreshAppIntent()
    }
}

// MARK: - Pure policy tests

final class MirsaAIPolicyTests: XCTestCase {
    func testExpiryAlertWindow() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let soon = MirsaAIExpiryItem(name: "Soon", bundleID: "com.a", kind: "app", expiresAt: now.addingTimeInterval(47 * 3600))
        let later = MirsaAIExpiryItem(name: "Later", bundleID: "com.b", kind: "app", expiresAt: now.addingTimeInterval(49 * 3600))
        let cert = MirsaAIExpiryItem(name: "Cert", bundleID: nil, kind: "certificate", expiresAt: now.addingTimeInterval(-3600))
        let due = MirsaAIExpiryAlert.dueItems([later, soon, cert], now: now)
        XCTAssertEqual(Set(due.map(\.name)), ["Soon", "Cert"])
        XCTAssertEqual(MirsaAIExpiryAlert.hoursLeft(soon, now: now), 47)
        let payload = MirsaAIExpiryAlert.payload(due, now: now)
        XCTAssertEqual(payload["autoRenew"] as? Bool, false)
        XCTAssertThrowsError(try MirsaAIRelayURL.validate("ws://example.com"))
    }

    func testIPARiskScannerAndCleanFixture() {
        let clean = MirsaAIIPASnapshot(bundleID: "com.clean.app", name: "Clean", version: "1.0", build: "1", sizeBytes: 1000,
                                       frameworkNames: ["Core.framework"], extensionNames: [], dylibNames: [],
                                       privacyKeys: ["NSCameraUsageDescription"], allowsArbitraryLoads: false,
                                       backgroundModes: [], urlSchemeCount: 0, entitlements: [:], hasProvisioningProfile: true)
        let cleanReport = MirsaAIIPARisk.scan(clean)
        XCTAssertTrue(cleanReport.findings.isEmpty)
        XCTAssertFalse(cleanReport.isRisky)
        XCTAssertEqual(clean.tweakStatus, "clean")

        let risky = MirsaAIIPASnapshot(bundleID: "com.risky.app", name: "Risky", version: "1.0", build: "1", sizeBytes: 2000,
                                       frameworkNames: ["libsubstrate.framework"], extensionNames: [], dylibNames: ["FridaGadget.dylib"],
                                       privacyKeys: [], allowsArbitraryLoads: true,
                                       backgroundModes: ["audio", "voip", "location"], urlSchemeCount: 2,
                                       entitlements: ["get-task-allow": true, "com.apple.private.tcc.allow": true], hasProvisioningProfile: true)
        let report = MirsaAIIPARisk.scan(risky)
        let codes = Set(report.findings.map(\.code))
        XCTAssertTrue(codes.contains("suspicious-dylib"))
        XCTAssertTrue(codes.contains("get-task-allow"))
        XCTAssertTrue(codes.contains("private-entitlements"))
        XCTAssertTrue(codes.contains("broad-background-modes"))
        XCTAssertTrue(codes.contains("ats-arbitrary"))
        XCTAssertTrue(report.isRisky)
        XCTAssertEqual(risky.tweakStatus, "injected")
    }

    func testVersionDiffAndTwoSentenceSummary() {
        let old = MirsaAIIPASnapshot(bundleID: "com.a", name: "App", version: "1.0", build: "10", sizeBytes: 100,
                                     frameworkNames: ["A.framework"], extensionNames: [], dylibNames: ["old.dylib"],
                                     privacyKeys: ["NSCameraUsageDescription"], allowsArbitraryLoads: false,
                                     backgroundModes: [], urlSchemeCount: 0, entitlements: ["get-task-allow": false], hasProvisioningProfile: false)
        let new = MirsaAIIPASnapshot(bundleID: "com.a", name: "App", version: "1.1", build: "11", sizeBytes: 180,
                                     frameworkNames: ["A.framework", "B.framework"], extensionNames: ["Widget.appex"], dylibNames: ["new.dylib"],
                                     privacyKeys: ["NSCameraUsageDescription", "NSLocationWhenInUseUsageDescription"], allowsArbitraryLoads: true,
                                     backgroundModes: ["audio"], urlSchemeCount: 1, entitlements: ["get-task-allow": true], hasProvisioningProfile: true)
        let diff = MirsaAIVersionDiffEngine.compare(old: old, new: new)
        XCTAssertEqual(diff.addedDylibs, ["new.dylib"])
        XCTAssertEqual(diff.removedDylibs, ["old.dylib"])
        XCTAssertEqual(diff.addedFrameworks, ["B.framework"])
        XCTAssertEqual(diff.addedExtensions, ["Widget.appex"])
        XCTAssertEqual(diff.addedPrivacyKeys, ["NSLocationWhenInUseUsageDescription"])
        XCTAssertEqual(diff.addedEntitlements, ["get-task-allow"])
        XCTAssertEqual(diff.sizeDeltaBytes, 80)
        XCTAssertTrue(diff.atsChangedToUnsafe)
        XCTAssertTrue(diff.hasChanges)
        XCTAssertTrue(MirsaAIVersionDiffEngine.summary(diff).contains("1.0"))
        let summary = MirsaAISummary.twoSentence(new)
        XCTAssertTrue(summary.contains("App"))
        XCTAssertTrue(summary.contains("1.1"))
    }

    func testCommandRouterARAndEN() {
        XCTAssertEqual(MirsaAICommandRouter.route("جدد كلشي"), .renewAll)
        XCTAssertEqual(MirsaAICommandRouter.route("renew all"), .renewAll)
        XCTAssertEqual(MirsaAICommandRouter.route("جدد مرسى"), .renewMirsa)
        XCTAssertEqual(MirsaAICommandRouter.route("مساحة"), .storage(nil))
        if case .xray(let url) = MirsaAICommandRouter.route("افحص https://example.com/a.ipa") {
            XCTAssertEqual(url?.host, "example.com")
        } else { XCTFail("expected xray") }
        if case .install(let url) = MirsaAICommandRouter.route("ثبت https://example.com/a.ipa") {
            XCTAssertEqual(url?.absoluteString, "https://example.com/a.ipa")
        } else { XCTFail("expected install") }
        if case .backups = MirsaAICommandRouter.route("وين نسخة Debs تبعت امبارح؟") {} else { XCTFail("expected backups") }
        XCTAssertEqual(MirsaAICommandRouter.route("تقرير الصباح"), .morningReport)
        XCTAssertEqual(MirsaAICommandRouter.route("سجل"), .auditLog)
        XCTAssertEqual(MirsaAICommandRouter.route("جدولة"), .schedule)
        XCTAssertEqual(MirsaAICommandRouter.route("blah blah"), .unknown)
        XCTAssertTrue(MirsaAICommandRouter.route("جدد كلشي").isMutating)
    }

    func testScheduleWindowWrapDueAndWifiRules() {
        let calendar = Calendar(identifier: .gregorian)
        func date(hour: Int) -> Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: hour, minute: 0))! }
        // Overnight wrap 23 → 5.
        XCTAssertTrue(MirsaAISchedulePolicy.isWithinQuietWindow(date(hour: 23), startHour: 23, endHour: 5, calendar: calendar))
        XCTAssertTrue(MirsaAISchedulePolicy.isWithinQuietWindow(date(hour: 2), startHour: 23, endHour: 5, calendar: calendar))
        XCTAssertTrue(MirsaAISchedulePolicy.isWithinQuietWindow(date(hour: 4), startHour: 23, endHour: 5, calendar: calendar))
        XCTAssertFalse(MirsaAISchedulePolicy.isWithinQuietWindow(date(hour: 5), startHour: 23, endHour: 5, calendar: calendar))
        XCTAssertFalse(MirsaAISchedulePolicy.isWithinQuietWindow(date(hour: 22), startHour: 23, endHour: 5, calendar: calendar))
        // Normal 2 → 5.
        XCTAssertTrue(MirsaAISchedulePolicy.isWithinQuietWindow(date(hour: 3), startHour: 2, endHour: 5, calendar: calendar))
        XCTAssertFalse(MirsaAISchedulePolicy.isWithinQuietWindow(date(hour: 12), startHour: 2, endHour: 5, calendar: calendar))

        var settings = MirsaAIScheduleSettings()
        settings.enabled = true
        settings.frequency = .weekly
        XCTAssertTrue(MirsaAISchedulePolicy.isDue(now: date(hour: 3), lastRunAt: nil, settings: settings, calendar: calendar))
        let last = calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 3))!
        XCTAssertTrue(MirsaAISchedulePolicy.isDue(now: date(hour: 3), lastRunAt: last, settings: settings, calendar: calendar))
        XCTAssertTrue(MirsaAISchedulePolicy.isDue(now: calendar.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 3))!, lastRunAt: last, settings: settings, calendar: calendar))
        let recent = calendar.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 3))!
        XCTAssertFalse(MirsaAISchedulePolicy.isDue(now: date(hour: 3), lastRunAt: recent, settings: settings, calendar: calendar))

        // Wi-Fi only skips cellular, expensive and constrained networks.
        XCTAssertTrue(MirsaAISchedulePolicy.networkAllows(wifiOnly: true, .wifi))
        XCTAssertFalse(MirsaAISchedulePolicy.networkAllows(wifiOnly: true, .cellular))
        XCTAssertFalse(MirsaAISchedulePolicy.networkAllows(wifiOnly: true, MirsaAINetworkSnapshot(isConnected: true, isWiFi: true, isExpensive: true, isConstrained: false)))
        XCTAssertFalse(MirsaAISchedulePolicy.networkAllows(wifiOnly: true, MirsaAINetworkSnapshot(isConnected: true, isWiFi: true, isExpensive: false, isConstrained: true)))
        XCTAssertFalse(MirsaAISchedulePolicy.networkAllows(wifiOnly: true, .unknown))
        XCTAssertTrue(MirsaAISchedulePolicy.networkAllows(wifiOnly: false, .cellular))

        XCTAssertEqual(MirsaAISchedulePolicy.evaluate(settings: settings, aiEnabled: false, now: date(hour: 3), network: .wifi, calendar: calendar), .skip(.disabled))
        XCTAssertEqual(MirsaAISchedulePolicy.evaluate(settings: settings, aiEnabled: true, now: date(hour: 12), network: .wifi, calendar: calendar), .skip(.outsideWindow))
        XCTAssertEqual(MirsaAISchedulePolicy.evaluate(settings: settings, aiEnabled: true, now: date(hour: 3), network: .cellular, calendar: calendar), .skip(.notWifi))
        XCTAssertEqual(MirsaAISchedulePolicy.evaluate(settings: settings, aiEnabled: true, now: date(hour: 3), network: .wifi, calendar: calendar), .due)
    }

    func testCrashDiagnosticsAndOffenderAttribution() {
        let tweakReport = MirsaCrashReport(id: "c1", bundleID: "com.x", appName: "X", version: "1", date: nil,
                                           exceptionType: "EXC_BAD_ACCESS", signal: "SIGSEGV", terminationReason: nil,
                                           crashedThread: 0,
                                           frames: [MirsaCrashFrame(index: 0, image: "Tweak.dylib", symbol: nil, offset: 10)],
                                           imageUUIDs: [:], importedManually: true, provenance: nil)
        XCTAssertEqual(MirsaAIInsights.offendingImage(in: tweakReport), "Tweak.dylib")
        XCTAssertEqual(MirsaAISafeMode.offendingImage(in: tweakReport), "Tweak.dylib")
        let lines = MirsaAIInsights.diagnose(tweakReport)
        XCTAssertFalse(lines.isEmpty)
        XCTAssertTrue(lines.first?.contains("Tweak.dylib") ?? false)

        let cleanReport = MirsaCrashReport(id: "c2", bundleID: "com.x", appName: "X", version: "1", date: nil,
                                           exceptionType: "Exception", signal: "SIGABRT", terminationReason: "LIBRARY_NOT_LOADED",
                                           crashedThread: 0,
                                           frames: [MirsaCrashFrame(index: 0, image: "dyld", symbol: nil, offset: 1)],
                                           imageUUIDs: [:], importedManually: true, provenance: nil)
        XCTAssertNil(MirsaAIInsights.offendingImage(in: cleanReport))
        let cleanLines = MirsaAIInsights.diagnose(cleanReport)
        XCTAssertTrue(cleanLines.joined().contains("library") || cleanLines.joined().contains("مكتبة") || cleanLines.joined().contains("dyld"))
    }

    func testSafeModeOnceFlagAndStorageBuckets() {
        let suite = UserDefaults(suiteName: "mirsa.ai.safe." + UUID().uuidString)!
        MirsaAISafeMode.arm(bundleID: "com.example.app", defaults: suite)
        XCTAssertTrue(MirsaAISafeMode.isArmed(bundleID: "com.example.app", defaults: suite))
        XCTAssertTrue(MirsaAISafeMode.consumeAtLaunch(bundleID: "com.example.app", defaults: suite, now: Date(timeIntervalSince1970: 100)))
        XCTAssertFalse(MirsaAISafeMode.isArmed(bundleID: "com.example.app", defaults: suite))
        XCTAssertFalse(MirsaAISafeMode.consumeAtLaunch(bundleID: "com.example.app", defaults: suite))
        XCTAssertEqual(MirsaAISafeMode.lastSafeLaunch(defaults: suite)?.bundleID, "com.example.app")
        MirsaAISafeMode.arm(bundleID: "com.example.app", defaults: suite)
        MirsaAISafeMode.clear(bundleID: "com.example.app", defaults: suite)
        XCTAssertFalse(MirsaAISafeMode.isArmed(bundleID: "com.example.app", defaults: suite))

        XCTAssertEqual(MirsaAIStorageBuckets.bucket(forRelativePath: "Documents/a.txt"), "Documents")
        XCTAssertEqual(MirsaAIStorageBuckets.bucket(forRelativePath: "Library/Caches/x"), "Caches")
        XCTAssertEqual(MirsaAIStorageBuckets.bucket(forRelativePath: "Library/Preferences/x.plist"), "Library")
        XCTAssertEqual(MirsaAIStorageBuckets.bucket(forRelativePath: "tmp/x"), "tmp")
        XCTAssertTrue(MirsaAIStorageBuckets.cleanableBuckets.isSuperset(of: ["Caches", "tmp"]))
    }

    func testSourceWatcherVersionCompare() {
        XCTAssertTrue(MirsaAISourceWatcher.isNewer(available: "1.4.10", than: "1.4.9"))
        XCTAssertFalse(MirsaAISourceWatcher.isNewer(available: "1.4.9", than: "1.4.10"))
        XCTAssertFalse(MirsaAISourceWatcher.isNewer(available: "2.0", than: "2.0.0"))
        let alerts = MirsaAISourceWatcher.alerts(
            installed: [(name: "App", bundleID: "com.a", version: "1.0"), (name: "Same", bundleID: "com.same", version: "2.0")],
            feed: [(name: "App", bundleID: "com.a", version: "1.1", sourceName: "src"),
                   (name: "Same", bundleID: "com.same", version: "2.0", sourceName: "src"),
                   (name: "Other", bundleID: "com.other", version: "9.0", sourceName: "src")]
        )
        XCTAssertEqual(alerts.map(\.bundleID), ["com.a"])
        XCTAssertEqual(alerts.first?.availableVersion, "1.1")
        let payload = MirsaAISourceWatcher.payload(alerts, now: Date())
        XCTAssertEqual(payload["autoInstall"] as? Bool, false)
    }

    func testBiometricPolicyAndBranding() {
        for tool in [MirsaAITools.installIPA, MirsaAITools.deleteContainer, MirsaAITools.restoreBackup, MirsaAITools.cleanupCaches, MirsaAITools.transferContainer] {
            XCTAssertTrue(MirsaAIBiometricPolicy.requiresBiometric(tool: tool), tool)
        }
        XCTAssertFalse(MirsaAIBiometricPolicy.requiresBiometric(tool: MirsaAITools.listContainers))
        XCTAssertFalse(MirsaAIBiometricPolicy.requiresBiometric(tool: MirsaAITools.renewApps))

        let dirty = "Muse and درغام and كات via relay and MCP team"
        XCTAssertTrue(MirsaAIBranding.containsForbidden(dirty))
        let clean = MirsaAIBranding.sanitizeUserFacing(dirty)
        XCTAssertFalse(MirsaAIBranding.containsForbidden(clean))
        XCTAssertFalse(MirsaAIBranding.containsForbidden("Mirsa AI is working on your request"))
        XCTAssertFalse(MirsaAIBranding.containsForbidden("مرسى AI عم تشتغل على طلبك"))
        XCTAssertFalse(MirsaAIBranding.containsForbidden("application"))
    }
}
