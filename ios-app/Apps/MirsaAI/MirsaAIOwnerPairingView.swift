import SwiftUI
import LocalAuthentication
import Security

// Isolated owner chat pairing + text-only chat transport.
//
// - Reads and writes ONLY the dedicated chat-pairing Keychain namespace
//   (`com.alaa.mirsa.ai.chat-pairing` / `owner-device-token`, this-device-only,
//   non-synchronizable). It never touches `MirsaAIKeychainDeviceCredentialStore`
//   (`com.alaa.mirsa.ai.device`), `MirsaAIController`, admin routes or tool execution.
// - The trusted origin is reviewed build configuration
//   (`MirsaAIOwnerPairingConfiguration.trustedOrigin`, Info.plist key
//   `MirsaAIOwnerRelayOrigin`), never a deep link, QR payload, remote response,
//   user-entered URL, clipboard value or stored relay URL.
// - HTTPS only, strict origin (no userinfo/query/fragment/extra path, port nil
//   or 443), default platform TLS validation, redirects rejected, ephemeral
//   session, no cookie/cache/credential storage, zero token logging.
// - No controller/admin/tool integration. Owner identity is confirmed by the
//   server: accountId == "alaa" && role == "owner" && canAccessAdmin && deviceId.

enum MirsaAIOwnerPairingConfiguration {
    static let infoPlistKey = "MirsaAIOwnerRelayOrigin"

    /// Trusted developer-configured HTTPS origin (scheme + host only). `nil` when
    /// the build did not configure a valid HTTPS origin.
    static var trustedOrigin: URL? {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: infoPlistKey) as? String else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed),
              MirsaAIChatPairingRules.strictComponents(url) != nil else { return nil }
        return url
    }
}

enum MirsaAIChatOnlyError: Error, Equatable {
    case invalidOrigin
    case invalidToken
    case invalidResponse
    case unavailable
    case unauthorized
    case forbidden
    case rateLimited
    case cancelled
}

enum MirsaAIChatPairingRules {
    static let ownerAccountId = "alaa"
    static let maxTokenBytes = 4096
    static let maxMessageChars = 4000
    static let maxResponseBytes = 65536

    /// Strip surrounding whitespace/newlines, then require 1...4096 visible ASCII bytes.
    static func sanitizedToken(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= maxTokenBytes,
              trimmed.utf8.allSatisfy({ $0 >= 33 && $0 <= 126 }) else { return nil }
        return trimmed
    }

    /// Strict origin: https, non-empty host, no credentials, query, fragment or extra path,
    /// and only the default port (nil or 443).
    static func strictComponents(_ origin: URL) -> URLComponents? {
        guard let components = URLComponents(url: origin, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.path.isEmpty || components.path == "/",
              components.port == nil || components.port == 443 else { return nil }
        return components
    }

    static func endpoint(origin: URL, path: String) -> URL? {
        guard var components = strictComponents(origin) else { return nil }
        components.path = path
        components.query = nil
        components.fragment = nil
        guard let url = components.url, url.scheme?.lowercased() == "https" else { return nil }
        return url
    }
}

// MARK: - Dedicated chat-pairing Keychain namespace

enum MirsaAIChatPairingKeychain {
    static let service = "com.alaa.mirsa.ai.chat-pairing"
    static let account = "owner-device-token"

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false
        ]
    }

    /// Update in place (SecItemUpdate) and add (SecItemAdd) only when absent.
    /// A working credential is never deleted before a successful save.
    static func save(_ token: String) -> Bool {
        guard let clean = MirsaAIChatPairingRules.sanitizedToken(token) else { return false }
        let attributes: [String: Any] = [
            kSecValueData as String: Data(clean.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let status = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }
        var item = baseQuery
        attributes.forEach { item[$0.key] = $0.value }
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    /// Reads only the dedicated chat-pairing namespace. Never falls back to the
    /// admin/device credential store (`com.alaa.mirsa.ai.device`).
    static func load() -> String? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let token = String(data: data, encoding: .utf8) else { return nil }
        return MirsaAIChatPairingRules.sanitizedToken(token)
    }

    static func delete() {
        SecItemDelete(baseQuery as CFDictionary)
    }
}

// MARK: - Network request (strict HTTPS, no redirects, cancellable)

struct MirsaAIChatSessionInfo: Equatable {
    let accountId: String
    let deviceId: String
    let role: String
    let canAccessAdmin: Bool
}

struct MirsaAIChatReply: Equatable {
    let text: String
    let model: String
    let role: String
}

