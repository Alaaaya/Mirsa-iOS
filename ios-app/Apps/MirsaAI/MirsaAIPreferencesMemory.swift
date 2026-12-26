import Foundation
import UIKit
import Vision

// MARK: - On-device preferences memory (never leaves this iPhone)

struct MirsaAIPreferences: Codable, Equatable, Sendable {
    var wifiOnlyRenewal: Bool = true
    var preferredNightWindowStart: Int = 2
    var preferredNightWindowEnd: Int = 5
    var preferredLanguage: String = ""     // "" follows the app language
    var autoBackupBeforeChanges: Bool = true
    var alwaysAskApproval: Bool = true
    var updatedAt: Date?
}

/// Learns explicit owner preferences from AR/EN phrases and applies them to the
/// renewal scheduler and command router. Stored locally in UserDefaults only;
/// nothing here is ever mirrored to the relay.
@MainActor
final class MirsaAIPreferencesMemory: ObservableObject {
    static let shared = MirsaAIPreferencesMemory()
    static let key = "mirsa.ai.preferences.v1"

    private let defaults: UserDefaults
    @Published private(set) var preferences: MirsaAIPreferences

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key),
           let decoded = try? JSONDecoder().decode(MirsaAIPreferences.self, from: data) {
            preferences = decoded
        } else {
            preferences = MirsaAIPreferences()
        }
    }

    /// Applies a natural-language AR/EN phrase. Returns true when something changed.
    @discardableResult
    func applyCommand(_ text: String, now: Date = Date()) -> Bool {
        let n = MirsaAICommandRouter.normalize(text)
        var next = preferences
        var changed = false

        let wifiPhrases = ["واي فاي", "وايفاي", "wi-fi", "wifi", "wireless"]
        let cellularPhrases = ["بيانات", "موبايل", "cellular", "data only", "mobile data"]
        if wifiPhrases.contains(where: { n.contains($0) }) &&
            (n.contains("بس") || n.contains("only") || n.contains("فقط") || n.contains("جدد") || n.contains("renew")) &&
            !cellularPhrases.contains(where: { n.contains($0) }) {
            if !next.wifiOnlyRenewal { next.wifiOnlyRenewal = true; changed = true }
        }

        // Quiet window: "من 23:00 ل 05:00" / "from 2 to 5" / "23-5"
        if let window = Self.parseWindow(in: text) {
            if next.preferredNightWindowStart != window.start { next.preferredNightWindowStart = window.start; changed = true }
            if next.preferredNightWindowEnd != window.end { next.preferredNightWindowEnd = window.end; changed = true }
        }

        if n.contains("بالانجليزي") || n.contains("english") {
            if next.preferredLanguage != "en" { next.preferredLanguage = "en"; changed = true }
        } else if n.contains("بالعربي") || n.contains("arabic") {
            if next.preferredLanguage != "ar" { next.preferredLanguage = "ar"; changed = true }
        }

        if n.contains("اسألني") || n.contains("always ask") || n.contains("ask me first") {
            if !next.alwaysAskApproval { next.alwaysAskApproval = true; changed = true }
        }

        if changed {
            next.updatedAt = now
            preferences = next
            persist()
        }
        return changed
    }

    func update(_ transform: (inout MirsaAIPreferences) -> Void) {
        var next = preferences
        transform(&next)
        next.autoBackupBeforeChanges = true   // pre-change backup is mandatory, never disabled by memory
        next.alwaysAskApproval = true         // mutating actions always need owner approval
        next.updatedAt = Date()
        preferences = next
        persist()
    }

    /// Preferences override the scheduler settings where the owner set them.
    func applied(to schedule: MirsaAIScheduleSettings) -> MirsaAIScheduleSettings {
        guard preferences.updatedAt != nil else { return schedule }
        var out = schedule
        out.wifiOnly = preferences.wifiOnlyRenewal
        out.quietStartHour = ((preferences.preferredNightWindowStart % 24) + 24) % 24
        out.quietEndHour = ((preferences.preferredNightWindowEnd % 24) + 24) % 24
        return out
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(preferences) { defaults.set(data, forKey: Self.key) }
    }

    /// Parses a quiet window like «من 23:00 ل 05:00» or «from 2 to 5».
    static func parseWindow(in text: String) -> (start: Int, end: Int)? {
        let pattern = "(\\d{1,2})(?::\\d{2})?\\s*(?:ل|إلى|الى|to|-|–|—)\\s*(\\d{1,2})(?::\\d{2})?"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges >= 3,
              let start = Int(ns.substring(with: match.range(at: 1))),
              let end = Int(ns.substring(with: match.range(at: 2))),
              (0...24).contains(start), (0...24).contains(end) else { return nil }
        // Reject plain version-like numbers such as "iOS 18-26"? Hours must look like a time.
        let lowered = text.lowercased()
        let hints = ["من", "ل", "ساع", "وقت", "الليل", "الفجر", "from", "to", "hour", "night", "am", "pm", ":"]
        guard hints.contains(where: { lowered.contains($0) }) else { return nil }
        return (start % 24, end % 24)
    }
}

