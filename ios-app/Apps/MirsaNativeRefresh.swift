import Foundation
import UIKit

/// Self-renewal re-signs and reinstalls the CURRENTLY INSTALLED Mirsa bundle
/// with Mirsa's own Apple ID session and pairing record: the same existing
/// installSelf path the in-app IPA update uses, with no downloaded IPA. Same
/// bundle id/team/entitlements are required for in-place replacement, but are
/// not by themselves proof that the session survives the replacement.
/// iOS terminates Mirsa when the replacement lands, so a returned call is NOT a
/// receipt; the receipt is checked on the next launch (MirsaSelfRenewReceipt).
@MainActor
final class MirsaNativeRefresh {
    static let shared = MirsaNativeRefresh()
    // Enabled at the owner's request after on-device in-place updates preserved
    // the active session through builds .49, .51 and .52. The next-launch
    // receipt still decides whether self-renewal actually completed.
    static let isReady = true
    private init() {}
    static var statusMessage: String {
        tr5("Mirsa renews itself last. iOS closes Mirsa when the renewed copy is installed; reopen Mirsa to see the result.",
            "مرسى بيجدّد حالو بالآخر. iOS بيسكّر مرسى لما تنزل النسخة المجدّدة؛ افتح مرسى من جديد لتشوف النتيجة.",
            de: "Mirsa erneuert sich zuletzt selbst. iOS schließt Mirsa, sobald die erneuerte Kopie installiert ist; Mirsa erneut öffnen, um das Ergebnis zu sehen.",
            ckb: "میرسا لە کۆتاییدا خۆی نوێ دەکاتەوە. iOS میرسا دادەخات کاتێک وەشانی نوێکراوە دادەمەزرێت؛ میرسا دووبارە بکەرەوە بۆ بینینی ئەنجام.",
            kmr: "Mirsa herî dawî xwe nû dike. Dema kopiya nûkirî tê sazkirin iOS Mirsa digire; ji bo dîtina encamê Mirsa dîsa veke.")
    }
    /// Re-sign + reinstall the running bundle. Throws on any recorded failure.
    func refresh(store: AppsStore, vm: AppViewModel, returnWhenAccepted: Bool = false) async throws {
        guard Self.isReady else {
            throw MirsaNativeRefreshError.failed("Self-renewal is paused while update session preservation is verified. Other app renewals are unchanged.")
        }
        MirsaSelfRenewReceipt.recordPending(expiry: store.ownExpiry,
                                            profileUUID: MirsaSelfRenewReceipt.currentProfileUUID())
        UserDefaults.standard.synchronize()
        store.error = nil
        store.installedSelfBundleID = nil
        await store.installSelf(vm: vm, from: nil, feedback: false, returnWhenAccepted: returnWhenAccepted)
        if let message = store.error {
            MirsaSelfRenewReceipt.clearPending()
            throw MirsaNativeRefreshError.failed(message)
        }
        guard store.installedSelfBundleID != nil, (!returnWhenAccepted || store.selfRenewAccepted) else {
            MirsaSelfRenewReceipt.clearPending()
            throw MirsaNativeRefreshError.failed(tr5("No installation result was reported.", "ما وصلت نتيجة تثبيت.",
                de: "Kein Installationsergebnis gemeldet.", ckb: "هیچ ئەنجامێکی دامەزراندن نەگەیشت.", kmr: "Tu encama sazkirinê nehat ragihandin."))
        }
        // Pending receipt stays; the next launch confirms or reports it.
    }
}

enum MirsaNativeRefreshError: LocalizedError {
    case failed(String)
    var errorDescription: String? {
        switch self {
        case .failed(let reason):
            return tr5("Mirsa was not renewed: ", "مرسى ما تجدّد: ", de: "Mirsa wurde nicht erneuert: ",
                       ckb: "میرسا نوێ نەکرایەوە: ", kmr: "Mirsa nehat nûkirin: ") + reason
        }
    }
}

/// Launch-time receipt: success only when the installed profile really changed
/// (new UUID) AND expires later than before. Anything else is reported.
enum MirsaSelfRenewReceipt {
    static let key = "mirsa.selfRenew.pending"
    static func recordPending(expiry: Date?, profileUUID: String?) {
        var d: [String: Any] = ["at": Date().timeIntervalSince1970]
        if let expiry { d["expiry"] = expiry.timeIntervalSince1970 }
        if let profileUUID { d["uuid"] = profileUUID }
        UserDefaults.standard.set(d, forKey: key)
    }
    static func clearPending() { UserDefaults.standard.removeObject(forKey: key) }