final class MirsaAIChatOnlyNetworkRequest: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var session: URLSession?
    private var cancelled = false

    /// Cancels the in-flight request and invalidates its session immediately.
    func cancel() {
        lock.lock()
        cancelled = true
        let active = session
        session = nil
        lock.unlock()
        active?.invalidateAndCancel()
    }

    private var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    private func perform(origin: URL, path: String, method: String,
                         token: String, body: [String: Any]?) async throws -> Data {
        guard let url = MirsaAIChatPairingRules.endpoint(origin: origin, path: path) else {
            throw MirsaAIChatOnlyError.invalidOrigin
        }
        guard !isCancelled, !Task.isCancelled else { throw MirsaAIChatOnlyError.cancelled }

        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 12
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)

        lock.lock()
        if cancelled {
            lock.unlock()
            session.invalidateAndCancel()
            throw MirsaAIChatOnlyError.cancelled
        }
        self.session = session
        lock.unlock()

        defer {
            lock.lock()
            if self.session === session { self.session = nil }
            lock.unlock()
            session.invalidateAndCancel()
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 12
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        if let body {
            guard JSONSerialization.isValidJSONObject(body),
                  let data = try? JSONSerialization.data(withJSONObject: body) else {
                throw MirsaAIChatOnlyError.invalidResponse
            }
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = data
        }

        let result: (Data, URLResponse)
        do {
            result = try await session.data(for: request)
        } catch {
            if isCancelled || Task.isCancelled { throw MirsaAIChatOnlyError.cancelled }
            throw MirsaAIChatOnlyError.unavailable
        }
        let data = result.0
        let response = result.1
        guard let http = response as? HTTPURLResponse, http.url == url,
              data.count <= MirsaAIChatPairingRules.maxResponseBytes else {
            throw MirsaAIChatOnlyError.invalidResponse
        }
        switch http.statusCode {
        case 200: return data
        case 401: throw MirsaAIChatOnlyError.unauthorized
        case 403: throw MirsaAIChatOnlyError.forbidden
        case 429: throw MirsaAIChatOnlyError.rateLimited
        default: throw MirsaAIChatOnlyError.invalidResponse
        }
    }

    private struct OwnerReply: Decodable {
        let accountId: String
        let role: String
        let canAccessAdmin: Bool
        let deviceId: String
    }

    private struct ChatReplyDTO: Decodable {
        let reply: String
        let model: String
        let role: String
        let toolsExecuted: Bool
    }

    func fetchSession(origin: URL, token: String) async throws -> MirsaAIChatSessionInfo {
        guard let clean = MirsaAIChatPairingRules.sanitizedToken(token) else {
            throw MirsaAIChatOnlyError.invalidToken
        }
        let data = try await perform(origin: origin, path: "/v1/mirsa-ai/session",
                                     method: "GET", token: clean, body: nil)
        let reply: OwnerReply
        do {
            reply = try JSONDecoder().decode(OwnerReply.self, from: data)
        } catch {
            throw MirsaAIChatOnlyError.invalidResponse
        }
        return MirsaAIChatSessionInfo(accountId: reply.accountId, deviceId: reply.deviceId,
                                      role: reply.role, canAccessAdmin: reply.canAccessAdmin)
    }

    /// Owner confirmation: accountId == "alaa" && role == "owner" && canAccessAdmin && deviceId.
    func verifyOwner(origin: URL, token: String) async throws -> Bool {
        let session = try await fetchSession(origin: origin, token: token)
        return session.accountId == MirsaAIChatPairingRules.ownerAccountId
            && session.role == "owner"
            && session.canAccessAdmin
            && !session.deviceId.isEmpty
    }

    /// Text-only, stateless chat request: body carries only `{ "message": ... }`.
    func sendText(origin: URL, token: String, message: String) async throws -> MirsaAIChatReply {
        guard let clean = MirsaAIChatPairingRules.sanitizedToken(token) else {
            throw MirsaAIChatOnlyError.invalidToken
        }
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= MirsaAIChatPairingRules.maxMessageChars else {
            throw MirsaAIChatOnlyError.invalidResponse
        }
        let data = try await perform(origin: origin, path: "/v1/mirsa-ai/chat",
                                     method: "POST", token: clean, body: ["message": trimmed])
        let reply: ChatReplyDTO
        do {
            reply = try JSONDecoder().decode(ChatReplyDTO.self, from: data)
        } catch {
            throw MirsaAIChatOnlyError.invalidResponse
        }
        guard !reply.toolsExecuted, !reply.reply.isEmpty else {
            throw MirsaAIChatOnlyError.invalidResponse
        }
        return MirsaAIChatReply(text: reply.reply, model: reply.model, role: reply.role)
    }
}

