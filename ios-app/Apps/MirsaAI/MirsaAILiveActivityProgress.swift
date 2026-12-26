import ActivityKit
import Foundation

/// Starts, updates and ends the renewal / install Live Activity using the existing
/// MirsaLiveActivity extension (no new bundle ID, no new target).
@MainActor
final class MirsaAIRenewalLiveActivity {
    static let shared = MirsaAIRenewalLiveActivity()
    private var activity: Activity<MirsaRenewalAttributes>?

    func start(title: String) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        endExisting()
        let attributes = MirsaRenewalAttributes(operationID: UUID().uuidString)
        let state = MirsaRenewalAttributes.ContentState(
            title: title, step: title, progress: nil, completed: 0, total: 0, done: false
        )
        do {
            activity = try Activity.request(attributes: attributes, content: ActivityContent(state: state, staleDate: nil))
        } catch {
            activity = nil
        }
    }

    func finish(step: String, completed: Int, total: Int) {
        guard let finished = activity else { return }
        activity = nil
        let current = finished.content.state
        let fraction: Double = total > 0 ? min(1, Double(completed) / Double(total)) : 1
        let state = MirsaRenewalAttributes.ContentState(
            title: current.title, step: step, progress: fraction,
            completed: completed, total: total, done: true
        )
        Task {
            await finished.update(ActivityContent(state: state, staleDate: nil))
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            await finished.end(ActivityContent(state: state, staleDate: nil), dismissalPolicy: .after(Date().addingTimeInterval(4)))
        }
    }

    private func endExisting() {
        guard let existing = activity else { return }
        activity = nil
        Task { await existing.end(nil, dismissalPolicy: .immediate) }
    }
}
