import Foundation

/// Native producers enqueue without a main-queue task per line. Bounded drains
/// prevent a single verbose pairing/download burst monopolizing the UI thread.
final class MirsaNativeLogRelay62: @unchecked Sendable {
    static let shared = MirsaNativeLogRelay62 { batch in
        for line in batch { AppViewModel.sharedLogSink?(line) }
    }
    private let lock = NSLock()
    private var lines: [String] = []
    private var readIndex = 0
    private var scheduled = false
    private let deliver: @MainActor ([String]) -> Void
    private let interval: TimeInterval
    private let batchLimit: Int

    init(interval: TimeInterval = 0.1, batchLimit: Int = 128,
         deliver: @escaping @MainActor ([String]) -> Void) {
        precondition(interval >= 0 && batchLimit > 0)
        self.interval = interval
        self.batchLimit = batchLimit
        self.deliver = deliver
    }

    func submit(_ line: String) {
        lock.lock()
        lines.append(line)
        let needsSchedule = !scheduled
        scheduled = true
        lock.unlock()
        if needsSchedule { schedule() }
    }

    private func schedule() {
        DispatchQueue.main.asyncAfter(deadline: .now() + interval) { [weak self] in
            MainActor.assumeIsolated { self?.flush() }
        }
    }

    @MainActor private func flush() {
        lock.lock()
        let end = min(lines.count, readIndex + batchLimit)
        let batch = Array(lines[readIndex..<end])
        readIndex = end
        let more = end < lines.count
        if !more {
            lines.removeAll(keepingCapacity: true)
            readIndex = 0
            scheduled = false
        } else if readIndex >= 4096 {
            lines.removeFirst(readIndex)
            readIndex = 0
        }
        lock.unlock()
        deliver(batch)
        if more { schedule() }
    }
}