// MARK: - Chat-only client (reads ONLY the chat-pairing namespace)

final class MirsaAIChatOnlyClient {
    let origin: URL
    private let request = MirsaAIChatOnlyNetworkRequest()

    init?(trustedOrigin: URL) {
        guard MirsaAIChatPairingRules.strictComponents(trustedOrigin) != nil else { return nil }
        self.origin = trustedOrigin
    }

    var hasStoredToken: Bool { MirsaAIChatPairingKeychain.load() != nil }

    func fetchSession() async throws -> MirsaAIChatSessionInfo {
        guard let token = MirsaAIChatPairingKeychain.load() else {
            throw MirsaAIChatOnlyError.invalidToken
        }
        return try await request.fetchSession(origin: origin, token: token)
    }

    func send(message: String) async throws -> MirsaAIChatReply {
        guard let token = MirsaAIChatPairingKeychain.load() else {
            throw MirsaAIChatOnlyError.invalidToken
        }
        return try await request.sendText(origin: origin, token: token, message: message)
    }

    func cancel() {
        request.cancel()
    }
}

// MARK: - Pairing screen

struct MirsaAIOwnerPairingView: View {
    let trustedOrigin: URL
    @Environment(\.scenePhase) private var scenePhase
    @State private var token = ""
    @State private var busy = false
    @State private var message = ""
    @State private var generation = UUID()
    @State private var pairingTask: Task<Void, Never>?
    @State private var pairingRequest: MirsaAIChatOnlyNetworkRequest?
    @State private var paired = MirsaAIChatPairingKeychain.load() != nil
    @State private var chatInput = ""
    @State private var chatReply = ""
    @State private var chatBusy = false
    @State private var chatTask: Task<Void, Never>?
    @State private var chatClient: MirsaAIChatOnlyClient?