// MARK: - On-device error screenshot reader + smart diagnostics

/// Vision OCR abstraction so hosted tests can inject deterministic text.
protocol MirsaAIOCREngine: AnyObject {
    func recognizeText(in imageData: Data) async -> String
}

/// Apple Vision on-device OCR (Arabic + English). Nothing leaves the iPhone;
/// no network call is made. Returns an empty string when Vision is unavailable
/// (for example in a simulator without OCR support).
final class MirsaAIVisionOCREngine: MirsaAIOCREngine {
    static let shared = MirsaAIVisionOCREngine()

    func recognizeText(in imageData: Data) async -> String {
        guard let image = UIImage(data: imageData), let cgImage = image.cgImage else { return "" }
        let wanted = ["ar-SA", "en-US"]
        let text = await Task.detached(priority: .userInitiated) { () -> String in
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            let supported = (try? request.supportedRecognitionLanguages()) ?? []
            let languages = wanted.filter { supported.isEmpty || supported.contains($0) }
            if !languages.isEmpty { request.recognitionLanguages = languages }
            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do { try handler.perform([request]) } catch { return "" }
            let observations = request.results ?? []
            return observations.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        }.value
        return text
    }
}

struct MirsaAIDiagnosis: Codable, Equatable, Sendable {
    let code: String
    let title: String
    let detail: String
    let fix: String

    var chatText: String { title + "\n" + detail + "\n" + fix }
}

