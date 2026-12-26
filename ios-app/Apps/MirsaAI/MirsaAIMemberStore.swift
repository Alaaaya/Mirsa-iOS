import Foundation
import Security

// MARK: - Members, tokens & permissions

/// One team member allowed to reach Mirsa AI through the relay.
/// Only metadata is stored here; the bearer token itself lives in Keychain.
struct MirsaAIMember: Codable, Identifiable, Equatable, Sendable {
    var id: UUID
    var name: String
    var role: MirsaMCPMemberRole
    var createdAt: Date
    var revokedAt: Date?
    var lastUsedAt: Date?
    /// SHA-256 hex of the revoked token, kept only so a revoked caller can be
    /// named in the audit log (`revoked_token`) after the secret is deleted.
    var revokedTokenDigest: String?
    /// True for the coordinator (Muse). A coordinator may read, delegate and
    /// summarize, but can never execute a mutating/sensitive action itself.
    var isCoordinator: Bool? = nil
    /// Id of the matching token on the Mirsa AI relay server, when this member
    /// was created through the server-verified owner sheet. Metadata only.
    var serverTokenID: String? = nil

    var isActive: Bool { revokedAt == nil }
    var isCoordinatorFlag: Bool { isCoordinator == true }
    var allowedScopes: Set<MirsaAIMCPScope> {
        var scopes = role.allowedScopes
        if isCoordinatorFlag { scopes.insert(.orchestrate) }
        return scopes
    }

    /// Coordinator least-privilege: mutating scopes are always refused.
    func allows(_ scope: MirsaAIMCPScope) -> Bool {
        if isCoordinatorFlag && scope.isMutating { return false }
        return allowedScopes.contains(scope)
    }

    func allows(_ tool: MirsaAIToolDefinition) -> Bool { allows(tool.scope) }
}

enum MirsaAIMemberAuthResult: Equatable {
    case authorized(MirsaAIMember)
    case revoked(MirsaAIMember)
    case rejected
}

/// Secret storage abstraction so hosted tests never depend on the simulator keychain.
protocol MirsaAIMCPSecretStore: AnyObject {
    func save(_ secret: String, for memberID: UUID) -> Bool
    func load(for memberID: UUID) -> String?
    func delete(for memberID: UUID)
}

/// Production store: Keychain only, this-device-only, never UserDefaults or logs.
final class MirsaAIMCPKeychainSecretStore: MirsaAIMCPSecretStore {
    static let service = "com.alaa.mirsa.mcp.member"

