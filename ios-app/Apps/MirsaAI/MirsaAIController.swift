import Foundation
import Network
import UserNotifications

// MARK: - Pending approvals & chat models

struct MirsaAIPendingApproval: Codable, Identifiable, Equatable {
    static let kindTool = "tool"
    static let kindCrashSend = "send_crash_log"

    var id: UUID
    var createdAt: Date
    var deadline: Date
    var kind: String
    var crashID: String?
    var memberID: String?
    var memberName: String
    var tool: String
    var summary: String
    var arguments: [String: String]
    var requestFrameID: String?
    var rpcID: String?

    var isCrashSend: Bool { kind == Self.kindCrashSend }
}

struct MirsaAIChatLine: Identifiable, Equatable {
    let id: UUID
    let date: Date
    let fromOwner: Bool
    let text: String
}

enum MirsaAIToolArguments {
    static func httpsURL(_ raw: String?) -> URL? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }
}

/// Live network snapshot for the Wi-Fi-only scheduled renewal rule.
@MainActor
final class MirsaAINetworkMonitor {
    static let shared = MirsaAINetworkMonitor()
    private let monitor = NWPathMonitor()
    private var started = false
    private(set) var snapshot: MirsaAINetworkSnapshot = .unknown

    func start() {
        guard !started else { return }
        started = true
        monitor.pathUpdateHandler = { [weak self] path in
            let next = MirsaAINetworkSnapshot(
                isConnected: path.status == .satisfied,
                isWiFi: path.usesInterfaceType(.wifi),
                isExpensive: path.isExpensive,
                isConstrained: path.isConstrained
            )
            Task { @MainActor in self?.snapshot = next }
        }
        monitor.start(queue: DispatchQueue(label: "mirsa.ai.network", qos: .utility))
    }

    func currentSnapshot(timeoutMs: Int = 1500) async -> MirsaAINetworkSnapshot {
        start()
        var waited = 0
        while snapshot == .unknown && waited < timeoutMs {
            try? await Task.sleep(nanoseconds: 100_000_000)
            waited += 100
        }
        return snapshot
    }
}

// MARK: - Mirsa AI controller (relay session, approvals, audit, Muse, schedule)

@MainActor
final class MirsaAIController: ObservableObject {
    static let shared = MirsaAIController()

    static let enabledKey = "mirsa.ai.enabled.v1"
    static let relayKey = "mirsa.ai.relayURL.v1"
    static let auditKey = "mirsa.ai.audit.v1"
    static let pendingKey = "mirsa.ai.pending.v1"
    static let scheduleKey = "mirsa.ai.schedule.v1"
    static let liwanKey = "mirsa.ai.liwan.room.v1"
    static let liwanSeenKey = "mirsa.ai.liwan.seen.v1"
    static let expiryFingerprintKey = "mirsa.ai.expiry.fp.v1"
    static let expiryAlertAtKey = "mirsa.ai.expiry.at.v1"
    static let outboxKey = "mirsa.ai.outbox.v1"
    static let seenInboundKey = "mirsa.ai.seenInbound.v1"

    let memberStore: MirsaAIMemberStore
    let services: MirsaAIHostServices
    let preferences: MirsaAIPreferencesMemory
    let biometric: MirsaAIBiometricAuthenticator
    let ocr: MirsaAIOCREngine
    private let transport: MirsaAITransport
    private let defaults: UserDefaults
    private let clock: () -> Date
    private let allowInsecureLoopback: Bool
    let approvalTimeout: TimeInterval
    let museTimeout: TimeInterval
    let heartbeatInterval: TimeInterval
    let gemini: MirsaAIGeminiAdapter

    // Published state
    @Published private(set) var enabled = false
    @Published private(set) var relayURLString = ""
    @Published private(set) var connectionState: MirsaAIConnectionState = .disabled
    @Published private(set) var pendingApprovals: [MirsaAIPendingApproval] = []
    @Published private(set) var auditLog: [MirsaMCPAuditRecord] = []
    @Published private(set) var schedule = MirsaAIScheduleSettings()
    @Published private(set) var chatLines: [MirsaAIChatLine] = []
    @Published private(set) var museTasks: [MirsaAIMuseTask] = []
    @Published private(set) var liwanRoomID = ""
    @Published private(set) var lastError: String?
    @Published private(set) var lastExpiryAlertAt: Date?
    @Published private(set) var lastMorningReport: String?

    // Server-verified owner state (fail-closed). Only GET /v1/mirsa-ai/session
    // can promote serverRole to .owner; a local toggle or cached flag never can.
    @Published private(set) var serverRole: MirsaAIServerRole = .unknown
    @Published private(set) var serverCanAccessAdmin = false
    @Published private(set) var serverCanRunTools = false
    @Published private(set) var serverDeviceId = ""
    @Published private(set) var serverConnected = false
    @Published private(set) var serverConfig: MirsaAIServerConfig?
    @Published private(set) var serverTokens: [MirsaAIServerToken] = []
    @Published private(set) var serverAuditEntries: [MirsaAIServerAuditEntry] = []
    @Published private(set) var adminSheetUnlocked = false
    @Published private(set) var adminNotice: String?
    @Published private(set) var lastOwnerServerPing: MirsaAIOwnerServerPing?

    let serverAPI: MirsaAIServerAPI
    private let deviceCredentials: MirsaAIDeviceCredentialStore
    private let deviceIDProvider: () -> String

    // Private state
    private var sessionGeneration = 0
    private var reconnectTask: Task<Void, Never>?
    private var outbox: [MirsaAIOutboundMessage] = []
    private var lastAckStates: [String: String] = [:]
    private var seenInboundMessageIDs: [String] = []
    private var pingAnswers: [String: Date] = [:]
    private var reconnectAttempt = 0
    private(set) var reconnectCount = 0
    private var everOpened = false
    private var lastInboundAt: Date?
    private var heartbeatTask: Task<Void, Never>?
    private var timeoutTasks: [UUID: Task<Void, Never>] = [:]
    private var museBatchID: UUID?
    private var museRequestText = ""
    private var museTimeoutTask: Task<Void, Never>?
    private var expiryFingerprint: String?
    private var sourceWatchFingerprint: String?
    private var seenLiwanIDs: [String] = []

    init(memberStore: MirsaAIMemberStore? = nil,
         services: MirsaAIHostServices? = nil,
         transport: MirsaAITransport? = nil,
         defaults: UserDefaults = .standard,
         clock: @escaping () -> Date = { Date() },
         allowInsecureLoopback: Bool = false,
         approvalTimeout: TimeInterval = MirsaAIProtocol.approvalTimeoutSeconds,
         museTimeout: TimeInterval = 12,
         heartbeatInterval: TimeInterval = 25,
         preferences: MirsaAIPreferencesMemory? = nil,
         biometric: MirsaAIBiometricAuthenticator? = nil,
         ocr: MirsaAIOCREngine? = nil,
         gemini: MirsaAIGeminiAdapter? = nil,
         serverAPI: MirsaAIServerAPI? = nil,
         deviceCredentials: MirsaAIDeviceCredentialStore? = nil,
         deviceIDProvider: (() -> String)? = nil) {
        self.memberStore = memberStore ?? MirsaAIMemberStore()
        self.services = services ?? MirsaAILiveServices.shared
        self.transport = transport ?? MirsaAIWebSocketTransport()
        self.defaults = defaults
        self.clock = clock
        self.allowInsecureLoopback = allowInsecureLoopback
        self.approvalTimeout = approvalTimeout
        self.museTimeout = museTimeout
        self.heartbeatInterval = heartbeatInterval
        self.gemini = gemini ?? MirsaAIGeminiFreeAdapter.shared
        self.preferences = preferences ?? MirsaAIPreferencesMemory.shared
        self.biometric = biometric ?? MirsaAILocalAuthBiometric()
        self.ocr = ocr ?? MirsaAIVisionOCREngine.shared
        self.serverAPI = serverAPI ?? MirsaAIHTTPServerAPI()
        self.deviceCredentials = deviceCredentials ?? MirsaAIKeychainDeviceCredentialStore()
        self.deviceIDProvider = deviceIDProvider ?? { MirsaDeviceIdentity.deviceID() }

        enabled = defaults.bool(forKey: Self.enabledKey)
        relayURLString = defaults.string(forKey: Self.relayKey) ?? ""
        liwanRoomID = defaults.string(forKey: Self.liwanKey) ?? ""
        seenLiwanIDs = (defaults.array(forKey: Self.liwanSeenKey) as? [String]) ?? []
        if let data = defaults.data(forKey: Self.auditKey),
           let decoded = try? JSONDecoder().decode([MirsaMCPAuditRecord].self, from: data) {
            auditLog = decoded
        }
        if let data = defaults.data(forKey: Self.pendingKey),
           let decoded = try? JSONDecoder().decode([MirsaAIPendingApproval].self, from: data) {
            pendingApprovals = decoded
        }
        if let data = defaults.data(forKey: Self.scheduleKey),
           let decoded = try? JSONDecoder().decode(MirsaAIScheduleSettings.self, from: data) {
            schedule = decoded
        }
        expiryFingerprint = defaults.string(forKey: Self.expiryFingerprintKey)
        if let data = defaults.data(forKey: Self.outboxKey),
           let decoded = try? JSONDecoder().decode([MirsaAIOutboundMessage].self, from: data) {
            outbox = decoded
        }
        seenInboundMessageIDs = (defaults.array(forKey: Self.seenInboundKey) as? [String]) ?? []
        let alertAt = defaults.double(forKey: Self.expiryAlertAtKey)
        if alertAt > 0 { lastExpiryAlertAt = Date(timeIntervalSince1970: alertAt) }
        connectionState = enabled ? .idle : .disabled

        self.transport.onOpen = { [weak self] in Task { @MainActor in self?.handleOpen() } }
        self.transport.onClose = { [weak self] reason in Task { @MainActor in self?.handleClose(reason) } }
        self.transport.onMessage = { [weak self] data in Task { @MainActor in self?.handleFrame(data) } }
    }

    /// Called once from app startup. Registers notification actions and reconnects
    /// only if the owner had enabled Mirsa AI before (Kill Switch persists off).
    func start() {
        MirsaAIApprovalNotifications.registerCategories()
        Task { [weak self] in
            await self?.publishWidgetSnapshot()
            await self?.purgeTrash()
        }
        guard enabled else { return }
        guard let url = validatedRelayURL() else { return }
        connect(url)
        let now = clock()
        for pending in pendingApprovals where pending.deadline > now {
            scheduleApprovalTimeout(pending.id, deadline: pending.deadline, generation: sessionGeneration)
            Task { await MirsaAIApprovalNotifications.postApprovalRequest(pending) }
        }
    }

    // MARK: Enable / kill switch / relay URL

    @discardableResult
    func setEnabled(_ on: Bool) -> Bool {
        guard on != enabled else { return true }
        if on {
            guard let url = validatedRelayURL() else { return false }
            enabled = true
            defaults.set(true, forKey: Self.enabledKey)
            lastError = nil
            connectionState = .idle
            connect(url)
            return true
        }
        disable(auditTool: "mcp.disable", summary: tr("MCP disabled by owner", "MCP معطّل من المالك"))
        return true
    }

    /// Instant kill switch: tears down the outbound session, disables completely,
    /// rejects queued/in-flight calls immediately and reports them to the relay.
    func killSwitch() {
        disable(auditTool: "kill_switch", summary: tr("Kill switch: disconnected and disabled", "مفتاح الإيقاف: انفصل وانعطّل"))
    }

    private func disable(auditTool: String, summary: String) {
        let wasActive = enabled || connectionState != .disabled || transport.isConnected
        sessionGeneration &+= 1
        enabled = false
        defaults.set(false, forKey: Self.enabledKey)
        reconnectTask?.cancel()
        reconnectTask = nil
        museTimeoutTask?.cancel()
        museTimeoutTask = nil
        for task in timeoutTasks.values { task.cancel() }
        timeoutTasks.removeAll()
        let queued = pendingApprovals
        pendingApprovals.removeAll()
        persistPending()
        for item in queued {
            record(memberName: item.memberName, memberID: item.memberID, tool: item.tool,
                   summary: "\(item.summary) — disabled before execution", result: .disabled)
            sendResult(requestId: item.id.uuidString, memberID: item.memberID, memberName: item.memberName,
                       status: "denied", reason: "disabled", summary: "MCP is disabled", isError: true)
            MirsaAIApprovalNotifications.clearApprovalRequest(id: item.id.uuidString)
        }
        heartbeatTask?.cancel()
        heartbeatTask = nil
        outbox.removeAll()
        persistOutbox()
        transport.disconnect()
        connectionState = .disabled
        if wasActive || auditTool == "kill_switch" {
            record(memberName: "owner", memberID: nil, tool: auditTool, summary: summary, result: .disabled)
        }
    }