    var body: some View {
        Form {
            Section {
                Text(trustedOrigin.host ?? "").font(.headline)
                Text("ربط محادثة المالك").font(.subheadline)
                SecureField("رمز الجهاز", text: $token)
                    .textContentType(.password)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .privacySensitive()
                    .accessibilityIdentifier("mirsa-chat-pairing-token")
                Button("تحقق باستخدام Face ID") { pair() }
                    .disabled(busy || token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Text(message).font(.footnote)
            } footer: {
                Text("صلاحية المالك يثبتها السيرفر. هذا الربط لا يفعّل تنفيذ الأدوات.")
            }
            .disabled(busy)

            if paired {
                chatSection
            }
        }
        .onAppear { paired = MirsaAIChatPairingKeychain.load() != nil }
        .onDisappear { invalidate() }
        .onChange(of: scenePhase) { _, phase in
            // Face ID itself can temporarily make the scene inactive.
            if phase == .background { invalidate() }
        }
    }

    private var chatSection: some View {
        Section {
            TextField("رسالة نصية", text: $chatInput, axis: .vertical)
                .lineLimit(1...4)
                .textInputAutocapitalization(.sentences)
                .autocorrectionDisabled()
                .disabled(chatBusy)
                .accessibilityIdentifier("mirsa-chat-only-input")
            Button("إرسال") { sendChat() }
                .disabled(chatBusy || chatInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if !chatReply.isEmpty {
                Text(chatReply).font(.footnote).textSelection(.enabled)
            }
        } header: {
            Text("محادثة نصية فقط")
        } footer: {
            Text("بدون أدوات وبدون حفظ سياق. التوكن يُقرأ من مساحة إقران المحادثة فقط.")
        }
    }

    private func invalidate() {
        generation = UUID()
        pairingTask?.cancel()
        pairingTask = nil
        pairingRequest?.cancel()
        pairingRequest = nil
        chatTask?.cancel()
        chatTask = nil
        chatClient?.cancel()
        chatClient = nil
        token = ""
        chatInput = ""
        chatReply = ""
        busy = false
        chatBusy = false
        message = ""
    }

    private func pair() {
        guard let candidate = MirsaAIChatPairingRules.sanitizedToken(token) else {
            message = "رمز الجهاز غير صالح."
            return
        }
        pairingTask?.cancel()
        pairingRequest?.cancel()
        let attempt = UUID()
        generation = attempt
        busy = true
        message = ""
        let request = MirsaAIChatOnlyNetworkRequest()
        pairingRequest = request
        let origin = trustedOrigin
        pairingTask = Task { @MainActor in
            defer {
                request.cancel()
                if generation == attempt {
                    busy = false
                    token = ""
                    pairingRequest = nil
                    pairingTask = nil
                }
            }
            let context = LAContext()
            defer { context.invalidate() }
            var error: NSError?
            guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error),
                  context.biometryType == .faceID else {
                if generation == attempt { message = "Face ID غير متاح." }
                return
            }
            do {
                let allowed = try await context.evaluatePolicy(
                    .deviceOwnerAuthenticationWithBiometrics,
                    localizedReason: "تأكيد ربط محادثة المالك")
                guard allowed, generation == attempt, !Task.isCancelled else { return }
                let verified = try await request.verifyOwner(origin: origin, token: candidate)
                guard verified, generation == attempt, !Task.isCancelled else {
                    if generation == attempt { message = "السيرفر لم يؤكد صلاحية المالك." }
                    return
                }
                guard MirsaAIChatPairingKeychain.save(candidate) else {
                    if generation == attempt { message = "تعذّر حفظ رمز الجهاز." }
                    return
                }
                if generation == attempt {
                    message = "تم التحقق وحفظ رمز الجهاز. لم يتم تفعيل الأدوات."
                    paired = true
                }
            } catch {
                if let apiError = error as? MirsaAIChatOnlyError, apiError == .cancelled { return }
                if generation == attempt && !Task.isCancelled {
                    message = "لم يكتمل الربط. لم يتم حفظ رمز جديد."
                }
            }
        }
    }

    private func sendChat() {
        let text = chatInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard text.count <= MirsaAIChatPairingRules.maxMessageChars else {
            chatReply = "الرسالة طويلة كثير."
            return
        }
        guard let client = MirsaAIChatOnlyClient(trustedOrigin: trustedOrigin) else {
            chatReply = "عنوان الربط غير مضبوط."
            return
        }
        chatTask?.cancel()
        chatClient?.cancel()
        chatBusy = true
        chatReply = ""
        chatClient = client
        chatTask = Task { @MainActor in
            defer {
                if !Task.isCancelled {
                    chatBusy = false
                    chatTask = nil
                    chatClient = nil
                }
            }
            do {
                let reply = try await client.send(message: text)
                guard !Task.isCancelled else { return }
                chatReply = reply.text
                chatInput = ""
            } catch {
                guard !Task.isCancelled else { return }
                if let apiError = error as? MirsaAIChatOnlyError {
                    switch apiError {
                    case .rateLimited:
                        chatReply = "طلبات كثيرة. جرّب بعد قليل."
                    case .unauthorized, .forbidden:
                        chatReply = "رمز الجهاز غير مقبول. أعد الربط."
                    case .cancelled:
                        return
                    default:
                        chatReply = "تعذّر إرسال الرسالة. جرّب مرة ثانية."
                    }
                } else {
                    chatReply = "تعذّر إرسال الرسالة. جرّب مرة ثانية."
                }
            }
        }
    }
}

// MARK: - Settings entry (outside the owner-only admin gate)

struct MirsaAIChatPairingSettingsSection: View {
    var body: some View {
        Section {
            if let origin = MirsaAIOwnerPairingConfiguration.trustedOrigin {
                NavigationLink {
                    MirsaAIOwnerPairingView(trustedOrigin: origin)
                } label: {
                    Label(tr5("Owner Chat Pairing", "ربط محادثة المالك",
                              de: "Eigentümer-Chat-Kopplung",
                              ckb: "بەستنەوەی چاتی خاوەن",
                              kmr: "Girêdana chatê ya xwedan"), systemImage: "faceid")
                }
            } else {
                Label(tr5("Chat pairing not configured", "ربط المحادثة غير مضبوط",
                          de: "Chat-Kopplung nicht konfiguriert",
                          ckb: "بەستنەوەی چات ڕێکنەخراوە",
                          kmr: "Girêdana chatê nehatiye saz kirin"), systemImage: "faceid")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text(tr5("Mirsa AI", "مرسى AI", de: "Mirsa AI", ckb: "Mirsa AI", kmr: "Mirsa AI"))
        } footer: {
            Text(tr5("Pairs this iPhone with the owner's text-only chat. Reachable without opening owner controls.",
                     "بيربط هالآيفون مع محادثة نصية للمالك. متاح بدون فتح لوحة المالك.",
                     de: "Koppelt dieses iPhone mit dem reinen Text-Chat des Eigentümers. Ohne Eigentümer-Steuerung erreichbar.",
                     ckb: "ئەم ئایفۆنە بە چاتی دەقی خاوەن دەبەستێتەوە. بەبێ کردنەوەی کۆنترۆڵی خاوەن بەردەستە.",
                     kmr: "Vê iPhone-ê bi chatê tenê-nivîsî yê xwedan ve girêdide. Bê vekirina kontrola xwedan tê gihîştin."))
        }
    }
}