    enum Outcome { case none, renewed(Date), notRenewed }
    /// Pure decision, unit-testable without a device.
    static func decide(pending: [String: Any]?, currentUUID: String?, currentExpiry: Date?) -> Outcome {
        guard let pending else { return .none }
        // Missing/corrupt baseline is not evidence of renewal. Require both
        // sides of the comparison, rather than treating absent fields as success.
        guard let old = pending["uuid"] as? String, UUID(uuidString: old) != nil,
              let oldExp = pending["expiry"] as? Double, oldExp.isFinite, oldExp > 0,
              let uuid = currentUUID, UUID(uuidString: uuid) != nil,
              let exp = currentExpiry, exp.timeIntervalSince1970.isFinite,
              old.caseInsensitiveCompare(uuid) != .orderedSame,
              exp.timeIntervalSince1970 > oldExp else { return .notRenewed }
        return .renewed(exp)
    }
    /// Consumes the pending receipt once at launch.
    static func consume(currentExpiry: Date?) -> Outcome {
        let pending = UserDefaults.standard.dictionary(forKey: key)
        clearPending()
        return decide(pending: pending, currentUUID: currentProfileUUID(), currentExpiry: currentExpiry)
    }
    static func currentProfileUUID() -> String? {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let s = String(data: data, encoding: .isoLatin1),
              let a = s.range(of: "<?xml"), let b = s.range(of: "</plist>") else { return nil }
        guard let d = String(s[a.lowerBound..<b.upperBound]).data(using: .isoLatin1),
              let p = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any] else { return nil }
        return p["UUID"] as? String
    }
}

// One foreground coordinator for EXISTING controls, not a new AppIntent.
// Existing managed-app/container operations retain their detailed results.
// Self-renewal has no fallback and cannot report success in this build.
struct MirsaRenewalResult {
    let succeeded: Bool
    let message: String
    var requested = 0
    var attempted = 0
    var completed = 0
    var failed = 0
    var skipped = 0
    var pendingSelf = false
}