    /// Validates and stores the relay URL. Returns a localized error, or nil on success.
    @discardableResult
    func updateRelayURL(_ raw: String) -> String? {
        do {
            _ = try MirsaAIRelayURL.validate(raw, allowInsecureLoopback: allowInsecureLoopback)
            relayURLString = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            defaults.set(relayURLString, forKey: Self.relayKey)
            lastError = nil
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func validatedRelayURL() -> URL? {
        do {
            return try MirsaAIRelayURL.validate(relayURLString, allowInsecureLoopback: allowInsecureLoopback)
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    func setLiwanRoom(_ raw: String) {
        let cleaned = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        liwanRoomID = cleaned
        defaults.set(cleaned, forKey: Self.liwanKey)
    }

    // MARK: Connection

    private func connect(_ url: URL) {
        reconnectTask?.cancel()
        reconnectTask = nil
        sessionGeneration &+= 1
        connectionState = .connecting
        transport.connect(to: url)
    }

    private func handleOpen() {
        guard enabled else {
            transport.disconnect()
            connectionState = .disabled
            return
        }
        if everOpened { reconnectCount += 1 }
        everOpened = true
        reconnectAttempt = 0
        reconnectTask?.cancel()
        reconnectTask = nil
        lastInboundAt = clock()
        connectionState = .connected
        lastError = nil
        if let hello = MirsaAIRelayFrame.encode(MirsaAIRelayFrame.hello()) { transport.send(hello) }
        flushOutbox()
        startHeartbeat()
        Task { [weak self] in await self?.checkExpiryAlerts() }
        // Re-verify the server-side role whenever the relay connection opens.
        Task { [weak self] in await self?.refreshServerSession() }
    }

    private func handleClose(_ reason: String?) {
        heartbeatTask?.cancel()
        heartbeatTask = nil
        guard enabled else {
            connectionState = .disabled
            return
        }
        if let reason, !reason.isEmpty { lastError = String(reason.prefix(160)) }
        connectionState = .reconnecting
        guard reconnectTask == nil else { return }
        reconnectAttempt += 1
        let delay = MirsaAIRelayBackoff.delay(attempt: reconnectAttempt)
        reconnectTask = Task { [weak self] in
            let nanos = UInt64(max(0.01, delay) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled, let self else { return }
            self.reconnectTask = nil
            guard self.enabled, let url = self.validatedRelayURL() else { return }
            self.connect(url)
        }
    }

    private func startHeartbeat() {
        heartbeatTask?.cancel()
        let interval = max(0.05, heartbeatInterval)
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                guard self.enabled, self.transport.isConnected else { return }
                let now = self.clock()
                if let last = self.lastInboundAt, now.timeIntervalSince(last) > interval * 2.5 {
                    self.transport.disconnect()
                    self.handleClose("heartbeat timeout")
                    return
                }
                self.sendFrame(["type": "ping", "id": "hb-" + String(UUID().uuidString.prefix(8))])
            }
        }
    }

    /// Frames are stored in a durable queue (queued → sent → delivered → acked by
    /// messageId). While disconnected they stay queued and flush on the next open
    /// (honest queued-pull on wake/reconnect; iOS suspends background sockets).
    private func sendFrame(_ object: [String: Any], messageID: String? = nil) {
        var frame = object
        let mid = messageID ?? (frame["messageId"] as? String) ?? (frame["id"] as? String) ?? ("msg-" + UUID().uuidString)
        frame["messageId"] = mid
        guard let data = MirsaAIRelayFrame.encode(frame) else { return }
        if outbox.contains(where: { $0.messageId == mid }) { return }
        let message = MirsaAIOutboundMessage(messageId: mid, createdAt: clock(), data: data, state: "queued", attempts: 0, sentAt: nil, deliveredAt: nil, ackedAt: nil)
        outbox.append(message)
        if outbox.count > 200 { outbox.removeFirst(outbox.count - 200) }
        persistOutbox()
        flushOutbox()
    }

    private func flushOutbox() {
        guard transport.isConnected else { return }
        var changed = false
        for index in outbox.indices where outbox[index].state == "queued" {
            transport.send(outbox[index].data)
            outbox[index].state = "sent"
            outbox[index].attempts += 1
            outbox[index].sentAt = clock()
            changed = true
        }
        if changed { persistOutbox() }
    }

    private func persistOutbox() {
        if let data = try? JSONEncoder().encode(outbox) { defaults.set(data, forKey: Self.outboxKey) }
    }

    /// Per-message ACK tracking: delivered → acked, de-duplicated by messageId.
    private func handleAck(messageId: String, state: String, at: Date) {
        lastAckStates[messageId] = state
        if lastAckStates.count > 500 { lastAckStates.removeAll() }
        guard let index = outbox.firstIndex(where: { $0.messageId == messageId }) else { return }
        if state == "delivered" {
            if outbox[index].state == "queued" || outbox[index].state == "sent" {
                outbox[index].state = "delivered"
                outbox[index].deliveredAt = at
                persistOutbox()
            }
        } else if state == "acked" {
            outbox[index].state = "acked"
            outbox[index].ackedAt = at
            outbox.removeAll { $0.messageId == messageId && $0.state == "acked" }
            persistOutbox()
        }
    }

    // MARK: Incoming frames

    private func handleFrame(_ data: Data) {
        Task { @MainActor [weak self] in await self?.processFrame(data) }
    }

    /// Internal entry point used by the transport and by hosted tests.
    func processFrame(_ data: Data) async {
        guard enabled else { return }
        guard let frame = MirsaAIRelayFrame.decode(data) else { return }
        lastInboundAt = clock()
        let type = (frame["type"] as? String) ?? ""
        let messageId = frame["messageId"] as? String
        switch type {
        case "ping":
            if let id = frame["id"] as? String { sendFrame(["type": "pong", "id": id]) }
        case "pong":
            if let id = frame["id"] as? String { pingAnswers[id] = clock() }
        case "ack", "delivered":
            if let messageId { handleAck(messageId: messageId, state: type == "ack" ? "acked" : "delivered", at: clock()) }
            if let messageId { pingAnswers[messageId] = clock() }
        case "request", "event":
            if let messageId {
                if seenInboundMessageIDs.contains(messageId) { return }
                seenInboundMessageIDs.append(messageId)
                if seenInboundMessageIDs.count > 500 { seenInboundMessageIDs.removeFirst(seenInboundMessageIDs.count - 500) }
                defaults.set(seenInboundMessageIDs, forKey: Self.seenInboundKey)
            }
            if type == "request" { await processRequest(frame) } else { await processEvent(frame) }
        default:
            break
        }
    }

    private func processEvent(_ frame: [String: Any]) async {
        let name = (frame["event"] as? String) ?? ""
        let payload = (frame["payload"] as? [String: Any]) ?? [:]
        switch name {
        case "task_result":
            await handleMuseTaskResult(payload)
        case "liwan.message":
            handleInboundLiwan(payload)
        default:
            break
        }
    }

    private func processRequest(_ frame: [String: Any]) async {
        let frameID = (frame["id"] as? String) ?? ""
        guard let body = frame["body"] as? [String: Any] else {
            sendFrame(MirsaAIRelayFrame.response(id: frameID, body: Self.rpcError(id: NSNull(), code: -32600, message: "Invalid request frame.")))
            return
        }
        let rpcID = body["id"] ?? NSNull()
        let method = (body["method"] as? String) ?? ""
        let auth = (frame["authorization"] as? String) ?? ""
        let token = auth.hasPrefix("Bearer ") ? String(auth.dropFirst(7)) : ""
        guard !token.isEmpty else {
            record(memberName: "unknown", memberID: nil, tool: method.isEmpty ? "request" : method,
                   summary: "missing bearer token", result: .denied)
            sendFrame(MirsaAIRelayFrame.response(id: frameID, body: Self.rpcError(id: rpcID, code: -32001, message: "Unauthorized.")))
            return
        }
        switch memberStore.authenticate(token: token, now: clock()) {
        case .rejected:
            record(memberName: "unknown", memberID: nil, tool: method.isEmpty ? "request" : method,
                   summary: "invalid token", result: .denied)
            sendFrame(MirsaAIRelayFrame.response(id: frameID, body: Self.rpcError(id: rpcID, code: -32001, message: "Unauthorized.")))
        case .revoked(let member):
            record(memberName: member.name, memberID: member.id.uuidString, tool: method.isEmpty ? "request" : method,
                   summary: "revoked member token", result: .revokedToken)
            sendFrame(MirsaAIRelayFrame.response(id: frameID, body: Self.rpcError(id: rpcID, code: -32001, message: "Token revoked.")))
        case .authorized(let member):
            await processAuthorizedRequest(member: member, frameID: frameID, rpcID: rpcID, method: method,
                                           params: (body["params"] as? [String: Any]) ?? [:])
        }
    }

    private func processAuthorizedRequest(member: MirsaAIMember, frameID: String, rpcID: Any, method: String, params: [String: Any]) async {
        switch method {
        case "initialize":
            record(memberName: member.name, memberID: member.id.uuidString, tool: "initialize", summary: "session opened", result: .succeeded)
            let result: [String: Any] = [
                "protocolVersion": MirsaAIProtocol.protocolVersion,
                "serverInfo": [
                    "name": MirsaAIProtocol.serverName, "title": MirsaAIProtocol.serverTitle,
                    "version": MirsaAIProtocol.serverVersion, "creator": MirsaAIProtocol.creator,
                ],
                "instructions": MirsaAIProtocol.instructions,
                "capabilities": ["tools": [:] as [String: Any]],
            ]
            sendFrame(MirsaAIRelayFrame.response(id: frameID, body: ["jsonrpc": "2.0", "id": rpcID, "result": result]))
        case "ping":
            sendFrame(MirsaAIRelayFrame.response(id: frameID, body: ["jsonrpc": "2.0", "id": rpcID, "result": [:] as [String: Any]]))
        case "tools/list":
            let visible = MirsaAITools.all.filter { member.allows($0) }
            let tools: [[String: Any]] = visible.map { def in
                ["name": def.name, "description": def.description, "inputSchema": Self.schema(def),
                 "requiresOwnerApproval": def.requiresOwnerApproval]
            }
            record(memberName: member.name, memberID: member.id.uuidString, tool: "tools/list", summary: "\(tools.count) tools", result: .succeeded)
            sendFrame(MirsaAIRelayFrame.response(id: frameID, body: ["jsonrpc": "2.0", "id": rpcID, "result": ["tools": tools]]))
        case "tools/call":
            guard let name = params["name"] as? String, let def = MirsaAITools.definition(name) else {
                sendFrame(MirsaAIRelayFrame.response(id: frameID, body: Self.rpcError(id: rpcID, code: -32602, message: "Unknown tool.")))
                return
            }
            let args = Self.normalizeArguments(params["arguments"])
            let bytes = args.values.reduce(0) { $0 + $1.utf8.count }
            guard args.count <= 32, bytes <= MirsaAIProtocol.maxToolArgumentBytes else {
                sendFrame(MirsaAIRelayFrame.response(id: frameID, body: Self.rpcError(id: rpcID, code: -32602, message: "Arguments too large.")))
                return
            }
            guard member.allows(def) else {
                let text = member.isCoordinatorFlag ? "coordinator cannot run mutating tools" : "role \(member.role.rawValue) does not allow \(def.scope.rawValue)"
                record(memberName: member.name, memberID: member.id.uuidString, tool: name,
                       summary: text, result: .denied)
                sendFrame(MirsaAIRelayFrame.response(id: frameID, body: Self.rpcError(id: rpcID, code: -32003, message: "Role does not allow this tool.")))
                return
            }
            if def.requiresOwnerApproval {
                await enqueueApproval(member: member, tool: def, arguments: args, frameID: frameID, rpcID: rpcID)
            } else {
                let generation = sessionGeneration
                let outcome = await executeTool(name: name, arguments: args)
                guard generation == sessionGeneration, enabled else {
                    record(memberName: member.name, memberID: member.id.uuidString, tool: name,
                           summary: "\(outcome.summary) — discarded: disabled", result: .disabled)
                    return
                }
                record(memberName: member.name, memberID: member.id.uuidString, tool: name,
                       summary: outcome.summary, result: outcome.ok ? .succeeded : .failed)
                sendFrame(MirsaAIRelayFrame.response(id: frameID, body: Self.toolResultJSONRPC(id: rpcID, outcome: outcome)))
            }
        default:
            sendFrame(MirsaAIRelayFrame.response(id: frameID, body: Self.rpcError(id: rpcID, code: -32601, message: "Method not found.")))
        }
    }

    // MARK: Approval flow

    private func enqueueApproval(member: MirsaAIMember, tool def: MirsaAIToolDefinition, arguments: [String: String], frameID: String, rpcID: Any) async {
        guard pendingApprovals.count < MirsaAIProtocol.maxPendingApprovals else {
            sendFrame(MirsaAIRelayFrame.response(id: frameID, body: Self.rpcError(id: rpcID, code: -32004, message: "Too many pending approvals.")))
            return
        }
        let now = clock()
        let pending = MirsaAIPendingApproval(
            id: UUID(), createdAt: now, deadline: now.addingTimeInterval(approvalTimeout),
            kind: MirsaAIPendingApproval.kindTool, crashID: nil,
            memberID: member.id.uuidString, memberName: member.name, tool: def.name,
            summary: Self.summarizeCall(tool: def.name, arguments: arguments),
            arguments: arguments, requestFrameID: frameID, rpcID: Self.rpcIDString(rpcID)
        )
        pendingApprovals.append(pending)
        persistPending()
        record(memberName: member.name, memberID: member.id.uuidString, tool: def.name,
               summary: "waiting approval: \(pending.summary)", result: .pendingApproval)
        sendFrame(MirsaAIRelayFrame.response(id: frameID, body: [
            "jsonrpc": "2.0", "id": rpcID,
            "result": ["status": "pending_owner_approval", "requestId": pending.id.uuidString,
                       "expiresAt": MirsaAIJSON.iso(pending.deadline)] as [String: Any],
        ]))
        await MirsaAIApprovalNotifications.postApprovalRequest(pending)
        scheduleApprovalTimeout(pending.id, deadline: pending.deadline, generation: sessionGeneration)
    }

    private func scheduleApprovalTimeout(_ id: UUID, deadline: Date, generation: Int) {
        timeoutTasks[id]?.cancel()
        let seconds = max(0.05, deadline.timeIntervalSinceNow)
        timeoutTasks[id] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.timeoutTasks[id] = nil
            guard generation == self.sessionGeneration else { return }
            await self.expireApproval(id: id, now: self.clock())
        }
    }

    /// Timeout → treated as denial: nothing executes, audited, reported back.
    func expireApproval(id: UUID, now: Date) async {
        guard let index = pendingApprovals.firstIndex(where: { $0.id == id }) else { return }
        let pending = pendingApprovals[index]
        guard now >= pending.deadline else { return }
        pendingApprovals.remove(at: index)
        persistPending()
        timeoutTasks[id]?.cancel()
        timeoutTasks[id] = nil
        record(memberName: pending.memberName, memberID: pending.memberID, tool: pending.tool,
               summary: "\(pending.summary) — timed out, nothing executed", result: .timedOut)
        sendResult(requestId: pending.id.uuidString, memberID: pending.memberID, memberName: pending.memberName,
                   status: "denied", reason: "timed_out", summary: "Approval timed out; nothing executed", isError: true)
        MirsaAIApprovalNotifications.clearApprovalRequest(id: pending.id.uuidString)
    }

    /// Owner tapped Approve. Executes the queued tool (after the pre-change backup gate).
    func approve(pendingID: UUID) async {
        guard let index = pendingApprovals.firstIndex(where: { $0.id == pendingID }) else { return }
        let pending = pendingApprovals.remove(at: index)
        persistPending()
        timeoutTasks[pending.id]?.cancel()
        timeoutTasks[pending.id] = nil
        MirsaAIApprovalNotifications.clearApprovalRequest(id: pending.id.uuidString)
        if !enabled && pending.memberID != nil {
            record(memberName: pending.memberName, memberID: pending.memberID, tool: pending.tool,
                   summary: "\(pending.summary) — disabled before execution", result: .disabled)
            return
        }
        let now = clock()
        guard now < pending.deadline else {
            record(memberName: pending.memberName, memberID: pending.memberID, tool: pending.tool,
                   summary: "\(pending.summary) — timed out, nothing executed", result: .timedOut)
            sendResult(requestId: pending.id.uuidString, memberID: pending.memberID, memberName: pending.memberName,
                       status: "denied", reason: "timed_out", summary: "Approval timed out; nothing executed", isError: true)
            return
        }
        let generation = sessionGeneration
        if pending.isCrashSend {
            guard enabled else {
                record(memberName: "owner", memberID: nil, tool: "crash.send", summary: "\(pending.summary) — disabled", result: .disabled)
                return
            }
            let crashID = pending.crashID ?? pending.arguments["id"] ?? ""
            let text = await services.crashLogText(id: crashID)
            guard generation == sessionGeneration, enabled else {
                record(memberName: pending.memberName, memberID: pending.memberID, tool: pending.tool,
                       summary: "\(pending.summary) — disabled", result: .disabled)
                return
            }
            guard let text, !text.isEmpty else {
                record(memberName: "owner", memberID: nil, tool: "crash.send", summary: "crash log missing or empty", result: .failed)
                return
            }
            let redacted = MirsaAILiwan.redact(text)
            sendFrame(MirsaAIRelayFrame.event("crash_log", payload: [
                "crashID": crashID, "requestId": pending.id.uuidString, "text": redacted,
            ]))
            record(memberName: "owner", memberID: nil, tool: "crash.send",
                   summary: "sent redacted crash log \(crashID.prefix(12)) after approval (\(redacted.utf8.count) bytes)", result: .succeeded)
            appendChatLine(fromOwner: false, text: MirsaAIMuseText.crashSentNotice)
            return
        }
        if let memberID = pending.memberID, let uuid = UUID(uuidString: memberID),
           let member = memberStore.member(id: uuid), !member.isActive {
            record(memberName: pending.memberName, memberID: pending.memberID, tool: pending.tool,
                   summary: "\(pending.summary) — revoked before approval", result: .revokedToken)
            sendResult(requestId: pending.id.uuidString, memberID: pending.memberID, memberName: pending.memberName,
                       status: "denied", reason: "revoked_token", summary: "Member token revoked; nothing executed", isError: true)
            return
        }
        if MirsaAIBiometricPolicy.requiresBiometric(tool: pending.tool) {
            let reason = tr5("Confirm to run: \(pending.summary)", "أكّد لتنفيذ: \(pending.summary)", de: "Bestätigen für: \(pending.summary)", ckb: "دڵنیابەرەوە بۆ: \(pending.summary)", kmr: "Piştrast bike ji bo: \(pending.summary)")
            let passed = await biometric.authenticate(reason: reason)
            guard passed else {
                record(memberName: pending.memberName, memberID: pending.memberID, tool: pending.tool,
                       summary: "biometric check failed — nothing executed: \(pending.summary)", result: .denied)
                sendResult(requestId: pending.id.uuidString, memberID: pending.memberID, memberName: pending.memberName,
                           status: "denied", reason: "biometric_failed", summary: "Biometric confirmation failed; nothing executed", isError: true)
                appendChatLine(fromOwner: false, text: tr5("Face ID confirmation failed. Nothing was executed.", "فشل تأكيد Face ID. ما انفّذ شي.", de: "Face ID Bestätigung fehlgeschlagen. Nichts wurde ausgeführt.", ckb: "دڵنیابوونەوەی Face ID شکست خوارد. هیچ شتێک جێبەجێ نەکرا.", kmr: "Piştrastkirina Face ID têk çû. Tiştek nehat cîbicîkirin."))
                return
            }
        }
        if generation != sessionGeneration || (pending.memberID != nil && !enabled) {
            record(memberName: pending.memberName, memberID: pending.memberID, tool: pending.tool,
                   summary: "\(pending.summary) — disabled before execution", result: .disabled)
            return
        }
        let outcome = await executeTool(name: pending.tool, arguments: pending.arguments)
        guard generation == sessionGeneration else {
            record(memberName: pending.memberName, memberID: pending.memberID, tool: pending.tool,
                   summary: "\(outcome.summary) — discarded: disabled", result: .disabled)
            return
        }
        record(memberName: pending.memberName, memberID: pending.memberID, tool: pending.tool,
               summary: outcome.summary, result: outcome.ok ? .succeeded : .failed)
        sendResult(requestId: pending.id.uuidString, memberID: pending.memberID, memberName: pending.memberName,
                   status: outcome.ok ? "succeeded" : "failed", reason: outcome.ok ? nil : "failed",
                   summary: outcome.summary, text: outcome.json, isError: !outcome.ok)
    }

    /// Owner tapped Deny (or the bubble's deny): nothing executes; denial is logged and reported.
    func deny(pendingID: UUID) {
        guard let index = pendingApprovals.firstIndex(where: { $0.id == pendingID }) else { return }
        let pending = pendingApprovals.remove(at: index)
        persistPending()
        timeoutTasks[pending.id]?.cancel()
        timeoutTasks[pending.id] = nil
        MirsaAIApprovalNotifications.clearApprovalRequest(id: pending.id.uuidString)
        record(memberName: pending.memberName, memberID: pending.memberID, tool: pending.tool,
               summary: "denied by owner: \(pending.summary)", result: .denied)
        sendResult(requestId: pending.id.uuidString, memberID: pending.memberID, memberName: pending.memberName,
                   status: "denied", reason: "denied_by_owner", summary: "Denied by owner; nothing executed", isError: true)
    }

    /// Notification action handler: `MIRSA_AI_APPROVE` approves, `MIRSA_AI_DENY` denies.
    func handleNotificationAction(actionIdentifier: String, requestIdentifier: String) async {
        let prefix = MirsaAIApprovalNotifications.requestIDPrefix
        guard requestIdentifier.hasPrefix(prefix),
              let id = UUID(uuidString: String(requestIdentifier.dropFirst(prefix.count))) else { return }
        switch actionIdentifier {
        case MirsaAIApprovalNotifications.actionApprove:
            await approve(pendingID: id)
        case MirsaAIApprovalNotifications.actionDeny:
            deny(pendingID: id)
        default:
            break
        }
    }

    /// Owner-initiated crash-log send: creates an approval item; nothing leaves the
    /// device until the owner approves it.
    @discardableResult
    func requestCrashLogSend(crashID: String) async -> MirsaAIPendingApproval? {
        guard enabled else { return nil }
        let logs = await services.crashLogs()
        guard let log = logs.first(where: { $0.id == crashID }) else { return nil }
        let now = clock()
        let name = log.appName.isEmpty ? log.bundleID : log.appName
        let pending = MirsaAIPendingApproval(
            id: UUID(), createdAt: now, deadline: now.addingTimeInterval(max(approvalTimeout, 300)),
            kind: MirsaAIPendingApproval.kindCrashSend, crashID: crashID,
            memberID: nil, memberName: "owner", tool: "crash.send",
            summary: "Send redacted crash log: \(name) — \(log.reason.prefix(80))",
            arguments: ["id": crashID], requestFrameID: nil, rpcID: nil
        )
        pendingApprovals.append(pending)
        persistPending()
        record(memberName: "owner", memberID: nil, tool: "crash.send", summary: "waiting approval: \(pending.summary)", result: .pendingApproval)
        await MirsaAIApprovalNotifications.postApprovalRequest(pending)
        scheduleApprovalTimeout(pending.id, deadline: pending.deadline, generation: sessionGeneration)
        return pending
    }

    // MARK: Tool execution + mandatory pre-change backup gate

    /// Executes a tool through the host services. Every mutating tool that touches
    /// container data takes an automatic pre-change backup first; if the backup
    /// fails the operation is aborted and the handler is never called.
    func executeTool(name: String, arguments: [String: String]) async -> MirsaAIToolOutcome {
        guard let def = MirsaAITools.definition(name) else { return .failure("Unknown tool.") }
        if def.requiresPreChangeBackup {
            if let target = await services.preChangeBackupTarget(tool: name, args: arguments) {
                let gate = await services.automaticPreChangeBackup(appID: target)
                if !gate.ok {
                    return MirsaAIToolOutcome(ok: false, summary: tr("Automatic pre-change backup failed; operation aborted", "نسخة الأمان التلقائية قبل التغيير فشلت، وانلغت العملية"), payload: [
                        "aborted": true, "reason": "backup_failed", "detail": gate.summary,
                    ])
                }
            }
        }
        switch name {
        case MirsaAITools.listContainers:
            return await services.listContainers()
        case MirsaAITools.renewApps:
            let raw = (arguments["target"] ?? "all").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let target: MirsaAIRenewTarget
            if raw.isEmpty || raw == "all" {
                target = .all
            } else if raw == "mirsa" {
                target = .mirsa
            } else if let app = arguments["app"], !app.isEmpty {
                target = .app(app)
            } else {
                target = .app(arguments["target"] ?? raw)
            }
            return await services.renew(target)
        case MirsaAITools.installIPA:
            guard let url = MirsaAIToolArguments.httpsURL(arguments["url"]) else {
                return .failure("A valid https IPA URL is required.")
            }
            let asReal = (arguments["as_real"] ?? "true").lowercased() != "false"
            return await services.installIPA(url: url, asReal: asReal, replaceAppID: arguments["app"])
        case MirsaAITools.backupContainer:
            guard let app = arguments["app"], !app.isEmpty else { return .failure("Missing app bundle ID.") }
            return await services.backupContainer(appID: app)
        case MirsaAITools.restoreBackup:
            guard let app = arguments["app"], !app.isEmpty, let file = arguments["file"], !file.isEmpty else {
                return .failure("Missing app bundle ID or backup file name.")
            }
            return await services.restoreBackup(appID: app, fileName: file)
        case MirsaAITools.xrayIPA:
            guard let url = MirsaAIToolArguments.httpsURL(arguments["url"]) else {
                return .failure("A valid https IPA URL is required.")
            }
            return await services.xrayIPA(url: url)
        case MirsaAITools.diffIPA:
            guard let old = MirsaAIToolArguments.httpsURL(arguments["old_url"]),
                  let new = MirsaAIToolArguments.httpsURL(arguments["new_url"]) else {
                return .failure("Two valid https IPA URLs are required.")
            }
            return await services.diffIPA(oldURL: old, newURL: new)
        case MirsaAITools.deleteContainer:
            guard let app = arguments["app"], !app.isEmpty else { return .failure("Missing app bundle ID.") }
            return await services.deleteContainer(appID: app)
        case MirsaAITools.storageInspect:
            guard let app = arguments["app"], !app.isEmpty else { return .failure("Missing app bundle ID.") }
            return await services.storageReport(appID: app)
        case MirsaAITools.cleanupCaches:
            guard let app = arguments["app"], !app.isEmpty else { return .failure("Missing app bundle ID.") }
            return await services.cleanupCaches(appID: app)
        case MirsaAITools.transferContainer:
            guard let app = arguments["app"], !app.isEmpty else { return .failure("Missing app bundle ID.") }
            return await services.transferContainer(appID: app)
        case MirsaAITools.crashDiagnose:
            let logs = await services.crashLogs()
            let filtered: [MirsaAICrashLogEntry]
            if let id = arguments["id"], !id.isEmpty {
                filtered = logs.filter { $0.id == id }
            } else {
                filtered = logs
            }
            let rows: [[String: Any]] = filtered.prefix(10).map { log in
                var row: [String: Any] = [
                    "id": log.id, "bundleID": log.bundleID, "app": log.appName,
                    "reason": log.reason, "diagnosis": log.diagnosis,
                ]
                if let date = log.date { row["date"] = MirsaAIJSON.iso(date) }
                if let offender = log.offendingImage { row["offendingImage"] = offender }
                return row
            }
            let summary = filtered.isEmpty ? "No redacted crash logs on this device" : "Diagnosed \(min(filtered.count, 10)) crash log(s)"
            return MirsaAIToolOutcome.success(summary, payload: ["crashes": rows, "count": filtered.count])
        case MirsaAITools.coordinate:
            let request = arguments["request"] ?? ""
            let coordinators = memberStore.activeMembers.filter { $0.isCoordinatorFlag || $0.name == MirsaAIMuse.name }
            let team = memberStore.activeMembers.filter { member in !coordinators.contains(where: { $0.id == member.id }) }
            let tasks = MirsaAIMusePlanner.plan(for: request, members: team, now: clock())
            guard !tasks.isEmpty, let batchID = tasks.first?.batchID else {
                return .failure("Nothing to delegate for this request.")
            }
            museTasks.append(contentsOf: tasks)
            if museTasks.count > 100 { museTasks.removeFirst(museTasks.count - 100) }
            museBatchID = batchID
            museRequestText = request
            for task in tasks {
                var payload: [String: Any] = [
                    "taskId": task.taskId, "assignee": task.assigneeName,
                    "instruction": task.instruction, "from": MirsaAIMuse.name, "request": request,
                ]
                if let id = task.assigneeID { payload["assigneeId"] = id }
                if let tool = task.tool { payload["tool"] = tool }
                sendFrame(MirsaAIRelayFrame.event("task_assign", payload: payload))
            }
            scheduleMuseTimeout(batchID: batchID, generation: sessionGeneration)
            let rows: [[String: Any]] = tasks.map { ["taskId": $0.taskId, "assignee": $0.assigneeName, "tool": $0.tool ?? ""] }
            return MirsaAIToolOutcome.success("Delegated \(tasks.count) task(s)", payload: ["tasks": rows, "batchId": batchID.uuidString])
        default:
            return .failure("Unknown tool.")
        }
    }

    // MARK: Audit log

    func record(memberName: String, memberID: String?, tool: String, summary: String, result: MirsaMCPAuditResult) {
        let entry = MirsaMCPAuditRecord(timestamp: clock(), memberID: memberID, memberName: memberName,
                                        tool: tool, summary: String(summary.prefix(500)), result: result)
        auditLog.insert(entry, at: 0)
        if auditLog.count > MirsaAIProtocol.maxAuditEntries {
            auditLog.removeLast(auditLog.count - MirsaAIProtocol.maxAuditEntries)
        }
        if let data = try? JSONEncoder().encode(auditLog) { defaults.set(data, forKey: Self.auditKey) }
    }

    // MARK: Members

    /// Creates a member token. The token is returned once and stored only in Keychain.
    @discardableResult
    func addMember(name: String, role: MirsaMCPMemberRole) -> (member: MirsaAIMember, token: String)? {
        guard let created = memberStore.addMember(name: name, role: role) else { return nil }
        record(memberName: created.member.name, memberID: created.member.id.uuidString, tool: "member.add",
               summary: "member added with role \(role.rawValue)", result: .succeeded)
        return created
    }

    /// Individually revokes one member; queued approvals from that member are denied.
    @discardableResult
    func revokeMember(id: UUID) -> MirsaAIMember? {
        guard let member = memberStore.revoke(id, now: clock()) else { return nil }
        let queued = pendingApprovals.filter { $0.memberID == id.uuidString }
        pendingApprovals.removeAll { $0.memberID == id.uuidString }
        persistPending()
        for item in queued {
            timeoutTasks[item.id]?.cancel()
            timeoutTasks[item.id] = nil
            record(memberName: member.name, memberID: member.id.uuidString, tool: item.tool,
                   summary: "\(item.summary) — revoked before execution", result: .revokedToken)
            sendResult(requestId: item.id.uuidString, memberID: item.memberID, memberName: item.memberName,
                       status: "denied", reason: "revoked_token", summary: "Member token revoked; nothing executed", isError: true)
            MirsaAIApprovalNotifications.clearApprovalRequest(id: item.id.uuidString)
        }
        record(memberName: member.name, memberID: member.id.uuidString, tool: "token.revoke", summary: "member token revoked", result: .revokedToken)
        return member
    }

    // MARK: Muse coordinator + Liwan room sync

    func museMember() -> MirsaAIMember? {
        memberStore.activeMembers.first(where: { member in
            let lower = member.name.lowercased()
            return lower == "muse" || lower == "ميوز" || member.name == MirsaAIMuse.name
        })
    }

    /// Creates the Muse coordinator member (coordinator flag, read-only scopes +
    /// orchestration only; it can never run a mutating tool itself).
    @discardableResult
    func ensureMuseMember() -> (member: MirsaAIMember, token: String?)? {
        if let existing = museMember() { return (existing, nil) }
        guard let created = memberStore.addMember(name: MirsaAIMuse.name, role: .readOnly, isCoordinator: true) else { return nil }
        record(memberName: created.member.name, memberID: created.member.id.uuidString, tool: "member.add",
               summary: "coordinator member created (least privilege, no mutating tools)", result: .succeeded)
        return (created.member, created.token)
    }

    func museIsAvailable() -> Bool {
        enabled && transport.isConnected && museMember() != nil
    }

    /// Owner writes a request in مرسى AI chat. Muse parses it, delegates subtasks
    /// to team members, and returns a summary. If Muse is unavailable (offline,
    /// revoked, disabled or times out) chat continues directly with the team.
    @discardableResult
    func handleOwnerChatRequest(_ text: String) async -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if preferences.applyCommand(trimmed, now: clock()) {
            updateSchedule(preferences.applied(to: schedule))
        }
        appendChatLine(fromOwner: true, text: trimmed)
        if museIsAvailable(), let muse = museMember() {
            let team = memberStore.activeMembers.filter { $0.id != muse.id }
            let tasks = MirsaAIMusePlanner.plan(for: trimmed, members: team, now: clock())
            if !tasks.isEmpty, let batchID = tasks.first?.batchID {
                museTasks.append(contentsOf: tasks)
                if museTasks.count > 100 { museTasks.removeFirst(museTasks.count - 100) }
                museBatchID = batchID
                museRequestText = trimmed
                for task in tasks {
                    var payload: [String: Any] = [
                        "taskId": task.taskId, "assignee": task.assigneeName,
                        "instruction": task.instruction, "from": muse.name, "request": trimmed,
                    ]
                    if let id = task.assigneeID { payload["assigneeId"] = id }
                    if let tool = task.tool { payload["tool"] = tool }
                    sendFrame(MirsaAIRelayFrame.event("task_assign", payload: payload))
                    record(memberName: muse.name, memberID: muse.id.uuidString, tool: task.tool ?? "task.assign",
                           summary: "delegated \(task.taskId) to \(task.assigneeName): \(task.instruction)", result: .pendingApproval)
                }
                let notice = MirsaAIMuseSummarizer.planNotice(request: trimmed, tasks: tasks)
                appendChatLine(fromOwner: false, text: notice)
                mirrorLiwanOutbound(text: notice)
                scheduleMuseTimeout(batchID: batchID, generation: sessionGeneration)
                return notice
            }
        }
        // Fallback: Muse unavailable (offline, revoked, disabled, unconfigured) or no plan.
        let notice = MirsaAIMuseText.unavailableNotice
        appendChatLine(fromOwner: false, text: notice)
        mirrorLiwanOutbound(text: notice)
        let reply = await answerWithFallbackChain(trimmed, reason: "unavailable")
        return notice + "\n" + reply
    }

    /// Ordered fallback chain after a coordinator timeout/offline: Tier 1 local
    /// deterministic engine, then optional Tier 2 Gemini Free adapter (default OFF,
    /// redacted prompt only). The Audit Log records which tier answered.
    @discardableResult
    func answerWithFallbackChain(_ text: String, reason: String) async -> String {
        let command = MirsaAICommandRouter.route(text)
        let knownError = MirsaAIDiagnostics.diagnose(errorText: text) != nil
        if command != .unknown || knownError {
            let local = await handleDirectOwnerCommand(text)
            record(memberName: "system", memberID: nil, tool: "ai.fallback",
                   summary: "tier=\(MirsaAIFallbackTier.localFallback) reason=\(reason)", result: .succeeded)
            return local
        }
        if gemini.isConfigured, let answer = await gemini.explain(prompt: MirsaAIGeminiPrompt.build(for: text)), !answer.isEmpty {
            let safe = MirsaAIBranding.sanitizeUserFacing(answer)
            appendChatLine(fromOwner: false, text: safe)
            mirrorLiwanOutbound(text: safe)
            record(memberName: "system", memberID: nil, tool: "ai.fallback",
                   summary: "tier=\(MirsaAIFallbackTier.geminiFreeFallback) reason=\(reason)", result: .succeeded)
            return safe
        }
        let local = await handleDirectOwnerCommand(text)
        record(memberName: "system", memberID: nil, tool: "ai.fallback",
               summary: "tier=\(MirsaAIFallbackTier.localFallback) reason=\(reason)", result: .succeeded)
        return local
    }

    /// Direct fallback: read commands run through the same tools; mutating commands
    /// still become pending approvals (never executed directly).
    @discardableResult
    func handleDirectOwnerCommand(_ text: String) async -> String {
        if preferences.applyCommand(text, now: clock()) {
            updateSchedule(preferences.applied(to: schedule))
        }
        if let diagnosis = MirsaAIDiagnostics.diagnose(errorText: text) {
            let command = MirsaAICommandRouter.route(text)
            if command == .unknown {
                record(memberName: "owner", memberID: nil, tool: "diagnostics.text", summary: diagnosis.code, result: .succeeded)
                return postDirectReply(diagnosis.chatText)
            }
        }
        let command = MirsaAICommandRouter.route(text)
        switch command {
        case .listContainers:
            let outcome = await executeTool(name: MirsaAITools.listContainers, arguments: [:])
            record(memberName: "owner", memberID: nil, tool: MirsaAITools.listContainers, summary: outcome.summary, result: outcome.ok ? .succeeded : .failed)
            return postDirectReply(outcome.summary + "\n" + String(outcome.json.prefix(500)))
        case .storage:
            let reply = tr5("Write the app bundle ID with «storage» to see its breakdown.", "اكتب مع «مساحة» رقم التطبيق (bundle ID) لتشوف تفصيل المساحة.", de: "Schreibe die App-Bundle-ID mit „Speicher“, um die Aufschlüsselung zu sehen.", ckb: "ئایدی ئەپەکە لەگەڵ «هەڵگرتن» بنووسە بۆ بینینی دابەشکردنەکە.", kmr: "ID-a appê bi «embar» binivîse da dabeşkirinê bibînî.")
            return postDirectReply(reply)
        case .xray(let url):
            guard let url else { return postDirectReply(MirsaAICommandRouter.describe(.xray(nil))) }
            let outcome = await executeTool(name: MirsaAITools.xrayIPA, arguments: ["url": url.absoluteString])
            record(memberName: "owner", memberID: nil, tool: MirsaAITools.xrayIPA, summary: outcome.summary, result: outcome.ok ? .succeeded : .failed)
            return postDirectReply(outcome.summary + "\n" + String(outcome.json.prefix(500)))
        case .crashDiagnose:
            let outcome = await executeTool(name: MirsaAITools.crashDiagnose, arguments: [:])
            record(memberName: "owner", memberID: nil, tool: MirsaAITools.crashDiagnose, summary: outcome.summary, result: outcome.ok ? .succeeded : .failed)
            return postDirectReply(outcome.summary + "\n" + String(outcome.json.prefix(500)))
        case .backups:
            let rows = await services.backupList()
            if rows.isEmpty {
                return postDirectReply(tr5("No local container backups yet.", "ما في نسخ احتياطية محلية للحاويات لسا.", de: "Noch keine lokalen Container-Sicherungen.", ckb: "هێشتا هیچ پاشەکەوتی ناوخۆیی نییە.", kmr: "Hê tu kopiyên konteyneran ên herêmî tune."))
            }
            let lines = rows.prefix(6).map { "• \($0.appName) — \($0.fileName) (\($0.sizeBytes) bytes)\($0.isPartial ? " ⚠︎" : "")" }.joined(separator: "\n")
            return postDirectReply(lines)
        case .morningReport:
            return postDirectReply(await morningReport())
        case .auditLog:
            let recent = auditLog.prefix(5).map { "• \($0.tool) — \($0.result.rawValue) — \($0.memberName)" }.joined(separator: "\n")
            return postDirectReply(recent.isEmpty ? tr5("The audit log is empty.", "السجل فاضي.", de: "Das Audit-Protokoll ist leer.", ckb: "تۆماری وردبینی بەتاڵە.", kmr: "Tîmara auditê vala ye.") : recent)
        case .schedule:
            let state = schedule.enabled
                ? tr5("Schedule is on: \(schedule.frequency.title), \(schedule.quietStartHour):00–\(schedule.quietEndHour):00\(schedule.wifiOnly ? ", Wi-Fi only" : "").", "الجدولة مفعّلة: \(schedule.frequency.title)، \(schedule.quietStartHour):00–\(schedule.quietEndHour):00\(schedule.wifiOnly ? "، وايفاي بس" : "").", de: "Zeitplan ist aktiv: \(schedule.frequency.title), \(schedule.quietStartHour):00–\(schedule.quietEndHour):00\(schedule.wifiOnly ? ", nur WLAN" : "").", ckb: "خشتەبەندی چالاکە: \(schedule.frequency.title)، \(schedule.quietStartHour):00–\(schedule.quietEndHour):00\(schedule.wifiOnly ? "، تەنها وایفای" : "").", kmr: "Plansazî çalak e: \(schedule.frequency.title), \(schedule.quietStartHour):00–\(schedule.quietEndHour):00\(schedule.wifiOnly ? ", tenê Wi-Fi" : "").")
                : tr5("Scheduled renewal is off (default).", "الجدولة موقّفة (الافتراضي).", de: "Die geplante Erneuerung ist aus (Standard).", ckb: "نوێکردنەوەی خشتەبەندکراو ناچالاکە (بنەڕەت).", kmr: "Nûkirina plansazkirî girtî ye (standard).")
            return postDirectReply(state)
        case .renewAll, .renewMirsa, .renewApp, .install:
            return await enqueueOwnerCommand(command, originalText: text)
        case .unknown:
            return postDirectReply(MirsaAICommandRouter.describe(.unknown))
        }
    }

    private func postDirectReply(_ text: String) -> String {
        appendChatLine(fromOwner: false, text: text)
        mirrorLiwanOutbound(text: text)
        return text
    }

    private func enqueueOwnerCommand(_ command: MirsaAICommand, originalText: String) async -> String {
        let now = clock()
        var tool = MirsaAITools.renewApps
        var args: [String: String] = ["target": "all"]
        var summary = MirsaAICommandRouter.describe(command)
        switch command {
        case .renewAll:
            args = ["target": "all"]
        case .renewMirsa:
            args = ["target": "mirsa"]
        case .renewApp(let name):
            args = ["target": name]
        case .install(let url):
            tool = MirsaAITools.installIPA
            args = ["url": url?.absoluteString ?? ""]
        default:
            break
        }
        let pending = MirsaAIPendingApproval(
            id: UUID(), createdAt: now, deadline: now.addingTimeInterval(max(approvalTimeout, 300)),
            kind: MirsaAIPendingApproval.kindTool, crashID: nil, memberID: nil, memberName: "owner",
            tool: tool, summary: summary, arguments: args, requestFrameID: nil, rpcID: nil
        )
        pendingApprovals.append(pending)
        persistPending()
        record(memberName: "owner", memberID: nil, tool: tool, summary: "waiting approval: \(summary)", result: .pendingApproval)
        await MirsaAIApprovalNotifications.postApprovalRequest(pending)
        scheduleApprovalTimeout(pending.id, deadline: pending.deadline, generation: sessionGeneration)
        let reply = tr5("Waiting for your approval on iPhone: \(summary)", "بانتظار موافقتك على الآيفون: \(summary)", de: "Wartet auf deine Freigabe am iPhone: \(summary)", ckb: "چاوەڕێی پەسندکردنتە لەسەر ئایفۆن: \(summary)", kmr: "Li benda pejirandina te li iPhone: \(summary)")
        _ = originalText
        return postDirectReply(reply)
    }

    private func handleMuseTaskResult(_ payload: [String: Any]) async {
        guard let taskID = payload["taskId"] as? String,
              let index = museTasks.firstIndex(where: { $0.taskId == taskID }) else { return }
        let assigneeID = (payload["assigneeId"] as? String) ?? ""
        if let expected = museTasks[index].assigneeID, !expected.isEmpty, !assigneeID.isEmpty, expected != assigneeID { return }
        if museTasks[index].status != "pending" { return }
        let raw = ((payload["status"] as? String) ?? "failed").lowercased()
        let ok = raw == "succeeded" || raw == "ok" || raw == "success"
        museTasks[index].status = ok ? "succeeded" : "failed"
        museTasks[index].summary = String(((payload["summary"] as? String) ?? "").prefix(300))
        museTasks[index].completedAt = clock()
        record(memberName: museTasks[index].assigneeName,
               memberID: assigneeID.isEmpty ? museTasks[index].assigneeID : assigneeID,
               tool: museTasks[index].tool ?? "task",
               summary: "task \(taskID): \(museTasks[index].summary)", result: ok ? .succeeded : .failed)
        await maybeFinishMuseBatch()
    }

    private func maybeFinishMuseBatch() async {
        guard let batchID = museBatchID else { return }
        let tasks = museTasks.filter { $0.batchID == batchID }
        guard !tasks.isEmpty, tasks.allSatisfy({ $0.status != "pending" }) else { return }
        museBatchID = nil
        museTimeoutTask?.cancel()
        museTimeoutTask = nil
        let summary = MirsaAIMuseSummarizer.chatSummary(request: museRequestText, tasks: tasks, now: clock())
        appendChatLine(fromOwner: false, text: summary)
        mirrorLiwanOutbound(text: summary)
        record(memberName: MirsaAIMuse.name, memberID: museMember()?.id.uuidString, tool: "muse.summary",
               summary: "tier=\(MirsaAIFallbackTier.relayCoordinator) posted summary (\(tasks.count) tasks)", result: .succeeded)
    }

    private func scheduleMuseTimeout(batchID: UUID, generation: Int) {
        museTimeoutTask?.cancel()
        let seconds = max(0.05, museTimeout)
        museTimeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            await self.museBatchTimedOut(batchID: batchID, generation: generation)
        }
    }

