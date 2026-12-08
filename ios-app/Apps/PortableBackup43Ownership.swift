import Foundation

/// All native root writers enter on the main actor and retain their token until
/// their awaited workers finish. No lock is held across an await.
@MainActor
final class PortableBackup43Ownership {
    static let shared = PortableBackup43Ownership()
    struct MutationLease: Hashable { fileprivate let id: UUID }
    enum OwnershipError: LocalizedError {
        case startupNotConfigured, recoveryFailed, busy
        var errorDescription: String? {
            switch self {
            case .startupNotConfigured: return "Portable storage recovery is not configured."
            case .recoveryFailed: return "Portable storage recovery failed. Reopen Mirsa after resolving the storage error."
            case .busy: return "A backup or native storage operation is in progress. Try again when it finishes."
            }
        }
    }
    private enum Startup { case unconfigured, configured, recovering, ready, failed }
    private enum Access { case normal, flushing, exclusive }
    private var startup: Startup = .unconfigured
    private var access: Access = .normal
    private var recovery: (@MainActor () throws -> Void)?
    private var mutations = Set<MutationLease>()
    // Injectable for the Foundation-only concurrency harness.
    private let flushDrafts: @MainActor () throws -> Void

    init(flushDrafts: @escaping @MainActor () throws -> Void = { try PersonalProjectDraftWriter.flushAll() }) {
        self.flushDrafts = flushDrafts
    }

    /// Install before any store singleton is first accessed. Never replaces a
    /// failed recovery with a no-op or opens partially recovered stores.
    func configureStartupRecovery(_ recover: @escaping @MainActor () throws -> Void) throws {
        guard startup == .unconfigured else { throw OwnershipError.busy }
        recovery = recover
        startup = .configured
    }

    func requireRecovered() throws {
        switch startup {
        case .ready: return
        case .unconfigured: throw OwnershipError.startupNotConfigured
        case .failed, .recovering: throw OwnershipError.recoveryFailed
        case .configured:
            startup = .recovering
            do {
                guard let recovery else { throw OwnershipError.startupNotConfigured }
                try recovery()
                self.recovery = nil
                startup = .ready
            } catch {
                startup = .failed
                throw error
            }
        }
    }

    func beginMutation() throws -> MutationLease {
        try requireRecovered()
        guard access == .normal else { throw OwnershipError.busy }
        return insertLease()
    }

    /// Used only by synchronous strict draft flushing while entering exclusive
    /// mode. Normal callers must never use this to bypass the exclusive fence.
    func beginDraftFlush() throws -> MutationLease {
        try requireRecovered()
        guard access != .exclusive else { throw OwnershipError.busy }
        return insertLease()
    }

    private func insertLease() -> MutationLease {
        let lease = MutationLease(id: UUID())
        mutations.insert(lease)
        return lease
    }

    func endMutation(_ lease: MutationLease) { mutations.remove(lease) }

    func beginExclusiveAccess() async throws {
        try Task.checkCancellation()
        try requireRecovered()
        guard access == .normal, mutations.isEmpty else { throw OwnershipError.busy }
        // Set the fence before flushing. Flush callbacks cannot start imports,
        // signing, or schedule another draft.
        try LocalFileServer43NativeFence.shared.beginExclusive()
        access = .flushing
        do {
            try flushDrafts()
            guard mutations.isEmpty else { throw OwnershipError.busy }
            try Task.checkCancellation()
            access = .exclusive
        } catch {
            access = .normal
            LocalFileServer43NativeFence.shared.endExclusive()
            throw error
        }
    }

    /// A committed restore with failed native reload must never leave stale writable stores.
    func failClosedAfterRestore() { startup = .failed }

    func endExclusiveAccess() {
        if access == .exclusive {
            access = .normal
            LocalFileServer43NativeFence.shared.endExclusive()
        }
    }

    func requireExclusiveAccess() throws {
        try requireRecovered()
        guard access == .exclusive else { throw OwnershipError.busy }
    }
}


extension Notification.Name {
    static let mirsaPortableRestored43 = Notification.Name("mirsa.portable.restored43")
}