@MainActor
enum MirsaRenewalCoordinator {
    enum ContainerPolicy { case changedCertificateOnly, all }
    private static var running = false
    static func run(store: AppsStore, vm: AppViewModel, withinDays: Int? = nil,
                    containerPolicy: ContainerPolicy = .changedCertificateOnly, includeSelf: Bool = true,
                    returnWhenSelfAccepted: Bool = false, deferSelfUntilReply: Bool = false) async -> MirsaRenewalResult {
        guard !Task.isCancelled else { return failure("Renewal cancelled.") }
        vm.refreshNetworkStatus()
        guard vm.vpnUp else {
            return failure(tr5("Enable LocalDevVPN and check your pairing file.", "فعّل LocalDevVPN وتأكد من ملف الاقتران.", de: "LocalDevVPN aktivieren und Kopplungsdatei prüfen.", ckb: "LocalDevVPN چالاک بکە و فایلی هاوتاکردن بپشکنە.", kmr: "LocalDevVPN çalak bike û pelê cotkirinê kontrol bike."))
        }
        guard !running && store.busy == nil else {
            return failure(tr5("Mirsa is busy. Try again later.", "مرسى مشغول، جرّب بعد شوي.", de: "Mirsa ist beschäftigt. Später erneut versuchen.", ckb: "میرسا سەرقاڵە. دواتر هەوڵ بدە.", kmr: "Mirsa mijûl e. Paşê biceribîne."))
        }
        running = true
        defer { running = false }
        guard await store.ensureSession() else {
            return failure(store.error ?? L.t("err.notSignedIn"))
        }
        store.error = nil
        await store.refreshAccount()
        let report = await store.refreshAllDetailed(vm: vm, withinDays: withinDays, includeLegacySelf: false,
                                                    renewContainers: containerPolicy == .changedCertificateOnly)
        var lines: [String] = []
        var containers: [AppsStore.ContainerResignResult] = []
        var containersOK = true
        for item in report.failed { lines.append("\(item.name): \(item.reason)") }
        switch containerPolicy {
        case .changedCertificateOnly:
            containers = report.containers
        case .all:
            var stopped = false
            for app in store.apps where app.location == .container {
                let outcome: AppsStore.ContainerResignOutcome
                if stopped {
                    outcome = .skipped(tr5("Not attempted after an earlier failure or skip.", "ما جربنا بعد فشل أو تخطي سابق.", de: "Nach vorherigem Fehler oder Überspringen nicht versucht.", ckb: "دوای هەڵە یان تێپەڕاندنی پێشوو هەوڵ نەدرا.", kmr: "Piştî têkçûn an derbaskirina berê nehat ceribandin."))
                } else {
                    store.error = nil
                    outcome = await store.resign(app, editBeforeSigning: false)
                    switch outcome {
                    case .completed: break
                    case .failed, .skipped: stopped = true
                    }
                }
                containers.append(AppsStore.ContainerResignResult(name: app.name, outcome: outcome))
                switch outcome {
                case .completed: break
                case .failed, .skipped: containersOK = false
                }
            }
        }
        var renewed = report.renewed.count
        var attempted = report.attempted
        for result in containers {
            switch result.outcome {
            case .completed:
                renewed += 1
                attempted += 1
            case .failed:
                attempted += 1
                containersOK = false
            case .skipped:
                // Scheduled unchanged-certificate checks are normal no-ops.
                // Explicit renewal must not report a skipped guest as success.
                if withinDays == nil || containerPolicy == .all { containersOK = false }
            }
            lines.append(containerLine(result))
        }
        lines.insert(L.f("refresh.report.ok", renewed, attempted), at: 0)
        // Mirsa itself goes LAST: iOS terminates this process when the renewed
        // copy replaces it. Only when due (or when no window was given).
        let selfDue: Bool = {
            guard let w = withinDays, let own = store.ownExpiry else { return true }
            return own.timeIntervalSinceNow <= Double(w) * 86_400
        }()
        var selfOK = true
        var pendingSelf = false
        if selfDue, !includeSelf {
            lines.append(tr5("Mirsa needs opening Mirsa to renew itself. Other apps were renewed without replacing Mirsa.",
                "تجديد مرسى بحاجة لفتح مرسى. تجدّدت التطبيقات الأخرى بدون إعادة تثبيت مرسى.",
                de: "Mirsa muss zum Erneuern geöffnet werden. Andere Apps wurden ohne Neuinstallation von Mirsa erneuert.",
                ckb: "بۆ نوێکردنەوەی میرسا پێویستە میرسا بکەیتەوە.",
                kmr: "Ji bo nûkirina Mirsa, Mirsa veke."))
        }
        if selfDue, includeSelf, !Task.isCancelled {
            do {
                if deferSelfUntilReply {
                    try MirsaShortcutSelfRenew61.shared.enqueue(store: store, vm: vm)
                } else {
                    try await MirsaNativeRefresh.shared.refresh(store: store, vm: vm, returnWhenAccepted: returnWhenSelfAccepted)
                }
                // A returned call is not a receipt; the next launch confirms it.
                pendingSelf = true
                lines.append(deferSelfUntilReply ? MirsaShortcutSelfRenew61.queuedMessage : returnWhenSelfAccepted ? "Mirsa renewal accepted by the device. Completion will be checked next launch." : MirsaNativeRefresh.statusMessage)
            } catch {
                selfOK = false
                lines.append(error.localizedDescription)
            }
        }
        // Never hide partial failure: any failed app or Mirsa step is not success.
        let ok = !Task.isCancelled && !pendingSelf && selfOK && report.failed.isEmpty && containersOK
        var result = MirsaRenewalResult(succeeded: ok, message: lines.joined(separator: "\n"))
        result.requested = report.attempted + containers.count + (selfDue && includeSelf ? 1 : 0)
        result.attempted = attempted + (selfDue && includeSelf && !Task.isCancelled ? 1 : 0)
        result.completed = renewed
        result.failed = report.failed.count + containers.filter { if case .failed = $0.outcome { return true }; return false }.count + (selfOK ? 0 : 1)
        result.skipped = containers.filter { if case .skipped = $0.outcome { return true }; return false }.count
        result.pendingSelf = pendingSelf
        return result
    }

    private static func containerLine(_ result: AppsStore.ContainerResignResult) -> String {
        switch result.outcome {
        case .completed: return "\(result.name): ✓"
        case .failed(let reason): return "\(result.name): ✗ \(reason)"
        case .skipped(let reason): return "\(result.name): \(reason)"
        }
    }

    private static func failure(_ message: String) -> MirsaRenewalResult {
        MirsaRenewalResult(succeeded: false, message: message + "\n" + MirsaNativeRefresh.statusMessage)
    }
}

/// Owns a finite UIKit background assertion independently of the AppIntent task.
/// Queue acceptance is not proof of installation or of Shortcuts consuming its reply.
@MainActor
final class MirsaShortcutSelfRenew61 {
    static let shared = MirsaShortcutSelfRenew61()
    static let queuedMessage = "Mirsa renewal queued. Keep LocalDevVPN connected while renewal runs. Completion is checked next launch."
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
