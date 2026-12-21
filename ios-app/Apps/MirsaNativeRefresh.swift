import Foundation

/// Self-renewal installs fresh authorized profiles through misagent without
/// replacing the running app. Downloaded IPA updates keep their install path.
@MainActor
final class MirsaNativeRefresh {
    static let shared = MirsaNativeRefresh()
    // Uses the existing authenticated signing and paired-device identity gates.
    static let isReady = true
    private init() {}
    static var statusMessage: String {
        tr5("Mirsa renews its profiles without closing or reinstalling the app.",
            "مرسى بيجدّد البروفايلات بدون ما يسكّر أو يعيد تثبيت التطبيق.",
            de: "Mirsa erneuert seine Profile, ohne die App zu schließen oder neu zu installieren.",
            ckb: "میرسا پرۆفایلەکانی نوێ دەکاتەوە بەبێ داخستن یان دامەزراندنەوەی ئەپەکە.",
            kmr: "Mirsa profîlên xwe nû dike bê girtin an ji nû ve sazkirina sepanê.")
    }
    /// Renew the running bundle profiles. Throws on any recorded failure.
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
        // Profile-only success is acknowledged synchronously by misagent.
        // Old reinstall receipts still apply to older/non-profile install paths.
        if store.selfRenewProfileOnly { MirsaSelfRenewReceipt.clearPending() }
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
// Profile-only self-renewal reports success after every misagent install succeeds.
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
            return failure(tr5("Enable your local VPN tunnel and check your pairing file.", "فعّل نفق VPN المحلي وتأكد من ملف الاقتران.", de: "Lokalen VPN-Tunnel aktivieren und Kopplungsdatei prüfen.", ckb: "تونێلی VPNی ناوخۆیی چالاک بکە و فایلی هاوتاکردن بپشکنە.", kmr: "Tunela VPN ya herêmî çalak bike û pelê cotkirinê kontrol bike."))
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
        // Mirsa itself goes last, only when due (or no window was given).
        let selfDue: Bool = {
            guard let w = withinDays, let own = store.ownExpiry else { return true }
            return own.timeIntervalSinceNow <= Double(w) * 86_400
        }()
        var selfOK = true
        var pendingSelf = false
        var completedSelf = false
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
                if !deferSelfUntilReply && store.selfRenewProfileOnly {
                    completedSelf = true
                    renewed += 1
                    attempted += 1
                    lines.append("Mirsa: ✓")
                    lines[0] = L.f("refresh.report.ok", renewed, attempted)
                } else {
                    pendingSelf = true
                    lines.append(deferSelfUntilReply ? MirsaShortcutSelfRenew61.queuedMessage : returnWhenSelfAccepted ? "Mirsa renewal accepted by the device. Completion will be checked next launch." : MirsaNativeRefresh.statusMessage)
                }
            } catch {
                selfOK = false
                lines.append(error.localizedDescription)
            }
        }
        // Never hide partial failure: any failed app or Mirsa step is not success.
        let ok = !Task.isCancelled && !pendingSelf && selfOK && report.failed.isEmpty && containersOK
        var result = MirsaRenewalResult(succeeded: ok, message: lines.joined(separator: "\n"))
        result.requested = report.attempted + containers.count + (selfDue && includeSelf ? 1 : 0)
        result.attempted = attempted + (selfDue && includeSelf && !Task.isCancelled && !completedSelf ? 1 : 0)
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

