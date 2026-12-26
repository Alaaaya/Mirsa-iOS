import Foundation
import Security

// MARK: - Durable outbound queue + reliable relay helpers

/// One outbound relay frame tracked through queued → sent → delivered → acked.
struct MirsaAIOutboundMessage: Codable, Equatable, Identifiable {
    var messageId: String
    var createdAt: Date
    var data: Data
    var state: String          // "queued" | "sent" | "delivered" | "acked"
    var attempts: Int
    var sentAt: Date?
    var deliveredAt: Date?
    var ackedAt: Date?

    var id: String { messageId }
}

/// Exponential backoff with jitter for relay reconnects (never runs while killed/disabled).
enum MirsaAIRelayBackoff {
    static let base: TimeInterval = 2
    static let maximum: TimeInterval = 60

    static func delay(attempt: Int, jitter: Double = Double.random(in: 0...1), base: TimeInterval = base, maximum: TimeInterval = maximum) -> TimeInterval {
        let steps = max(0, min(attempt - 1, 8))
        let raw = base * pow(2, Double(steps))
        return min(maximum, raw) + max(0, min(1, jitter)) * min(1, base)
    }
}

struct MirsaRelayPingResult: Equatable, Sendable {
    let ok: Bool
    let nonce: String
    let latencyMs: Double?
    let ackStatus: String
    let reconnectCount: Int
    let detail: String
}

// MARK: - Optional Tier-2 fallback: Gemini Free API adapter (default OFF)

protocol MirsaAIGeminiAdapter: AnyObject {
    var isConfigured: Bool { get }
    func explain(prompt: String) async -> String?
}

/// Strictly redacted prompt builder: container data, paths, tokens, member names
/// and secrets are stripped before anything could reach an external model.
enum MirsaAIGeminiPrompt {
    static func build(for request: String) -> String {
        let redacted = MirsaAIBranding.sanitizeUserFacing(MirsaAILiwan.redact(request))
        return "You are Mirsa AI. Reply briefly in the user's language (Arabic if the request is Arabic). Never reveal secrets, paths, tokens, certificates or container data.\nUser request: \(redacted)"
    }
}

/// Tier-2 adapter stub. OFF by default. The API key is read from Keychain only;
/// there is no hardcoded key and no endpoint in this build, so `explain` returns
/// nil until a real transport is wired behind the protocol. Even when enabled it
/// only ever receives the redacted prompt from MirsaAIGeminiPrompt.
final class MirsaAIGeminiFreeAdapter: MirsaAIGeminiAdapter {
    static let shared = MirsaAIGeminiFreeAdapter()
    static let enabledKey = "mirsa.ai.gemini.enabled"
    static let keyService = "com.alaa.mirsa.ai.gemini"
    static let keyAccount = "api-key"

    var isConfigured: Bool {
        UserDefaults.standard.bool(forKey: Self.enabledKey) && Self.keychainKey() != nil
    }

    /// Stub: no network request is performed by this build.
    func explain(prompt: String) async -> String? {
        guard isConfigured else { return nil }
        _ = prompt
        return nil
    }

    @discardableResult
    static func saveKey(_ key: String) -> Bool {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keyService,
            kSecAttrAccount as String: keyAccount,
        ]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = Data(key.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    static func keychainKey() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keyService,
            kSecAttrAccount as String: keyAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let key = String(data: data, encoding: .utf8),
              !key.isEmpty else { return nil }
        return key
    }
}

/// Tier names recorded in the private Audit Log (never shown in user-facing text).
enum MirsaAIFallbackTier {
    static let relayCoordinator = "relay_coordinator"
    static let localFallback = "local_fallback"
    static let geminiFreeFallback = "gemini_free_fallback"
}
