import Foundation

/// Worker-side coalescing. No task or main-queue hop per archive entry.
/// Completion explicitly drains before the operation publishes its terminal state.
final class MirsaSigningEventRelay62: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: PersonalSigningEvent?
    private var lines: [String] = []
    private var scheduled = false
    private var closed = false
    private let deliver: @MainActor (PersonalSigningEvent) -> Void

    @MainActor init(deliver: @escaping @MainActor (PersonalSigningEvent) -> Void) {
        self.deliver = deliver
    }

    func submit(_ event: PersonalSigningEvent) {
        lock.lock()
        guard !closed else { lock.unlock(); return }
        if let line = event.diagnosticLine { lines.append(line) }
        else if pending == nil || event.stage.order >= pending!.stage.order { pending = event }
        let needsSchedule = !scheduled
        scheduled = true
        lock.unlock()
        if needsSchedule {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                MainActor.assumeIsolated { self?.flush() }
            }
        }
    }

    @MainActor func flush() {
        lock.lock()
        let event = pending
        let batch = lines
        pending = nil
        lines = []
        scheduled = false
        lock.unlock()
        if !batch.isEmpty {
            deliver(PersonalSigningEvent(stage: event?.stage ?? .preparing,
                                         diagnosticLine: batch.joined(separator: "\n")))
        }
        if let event { deliver(event) }
    }

    @MainActor func finish() {
        lock.lock()
        closed = true
        lock.unlock()
        flush()
    }
}
