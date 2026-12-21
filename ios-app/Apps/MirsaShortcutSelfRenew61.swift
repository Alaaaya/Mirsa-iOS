import Foundation
import UIKit

/// Owns a finite UIKit background assertion independently of the AppIntent task.
/// Queue acceptance is not proof of installation or of Shortcuts consuming its reply.
@MainActor
final class MirsaShortcutSelfRenew61 {
    static let shared = MirsaShortcutSelfRenew61()
    static let queuedMessage = "Mirsa renewal queued. Keep your local VPN tunnel connected while renewal runs. Completion is checked next launch."
    private var work: Task<Void, Never>?
    private var assertion: UIBackgroundTaskIdentifier = .invalid
    private init() {}

    func enqueue(store: AppsStore, vm: AppViewModel) throws {
        guard work == nil, store.busy == nil, !Task.isCancelled else {
            throw MirsaNativeRefreshError.failed("Mirsa is busy or renewal was cancelled.")
        }
        let token = UIApplication.shared.beginBackgroundTask(withName: "MirsaShortcutSelfRenew61") { [weak self] in
            Task { @MainActor in self?.expire() }
        }
        guard token != .invalid else {
            throw MirsaNativeRefreshError.failed("iOS did not grant background time for self-renewal.")
        }
        assertion = token
        UserDefaults.standard.set("queued", forKey: "mirsa.shortcutSelfRenew61")
        UserDefaults.standard.synchronize()
        // The intent returns without awaiting this independent task. A grace
        // interval lets Shortcuts consume the reply before any replacement.
        work = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.finish() }
            do {
                try await Task.sleep(nanoseconds: 5_000_000_000)
                try Task.checkCancellation()
                guard self.assertion != .invalid else { return }
                UserDefaults.standard.set("running", forKey: "mirsa.shortcutSelfRenew61")
                try await MirsaNativeRefresh.shared.refresh(store: store, vm: vm, returnWhenAccepted: true)
                UserDefaults.standard.set("accepted", forKey: "mirsa.shortcutSelfRenew61")
            } catch {
                UserDefaults.standard.set("failed: " + error.localizedDescription, forKey: "mirsa.shortcutSelfRenew61")
            }
            UserDefaults.standard.synchronize()
        }
    }

    private func expire() {
        UserDefaults.standard.set("background time expired; renewal is not confirmed", forKey: "mirsa.shortcutSelfRenew61")
        UserDefaults.standard.synchronize()
        work?.cancel()
        endAssertion()
    }

    private func endAssertion() {
        guard assertion != .invalid else { return }
        let token = assertion
        assertion = .invalid
        UIApplication.shared.endBackgroundTask(token)
    }

    private func finish() {
        work = nil
        endAssertion()
    }
}
