import UIKit
import Darwin

@_silgen_name("MirsaJIT68Probe")
private func MirsaJIT68Probe(_ osMajor: UInt32) -> Int32

@MainActor
final class MirsaJITPermit68 {
    private var lease: MirsaJITLease68
    fileprivate init(pid: Int32, deadline: TimeInterval) {
        lease = MirsaJITLease68(pid: pid, deadline: deadline)
    }
    /// Consume immediately before MirsaGuestLaunchNow. Never relaunch the host.
    func consume() -> Bool {
        lease.consume(currentPID: getpid(), now: Date().timeIntervalSince1970,
            probeSucceeded: MirsaJIT68Probe(UInt32(ProcessInfo.processInfo.operatingSystemVersion.majorVersion)) == 1)
    }
}
enum MirsaJITOutcome68 {
    case ready(MirsaJITPermit68)
    case cancelled
    case unavailable(String)
}

/// Cancellation does not prove helper cleanup. This revision never starts one.
@MainActor
final class MirsaJITCancellation68 {
    fileprivate var cancelled = false
    func cancel() { cancelled = true }
}

@MainActor
enum MirsaJITCoordinator68 {
    /// Fail closed until fresh host authorization and independent cleanup
    /// acknowledgements survive share cancellation and extension termination.
    /// No share sheet, pairing access, network operation or attach starts here.
    /// Completion is asynchronous and exactly once, including cancellation.
    @discardableResult
    static func enable(from presenter: UIViewController, pairing: Data, targetHost: String,
                       isCurrent: @escaping () -> Bool,
                       completion: @escaping (MirsaJITOutcome68) -> Void) -> MirsaJITCancellation68 {
        let cancellation = MirsaJITCancellation68()
        Task { @MainActor in
            let current = !cancellation.cancelled && isCurrent()
            let major = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
            switch MirsaJITAvailability68.outcome(current: current, osMajor: major) {
            case .cancelled: completion(.cancelled)
            case .unavailable(let reason): completion(.unavailable(reason))
            }
        }
        return cancellation
    }
}
