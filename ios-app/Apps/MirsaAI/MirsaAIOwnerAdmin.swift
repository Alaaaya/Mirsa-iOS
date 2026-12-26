import Foundation
import Security

// MARK: - Server-verified owner session model
//
// The iOS client never decides by itself who is the owner.  The relay server
// answers GET /v1/mirsa-ai/session with a role derived on the server; until
// that answer is `role == "owner"` with `canAccessAdmin == true` the owner
// controls stay hidden and fail-closed (`.unknown`).

enum MirsaAIServerRole: String, Codable, Equatable, Sendable {
    case unknown
    case user
    case owner

    init(serverValue: String?) {
        switch (serverValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "owner": self = .owner
        case "user": self = .user
        default: self = .unknown
        }
    }
}

struct MirsaAIServerSession: Equatable, Sendable {
    var role: MirsaAIServerRole
    var deviceId: String
    var canAccessAdmin: Bool
    var canRunTools: Bool
    var connected: Bool

    static let unknown = MirsaAIServerSession(role: .unknown, deviceId: "", canAccessAdmin: false,
                                              canRunTools: false, connected: false)
}

struct MirsaAIServerConfig: Codable, Equatable, Sendable {
    var enabled: Bool
    var killSwitch: Bool
    var relayUrl: String
    var model: String?
    var updatedAt: String?
    var updatedBy: String?

    static let fallback = MirsaAIServerConfig(enabled: true, killSwitch: false, relayUrl: "",
                                              model: nil, updatedAt: nil, updatedBy: nil)
}

struct MirsaAIServerToken: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var accountId: String
    var accountEmail: String?
    var deviceId: String
    var label: String
    var createdAt: String?
    var lastUsedAt: String?
    var revokedAt: String?
    var active: Bool
}

struct MirsaAIServerAuditEntry: Identifiable, Equatable, Sendable {
    var numericId: Int
    var timestamp: String
    var accountId: String
    var deviceId: String
    var role: String
    var method: String
    var route: String
    var action: String
    var result: String
    var status: Int
    var detail: String?

    var id: Int { numericId }
}

struct MirsaAIServerPingReply: Equatable, Sendable {
    var pong: Bool
    var nonce: String
    var serverTimestamp: String
    var serverTimeMs: Double
    var service: String
    var version: String
    var role: String
}

struct MirsaAIOwnerServerPing: Equatable, Sendable {
    var reply: MirsaAIServerPingReply
    var rttMs: Double
    var at: Date
}

enum MirsaAIServerError: Error, Equatable, Sendable, LocalizedError {
    case unauthorized
    case forbidden
    case disabled
    case unavailable
    case invalidResponse

    var isAuthorizationFailure: Bool { self == .unauthorized || self == .forbidden }

    var errorDescription: String? {
        switch self {
        case .unauthorized:
            return tr5("Your session is no longer valid. Admin controls were closed.",
                       "جلستك ما عادت صالحة. انسكّرت لوحة الإدارة.",
                       de: "Deine Sitzung ist nicht mehr gültig. Die Admin-Steuerung wurde geschlossen.",
                       ckb: "دانیشتنەکەت چیتر دروست نییە. کۆنترۆڵی ئەدمین داخرا.",
                       kmr: "Danişîna te êdî derbasdar nîne. Kontrola admin hate girtin.")
        case .forbidden:
            return tr5("The server refused owner access. Admin controls were closed.",
                       "السيرفر رفض صلاحية المالك. انسكّرت لوحة الإدارة.",
                       de: "Der Server hat den Eigentümerzugriff abgelehnt. Die Admin-Steuerung wurde geschlossen.",
                       ckb: "سێرڤەر دەستگەیشتنی خاوەنەکەی ڕەتکردەوە. کۆنترۆڵی ئەدمین داخرا.",
                       kmr: "Serverê gihîştina xwedan red kir. Kontrola admin hate girtin.")
        case .disabled:
            return tr5("The relay is disabled by the kill switch.", "الريلاي موقّف بمفتاح الإيقاف.",
                       de: "Das Relay ist durch den Kill-Switch deaktiviert.",
                       ckb: "ڕێلای بە کلیلی وەستاندن ناچالاک کراوە.", kmr: "Relay bi kilîta rawestandinê neçalak e.")
        case .unavailable:
            return tr5("Could not reach the relay server.", "ما قدرنا نوصل لسيرفر الريلاي.",
                       de: "Der Relay-Server ist nicht erreichbar.", ckb: "نەتوانرا بگەینە سێرڤەری ڕێلای.",
                       kmr: "Negihîşt servera relayê.")
        case .invalidResponse:
            return tr5("The relay server sent an unexpected response.", "السيرفر رجّع رد غير متوقع.",
                       de: "Der Relay-Server hat unerwartet geantwortet.", ckb: "سێرڤەر وەڵامێکی چاوەڕواننەکراوی دایەوە.",
                       kmr: "Serverê bersiveke nediyar vegerand.")
        }
    }
}

// MARK: - Device credential (Bearer token for this iPhone)
//
// Only the device's own bearer token is kept, in the Keychain, this-device-only.
// It is never written to app preferences, logs or exported settings.

