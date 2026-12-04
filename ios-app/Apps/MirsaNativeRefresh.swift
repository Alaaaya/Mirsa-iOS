import Foundation

/// Compile-only entry point. No imported record, cached UDID, account login or
/// generic sideloader can make this build ready. Enabling requires the reviewed
/// foreground handoff and cryptographic artifact-verification gates.
@MainActor
final class MirsaNativeRefresh {
    static let shared = MirsaNativeRefresh()
    static let isReady = false
    private init() {}
    static var statusMessage: String {
        tr5("Renewal setup is incomplete (NOT_CONFIGURED). This test build cannot renew Mirsa.",
            "إعداد التجديد لسا مو مكتمل (NOT_CONFIGURED). نسخة الاختبار ما بتجدّد مرسى.",
            de: "Die Erneuerung ist nicht eingerichtet (NOT_CONFIGURED). Dieser Testbuild kann Mirsa nicht erneuern.",
            ckb: "ڕێکخستنی نوێکردنەوە تەواو نییە (NOT_CONFIGURED). ئەم وەشانەی تاقیکردنەوەیە ناتوانێت مرسى نوێ بکاتەوە.",
            kmr: "Mîhenga nûkirinê ne temam e (NOT_CONFIGURED). Ev guhertoya ceribandinê nikare Mirsa nû bike.")
    }
    func refresh() async throws {
        // Deliberately no ensureSession, installSelf, refreshAll or fallback.
        throw MirsaNativeRefreshError.notConfigured
    }
}

enum MirsaNativeRefreshError: LocalizedError {
    case notConfigured
    var errorDescription: String? {
        tr5("Renewal is not configured (NOT_CONFIGURED).",
            "التجديد مو مجهّز (NOT_CONFIGURED).",
            de: "Erneuerung nicht eingerichtet (NOT_CONFIGURED).",
            ckb: "نوێکردنەوە ڕێکنەخراوە (NOT_CONFIGURED).",
            kmr: "Nûkirin nehatiye mîhengkirin (NOT_CONFIGURED).")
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
    static func run(store: AppsStore, vm: AppViewModel, withinDays: Int? = nil,
                    containerPolicy: ContainerPolicy = .changedCertificateOnly) async -> MirsaRenewalResult {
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
            return failure(L.t("err.notSignedIn"))
        }
        store.error = nil
        await store.refreshAccount()
        let report = await store.refreshAllDetailed(vm: vm, withinDays: withinDays, includeLegacySelf: false)
        var lines = [L.f("refresh.report.ok", report.renewed.count, report.attempted)]
        for item in report.failed { lines.append("\(item.name): \(item.reason)") }
        switch containerPolicy {
        case .changedCertificateOnly:
            for result in report.containers { lines.append(containerLine(result)) }
        case .all:
            var stopped = false
            for app in store.apps where app.location == .container {
                let outcome: AppsStore.ContainerResignOutcome
                if stopped {
                    outcome = .skipped(tr5("Not attempted after an earlier failure or skip.", "ما جربنا بعد فشل أو تخطي سابق.", de: "Nach vorherigem Fehler oder Überspringen nicht versucht.", ckb: "دوای هەڵە یان تێپەڕاندنی پێشوو هەوڵ نەدرا.", kmr: "Piştî têkçûn an derbaskirina berê nehat ceribandin."))
                } else {
                    store.error = nil
                    outcome = await store.resign(app)
                    switch outcome {
                    case .completed: break
                    case .failed, .skipped: stopped = true
                    }
                }
                lines.append(containerLine(AppsStore.ContainerResignResult(name: app.name, outcome: outcome)))
            }
        }
        do {
            try await MirsaNativeRefresh.shared.refresh()
            // Even an eventual returned call is not an installation receipt.
            lines.append(MirsaNativeRefresh.statusMessage)
        } catch {
            lines.append("Mirsa: \(error.localizedDescription)")
        }
        // No successful self-renewal receipt exists. Never hide partial failure.
        return MirsaRenewalResult(succeeded: false, message: lines.joined(separator: "\n"))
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