    private func museBatchTimedOut(batchID: UUID, generation: Int) async {
        guard generation == sessionGeneration, museBatchID == batchID else { return }
        museBatchID = nil
        let timedOut = museTasks.filter { $0.batchID == batchID && $0.status == "pending" }
        for index in museTasks.indices where museTasks[index].batchID == batchID && museTasks[index].status == "pending" {
            museTasks[index].status = "failed"
            museTasks[index].summary = "timed out"
            museTasks[index].completedAt = clock()
        }
        let notice = MirsaAIMuseText.timeoutNotice
        appendChatLine(fromOwner: false, text: notice)
        mirrorLiwanOutbound(text: notice)
        for task in timedOut {
            record(memberName: MirsaAIMuse.name, memberID: museMember()?.id.uuidString, tool: "muse.timeout",
                   summary: "task \(task.taskId) timed out", result: .timedOut)
        }
        _ = await answerWithFallbackChain(museRequestText, reason: "timeout")
    }

    /// Two-way Liwan room sync: outbound mirror (already redacted) with a stable
    /// message ID; inbound messages are redacted and de-duplicated by message ID so
    /// an echoed mirror never loops back.
    func mirrorLiwanOutbound(text: String) {
        let room = liwanRoomID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !room.isEmpty, enabled else { return }
        let messageID = UUID().uuidString
        markLiwanSeen(messageID)
        let payload = MirsaAILiwan.outboundPayload(messageID: messageID, roomID: room,
                                                   text: MirsaAILiwan.redact(text), now: clock())
        sendFrame(MirsaAIRelayFrame.event("liwan.message", payload: payload))
    }