protocol MirsaAIDeviceCredentialStore: AnyObject {
    func load() -> String?
    func save(_ token: String) -> Bool
    func delete()
}

final class MirsaAIKeychainDeviceCredentialStore: MirsaAIDeviceCredentialStore {
    static let service = "com.alaa.mirsa.ai.device"
    static let account = "device-token"

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.account,
        ]
    }

    func load() -> String? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let token = String(data: data, encoding: .utf8),
              !token.isEmpty else { return nil }
        return token
    }

    func save(_ token: String) -> Bool {
        let query = baseQuery
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = Data(token.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        add[kSecAttrSynchronizable as String] = false
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    func delete() {
        SecItemDelete(baseQuery as CFDictionary)
    }
}

/// In-memory credential store for unit tests only. Never wired into the app.
final class MirsaAIMemoryDeviceCredentialStore: MirsaAIDeviceCredentialStore {
    var value: String?
    func load() -> String? { value }
    func save(_ token: String) -> Bool { value = token; return true }
    func delete() { value = nil }
}

// MARK: - Relay server API

@MainActor
protocol MirsaAIServerAPI: AnyObject {
    var baseURL: URL? { get set }
    func fetchSession(token: String) async throws -> MirsaAIServerSession
    func fetchConfig(token: String) async throws -> MirsaAIServerConfig
    func updateConfig(token: String, patch: [String: Any]) async throws -> MirsaAIServerConfig
    func listTokens(token: String) async throws -> [MirsaAIServerToken]
    func createToken(token: String, accountId: String?, deviceId: String?, label: String) async throws -> (token: MirsaAIServerToken, secret: String)
    func revokeToken(token: String, id: String) async throws
    func fetchAudit(token: String, limit: Int) async throws -> [MirsaAIServerAuditEntry]
    func adminPing(token: String, nonce: String) async throws -> MirsaAIServerPingReply
    func executeTool(token: String, tool: String, arguments: [String: Any]) async throws -> String
    func disconnectDevice(token: String, deviceId: String) async throws
}

/// URLSession implementation talking to `backend/mirsa-ai-relay` over HTTPS.
/// Bearer token in `Authorization`; never logs the token or response bodies.
@MainActor
final class MirsaAIHTTPServerAPI: MirsaAIServerAPI {
    var baseURL: URL?
    private let session: URLSession
    private let timeout: TimeInterval

    init(session: URLSession? = nil, timeout: TimeInterval = 10) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = timeout
            config.timeoutIntervalForResource = timeout + 2
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.urlCache = nil
            config.httpCookieAcceptPolicy = .never
            config.httpShouldSetCookies = false
            self.session = URLSession(configuration: config)
        }
        self.timeout = timeout
    }

    private func send(_ method: String, _ path: String, token: String, body: [String: Any]? = nil) async throws -> [String: Any] {
        guard let baseURL = self.baseURL,
              var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw MirsaAIServerError.unavailable
        }
        comps.path = path
        comps.query = nil
        comps.fragment = nil
        guard let url = comps.url else { throw MirsaAIServerError.unavailable }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            guard JSONSerialization.isValidJSONObject(body),
                  let data = try? JSONSerialization.data(withJSONObject: body) else {
                throw MirsaAIServerError.invalidResponse
            }
            request.httpBody = data
        }
        let result: (Data, URLResponse)
        do {
            result = try await session.data(for: request)
        } catch {
            throw MirsaAIServerError.unavailable
        }
        let data = result.0
        let response = result.1
        guard let http = response as? HTTPURLResponse else { throw MirsaAIServerError.invalidResponse }
        switch http.statusCode {
        case 413: throw MirsaAIServerError.invalidResponse
        case 401: throw MirsaAIServerError.unauthorized
        case 403: throw MirsaAIServerError.forbidden
        case 503: throw MirsaAIServerError.disabled
        case 200...299:
            guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                throw MirsaAIServerError.invalidResponse
            }
            return obj
        default:
            throw MirsaAIServerError.invalidResponse
        }
    }

    func fetchSession(token: String) async throws -> MirsaAIServerSession {
        let json = try await send("GET", "/v1/mirsa-ai/session", token: token)
        let role = MirsaAIServerRole(serverValue: json["role"] as? String)
        let serverConfirmsOwner = role == .owner
        return MirsaAIServerSession(
            role: role,
            deviceId: (json["deviceId"] as? String) ?? "",
            canAccessAdmin: serverConfirmsOwner && ((json["canAccessAdmin"] as? Bool) ?? false),
            canRunTools: serverConfirmsOwner && ((json["canRunTools"] as? Bool) ?? false),
            connected: (json["connected"] as? Bool) ?? false
        )
    }

    func fetchConfig(token: String) async throws -> MirsaAIServerConfig {
        let json = try await send("GET", "/v1/mirsa-ai/admin/config", token: token)
        return Self.config(from: json)
    }

    func updateConfig(token: String, patch: [String: Any]) async throws -> MirsaAIServerConfig {
        let json = try await send("PUT", "/v1/mirsa-ai/admin/config", token: token, body: patch)
        return Self.config(from: json)
    }

    func listTokens(token: String) async throws -> [MirsaAIServerToken] {
        let json = try await send("GET", "/v1/mirsa-ai/admin/tokens", token: token)
        let rows = (json["tokens"] as? [[String: Any]]) ?? []
        return rows.map(Self.token(from:))
    }

    func createToken(token: String, accountId: String?, deviceId: String?, label: String) async throws -> (token: MirsaAIServerToken, secret: String) {
        var body: [String: Any] = ["label": label]
        if let accountId, !accountId.isEmpty { body["accountId"] = accountId }
        if let deviceId, !deviceId.isEmpty { body["deviceId"] = deviceId }
        let json = try await send("POST", "/v1/mirsa-ai/admin/tokens", token: token, body: body)
        guard let row = json["token"] as? [String: Any], let secret = json["secret"] as? String, !secret.isEmpty else {
            throw MirsaAIServerError.invalidResponse
        }
        return (Self.token(from: row), secret)
    }

    func revokeToken(token: String, id: String) async throws {
        let encoded = id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? id
        _ = try await send("DELETE", "/v1/mirsa-ai/admin/tokens/" + encoded, token: token)
    }

    func fetchAudit(token: String, limit: Int) async throws -> [MirsaAIServerAuditEntry] {
        let json = try await send("GET", "/v1/mirsa-ai/admin/audit?limit=\(max(1, min(limit, 500)))", token: token)
        let rows = (json["entries"] as? [[String: Any]]) ?? []
        return rows.map { row in
            MirsaAIServerAuditEntry(
                numericId: (row["id"] as? NSNumber)?.intValue ?? 0,
                timestamp: (row["timestamp"] as? String) ?? "",
                accountId: (row["accountId"] as? String) ?? "",
                deviceId: (row["deviceId"] as? String) ?? "",
                role: (row["role"] as? String) ?? "",
                method: (row["method"] as? String) ?? "",
                route: (row["route"] as? String) ?? "",
                action: (row["action"] as? String) ?? "",
                result: (row["result"] as? String) ?? "",
                status: (row["status"] as? NSNumber)?.intValue ?? 0,
                detail: row["detail"] as? String
            )
        }
    }

    func adminPing(token: String, nonce: String) async throws -> MirsaAIServerPingReply {
        let json = try await send("POST", "/v1/mirsa-ai/admin/ping", token: token, body: ["nonce": nonce])
        return MirsaAIServerPingReply(
            pong: (json["pong"] as? Bool) ?? false,
            nonce: (json["nonce"] as? String) ?? "",
            serverTimestamp: (json["serverTimestamp"] as? String) ?? "",
            serverTimeMs: (json["serverTimeMs"] as? NSNumber)?.doubleValue ?? 0,
            service: (json["service"] as? String) ?? "",
            version: (json["version"] as? String) ?? "",
            role: (json["role"] as? String) ?? ""
        )
    }

    func executeTool(token: String, tool: String, arguments: [String: Any]) async throws -> String {
        let json = try await send("POST", "/v1/mirsa-ai/admin/tools/execute", token: token,
                                  body: ["tool": tool, "arguments": arguments])
        let result: Any = json["result"] ?? [String: Any]()
        if JSONSerialization.isValidJSONObject(result),
           let data = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]),
           let text = String(data: data, encoding: .utf8) {
            return text
        }
        return "ok"
    }

    func disconnectDevice(token: String, deviceId: String) async throws {
        _ = try await send("POST", "/v1/mirsa-ai/device/disconnect", token: token, body: ["deviceId": deviceId])
    }

    private static func config(from json: [String: Any]) -> MirsaAIServerConfig {
        MirsaAIServerConfig(
            enabled: (json["enabled"] as? Bool) ?? false,
            killSwitch: (json["killSwitch"] as? Bool) ?? false,
            relayUrl: (json["relayUrl"] as? String) ?? "",
            model: json["model"] as? String,
            updatedAt: json["updatedAt"] as? String,
            updatedBy: json["updatedBy"] as? String
        )
    }

    private static func token(from row: [String: Any]) -> MirsaAIServerToken {
        MirsaAIServerToken(
            id: (row["id"] as? String) ?? "",
            accountId: (row["accountId"] as? String) ?? "",
            accountEmail: row["accountEmail"] as? String,
            deviceId: (row["deviceId"] as? String) ?? "",
            label: (row["label"] as? String) ?? "",
            createdAt: row["createdAt"] as? String,
            lastUsedAt: row["lastUsedAt"] as? String,
            revokedAt: row["revokedAt"] as? String,
            active: (row["active"] as? Bool) ?? false
        )
    }
}

// MARK: - Token row shown in the owner sheet

struct MirsaAIOwnerTokenRow: Identifiable, Equatable, Sendable {
    var id: String
    var label: String
    var deviceId: String
    var accountId: String
    var createdAt: String?
    var lastUsedAt: String?
    var active: Bool
    var localMemberID: UUID?
    var isServerBacked: Bool
}
