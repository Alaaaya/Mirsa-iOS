import Foundation

/// Self-renewal re-signs and reinstalls the CURRENTLY INSTALLED Mirsa bundle
/// with Mirsa's own Apple ID session and pairing record: the same existing
/// installSelf path the in-app IPA update uses, with no downloaded IPA. Same
/// bundle id/team/entitlements, so iOS upgrades in place and keeps data.
/// iOS terminates Mirsa when the replacement lands, so a returned call is NOT a
/// receipt; the receipt is checked on the next launch (MirsaSelfRenewReceipt).
@MainActor
final class MirsaNativeRefresh {
    static let shared = MirsaNativeRefresh()
    static let isReady = false
    private init() {}
    static var statusMessage: String {
        tr5("Mirsa self-renewal is paused while session preservation is verified.",
            "تجديد مرسى نفسه متوقف لحين التأكد من بقاء جلسة الحساب.",
            de: "Mirsas Selbsterneuerung ist bis zur Prüfung des Sitzungserhalts pausiert.",
            ckb: "نوێکردنەوەی خۆی میرسا تا پشتڕاستکردنەوەی پاراستنی دانیشتن وەستێنراوە.",
            kmr: "Nûkirina Mirsa bi xwe heta piştrastkirina parastina danişînê hatiye rawestandin.")
    }
    /// Re-sign + reinstall the running bundle. Throws on any recorded failure.
    func refresh(store: AppsStore, vm: AppViewModel) async throws {
        guard Self.isReady else {
            throw MirsaNativeRefreshError.failed("Self-renewal is paused while update session preservation is verified. Other app renewals are unchanged.")
        }
        MirsaSelfRenewReceipt.recordPending(expiry: store.ownExpiry,
                                            profileUUID: MirsaSelfRenewReceipt.currentProfileUUID())
        store.error = nil
        store.installedSelfBundleID = nil
        await store.installSelf(vm: vm, from: nil, feedback: false)
        if let message = store.error {
            MirsaSelfRenewReceipt.clearPending()
            throw MirsaNativeRefreshError.failed(message)
        }
        guard store.installedSelfBundleID != nil else {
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
        guard let uuid = currentUUID, let exp = currentExpiry else { return .notRenewed }
        if let old = pending["uuid"] as? String, old == uuid { return .notRenewed }
        if let oldExp = pending["expiry"] as? Double, exp.timeIntervalSince1970 <= oldExp { return .notRenewed }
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
}

@MainActor
enum MirsaRenewalCoordinator {
    enum ContainerPolicy { case changedCertificateOnly, all }
    private static var running = false
    private static var stopped = false
    private static var sessionOperation: RenewalOperation?
    static func cancel() { stopped = true; sessionOperation?.cancel() }
    static func run(store: AppsStore, vm: AppViewModel, withinDays: Int? = nil,
                    containerPolicy: ContainerPolicy = .changedCertificateOnly, backgroundOnly: Bool = false) async -> MirsaRenewalResult {
        guard !Task.isCancelled else { return failure("تم إلغاء التجديد.") }
        vm.refreshNetworkStatus()
        guard vm.vpnUp else {
            return failure(tr5("Enable LocalDevVPN and check your pairing file.", "فعّل LocalDevVPN وتأكد من ملف الاقتران.", de: "LocalDevVPN aktivieren und Kopplungsdatei prüfen.", ckb: "LocalDevVPN چالاک بکە و فایلی هاوتاکردن بپشکنە.", kmr: "LocalDevVPN çalak bike û pelê cotkirinê kontrol bike."))
        }
        guard !running && store.busy == nil else {
            return failure(tr5("Mirsa is busy. Try again later.", "مرسى مشغول، جرّب بعد شوي.", de: "Mirsa ist beschäftigt. Später erneut versuchen.", ckb: "میرسا سەرقاڵە. دواتر هەوڵ بدە.", kmr: "Mirsa mijûl e. Paşê biceribîne."))
        }
        running = true
        defer { running = false; sessionOperation = nil }
        stopped = false
        let generation = store.renewalAccountVersion
        do { try store.preflightRenewalLibrary(background: backgroundOnly) }
        catch { return failure(error.localizedDescription) }
        let session = RenewalOperation(noninteractive: backgroundOnly)
        sessionOperation = session
        guard await store.ensureSession(renewal: session) else {
            return failure(store.error ?? RenewalOperation.foregroundMessage)
        }
        store.error = nil
        guard !Task.isCancelled, !stopped, generation == store.renewalAccountVersion else {
            return failure("تم إلغاء التجديد.")
        }
        // Account-info can itself ask for a certificate. Never use that interactive
        // legacy call as background renewal preflight. Signing reads its own session.
        let report = await store.refreshAllDetailed(vm: vm, withinDays: withinDays, includeLegacySelf: false, renewContainers: !backgroundOnly && containerPolicy == .changedCertificateOnly, backgroundOnly: backgroundOnly)
        var lines = [L.f("refresh.report.ok", report.renewed.count, report.attempted)]
        for item in report.failed { lines.append("\(item.name): \(item.reason)") }
        guard !Task.isCancelled, !stopped, generation == store.renewalAccountVersion else {
            lines.append("تم إلغاء التجديد.")
            return MirsaRenewalResult(succeeded: false, message: lines.joined(separator: "\n"))
        }
        var containersOK = true
        if backgroundOnly {
            // Container signing writes in place and has no cancellable transaction yet.
            // Do not invoke its interactive legacy bridge in the background.
            if !store.containerApps.isEmpty {
                lines.append("افتح مرسى لتجديد تطبيقات الحاوية.")
                containersOK = false
            }
        } else {
        switch containerPolicy {
        case .changedCertificateOnly:
            for result in report.containers {
                lines.append(containerLine(result))
                if case .failed = result.outcome { containersOK = false }
            }
        case .all:
            var stopContainers = false
            for app in store.apps where app.location == .container {
                if Task.isCancelled || Self.stopped || generation != store.renewalAccountVersion {
                    lines.append("تم إلغاء التجديد."); containersOK = false; break
                }
                let outcome: AppsStore.ContainerResignOutcome
                if stopContainers {
                    outcome = .skipped(tr5("Not attempted after an earlier failure or skip.", "ما جربنا بعد فشل أو تخطي سابق.", de: "Nach vorherigem Fehler oder Überspringen nicht versucht.", ckb: "دوای هەڵە یان تێپەڕاندنی پێشوو هەوڵ نەدرا.", kmr: "Piştî têkçûn an derbaskirina berê nehat ceribandin."))
                } else {
                    store.error = nil
                    outcome = await store.resign(app)
                    switch outcome {
                    case .completed: break
                    case .failed, .skipped: stopContainers = true; containersOK = false
                    }
                }
                lines.append(containerLine(AppsStore.ContainerResignResult(name: app.name, outcome: outcome)))
            }
        }
        }
        // Mirsa itself goes LAST: iOS terminates this process when the renewed
        // copy replaces it. Only when due (or when no window was given).
        let selfDue: Bool = {
            guard let w = withinDays, let own = store.ownExpiry else { return true }
            return own.timeIntervalSinceNow <= Double(w) * 86_400
        }()
        var selfOK = true
        if selfDue {
            do {
                try await MirsaNativeRefresh.shared.refresh(store: store, vm: vm)
                // A returned call is not a receipt; the next launch confirms it.
                lines.append(MirsaNativeRefresh.statusMessage)
            } catch {
                selfOK = false
                lines.append(error.localizedDescription)
            }
        }
        // Never hide partial failure: any failed app or Mirsa step is not success.
        let ok = selfOK && containersOK && report.failed.isEmpty && !Task.isCancelled && !stopped && generation == store.renewalAccountVersion
        return MirsaRenewalResult(succeeded: ok, message: lines.joined(separator: "\n"))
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
