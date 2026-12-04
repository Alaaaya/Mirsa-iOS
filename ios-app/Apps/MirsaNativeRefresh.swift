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
