import Foundation

@main @MainActor enum Coordinator68Fixture {
    static func main() async {
        let presenter = UIViewController()
        var completionCount = 0
        var currentChecks = 0
        var retained: MirsaJITCancellation68?
        let cancelled: String = await withCheckedContinuation { continuation in
            let operation = MirsaJITCoordinator68.enable(from: presenter, pairing: Data([1,2,3]),
                targetHost: "10.7.0.1", isCurrent: { currentChecks += 1; return true }) { outcome in
                completionCount += 1
                switch outcome {
                case .cancelled: continuation.resume(returning: "cancelled")
                default: preconditionFailure("cancel must fail closed")
                }
            }
            retained = operation
            operation.cancel()
            operation.cancel()
            precondition(completionCount == 0)
        }
        precondition(cancelled == "cancelled" && completionCount == 1 && currentChecks == 0)
        retained?.cancel()
        await Task.yield()
        precondition(completionCount == 1)
        let stale: Bool = await withCheckedContinuation { continuation in
            MirsaJITCoordinator68.enable(from: presenter, pairing: Data(), targetHost: "",
                isCurrent: { false }) { outcome in
                switch outcome {
                case .cancelled: continuation.resume(returning: true)
                default: preconditionFailure("stale operation must cancel")
                }
            }
        }
        precondition(stale)
        let blocked: Bool = await withCheckedContinuation { continuation in
            MirsaJITCoordinator68.enable(from: presenter, pairing: Data(), targetHost: "",
                isCurrent: { true }) { outcome in
                switch outcome {
                case .unavailable(let reason):
                    precondition(reason.contains("No debugger attachment was attempted."))
                    continuation.resume(returning: true)
                default: preconditionFailure("this revision must never enable JIT")
                }
            }
        }
        precondition(blocked)
        print("JIT68 coordinator cancellation, stale-operation and no-side-effect completion fixtures passed")
    }
}
