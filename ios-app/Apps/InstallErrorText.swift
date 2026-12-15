import Foundation

/// One presentation boundary for install, renewal and signing diagnostics.
/// Keep the useful stage/OS reason, not Rust source locations or sandbox paths.
enum InstallErrorText {
    /// InstallationProxy uses this precise reason when an installed copy has a
    /// different application-identifier entitlement. Do not auto-delete user apps.
    static func identifierConflictMessage(languageCode: String) -> String {
        switch languageCode {
        case "ar": return "توقّف التحديث لأن هوية التوقيع مختلفة عن النسخة المثبتة. احتفظ بالنسخة الحالية وبياناتها، واستخدم ملف توقيع يسمح بنفس الهوية."
        case "de": return "Das Update wurde wegen einer anderen Signierungsidentität gestoppt. Behalte die installierte App und ihre Daten. Verwende ein Profil, das ihre genaue Identität erlaubt."
        case "kmr": return "Nûkirin ji ber nasnameya îmzeyê ya cuda hate rawestandin. Guhertoya heyî û daneyên wê biparêze; profîla destûrdar ji bo heman nasnameyê bi kar bîne."
        case "ckb": return "نوێکردنەوە وەستا چونکە ناسنامەی واژۆ جیاوازە. ئەپی ئێستا و داتاکانی بپارێزە و پرۆفایلێکی ڕێگەپێدراو بۆ هەمان ناسنامە بەکاربهێنە."
        default: return "The update stopped because its signing identity differs from the installed app. Keep the existing app and its data. Use a profile that authorizes its exact identity."
        }
    }

    /// Accept only exact native reason messages, never reflect nested errors or session material.
    static func sessionSaveFailure(_ raw: String, languageCode: String) -> String? {
        guard let code = (1...21).map({ String(format: "MSX%02d", $0) }).first(where: {
            raw == "Developer session save failed [\($0)]"
        }) else { return nil }
        let message: String
        switch languageCode {
        case "ar": message = "نجح تسجيل الدخول إلى Apple، لكن تعذّر حفظ الجلسة للاستعادة. بيانات تسجيل الدخول المحفوظة سابقًا لم تُحذف. لم تتم إعادة المحاولة تلقائيًا."
        case "de": message = "Die Apple-Anmeldung war erfolgreich, aber die Sitzung konnte nicht zur Wiederherstellung gespeichert werden. Bisher gespeicherte Anmeldedaten wurden nicht gelöscht. Es gab keinen automatischen Wiederholungsversuch."
        case "kmr": message = "Têketina Apple serketî bû, lê danişîn ji bo vegerandinê nehat tomarkirin. Daneyên têketinê yên berê nehatin jêbirin. Dubarekirina xweber nehat kirin."
        case "ckb": message = "چوونەژوورەوەی Apple سەرکەوتوو بوو، بەڵام دانیشتنەکە بۆ گەڕاندنەوە پاشەکەوت نەکرا. زانیارییەکانی چوونەژوورەوەی پێشوو نەسڕاونەتەوە. هەوڵی دووبارەی خۆکار نەدرا."
        default: message = "Apple sign-in succeeded, but the session could not be saved for restoration. Previously saved login data was not deleted. No automatic retry was made."
        }
        return message + " [" + code + "]"
    }

    private static func isIdentifierConflict(_ raw: String) -> Bool {
        raw.localizedCaseInsensitiveContains("MismatchedApplicationIdentifierEntitlement") ||
            ["ar", "en", "de", "kmr", "ckb"].contains {
                raw == identifierConflictMessage(languageCode: $0)
            }
    }

    /// A terminated process is not an installation-proxy failure. In particular,
    /// replacing Mirsa itself ends the process before Swift defer blocks execute.
    static func completedSelfUpdate(expected: String?, previous: String?, current: String) -> Bool {
        guard let expected, let previous, !expected.isEmpty, !previous.isEmpty else { return false }
        return expected == current && previous != current
    }

    static func interrupted(arabic: Bool) -> String {
        arabic
            ? "انتهت جلسة مرسى أثناء التثبيت، وما تسجّل سبب خطأ. إذا كنت عم تحدّث مرسى، شيّك رقم النسخة بالإعدادات أولاً؛ ممكن التحديث اكتمل. إذا التطبيق المطلوب مو مثبت، جرّب من جديد."
            : "Mirsa closed during installation; no failure reason was recorded. If you were updating Mirsa, check its version in Settings first; the update may have completed. Retry only if the requested app is not installed."
    }