/// Deterministic on-device diagnostics over OCR text and crash reports.
enum MirsaAIDiagnostics {
    static func diagnose(errorText: String) -> MirsaAIDiagnosis? {
        let lower = errorText.lowercased()
        func hit(_ needles: [String]) -> Bool { needles.contains(where: { lower.contains($0) }) }

        if hit(["lc_id_dylib", "no free header space", "header padding", "not enough header space"]) {
            return MirsaAIDiagnosis(
                code: "lc_id_dylib_header_space",
                title: tr5("No free header space for LC_ID_DYLIB", "ما في مساحة كافية بالهيدر لـLC_ID_DYLIB", de: "Kein freier Header-Platz für LC_ID_DYLIB", ckb: "شوێنی سەرپەڕەی ئازاد نییە بۆ LC_ID_DYLIB", kmr: "Cihê sernavê yê azad ji bo LC_ID_DYLIB tune"),
                detail: tr5("The app binary has no room to add a new dylib load command. This happens after many injections or on thin signed binaries.",
                            "ملف التطبيق ما فيه مكان يضيف أمر تحميل دايليب جديد. بيصير بعد حقن كتير أو على ملفات موقّعة ضيّقة.",
                            de: "Die App-Binärdatei hat keinen Platz für einen neuen Dylib-Load-Befehl. Das passiert nach vielen Injektionen.",
                            ckb: "فایلی ئەپەکە جێگای نییە بۆ زیادکردنی فەرمانی بارکردنی دایلیبی نوێ.",
                            kmr: "Pela appê cih tune ji bo zêdekirina fermana barkirina dylib a nû."),
                fix: tr5("Fix: remove one injected dylib or re-sign without extra libraries, then let Mirsa AI retry after your approval.",
                         "الحل: شيل دايليب محقون واحد أو أعد التوقيع بلا مكتبات إضافية، وبعدين خلي مرسى AI تعيد المحاولة بعد موافقتك.",
                         de: "Lösung: Eine eingeschleuste Dylib entfernen oder ohne Zusatzbibliotheken neu signieren; Mirsa AI versucht es nach deiner Freigabe erneut.",
                         ckb: "چارەسەر: یەک دایلیبی تێخستوو لابەرە یان بەبێ کتێبخانەی زیاتر دووبارە واژۆ بکە؛ Mirsa AI دوای پەسەندکردنت هەوڵ دەداتەوە.",
                         kmr: "Çareserî: dylibek injected rake an bê pirtûkxaneyên zêde dîsa îmze bike; Mirsa AI piştî pejirandina te dîsa diceribîne.")
            )
        }
        if hit(["expired", "منتهي", "منتهية", "انتهت"]) && hit(["profile", "provision", "certificate", "شهادة", "بروفايل"]) {
            return MirsaAIDiagnosis(
                code: "expired_profile_or_certificate",
                title: tr5("Expired profile or certificate", "بروفايل أو شهادة منتهية", de: "Profil oder Zertifikat abgelaufen", ckb: "پرۆفایل یان بڕوانامەی بەسەرچوو", kmr: "Profîl an sertîfîkaya qediyayî"),
                detail: tr5("The signature is no longer valid because the provisioning profile or certificate expiry passed.",
                            "التوقيع ما عاد صالح لأن تاريخ انتهاء البروفايل أو الشهادة خلص.",
                            de: "Die Signatur ist nicht mehr gültig, weil Profil oder Zertifikat abgelaufen sind.",
                            ckb: "واژۆکە چیتر دروست نییە چونکە پرۆفایل یان بڕوانامەکە بەسەرچووە.",
                            kmr: "Îmze êdî derbasdar nîne ji ber ku profîl an sertîfîka qediyaye."),
                fix: tr5("Fix: ask Mirsa AI to renew through the approval flow (it never renews without your approval).",
                         "الحل: اطلب من مرسى AI التجديد عبر طلب الموافقة (ما بتجدّد أبداً بلا موافقتك).",
                         de: "Lösung: Mirsa AI über den Freigabe-Ablauf um Erneuerung bitten (ohne deine Freigabe wird nie erneuert).",
                         ckb: "چارەسەر: داوای نوێکردنەوە لە Mirsa AI بکە لە ڕێگەی پەسەندکردن (هەرگیز بەبێ پەسەندکردنت نوێ ناکاتەوە).",
                         kmr: "Çareserî: ji Mirsa AI bixwaze ku bi rêya pejirandinê nû bike (qet bê pejirandina te nû nake).")
            )
        }
        if hit(["unresolved", "undefined symbol", "symbol not found", "library not loaded", "dyld:", "dependent dylib"]) {
            return MirsaAIDiagnosis(
                code: "unresolved_dependency",
                title: tr5("Unresolved dependency or linked symbol", "اعتماد أو رمز غير محلول", de: "Ungelöste Abhängigkeit oder Symbol", ckb: "پێویستی یان هێمای چارەسەرنەکراو", kmr: "Girêdan an sembola çareserkirî tune"),
                detail: tr5("A library or symbol the app needs is missing, so dyld cannot load it.",
                            "مكتبة أو رمز محتاجه التطبيق مو موجود، فـdyld ما يقدر يحمّله.",
                            de: "Eine benötigte Bibliothek oder ein Symbol fehlt, daher kann dyld sie nicht laden.",
                            ckb: "کتێبخانەیەک یان هێمایەک کە ئەپەکە پێویستی پێیەت ونە، بۆیە dyld بارکردنی ناتوانێت.",
                            kmr: "Pirtûkxaneyek an sembolek ku app pêwîst e tune ye, ji ber vê dyld nikare bar bike."),
                fix: tr5("Fix: install the matching dependency or remove the tweak that needs it, then retry after approval.",
                         "الحل: ثبّت المكتبة المطلوبة أو شيل التويك اللي يحتاجها، وبعدين جرّب بعد الموافقة.",
                         de: "Lösung: die passende Abhängigkeit installieren oder den benötigten Tweak entfernen, dann nach Freigabe erneut versuchen.",
                         ckb: "چارەسەر: پێویستیی گونجاو دابمەزرێنە یان ئەو تویکە لابەرە کە پێویستی پێیەتی.",
                         kmr: "Çareserî: girêdana guncav saz bike an tweaka ku pêwîst e rake.")
            )
        }
        if hit(["app transport security", "tls", "ssl", "nsurlerror", "certificate for", "network connection was lost", "timed out"]) {
            return MirsaAIDiagnosis(
                code: "network_tls",
                title: tr5("Network or TLS error", "خطأ شبكة أو TLS", de: "Netzwerk- oder TLS-Fehler", ckb: "هەڵەی تۆڕ یان TLS", kmr: "Xeletiya torê an TLS"),
                detail: tr5("The connection was refused, timed out or its TLS certificate was not trusted. Insecure ws or plain links are rejected on purpose.",
                            "الاتصال انرفض أو انتهى وقته أو شهادته غير موثوقة. الروابط غير المشفّرة مرفوضة عن قصد.",
                            de: "Die Verbindung wurde abgelehnt, lief ab oder das TLS-Zertifikat war nicht vertrauenswürdig. Unverschlüsselte Links werden absichtlich abgelehnt.",
                            ckb: "پەیوەندی ڕەتکرایەوە، کاتی بەسەرچوو یان بڕوانامەی TLS متمانەپێنەکراوە. بەستەرە نەشیفرەکراوەکان بە مەبەست ڕەت دەکرێنەوە.",
                            kmr: "Girêdan hat red kirin, dem borî an sertîfîkaya TLS ne ewle bû. Girêdanên neşîfrekirî bi mebest têne red kirin."),
                fix: tr5("Fix: check the network connection, then use a secure wss:// or https:// address and retry.",
                         "الحل: تأكد من الاتصال بالشبكة، واستعمل عنوان wss:// أو https:// الآمن وبعدين جرّب مرة تانية.",
                         de: "Lösung: die Netzwerkverbindung prüfen, dann eine sichere wss://- oder https://-Adresse verwenden und erneut versuchen.",
                         ckb: "چارەسەر: پەیوەندی تۆڕ بپشکنە، پاشان ناونیشانێکی پارێزراوی wss:// یان https:// بەکاربهێنە و دووبارە هەوڵبدە.",
                         kmr: "Çareserî: girêdana torê kontrol bike, paşê navnîşaneke ewle wss:// an https:// bi kar bîne û dîsa biceribîne.")
            )
        }
        if hit(["exc_bad_access", "sigsegv", "sigabrt", "0x8badf00d", "crash", "terminated", "انهيار"]) {
            return MirsaAIDiagnosis(
                code: "crash_signature",
                title: tr5("Crash signature detected", "توقيع انهيار واضح", de: "Absturzsignatur erkannt", ckb: "واژۆی داڕووخان دۆزرایەوە", kmr: "Îmzeya qewimînê hat dîtin"),
                detail: tr5("The screenshot shows a crash signature. Open the redacted crash log to see the faulting image or tweak.",
                            "الصورة فيها توقيع انهيار. افتح سجل الانهيار المنقّح لتعرف الصورة أو التويك اللي سبّبه.",
                            de: "Der Screenshot zeigt eine Absturzsignatur. Öffne das redigierte Absturzprotokoll für das schuldige Image.",
                            ckb: "وێنەکە واژۆی داڕووخانی تێدایە. تۆماری داڕووخانی پاککراوە بکەرەوە بۆ زانینی هۆکارەکە.",
                            kmr: "Wêne îmzeya qewimînê nîşan dide. Tîmara qewimînê ya paqijkirî veke da sedemê bizanibî."),
                fix: tr5("Fix: run the app once in Safe Mode to skip tweaks, then send the crash log only if you approve it.",
                         "الحل: شغّل التطبيق مرة بالوضع الآمن لتخطي التويكات، وبعدين ابعت سجل الانهيار بس إذا وافقت.",
                         de: "Lösung: App einmal im Sicherheitsmodus starten (Tweaks überspringen) und das Protokoll nur mit deiner Freigabe senden.",
                         ckb: "چارەسەر: ئەپەکە جارێک لە دۆخی سەلامەت دەستپێبکە، پاشان تۆمارەکە تەنها ئەگەر پەسەندت کرد بنێرە.",
                         kmr: "Çareserî: app carekê di Moda Ewle de dest pê bike, paşê tîmarê tenê heke tu pejirandî bişîne.")
            )
        }
        return nil
    }

    /// OCR the screenshot strictly on-device, then match known errors.
    static func diagnoseScreenshot(imageData: Data, ocr: MirsaAIOCREngine) async -> (text: String, diagnosis: MirsaAIDiagnosis?)? {
        let text = await ocr.recognizeText(in: imageData)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return (trimmed, diagnose(errorText: trimmed))
    }
}
