import Foundation

// Lifecycle permission only, never sender/credential authority. Not connected to UI,
// Keychain, transport or decryptor. Production capability gates remain mandatory.
@MainActor
final class MirsaHandoffBoundedValidation {
    enum Failure: Error { case invalidated }
    final class Operation {
        fileprivate let pending: MirsaHandoffPending
        fileprivate let session: UUID
        fileprivate let revision: UInt64
        fileprivate init(pending: MirsaHandoffPending, session: UUID, revision: UInt64) {
            self.pending = pending; self.session = session; self.revision = revision
        }
    }
    private let policy = MirsaHandoffConsentPolicy()
    private var current: Operation?
    private var revision: UInt64 = 0
    private var active = false
    private var unlocked = false
    private var stopped = false
    var epoch: UUID { policy.epoch }
    var generation: UInt64 { policy.generation }

    func environment(active: Bool, protectedDataAvailable: Bool) {
        self.active = active; unlocked = protectedDataAvailable
        if !active || !protectedDataAvailable { cancel() }
        policy.environment(active: active, protectedDataAvailable: protectedDataAvailable)
    }
    func offer(_ pending: MirsaHandoffPending, utc: UInt64, monotonic: TimeInterval) -> Bool {
        guard !stopped, current == nil else { return false }
        return policy.offer(pending, utc: utc, monotonic: monotonic)
    }
    // The caller must derive session from the actual authenticated transport instance,
    // never from request fields. UUID is a local association, NOT authentication.
    func approve(exact pending: MirsaHandoffPending, session: UUID,
                 utc: UInt64, monotonic: TimeInterval) -> Operation? {
        guard !stopped, current == nil,
              let token = policy.approve(exact: pending, utc: utc, monotonic: monotonic),
              policy.consume(token, exact: pending, utc: utc, monotonic: monotonic) else {
            cancel(); return nil
        }
        let operation = Operation(pending: pending, session: session, revision: revision)
        current = operation
        return operation
    }
    // Required at operation entry, after EVERY suspension, and before final synchronous
    // validated atomic commit. No method here claims those external checks have passed.
    func checkpoint(_ operation: Operation, session: UUID,
                    utc: UInt64, monotonic: TimeInterval) throws {
        guard !stopped, current === operation, operation.revision == revision,
              operation.session == session, active, unlocked, !Task.isCancelled,
              operation.pending.valid(epoch: epoch, utc: utc, monotonic: monotonic) else {
            cancel(); throw Failure.invalidated
        }
    }
    // The only allowed commit call consumes the operation BEFORE invoking synchronous
    // caller code. No await, retry, storage implementation or authority is supplied here.
    func finish(_ operation: Operation, session: UUID, utc: UInt64,
                monotonic: TimeInterval, commit: () throws -> Void) throws {
        try checkpoint(operation, session: session, utc: utc, monotonic: monotonic)
        cancel()
        try commit()
    }
    func cancel() {
        current = nil
        policy.deny()
        let (next, overflow) = revision.addingReportingOverflow(1)
        revision = next
        if overflow { stopped = true }
    }
    func revoke() { cancel(); policy.revoke() }
}