    static func nextStep(for raw: String, arabic: Bool, languageCode: String? = nil) -> String {
        if let message = sessionSaveFailure(raw, languageCode: languageCode ?? (arabic ? "ar" : "en")) {
            return message
        }
        if isIdentifierConflict(raw) {
            return identifierConflictMessage(languageCode: languageCode ?? (arabic ? "ar" : "en"))
        }
        let text = raw.lowercased()
        if text.contains("1100") || text.contains("session expired") || text.contains("not signed in") {
            return arabic ? "سجّل خروج من Apple ID داخل مرسى وسجّل دخول من جديد، وبعدين جرّب." : "Sign out of Apple ID in Mirsa, sign in again, then retry."
        }
        if text.contains("timed out") || text.contains("remotexpc") || text.contains("device connection failed") {
            return arabic ? "وصّل على الواي فاي وشغّل LocalDevVPN وتأكد من ملف الاقتران، وبعدين جرّب." : "Connect to Wi-Fi, enable LocalDevVPN and check the pairing file, then retry."
        }
        if text.contains("maximum") && text.contains("app") || text.contains("applicationlimit") {
            return arabic ? "وصلت لحد التطبيقات المسموح لهالـApple ID. راجع خانات التطبيقات الموقّعة قبل ما تعيد المحاولة؛ هالعملية ما شالت أي تطبيق." : "The Apple ID app limit was reached. Review signed-app slots before retrying. This operation did not remove an app."
        }
        if text.contains("provision") || text.contains("certificate") {
            return arabic ? "راجع حالة شهادة Apple ID والتوقيع داخل مرسى، وبعدين أعد التوقيع والتثبيت." : "Check the Apple ID certificate and signing status in Mirsa, then sign and install again."
        }
        if text.contains("cancelled") || text.contains("canceled") {
            return arabic ? "انلغت العملية. ابدأ التثبيت من جديد إذا لسا بدك تثبّت التطبيق." : "The operation was cancelled. Start it again if you still want to install."
        }
        if text.contains("no such file") || text.contains("os error 2") {
            return arabic ? "الملف أو المجلد المؤقت انحذف قبل ما يخلص التوقيع. جرّب من جديد فوراً، وإذا تكرر، أعد تشغيل مرسى قبل التوقيع." : "A temporary file or folder was removed before signing finished. Retry right away; if it repeats, restart Mirsa before signing."
        }
        return arabic ? "انسخ السجل من هالتنبيه وابعتو مع وصف اللي صار قبل ما تعيد المحاولة." : "Copy the log from this alert and send it with what happened before retrying."
    }

    /// Keep only the relative tail of absolute paths (last two components),
    /// so the failing file stays named without leaking sandbox paths.
    /// e.g. "/private/var/.../mirsa-install-1-2/source.partial" -> "…/mirsa-install-1-2/source.partial". (#53, audit b-6)
    private static func relativeTails(_ text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"(?<![\p{L}\p{N}_:/…])/(?:[^\s\x22'<>\[\]()]+)"#) else { return text }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        var out = ""
        var cursor = 0
        for match in matches {
            let r = match.range
            out += ns.substring(with: NSRange(location: cursor, length: r.location - cursor))
            let parts = ns.substring(with: r).split(separator: "/").filter { !$0.isEmpty }
            out += "…/" + parts.suffix(2).joined(separator: "/")
            cursor = r.location + r.length
        }
        out += ns.substring(from: cursor)
        return out
    }

    static func sanitize(_ raw: String, arabic: Bool, languageCode: String? = nil) -> String {
        if let message = sessionSaveFailure(raw, languageCode: languageCode ?? (arabic ? "ar" : "en")) {
            return message
        }
        // Structured native diagnostics are scrubbed field-by-field by the
        // common privacy boundary. Textual path shortening would corrupt JSON.
        if raw.hasPrefix("MIRSA_IDENTITY43|") || raw.hasPrefix("MIRSA_INSTALL_ERROR43|") {
            return MirsaDiagnosticPrivacy.line(raw)
        }
        // Preserve the OS reason and observed identity fields. Recovery advice
        // belongs in nextStep, never in place of the recorded error.
        if raw == "MIRSA_SOURCE_IPA_MISSING" {
            return arabic ? "ملف التثبيت الأصلي مو موجود. استورد ملف الـIPA أو حمّله من الرابط من جديد." : "The original IPA is missing. Import the IPA again or download it from its link."
        }
        // Apple rejects an App ID owned by another developer with 9401.
        // Retry is not a promise: keep the code and explain the identity remedy.
        if raw.range(of: #"(?<![0-9])9401(?![0-9])"#, options: .regularExpression) != nil {
            return arabic
                ? "رفضت Apple معرّف التطبيق (9401)، غالباً مستخدم من مطوّر آخر. التثبيت الجديد لازم يستخدم لاحقة فريق حسابك المحدد. سجّل الدخول واختر الفريق وأعد المحاولة. إذا كان تحديثاً، لا تغيّر المعرّف حتى تبقى بياناتك."
                : "Apple rejected the bundle identifier (9401), usually because another developer owns it. Fresh installs must use the selected account’s team suffix. Sign in, select the team and retry. For an update, keep the installed identifier to preserve data."
        }
        var text = raw
        // Rootcause appends a compiler-machine source location after the cause.
        text = text.replacingOccurrences(of: #"(?m)^\s*(?:at\s+)?/[^\n]+\.rs:\d+(?::\d+)?\s*$"#,
                                         with: "", options: .regularExpression)
        text = relativeTails(text)
        text = text.replacingOccurrences(of: #"\b[A-Za-z]:\\[^\s\x22'<>]+"#,
                                         with: "[path]", options: .regularExpression)
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return arabic ? "ما اكتملت العملية. جرّب من جديد." : "The operation did not complete. Try again." }
        if arabic {
            let stages = [
                ("Install failed:", "ما اكتمل تثبيت التطبيق"),
                ("Signing failed:", "ما اكتمل توقيع التطبيق"),
                ("Preparing app archive:", "ما اكتمل تجهيز ملف التطبيق"),
                ("Preparing extracted app:", "ما اكتمل تجهيز ملفات التطبيق"),
                ("Preparing install workspace:", "ما اكتمل تجهيز مجلد التثبيت"),
                ("Preparing app snapshot:", "ما اكتمل تجهيز نسخة التثبيت"),
                ("Reading source app:", "ما اكتملت قراءة ملف التطبيق"),
                ("Saving app snapshot:", "ما اكتمل حفظ نسخة التثبيت"),
                ("Publishing app snapshot:", "ما اكتمل تجهيز نسخة التثبيت")
            ]
            for (prefix, localized) in stages where text.hasPrefix(prefix) {
                text = localized + "، " + text.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
                break
            }
            text = text.replacingOccurrences(of: "No such file or directory", with: "ملف أو مجلد مؤقت مو متاح")
        }
        return text
    }
}