    private func handleInboundLiwan(_ payload: [String: Any]) {
        guard let message = MirsaAILiwan.parseInbound(payload) else { return }
        let room = liwanRoomID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !room.isEmpty, !message.roomID.isEmpty, message.roomID != room { return }
        guard !hasLiwanSeen(message.id) else { return }
        markLiwanSeen(message.id)
        let safeText = MirsaAILiwan.redact(message.text)
        guard !safeText.isEmpty else { return }
        appendChatLine(fromOwner: false, text: MirsaAILiwan.chatLineText(for: message))
    }

    private func hasLiwanSeen(_ id: String) -> Bool { seenLiwanIDs.contains(id) }

    private func markLiwanSeen(_ id: String) {
        seenLiwanIDs.append(id)
        if seenLiwanIDs.count > 500 { seenLiwanIDs.removeFirst(seenLiwanIDs.count - 500) }
        defaults.set(seenLiwanIDs, forKey: Self.liwanSeenKey)
    }

    // MARK: Expiry alerts (48h, never auto-renews)

    func checkExpiryAlerts(now: Date? = nil) async {
        let now = now ?? clock()
        guard enabled else { return }
        let due = MirsaAIExpiryAlert.dueItems(await services.expiryItems(), now: now)
        guard !due.isEmpty else { return }
        let fingerprint = MirsaAIExpiryAlert.fingerprint(due)
        if fingerprint == expiryFingerprint, let at = lastExpiryAlertAt, now.timeIntervalSince(at) < 6 * 3600 { return }
        expiryFingerprint = fingerprint
        lastExpiryAlertAt = now
        defaults.set(fingerprint, forKey: Self.expiryFingerprintKey)
        defaults.set(now.timeIntervalSince1970, forKey: Self.expiryAlertAtKey)
        sendFrame(MirsaAIRelayFrame.event("expiry_alert", payload: MirsaAIExpiryAlert.payload(due, now: now)))
        record(memberName: "system", memberID: nil, tool: "alert.expiry",
               summary: MirsaAIExpiryAlert.summary(due, now: now), result: .succeeded)
        for suggestion in MirsaAIProactive.suggestions(expiring: due, now: now).prefix(2) {
            appendChatLine(fromOwner: false, text: suggestion.title)
        }
    }

