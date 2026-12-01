import Foundation

/// Build progress for the Dylib Forge "waiting" card (#33).
///
/// What is REAL here and what is estimated — read before changing the math:
/// - The server's dylib_status answers only queued / building / ready / failed
///   (verified in server.py: no stage, percent or ETA field). So the only
///   true signals are: code sent (submit returned a job id), queued,
///   building, ready, failed.
/// - The six steps and the 0–10 / 10–30 / 30–85 / 85–100 bands are the
///   owner's spec: inside "building" the step follows the percent band,
///   and the percent follows elapsed time against the average of the last
///   successful builds on this device (default 5 min with no history).
///   Nothing here is presented as a server-reported stage. For TRUE
///   GitHub-run stages the server's status endpoint would need a `stage`
///   field — a server-side change, not a client one.

enum ForgeBuildStep: Int, CaseIterable {
    case sent = 0, queued, decrypt, assemble, encryptUpload, ready

    var title: String {
        switch self {
        case .sent: return tr5("Code sent", "انبعت الكود", de: "Code gesendet", ckb: "انبعت الكود", kmr: "انبعت الكود")
        case .queued: return tr5("In queue — waiting for a free server", "بالدور — ناطرين سيرفر فاضي", de: "In Warteschlange — warten auf freien Server", ckb: "بالدور — ناطرين سيرفر فاضي", kmr: "بالدور — ناطرين سيرفر فاضي")
        case .decrypt: return tr5("Decrypting & preparing", "فك التشفير والتجهيز", de: "Entschlüsseln & Vorbereiten", ckb: "فك التشفير والتجهيز", kmr: "فك التشفير والتجهيز")
        case .assemble: return tr5("Assembling the code", "تجميع الكود", de: "Code wird zusammengesetzt", ckb: "تجميع الكود", kmr: "تجميع الكود")
        case .encryptUpload: return tr5("Encrypting & uploading the result", "تشفير ورفع النتيجة", de: "Ergebnis wird verschlüsselt & hochgeladen", ckb: "تشفير ورفع النتيجة", kmr: "تشفير ورفع النتيجة")
        case .ready: return tr5("Ready", "جاهز", de: "Fertig", ckb: "ئامادەیە", kmr: "Amade ye")
        }
    }
}

struct ForgeBuildProgress {
    /// Current step — for a failure, the step it failed at.
    let step: ForgeBuildStep
    /// 0...1. Never 1 before ready.
    let fraction: Double
    let elapsed: TimeInterval
    /// Seconds left against the average; nil when ready/failed.
    let remaining: TimeInterval?
    let isFailed: Bool

    /// Expected total build time when there is no local history yet.
    static let defaultAverage: TimeInterval = 300

    /// Progress from the raw server status ("queued" / "building" / "ready").
    static func current(rawStatus: String, startedAt: Date?, buildingSince: Date?,
                        average: TimeInterval, now: Date) -> ForgeBuildProgress {
        let start = startedAt ?? now
        let elapsed = max(0, now.timeIntervalSince(start))
        switch rawStatus {
        case "ready":
            return ForgeBuildProgress(step: .ready, fraction: 1, elapsed: elapsed, remaining: 0, isFailed: false)
        case "building":
            let queueElapsed = max(0, (buildingSince ?? start).timeIntervalSince(start))
            let expectedBuild = max(average - queueElapsed, 60)
            let buildElapsed = max(0, now.timeIntervalSince(buildingSince ?? start))
            let r = min(buildElapsed / expectedBuild, 1)
            let fraction = min(0.10 + r * 0.89, 0.99)
            let step: ForgeBuildStep = fraction < 0.30 ? .decrypt : fraction < 0.85 ? .assemble : .encryptUpload
            return ForgeBuildProgress(step: step, fraction: fraction, elapsed: elapsed,
                                      remaining: max(0, average - elapsed), isFailed: false)
        default: // queued — and anything unknown while polling
            let fraction = min(elapsed / max(average, 1), 0.10)
            return ForgeBuildProgress(step: .queued, fraction: fraction, elapsed: elapsed,
                                      remaining: max(0, average - elapsed), isFailed: false)
        }
    }

    /// Failure snapshot: keeps the fraction reached, marks the failed step.
    static func failed(at step: ForgeBuildStep, fraction: Double, elapsed: TimeInterval) -> ForgeBuildProgress {
        ForgeBuildProgress(step: step, fraction: fraction, elapsed: elapsed, remaining: nil, isFailed: true)
    }

    /// "02:34" from seconds.
    static func elapsedText(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    /// "باقي تقريباً 3 دقائق" — Arabic plurals handled (1 دقيقة / 2 دقيقتان / 3–10 دقائق / 11+ دقيقة).
    static func remainingText(_ seconds: TimeInterval) -> String {
        if seconds < 60 {
            return tr5("Less than a minute left", "باقي أقل من دقيقة", de: "Weniger als eine Minute übrig", ckb: "باقي أقل من دقيقة", kmr: "باقي أقل من دقيقة")
        }
        let m = Int(ceil(seconds / 60))
        switch L.lang {
        case .arabic, .sorani, .kurmanji:
            switch m {
            case 1: return "باقي تقريباً دقيقة"
            case 2: return "باقي تقريباً دقيقتان"
            case 3...10: return "باقي تقريباً \(m) دقائق"
            default: return "باقي تقريباً \(m) دقيقة"
            }
        case .german: return "Ca. \(m) Min. übrig"
        case .english: return m == 1 ? "About 1 minute left" : "About \(m) minutes left"
        }
    }

    static var elapsedLabel: String {
        tr5("Elapsed time", "الوقت المنقضي", de: "Vergangene Zeit", ckb: "الوقت المنقضي", kmr: "الوقت المنقضي")
    }

    static func failedAt(step: ForgeBuildStep) -> String {
        tr5("Failed at step “\(step.title)”", "فشل بخطوة «\(step.title)»", de: "Fehler bei Schritt „\(step.title)“", ckb: "فشل بخطوة «\(step.title)»", kmr: "فشل بخطوة «\(step.title)»")
    }

    static var errorLineTitle: String {
        tr5("Compiler error", "سطر الخطأ من الكومبايلر", de: "Compiler-Fehler", ckb: "سطر الخطأ من الكومبايلر", kmr: "سطر الخطأ من الكومبايلر")
    }
}