    private func baseQuery(_ memberID: UUID) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: memberID.uuidString,
        ]
    }

    func save(_ secret: String, for memberID: UUID) -> Bool {
        let query = baseQuery(memberID)
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = Data(secret.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        add[kSecAttrSynchronizable as String] = false
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    func load(for memberID: UUID) -> String? {
        var query = baseQuery(memberID)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let secret = String(data: data, encoding: .utf8),
              !secret.isEmpty else { return nil }
        return secret
    }

    func delete(for memberID: UUID) {
        SecItemDelete(baseQuery(memberID) as CFDictionary)
    }
}

/// In-memory secret store for unit tests only. Never wired into the app.
final class MirsaAIMCPMemorySecretStore: MirsaAIMCPSecretStore {
    private var values: [UUID: String] = [:]

    func save(_ secret: String, for memberID: UUID) -> Bool {
        values[memberID] = secret
        return true
    }

    func load(for memberID: UUID) -> String? { values[memberID] }

    func delete(for memberID: UUID) { values.removeValue(forKey: memberID) }
}

/// Member metadata (UserDefaults JSON) + Keychain token secrets.
@MainActor
final class MirsaAIMemberStore: ObservableObject {
    static let membersKey = "mirsa.ai.members.v1"

    private let defaults: UserDefaults
    private let secrets: MirsaAIMCPSecretStore
    @Published private(set) var members: [MirsaAIMember] = []

    init(defaults: UserDefaults = .standard, secrets: MirsaAIMCPSecretStore = MirsaAIMCPKeychainSecretStore()) {
        self.defaults = defaults
        self.secrets = secrets
        if let data = defaults.data(forKey: Self.membersKey),
           let decoded = try? JSONDecoder().decode([MirsaAIMember].self, from: data) {
            members = decoded
        }
    }

    var activeMembers: [MirsaAIMember] { members.filter(\.isActive) }
    var revokedMembers: [MirsaAIMember] { members.filter { !$0.isActive }.sorted { ($0.revokedAt ?? .distantPast) > ($1.revokedAt ?? .distantPast) } }

    /// Creates a member and returns the plaintext token exactly once.
    /// Nothing is stored in UserDefaults except metadata; the token goes to Keychain.
    /// When the server already issued the token (owner sheet), `token` carries that
    /// secret so the Keychain holds the same credential the relay knows by hash.
    @discardableResult
    func addMember(name: String, role: MirsaMCPMemberRole, isCoordinator: Bool = false,
                   token suppliedToken: String? = nil, serverTokenID: String? = nil) -> (member: MirsaAIMember, token: String)? {
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(MirsaAIProtocol.maxMemberNameLength))
        guard !trimmed.isEmpty, members.count < MirsaAIProtocol.maxMembers else { return nil }
        let id = UUID()
        let token = suppliedToken ?? MirsaAIProtocol.generateMemberToken()
        guard !token.isEmpty, secrets.save(token, for: id) else { return nil }
        let member = MirsaAIMember(id: id, name: trimmed, role: role, createdAt: Date(), revokedAt: nil, lastUsedAt: nil, revokedTokenDigest: nil, isCoordinator: isCoordinator ? true : nil, serverTokenID: serverTokenID)
        members.append(member)
        persist()
        return (member, token)
    }

    func setRole(_ role: MirsaMCPMemberRole, for id: UUID) {
        guard let index = members.firstIndex(where: { $0.id == id && $0.isActive }) else { return }
        members[index].role = role
        persist()
    }

    func rename(_ name: String, for id: UUID) {
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(MirsaAIProtocol.maxMemberNameLength))
        guard !trimmed.isEmpty, let index = members.firstIndex(where: { $0.id == id }) else { return }
        members[index].name = trimmed
        persist()
    }

    /// Individual revoke: deletes this member's Keychain secret and keeps a digest
    /// only for audit attribution. Other members are unaffected.
    @discardableResult
    func revoke(_ id: UUID, now: Date = Date()) -> MirsaAIMember? {
        guard let index = members.firstIndex(where: { $0.id == id && $0.isActive }) else { return nil }
        if let secret = secrets.load(for: id) {
            members[index].revokedTokenDigest = MirsaAIProtocol.sha256Hex(secret)
        }
        secrets.delete(for: id)
        members[index].revokedAt = now
        persist()
        return members[index]
    }

    /// Constant-time verification against active Keychain secrets, then against
    /// revoked digests so a revoked caller is still named in the audit log.
    func authenticate(token: String, now: Date = Date()) -> MirsaAIMemberAuthResult {
        guard !token.isEmpty else { return .rejected }
        for index in members.indices where members[index].isActive {
            guard let secret = secrets.load(for: members[index].id) else { continue }
            if MirsaAIProtocol.tokensMatch(token, secret) {
                members[index].lastUsedAt = now
                let updated = members[index]
                persist()
                return .authorized(updated)
            }
        }
        let digest = MirsaAIProtocol.sha256Hex(token)
        for member in members where !member.isActive {
            if let revoked = member.revokedTokenDigest, MirsaAIProtocol.tokensMatch(digest, revoked) {
                return .revoked(member)
            }
        }
        return .rejected
    }

    func member(id: UUID) -> MirsaAIMember? { members.first(where: { $0.id == id }) }

    /// Test/diagnostic helper: number of active members holding a Keychain secret.
    func secretCount() -> Int {
        members.filter { $0.isActive && secrets.load(for: $0.id) != nil }.count
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(members) {
            defaults.set(data, forKey: Self.membersKey)
        }
    }
}