    // MARK: Scheduling (default OFF)

    func updateSchedule(_ newValue: MirsaAIScheduleSettings) {
        var next = newValue
        next.intervalDays = max(1, min(30, next.intervalDays))
        next.quietStartHour = ((next.quietStartHour % 24) + 24) % 24
        next.quietEndHour = ((next.quietEndHour % 24) + 24) % 24
        schedule = next
        persistSchedule()
    }

    @discardableResult
    func runScheduledRenewalIfDue(now: Date? = nil, network: MirsaAINetworkSnapshot) async -> MirsaAIScheduleVerdict {
        let now = now ?? clock()
        let effective = preferences.applied(to: schedule)
        let verdict = MirsaAISchedulePolicy.evaluate(settings: effective, aiEnabled: enabled, now: now, network: network)
        switch verdict {
        case .idle:
            return .idle
        case .skip(let skip):
            record(memberName: "system", memberID: nil, tool: "schedule.renew", summary: skip.title,
                   result: skip == .disabled ? .disabled : .skipped)
            return verdict
        case .due:
            if schedule.requiresOwnerApproval {
                let pending = MirsaAIPendingApproval(
                    id: UUID(), createdAt: now, deadline: now.addingTimeInterval(max(approvalTimeout, 300)),
                    kind: MirsaAIPendingApproval.kindTool, crashID: nil, memberID: nil, memberName: "schedule",
                    tool: MirsaAITools.renewApps, summary: tr("Scheduled renewal: renew all apps", "تجديد مجدول: جدّد كل التطبيقات"),
                    arguments: ["target": "all"], requestFrameID: nil, rpcID: nil
                )
                pendingApprovals.append(pending)
                persistPending()
                schedule.lastRunAt = now
                schedule.lastOutcome = "queued_for_approval"
                persistSchedule()
                record(memberName: "system", memberID: nil, tool: "schedule.renew", summary: "queued for owner approval", result: .pendingApproval)
                await MirsaAIApprovalNotifications.postApprovalRequest(pending)
                scheduleApprovalTimeout(pending.id, deadline: pending.deadline, generation: sessionGeneration)
                return .due
            }
            let outcome = await services.renew(.all)
            schedule.lastRunAt = now
            schedule.lastOutcome = outcome.ok ? "renewed" : "failed"
            persistSchedule()
            record(memberName: "system", memberID: nil, tool: "schedule.renew", summary: outcome.summary, result: outcome.ok ? .succeeded : .failed)
            appendChatLine(fromOwner: false, text: outcome.summary)
            return .due
        }
    }

