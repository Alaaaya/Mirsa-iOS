import Foundation

// Secret-free policy model only. No transport, decryptor, credentials, persistence,
// successful-import receipt or authority constructor exists in this candidate.
struct MirsaHandoffPending: Equatable, Identifiable {
    let requestID: Data
    let processEpoch: UUID
    let generation: UInt64
    let transcriptDigest: Data
    let targetDigest: Data
    let policyDigest: Data
    let createdUTC: UInt64
    let expiresUTC: UInt64
    let monotonicDeadline: TimeInterval
    var id: Data { requestID }

    func valid(epoch: UUID, utc: UInt64, monotonic: TimeInterval) -> Bool {
        let (maxExpiry, overflow) = createdUTC.addingReportingOverflow(600)
        return requestID.count == 32 && transcriptDigest.count == 32 &&
            targetDigest.count == 32 && policyDigest.count == 32 &&
            processEpoch == epoch && !overflow && createdUTC < expiresUTC &&
            expiresUTC <= maxExpiry && utc >= createdUTC && utc < expiresUTC &&
            monotonic.isFinite && monotonicDeadline.isFinite &&
            monotonic >= 0 && monotonic < monotonicDeadline
    }
}

// Equality is a policy decision on already-validated public inputs, NOT validation.
// No constructor here authenticates an incoming pairing or public key.
// A trusted local re-pair generation must exist; unknown external re-pair observability
// is unsupported even when every visible public field is identical.
struct MirsaHandoffRelationship: Equatable {
    let hostKey: Data
    let hostIdentifier: String
    let peerKey: Data
    let peerIdentifier: String
    let peerUDID: String
    let team: String
    let stableTargetDigest: Data
    let policyDigest: Data
    let certificateSPKIDigest: Data
    let localRepairGeneration: UUID?

    enum Continuity { case sameRelationship, needsConsent, unsupported }
    static func compare(_ old: Self, _ new: Self) -> Continuity {
        guard old.localRepairGeneration != nil, new.localRepairGeneration != nil,
              [old, new].allSatisfy({ $0.hostKey.count == 32 && $0.peerKey.count == 32 &&
                  $0.certificateSPKIDigest.count == 32 && $0.stableTargetDigest.count == 32 &&
                  $0.policyDigest.count == 32 && !$0.hostIdentifier.isEmpty &&
                  !$0.peerIdentifier.isEmpty && !$0.peerUDID.isEmpty && !$0.team.isEmpty }) else {
            return .unsupported
        }
        guard old.team == new.team, old.stableTargetDigest == new.stableTargetDigest,
              old.policyDigest == new.policyDigest else { return .unsupported }
        // Certificate DER/serial/expiry intentionally are not relationship identity.
        // The full current certificate still needs strict per-cycle verification.
        return old == new ? .sameRelationship : .needsConsent
    }
}

final class MirsaHandoffConsentPolicy {
    // Not Codable/NSSecureCoding, private construction, process-local object identity.
    final class Token {
        fileprivate let reference: MirsaHandoffPending
        fileprivate init(_ reference: MirsaHandoffPending) { self.reference = reference }
    }
    private(set) var pending: MirsaHandoffPending?
    private var issued: Token?
    private(set) var generation: UInt64 = 0
    let epoch = UUID()
    private var foreground = false
    private var unlocked = false
    private var consumed = Set<Data>()
    private var stopped = false
    private let historyLimit = 256

    func environment(active: Bool, protectedDataAvailable: Bool) {
        foreground = active
        unlocked = protectedDataAvailable
        if !active || !protectedDataAvailable { deny() }
    }
    func offer(_ value: MirsaHandoffPending, utc: UInt64, monotonic: TimeInterval) -> Bool {
        guard !stopped, foreground, unlocked, pending == nil, issued == nil,
              value.generation == generation, value.monotonicDeadline <= monotonic + 600,
              !consumed.contains(value.requestID),
              value.valid(epoch: epoch, utc: utc, monotonic: monotonic) else { return false }
        pending = value
        return true
    }
    func approve(exact value: MirsaHandoffPending, utc: UInt64, monotonic: TimeInterval) -> Token? {
        guard issued == nil, foreground, unlocked, pending == value,
              value.valid(epoch: epoch, utc: utc, monotonic: monotonic) else {
            deny()
            return nil
        }
        let token = Token(value)
        issued = token
        return token
    }
    // Consume FIRST, including failed attempts. This grants no import authority.
    // A real synchronous validation/commit adapter is deliberately absent.
    func consume(_ token: Token, exact value: MirsaHandoffPending,
                 utc: UInt64, monotonic: TimeInterval) -> Bool {
        let recognized = issued === token
        issued = nil
        let accepted = recognized && foreground && unlocked && pending == value &&
            token.reference == value && !consumed.contains(value.requestID) &&
            value.valid(epoch: epoch, utc: utc, monotonic: monotonic)
        invalidate()
        return accepted
    }
    func deny() { invalidate() }
    func revoke() { invalidate() }
    func willSuspend() { invalidate() }
    private func invalidate() {
        if let pending {
            if consumed.count < historyLimit { consumed.insert(pending.requestID) }
            else { stopped = true }
        }
        pending = nil
        issued = nil
        let (next, overflow) = generation.addingReportingOverflow(1)
        generation = next
        if overflow { stopped = true }
    }
}
