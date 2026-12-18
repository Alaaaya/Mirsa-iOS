import Foundation

/// A process-local fence for project writers on both the main actor and utility
/// workers. Storage/HTTP writers must use the same instance as native writers.
/// This does not replace the portable-backup root ownership lease.
final class PersonalProjectMutationFence: @unchecked Sendable {
    static let shared = PersonalProjectMutationFence()
    enum AccessError: Error, Equatable {
        case unavailable, locked, archived, busy, stale
    }
    struct Ticket: Equatable, Sendable {
        fileprivate let fence: UUID
        fileprivate let project: UUID
        fileprivate let generation: UUID
    }
    struct Lease: Hashable, Sendable {
        fileprivate let fence: UUID
        fileprivate let project: UUID
        fileprivate let token: UUID
    }
    private struct Entry {
        var policy: PersonalProjectPolicy
        var generation = UUID()
        var leases = Set<UUID>()
        var exclusive: UUID?
        var transitioning = false
    }
    private let mutex = NSLock()
    private let identity = UUID()
    private var entries: [UUID: Entry] = [:]
    private var accepting = true

    private func synchronized<T>(_ work: () throws -> T) rethrows -> T {
        mutex.lock()
        defer { mutex.unlock() }
        return try work()
    }

    /// Call after validating the complete library index, not from a draft read.
    /// Reload refuses in-flight workers; stale queued tickets never survive it.
    func replaceSnapshot(_ policies: [UUID: PersonalProjectPolicy]) throws {
        try synchronized {
            guard entries.values.allSatisfy({ $0.leases.isEmpty && !$0.transitioning }) else {
                throw AccessError.busy
            }
            entries = policies.mapValues { Entry(policy: $0) }
            accepting = true
        }
    }

    /// An unreadable native index must not leave old queued writes authorized.
    /// Already-running leases can finish and release, but new work stays closed
    /// until a completely validated snapshot has been published successfully.
    func invalidateSnapshot() {
        synchronized {
            accepting = false
            for project in Array(entries.keys) { entries[project]!.generation = UUID() }
        }
    }

    /// Register an import without invalidating queued work on existing projects.
    /// Reserve before persistence so a failed index write publishes no entry.
    func register(_ project: UUID, policy: PersonalProjectPolicy,
                  persist: () throws -> Void) throws {
        try synchronized {
            guard accepting else { throw AccessError.unavailable }
            guard entries[project] == nil else { throw AccessError.busy }
            var entry = Entry(policy: policy)
            entry.transitioning = true
            entries[project] = entry
        }
        do {
            try persist()
            synchronized { entries[project]!.transitioning = false }
        } catch {
            synchronized { _ = entries.removeValue(forKey: project) }
            throw error
        }
    }

    func policy(for project: UUID) throws -> PersonalProjectPolicy {
        try synchronized {
            guard accepting, let entry = entries[project] else { throw AccessError.unavailable }
            guard !entry.transitioning else { throw AccessError.busy }
            return entry.policy
        }
    }

    /// Capture when scheduling, not after a delayed task or attachment finishes.
    /// A lock/archive/unlock cycle invalidates work from the earlier generation.
    func ticket(for project: UUID) throws -> Ticket {
        try synchronized {
            guard accepting, let entry = entries[project] else { throw AccessError.unavailable }
            try requireWritable(entry)
            return Ticket(fence: identity, project: project, generation: entry.generation)
        }
    }

    /// Retain until the awaited worker has actually finished, including errors
    /// and cancellation. Cancelling a Task alone does not release its lease.
    /// Destructive operations require exclusive=true before any filesystem I/O.
    func begin(_ ticket: Ticket, exclusive: Bool = false) throws -> Lease {
        try synchronized {
            guard accepting, ticket.fence == identity, var entry = entries[ticket.project] else {
                throw AccessError.unavailable
            }
            guard entry.generation == ticket.generation else { throw AccessError.stale }
            try requireWritable(entry)
            guard !exclusive || entry.leases.isEmpty else { throw AccessError.busy }
            let token = UUID()
            entry.leases.insert(token)
            if exclusive { entry.exclusive = token }
            entries[ticket.project] = entry
            return Lease(fence: identity, project: ticket.project, token: token)
        }
    }

    func end(_ lease: Lease) {
        synchronized {
            guard lease.fence == identity, var entry = entries[lease.project],
                  entry.leases.remove(lease.token) != nil else { return }
            if entry.exclusive == lease.token { entry.exclusive = nil }
            entries[lease.project] = entry
        }
    }

    /// Persist the new library metadata before publishing the in-memory policy.
    /// The fence is closed during persistence, without holding a mutex across
    /// disk I/O or callbacks. On failure the previous policy remains authoritative.
    /// Even unlock/restore must use this method so old queued edits stay stale.
    func setPolicy(_ policy: PersonalProjectPolicy, for project: UUID,
                   persist: (PersonalProjectPolicy) throws -> Void) throws {
        try synchronized {
            guard accepting, var entry = entries[project] else { throw AccessError.unavailable }
            guard entry.leases.isEmpty, !entry.transitioning else { throw AccessError.busy }
            entry.transitioning = true
            entries[project] = entry
        }
        do {
            try persist(policy)
            synchronized {
                // No API can replace/remove a transitioning entry.
                entries[project]!.policy = policy
                entries[project]!.generation = UUID()
                entries[project]!.transitioning = false
            }
        } catch {
            synchronized { entries[project]!.transitioning = false }
            throw error
        }
    }

    /// Storage pruning must prove it still owns this exact project exclusively.
    /// An arbitrary UUID or a lease from another fence cannot authorize I/O.
    func validateExclusive(_ lease: Lease, for project: UUID) throws {
        try synchronized {
            guard accepting, lease.fence == identity, lease.project == project,
                  let entry = entries[project], entry.exclusive == lease.token,
                  entry.leases == [lease.token], !entry.transitioning else {
                throw AccessError.stale
            }
        }
    }

    /// Even deleting only an icon/draft or one legacy representation invalidates
    /// queued edits, so an earlier editor cannot recreate a removed companion.
    func invalidateQueued(_ lease: Lease) throws {
        try synchronized {
            guard accepting, lease.fence == identity, var entry = entries[lease.project],
                  entry.exclusive == lease.token, entry.leases == [lease.token] else {
                throw AccessError.stale
            }
            entry.generation = UUID()
            entries[lease.project] = entry
        }
    }

    /// Remove only after exclusive deletion and its index update both succeed.
    /// Failure leaves the entry fenced until the caller ends its lease.
    func didDelete(_ lease: Lease) throws {
        try synchronized {
            guard lease.fence == identity, let entry = entries[lease.project],
                  entry.exclusive == lease.token, entry.leases == [lease.token] else {
                throw AccessError.stale
            }
            entries.removeValue(forKey: lease.project)
        }
    }

    private func requireWritable(_ entry: Entry) throws {
        guard !entry.transitioning, entry.exclusive == nil else { throw AccessError.busy }
        guard !entry.policy.isLocked else { throw AccessError.locked }
        guard !entry.policy.isArchived else { throw AccessError.archived }
    }
}