    func nextScheduleDate(after now: Date? = nil) -> Date? {
        guard schedule.enabled else { return nil }
        if let last = schedule.lastRunAt {
            return MirsaAISchedulePolicy.nextDueDate(after: last, settings: schedule)
        }
        return (now ?? clock()).addingTimeInterval(60)
    }

    /// Called from the existing background refresh task and on foreground wake.
    func backgroundTick(now: Date? = nil, network: MirsaAINetworkSnapshot? = nil) async {
        let snapshot: MirsaAINetworkSnapshot
        if let network {
            snapshot = network
        } else {
            snapshot = await MirsaAINetworkMonitor.shared.currentSnapshot(timeoutMs: 1000)
        }
        _ = await runScheduledRenewalIfDue(now: now, network: snapshot)
        await checkExpiryAlerts(now: now)
        await checkSourceUpdates(now: now)
        await purgeTrash(now: now)
        await publishWidgetSnapshot(now: now)
    }

    // MARK: Morning report & chat stream

    func morningReport(now: Date? = nil) async -> String {
        let now = now ?? clock()
        let items = MirsaAIExpiryAlert.dueItems(await services.expiryItems(), now: now)
        let report = MirsaAIMorningReport.report(expiring: items, audit: auditLog, now: now)
        lastMorningReport = report
        return report
    }

    func appendChatLine(fromOwner: Bool, text: String) {
        let safe = fromOwner ? text : MirsaAIBranding.sanitizeUserFacing(text)
        let trimmed = safe.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        chatLines.append(MirsaAIChatLine(id: UUID(), date: clock(), fromOwner: fromOwner, text: trimmed))
        if chatLines.count > 100 { chatLines.removeFirst(chatLines.count - 100) }
    }

    func clearChatLines() { chatLines.removeAll() }

    // MARK: Persistence helpers

    private func persistPending() {
        if let data = try? JSONEncoder().encode(pendingApprovals) { defaults.set(data, forKey: Self.pendingKey) }
    }

    private func persistSchedule() {
        if let data = try? JSONEncoder().encode(schedule) { defaults.set(data, forKey: Self.scheduleKey) }
    }

    // MARK: Widget, screenshot diagnostics, source watcher, trash, settings transfer

    /// Publishes the secret-free expiry snapshot that the existing widget extension reads.
    func publishWidgetSnapshot(now: Date? = nil) async {
        let items = await services.expiryItems()
        let snapshot = MirsaExpiryWidgetSnapshot(generatedAt: now ?? clock(), items: items.map { item in
            MirsaExpiryWidgetItem(name: item.name, bundleID: item.bundleID, kind: item.kind, expiresAt: item.expiresAt)
        })
        MirsaExpiryWidgetStore.save(snapshot)
    }

    /// Widget «تجديد» deep link: only queues an approval; it never renews by itself.
    @discardableResult
    func enqueueWidgetRenewApproval(appID: String?, now: Date? = nil) async -> MirsaAIPendingApproval {
        let stamp = now ?? clock()
        let trimmed = (appID ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let target = trimmed.isEmpty ? "all" : trimmed
        let pending = MirsaAIPendingApproval(
            id: UUID(), createdAt: stamp, deadline: stamp.addingTimeInterval(max(approvalTimeout, 300)),
            kind: MirsaAIPendingApproval.kindTool, crashID: nil, memberID: nil, memberName: "owner",
            tool: MirsaAITools.renewApps, summary: "Widget renewal: \(target)", arguments: ["target": target],
            requestFrameID: nil, rpcID: nil
        )
        pendingApprovals.append(pending)
        persistPending()
        record(memberName: "owner", memberID: nil, tool: MirsaAITools.renewApps, summary: "widget renewal waits for approval: \(target)", result: .pendingApproval)
        await MirsaAIApprovalNotifications.postApprovalRequest(pending)
        scheduleApprovalTimeout(pending.id, deadline: pending.deadline, generation: sessionGeneration)
        return pending
    }

    /// On-device Vision OCR + diagnostics for an error screenshot. Never uploads the image.
    @discardableResult
    func handleScreenshotDiagnostics(imageData: Data) async -> String {
        guard let result = await MirsaAIDiagnostics.diagnoseScreenshot(imageData: imageData, ocr: ocr) else {
            let reply = tr5("Could not read any error text in this screenshot. The image stayed on this device.",
                            "ما قدرت اقرأ نص خطأ بهالصورة. الصورة ضلّت على جهازك.",
                            de: "In diesem Screenshot konnte kein Fehlertext gelesen werden. Das Bild blieb auf diesem Gerät.",
                            ckb: "نەتوانرا هیچ دەقی هەڵە لەم وێنەیەدا بخوێندرێتەوە. وێنەکە لەسەر ئەم ئامێرە مایەوە.",
                            kmr: "Di vê wêneyê de çu nivîsa xeletiyê nehat xwendin. Wêne li ser vê amûrê ma.")
            return postDirectReply(reply)
        }
        record(memberName: "owner", memberID: nil, tool: "diagnostics.screenshot", summary: result.diagnosis?.code ?? "no_known_signature", result: .succeeded)
        guard let diagnosis = result.diagnosis else {
            let excerpt = String(result.text.prefix(160))
            return postDirectReply(tr5("Read the screenshot, but no known error matched. Recognized text: \(excerpt)",
                                       "قرأت الصورة، بس ما تطابق خطأ معروف. النص المقروء: \(excerpt)",
                                       de: "Screenshot gelesen, aber kein bekannter Fehler erkannt. Erkannter Text: \(excerpt)",
                                       ckb: "وێنەکە خوێندرایەوە، بەڵام هیچ هەڵەیەکی ناسراو نەدۆزرایەوە. دەقی خوێندراو: \(excerpt)",
                                       kmr: "Wêne hat xwendin, lê çu xeletiyeke naskirî nehat dîtin. Nivîsa xwendî: \(excerpt)"))
        }
        return postDirectReply(diagnosis.chatText)
    }

    /// Source Update Watcher: alert only, never installs.
    func checkSourceUpdates(now: Date? = nil) async {
        let stamp = now ?? clock()
        let items = await services.sourceUpdateAlerts()
        guard !items.isEmpty else { return }
        let fingerprint = MirsaAIProtocol.sha256Hex(items.map { $0.bundleID + ":" + $0.availableVersion }.joined(separator: "|"))
        if fingerprint == sourceWatchFingerprint { return }
        sourceWatchFingerprint = fingerprint
        sendFrame(MirsaAIRelayFrame.event("source_update_alert", payload: MirsaAISourceWatcher.payload(items, now: stamp)))
        record(memberName: "system", memberID: nil, tool: "alert.source_update", summary: MirsaAISourceWatcher.summary(items), result: .succeeded)
        let names = items.prefix(3).map { $0.name }.joined(separator: ", ")
        let arNames = items.prefix(3).map { $0.name }.joined(separator: "، ")
        appendChatLine(fromOwner: false, text: tr5("Mirsa AI noticed newer versions: \(names). Nothing is installed without your approval.",
                                                   "مرسى AI لاحظت نسخ أحدث: \(arNames). ما بينثبّت شي بدون موافقتك.",
                                                   de: "Mirsa AI hat neuere Versionen bemerkt: \(names). Ohne deine Freigabe wird nichts installiert.",
                                                   ckb: "Mirsa AI وەشانی نوێتری بینی: \(arNames). بەبێ پەسەندکردنت هیچ نادەمەزرێنرێت.",
                                                   kmr: "Mirsa AI guhertoyên nûtir dît: \(names). Bê pejirandina te tiştek nayê sazkirin."))
    }

    // Container Trash (7-day recycle bin)
    @discardableResult
    func restoreTrashEntry(id: UUID, now: Date? = nil) -> MirsaAITrashEntry? {
        let entry = MirsaAITrashStore.shared.restore(id: id, now: now ?? clock())
        if let entry {
            record(memberName: "owner", memberID: nil, tool: "trash.restore", summary: "restored \(entry.appName) (\(entry.appID)) from trash before expiry", result: .succeeded)
        }
        return entry
    }

    func purgeTrash(now: Date? = nil) async {
        let expired = MirsaAITrashStore.shared.purgeExpired(now: now ?? clock())
        guard !expired.isEmpty else { return }
        for entry in expired {
            if let file = entry.backupFileName {
                await services.discardTrashBackup(appID: entry.appID, fileName: file)
            }
            record(memberName: "system", memberID: nil, tool: "trash.purge", summary: "purged expired trash entry for \(entry.appName) (\(entry.appID))", result: .succeeded)
        }
    }

    // Settings export / import: non-secret settings only.
    func exportSettingsJSON() -> Data? {
        let data = MirsaAISettingsTransfer.export(preferences: preferences.preferences, schedule: schedule, liwanRoomID: liwanRoomID)
        if data != nil {
            record(memberName: "owner", memberID: nil, tool: "settings.export", summary: "exported non-secret Mirsa AI settings", result: .succeeded)
        }
        return data
    }

    @discardableResult
    func importSettingsJSON(_ data: Data) -> String? {
        switch MirsaAISettingsTransfer.importData(data) {
        case .success(let payload):
            preferences.update { prefs in prefs = payload.preferences }
            updateSchedule(payload.schedule)
            if !payload.liwanRoomID.isEmpty { setLiwanRoom(payload.liwanRoomID) }
            record(memberName: "owner", memberID: nil, tool: "settings.import", summary: "imported non-secret Mirsa AI settings", result: .succeeded)
            return nil
        case .failure(let error):
            record(memberName: "owner", memberID: nil, tool: "settings.import", summary: "import rejected: \(error.localizedDescription)", result: .denied)
            return error.localizedDescription
        }
    }

    /// Biometric-gated individual revoke.
    @discardableResult
    func revokeMemberWithBiometrics(id: UUID) async -> Bool {
        let reason = tr5("Confirm to revoke this access token", "أكّد لإلغاء هالتوكن", de: "Bestätigen, um diesen Zugriffstoken zu widerrufen", ckb: "دڵنیابەرەوە بۆ هەڵوەشاندنەوەی ئەم تۆکنە", kmr: "Piştrast bike ji bo betalkirina vê tokenê")
        let passed = await biometric.authenticate(reason: reason)
        guard passed else {
            record(memberName: "owner", memberID: id.uuidString, tool: "token.revoke", summary: "biometric check failed — token not revoked", result: .denied)
            return false
        }
        return revokeMember(id: id) != nil
    }

    // MARK: Dry-run relay ping test (zero side effects)

    /// Sends a test nonce over the relay and measures round-trip latency, ACK status
    /// and reconnect count. It never touches any container, app or signing service.
    func runRelayPingTest(nonce: String? = nil, timeout: TimeInterval = 2) async -> MirsaRelayPingResult {
        let id = nonce ?? ("ping-" + String(UUID().uuidString.prefix(8)))
        guard enabled, transport.isConnected else {
            return MirsaRelayPingResult(ok: false, nonce: id, latencyMs: nil, ackStatus: "disconnected",
                                        reconnectCount: reconnectCount, detail: tr("Relay is not connected; nothing was sent to any app or container.", "الريلاي مو متصل، وما انبعت شي لأي تطبيق أو حاوية."))
        }
        pingAnswers[id] = nil
        let sentAt = clock()
        sendFrame(["type": "ping", "id": id, "kind": "mirsa_ping_test"], messageID: id)
        let deadline = Date().addingTimeInterval(max(0.05, timeout))
        while Date() < deadline {
            if let answered = pingAnswers[id] {
                let latency = max(0, answered.timeIntervalSince(sentAt) * 1000)
                let status = outbox.first(where: { $0.messageId == id })?.state ?? (lastAckStates[id] ?? "acked")
                record(memberName: "system", memberID: nil, tool: "relay.ping",
                       summary: "dry-run ping \(id): \(Int(latency)) ms, \(status)", result: .succeeded)
                return MirsaRelayPingResult(ok: true, nonce: id, latencyMs: latency, ackStatus: status,
                                            reconnectCount: reconnectCount, detail: tr("Dry-run only; zero container/app calls.", "تجربة فقط بدون تنفيذ، ولا نداء على أي حاوية أو تطبيق."))
            }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        record(memberName: "system", memberID: nil, tool: "relay.ping", summary: "dry-run ping \(id) timed out", result: .timedOut)
        return MirsaRelayPingResult(ok: false, nonce: id, latencyMs: nil, ackStatus: "timeout",
                                    reconnectCount: reconnectCount, detail: tr("No pong before timeout; zero container/app calls.", "ما وصل رد قبل انتهاء الوقت، ولا نداء على أي حاوية أو تطبيق."))
    }

    // MARK: Server-verified owner admin (fail-closed)

    /// True only after the relay server answered `role: "owner"` with
    /// `canAccessAdmin: true` for this device. Never derived from a local toggle.
    var canShowAdminUI: Bool { serverRole == .owner && serverCanAccessAdmin }

    /// Tool execution is owner-only, and only while the server confirms it.
    var canRunTools: Bool { serverRole == .owner && serverCanRunTools }

    var hasDeviceCredential: Bool {
        guard let token = deviceCredentials.load() else { return false }
        return !token.isEmpty
    }

    /// HTTPS base derived from the saved relay address (wss -> https, ws -> http
    /// only for loopback in tests). Path/query are dropped because the relay
    /// routes live at /v1/mirsa-ai/*.
    func serverBaseURL() -> URL? {
        guard let url = try? MirsaAIRelayURL.validate(relayURLString, allowInsecureLoopback: allowInsecureLoopback),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.scheme = (components.scheme?.lowercased() == "wss") ? "https" : "http"
        components.path = ""
        components.query = nil
        components.fragment = nil
        return components.url
    }

    /// Saves this iPhone's own bearer credential in Keychain and re-verifies the
    /// server-side role. Returns false when the token is empty or cannot be stored.
    @discardableResult
    func setDeviceCredential(_ token: String) -> Bool {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, deviceCredentials.save(trimmed) else { return false }
        Task { [weak self] in await self?.refreshServerSession() }
        return true
    }

    func clearDeviceCredential() {
        deviceCredentials.delete()
        applyServerSession(.unknown)
    }

    /// Asks the relay server who this device is (GET /v1/mirsa-ai/session).
    /// Fail-closed: no credential, network error or a non-owner answer all demote
    /// the role to `.unknown` / `.user` and hide every admin control.
    func refreshServerSession() async {
        guard let token = deviceCredentials.load(), !token.isEmpty, let base = serverBaseURL() else {
            applyServerSession(.unknown)
            return
        }
        serverAPI.baseURL = base
        do {
            let session = try await serverAPI.fetchSession(token: token)
            applyServerSession(session)
        } catch let error as MirsaAIServerError where error.isAuthorizationFailure {
            applyServerSession(.unknown)
        } catch {
            applyServerSession(.unknown)
        }
    }

    private func applyServerSession(_ session: MirsaAIServerSession) {
        serverRole = session.role
        serverCanAccessAdmin = session.role == .owner && session.canAccessAdmin
        serverCanRunTools = session.role == .owner && session.canRunTools
        serverDeviceId = session.deviceId.isEmpty ? deviceIDProvider() : session.deviceId
        serverConnected = session.connected
        if serverRole != .owner || !serverCanAccessAdmin {
            adminSheetUnlocked = false
            serverConfig = nil
            serverTokens = []
            serverAuditEntries = []
        }
    }

    /// Owner gate: first re-verify GET /v1/mirsa-ai/session says `owner`, then
    /// require Face ID / device biometric (existing LocalAuthentication helper).
    /// Only when BOTH pass does the owner sheet unlock.
    func verifyOwnerAccessWithBiometrics() async -> Bool {
        await refreshServerSession()
        guard canShowAdminUI else {
            adminSheetUnlocked = false
            adminNotice = tr5("Owner verification failed. The server did not confirm this account as the owner.",
                              "فشل التحقق من المالك. السيرفر ما أكّد إنه هالحساب هو المالك.",
                              de: "Eigentümerprüfung fehlgeschlagen. Der Server hat dieses Konto nicht als Eigentümer bestätigt.",
                              ckb: "پشکنینی خاوەن شکست خوارد. سێرڤەر ئەم هەژمارەی وەک خاوەن پشتڕاست نەکردەوە.",
                              kmr: "Piştrastkirina xwedan têk çû. Serverê vê hesabî wek xwedan piştrast nekir.")
            record(memberName: "system", memberID: nil, tool: "admin.gate",
                   summary: "server did not confirm owner; admin sheet stayed locked", result: .denied)
            return false
        }
        let reason = tr5("Confirm to open the Mirsa AI owner controls",
                         "أكّد لفتح لوحة تحكم مالك مرسى AI",
                         de: "Bestätigen, um die Mirsa AI Eigentümer-Steuerung zu öffnen",
                         ckb: "دڵنیابەرەوە بۆ کردنەوەی کۆنترۆڵی خاوەنی Mirsa AI",
                         kmr: "Piştrast bike ji bo vekirina kontrola xwedan a Mirsa AI")
        let passed = await biometric.authenticate(reason: reason)
        guard passed else {
            adminSheetUnlocked = false
            adminNotice = tr5("Face ID confirmation failed. Owner controls stayed locked.",
                              "فشل تأكيد Face ID. لوحة المالك ضلّت مقفولة.",
                              de: "Face ID Bestätigung fehlgeschlagen. Die Eigentümer-Steuerung bleibt gesperrt.",
                              ckb: "دڵنیابوونەوەی Face ID شکست خوارد. کۆنترۆڵی خاوەن قفڵ ماوە.",
                              kmr: "Piştrastkirina Face ID têk çû. Kontrola xwedan girtî ma.")
            record(memberName: "owner", memberID: nil, tool: "admin.gate",
                   summary: "biometric check failed; admin sheet stayed locked", result: .denied)
            return false
        }
        guard canShowAdminUI else {
            adminSheetUnlocked = false
            return false
        }
        adminNotice = nil
        adminSheetUnlocked = true
        return true
    }

    /// Any admin call answered 401/403 immediately demotes the role, closes the
    /// owner sheet and records a local notice.
    func handleAdminFailure(_ error: MirsaAIServerError, action: String = "admin") {
        guard error.isAuthorizationFailure else {
            adminNotice = error.localizedDescription
            return
        }
        serverRole = error == .forbidden ? .user : .unknown
        serverCanAccessAdmin = false
        serverCanRunTools = false
        serverConfig = nil
        serverTokens = []
        serverAuditEntries = []
        adminSheetUnlocked = false
        adminNotice = error.localizedDescription
        record(memberName: "system", memberID: nil, tool: "admin.\(action)",
               summary: "server refused admin call (\(error == .forbidden ? 403 : 401)); admin access cleared", result: .denied)
    }

    private func adminRequestContext() -> (api: MirsaAIServerAPI, token: String)? {
        guard canShowAdminUI else { return nil }
        guard let token = deviceCredentials.load(), !token.isEmpty, let base = serverBaseURL() else {
            return nil
        }
        serverAPI.baseURL = base
        return (serverAPI, token)
    }

    /// Validate & Save from the owner sheet: validates wss/https locally, then
    /// stores it on the relay server (PUT /admin/config) before saving locally.
    /// Returns a localized error, or nil on success.
    @discardableResult
    func setRelayURL(_ raw: String) async -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            _ = try MirsaAIRelayURL.validate(trimmed, allowInsecureLoopback: allowInsecureLoopback)
        } catch {
            return error.localizedDescription
        }
        guard let context = adminRequestContext() else {
            return tr5("Owner access is not verified by the server.",
                       "صلاحية المالك مو متأكدة من السيرفر.",
                       de: "Der Eigentümerzugriff ist nicht durch den Server bestätigt.",
                       ckb: "دەستگەیشتنی خاوەن لەلایەن سێرڤەرەوە پشتڕاست نەکراوەتەوە.",
                       kmr: "Gihîştina xwedan ji aliyê serverê ve nehat piştrastkirin.")
        }
        do {
            _ = try await context.api.updateConfig(token: context.token, patch: ["relayUrl": trimmed])
            _ = updateRelayURL(trimmed)
            await refreshAdminData()
            return nil
        } catch let error as MirsaAIServerError {
            handleAdminFailure(error, action: "config.set")
            return error.localizedDescription
        } catch {
            return MirsaAIServerError.invalidResponse.localizedDescription
        }
    }

    /// Owner connection toggle: updates the server config first, then the local socket.
    @discardableResult
    func setAdminEnabled(_ on: Bool) async -> Bool {
        guard let context = adminRequestContext() else {
            adminNotice = tr5("Owner access is not verified by the server.",
                              "صلاحية المالك مو متأكدة من السيرفر.",
                              de: "Der Eigentümerzugriff ist nicht durch den Server bestätigt.",
                              ckb: "دەستگەیشتنی خاوەن لەلایەن سێرڤەرەوە پشتڕاست نەکراوەتەوە.",
                              kmr: "Gihîştina xwedan ji aliyê serverê ve nehat piştrastkirin.")
            return false
        }
        do {
            let config = try await context.api.updateConfig(token: context.token, patch: ["enabled": on, "killSwitch": false])
            serverConfig = config
            if on {
                guard setEnabled(true) else {
                    adminNotice = tr5("Set a valid relay address first.", "حدّد عنوان ريلاي صحيح أول.",
                                      de: "Lege zuerst eine gültige Relay-Adresse fest.",
                                      ckb: "سەرەتا ناونیشانێکی ڕێلای دروست دیاری بکە.",
                                      kmr: "Pêşî navnîşaneke relayê ya derbasdar diyar bike.")
                    return false
                }
            } else {
                _ = setEnabled(false)
            }
            adminNotice = nil
            return true
        } catch let error as MirsaAIServerError {
            handleAdminFailure(error, action: "config.set")
            return false
        } catch {
            adminNotice = MirsaAIServerError.invalidResponse.localizedDescription
            return false
        }
    }

    /// Owner kill switch: disables the relay globally on the server and locally.
    @discardableResult
    func adminKillSwitch() async -> Bool {
        guard let context = adminRequestContext() else {
            adminNotice = tr5("Owner access is not verified by the server.",
                              "صلاحية المالك مو متأكدة من السيرفر.",
                              de: "Der Eigentümerzugriff ist nicht durch den Server bestätigt.",
                              ckb: "دەستگەیشتنی خاوەن لەلایەن سێرڤەرەوە پشتڕاست نەکراوەتەوە.",
                              kmr: "Gihîştina xwedan ji aliyê serverê ve nehat piştrastkirin.")
            return false
        }
        do {
            let config = try await context.api.updateConfig(token: context.token, patch: ["killSwitch": true])
            serverConfig = config
        } catch let error as MirsaAIServerError {
            handleAdminFailure(error, action: "config.kill")
            return false
        } catch {
            adminNotice = MirsaAIServerError.invalidResponse.localizedDescription
            return false
        }
        killSwitch()
        adminNotice = nil
        return true
    }

    /// Loads config, token metadata and audit entries from the owner-only server routes.
    @discardableResult
    func refreshAdminData() async -> Bool {
        guard let context = adminRequestContext() else { return false }
        do {
            let config = try await context.api.fetchConfig(token: context.token)
            let tokens = try await context.api.listTokens(token: context.token)
            let audit = try await context.api.fetchAudit(token: context.token, limit: 100)
            guard canShowAdminUI else { return false }
            serverConfig = config
            serverTokens = tokens
            serverAuditEntries = audit
            return true
        } catch let error as MirsaAIServerError {
            handleAdminFailure(error, action: "refresh")
            return false
        } catch {
            adminNotice = MirsaAIServerError.invalidResponse.localizedDescription
            return false
        }
    }

    /// Owner creates a token on the server (secret returned once) and stores the
    /// same secret in this device's Keychain through MirsaAIMemberStore.
    /// A blank accountId becomes a fresh `member-…` account so the new token is
    /// a regular user, never the owner account.
    func createAdminToken(label: String, accountId: String = "") async -> (member: MirsaAIMember, secret: String)? {
        guard let context = adminRequestContext() else {
            adminNotice = tr5("Owner access is not verified by the server.",
                              "صلاحية المالك مو متأكدة من السيرفر.",
                              de: "Der Eigentümerzugriff ist nicht durch den Server bestätigt.",
                              ckb: "دەستگەیشتنی خاوەن لەلایەن سێرڤەرەوە پشتڕاست نەکراوەتەوە.",
                              kmr: "Gihîştina xwedan ji aliyê serverê ve nehat piştrastkirin.")
            return nil
        }
        let trimmedLabel = String(label.trimmingCharacters(in: .whitespacesAndNewlines).prefix(MirsaAIProtocol.maxMemberNameLength))
        let finalLabel = trimmedLabel.isEmpty ? "Mirsa AI" : trimmedLabel
        let trimmedAccount = accountId.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalAccount = trimmedAccount.isEmpty ? "member-" + String(UUID().uuidString.prefix(8)).lowercased() : String(trimmedAccount.prefix(120))
        let deviceID = deviceIDProvider()
        do {
            let created = try await context.api.createToken(token: context.token, accountId: finalAccount,
                                                            deviceId: deviceID, label: finalLabel)
            guard let added = memberStore.addMember(name: finalLabel, role: .full,
                                                    token: created.secret, serverTokenID: created.token.id) else {
                adminNotice = tr5("Could not store the token on this device.",
                                  "ما قدرنا نخزّن التوكن على هالجهاز.",
                                  de: "Der Token konnte auf diesem Gerät nicht gespeichert werden.",
                                  ckb: "نەتوانرا تۆکنەکە لەم ئامێرەدا هەڵبگیرێت.",
                                  kmr: "Token li ser vê amûrê nehat tomarkirin.")
                return nil
            }
            serverTokens = [created.token] + serverTokens.filter { $0.id != created.token.id }
            record(memberName: "owner", memberID: added.member.id.uuidString, tool: "admin.token.create",
                   summary: "server token created for \(finalAccount) (\(finalLabel))", result: .succeeded)
            return (added.member, created.secret)
        } catch let error as MirsaAIServerError {
            handleAdminFailure(error, action: "tokens.create")
            return nil
        } catch {
            adminNotice = MirsaAIServerError.invalidResponse.localizedDescription
            return nil
        }
    }

    /// Owner revokes a server token: Face ID, DELETE /admin/tokens/:id, then the
    /// matching local Keychain member (if any). 401/403 demotes and closes admin.
    @discardableResult
    func revokeServerToken(id: String) async -> Bool {
        guard let context = adminRequestContext() else { return false }
        let reason = tr5("Confirm to revoke this access token", "أكّد لإلغاء هالتوكن",
                         de: "Bestätigen, um diesen Zugriffstoken zu widerrufen",
                         ckb: "دڵنیابەرەوە بۆ هەڵوەشاندنەوەی ئەم تۆکنە",
                         kmr: "Piştrast bike ji bo betalkirina vê tokenê")
        let passed = await biometric.authenticate(reason: reason)
        guard passed else {
            adminNotice = tr5("Face ID confirmation failed. Nothing was revoked.",
                              "فشل تأكيد Face ID. ما انلغى شي.",
                              de: "Face ID Bestätigung fehlgeschlagen. Nichts wurde widerrufen.",
                              ckb: "دڵنیابوونەوەی Face ID شکست خوارد. هیچ شتێک هەڵنەوەشرایەوە.",
                              kmr: "Piştrastkirina Face ID têk çû. Tiştek nehat betalkirin.")
            record(memberName: "owner", memberID: nil, tool: "admin.token.revoke",
                   summary: "biometric check failed — nothing revoked", result: .denied)
            return false
        }
        do {
            try await context.api.revokeToken(token: context.token, id: id)
        } catch let error as MirsaAIServerError {
            handleAdminFailure(error, action: "tokens.revoke")
            return false
        } catch {
            adminNotice = MirsaAIServerError.invalidResponse.localizedDescription
            return false
        }
        for member in memberStore.members where member.serverTokenID == id && member.isActive {
            _ = memberStore.revoke(member.id)
        }
        record(memberName: "owner", memberID: nil, tool: "admin.token.revoke",
               summary: "server token \(id) revoked", result: .succeeded)
        await refreshAdminData()
        return true
    }

    /// Unified list for the owner sheet: server metadata when loaded, otherwise
    /// the local Keychain members.
    var ownerTokenRows: [MirsaAIOwnerTokenRow] {
        if !serverTokens.isEmpty {
            return serverTokens.map { token in
                let linked = memberStore.members.first(where: { $0.serverTokenID == token.id })
                return MirsaAIOwnerTokenRow(id: token.id, label: token.label, deviceId: token.deviceId,
                                            accountId: token.accountId, createdAt: token.createdAt,
                                            lastUsedAt: token.lastUsedAt, active: token.active,
                                            localMemberID: linked?.id, isServerBacked: true)
            }
        }
        let currentDevice = deviceIDProvider()
        return memberStore.members.map { member in
            MirsaAIOwnerTokenRow(id: member.id.uuidString, label: member.name, deviceId: currentDevice,
                                 accountId: "", createdAt: nil, lastUsedAt: nil, active: member.isActive,
                                 localMemberID: member.id, isServerBacked: false)
        }
    }

    /// Owner Ping/Echo smoke test against POST /v1/mirsa-ai/admin/ping.
    @discardableResult
    func runOwnerServerPing() async -> MirsaAIOwnerServerPing? {
        guard let context = adminRequestContext() else { return nil }
        let nonce = "ping-" + String(UUID().uuidString.prefix(8)).lowercased()
        let started = clock()
        do {
            let reply = try await context.api.adminPing(token: context.token, nonce: nonce)
            let now = clock()
            let rtt = max(0, now.timeIntervalSince(started) * 1000)
            let outcome = MirsaAIOwnerServerPing(reply: reply, rttMs: rtt, at: now)
            lastOwnerServerPing = outcome
            record(memberName: "owner", memberID: nil, tool: "admin.ping",
                   summary: "server pong \(reply.nonce): \(Int(rtt)) ms", result: reply.pong ? .succeeded : .failed)
            return outcome
        } catch let error as MirsaAIServerError {
            handleAdminFailure(error, action: "ping")
            return nil
        } catch {
            adminNotice = MirsaAIServerError.invalidResponse.localizedDescription
            return nil
        }
    }

    /// Owner-only tool execution through POST /v1/mirsa-ai/admin/tools/execute.
    /// Regular users cannot reach this: it requires server-verified owner state.
    func runOwnerAdminTool(name: String, arguments: [String: String] = [:]) async -> String? {
        guard canShowAdminUI else {
            adminNotice = tr5("Tool execution is owner-only.", "تشغيل الأدوات للمالك بس.",
                              de: "Die Tool-Ausführung ist nur für den Eigentümer.",
                              ckb: "جێبەجێکردنی ئامراز تەنها بۆ خاوەنەکەیە.",
                              kmr: "Cîbicîkirina amûran tenê ji xwedan re ye.")
            record(memberName: "system", memberID: nil, tool: "admin.tools",
                   summary: "blocked client-side: not a server-verified owner", result: .denied)
            return nil
        }
        guard let context = adminRequestContext() else { return nil }
        let tool = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tool.isEmpty else { return nil }
        do {
            let text = try await context.api.executeTool(token: context.token, tool: tool, arguments: arguments)
            record(memberName: "owner", memberID: nil, tool: "admin.tool.\(tool.prefix(40))",
                   summary: "server tool executed", result: .succeeded)
            return text
        } catch let error as MirsaAIServerError {
            handleAdminFailure(error, action: "tools.execute")
            return nil
        } catch {
            adminNotice = MirsaAIServerError.invalidResponse.localizedDescription
            return nil
        }
    }

    /// Disconnects ONLY this device: tells the relay to disconnect this device's
    /// session and tears down the local socket. It never changes global relay
    /// config, the kill switch, or any other user's session.
    @discardableResult
    func disconnectThisDevice() async -> Bool {
        var serverOK = true
        if let token = deviceCredentials.load(), !token.isEmpty, let base = serverBaseURL() {
            serverAPI.baseURL = base
            do {
                try await serverAPI.disconnectDevice(token: token, deviceId: deviceIDProvider())
            } catch {
                serverOK = false
            }
        }
        disconnectLocalSocketOnly()
        return serverOK
    }

    private func disconnectLocalSocketOnly() {
        sessionGeneration &+= 1
        reconnectTask?.cancel()
        reconnectTask = nil
        heartbeatTask?.cancel()
        heartbeatTask = nil
        transport.disconnect()
        connectionState = enabled ? .idle : .disabled
        serverConnected = false
    }

    // MARK: JSON-RPC helpers

    private func sendResult(requestId: String, memberID: String?, memberName: String, status: String,
                            reason: String? = nil, summary: String, text: String = "{}", isError: Bool) {
        sendFrame(MirsaAIRelayFrame.result(requestId: requestId, memberID: memberID, memberName: memberName,
                                           status: status, reason: reason, summary: summary, text: text, isError: isError))
    }

    static func rpcError(id: Any, code: Int, message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
    }

    static func toolResultJSONRPC(id: Any, outcome: MirsaAIToolOutcome) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id,
         "result": ["content": [["type": "text", "text": outcome.json]], "isError": !outcome.ok] as [String: Any]]
    }

    static func schema(_ def: MirsaAIToolDefinition) -> [String: Any] {
        let propsData = Data((def.inputSchema["properties"] ?? "{}").utf8)
        let props = (try? JSONSerialization.jsonObject(with: propsData)) as? [String: Any] ?? [:]
        let reqData = Data((def.inputSchema["required"] ?? "[]").utf8)
        let required = (try? JSONSerialization.jsonObject(with: reqData)) as? [String] ?? []
        return ["type": "object", "properties": props, "required": required, "additionalProperties": false]
    }

    static func normalizeArguments(_ value: Any?) -> [String: String] {
        guard let dict = value as? [String: Any] else { return [:] }
        var out: [String: String] = [:]
        for (key, raw) in dict {
            guard key.count <= 64 else { continue }
            if let string = raw as? String {
                out[key] = String(string.prefix(1024))
            } else if let number = raw as? NSNumber {
                out[key] = number.stringValue
            }
        }
        return out
    }

    static func rpcIDString(_ id: Any) -> String {
        if id is NSNull { return "" }
        return String(describing: id)
    }

    static func summarizeCall(tool: String, arguments: [String: String]) -> String {
        switch tool {
        case MirsaAITools.renewApps:
            return "renew \(arguments["target"] ?? "all")"
        case MirsaAITools.installIPA:
            return "install IPA from \(MirsaAIToolArguments.httpsURL(arguments["url"])?.host ?? "link")"
        case MirsaAITools.xrayIPA:
            return "X-Ray IPA from \(MirsaAIToolArguments.httpsURL(arguments["url"])?.host ?? "link")"
        case MirsaAITools.diffIPA:
            return "compare two IPA versions"
        case MirsaAITools.backupContainer:
            return "back up container \(arguments["app"] ?? "?")"
        case MirsaAITools.restoreBackup:
            return "restore backup \(arguments["file"] ?? "?") for \(arguments["app"] ?? "?")"
        case MirsaAITools.deleteContainer:
            return "delete container \(arguments["app"] ?? "?")"
        case MirsaAITools.cleanupCaches:
            return "clean cache for \(arguments["app"] ?? "?")"
        case MirsaAITools.transferContainer:
            return "create encrypted transfer package for \(arguments["app"] ?? "?")"
        case MirsaAITools.storageInspect:
            return "storage breakdown for \(arguments["app"] ?? "?")"
        default:
            return tool
        }
    }
}
