import Foundation
import UIKit
import AirliftFFI

@_silgen_name("al_ipa_editor_run")
private func al_ipa_editor_run(_ request: UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?

/// All Rust operations block. Call only from a detached task.
enum IPAEditorService {
    static let maximumFileSize: Int64 = 512 * 1024 * 1024

    static func run(_ operation: String, input: URL, output: URL? = nil,
                    executable: String? = nil, libraries: [URL] = [], newFirst: Bool = false,
                    injections: [InjectionPlanEntry]? = nil, order: [String]? = nil, useLoader: Bool = false, signingOptions: PersonalProjectOptions? = nil, cancellation: URL? = nil,
                    compressionLevel: Int64? = nil, reuseCompressedEntries: Bool = false, replaceCollisions: Bool = false,
                    sourcePin: String? = nil, snapshotRoot: URL? = nil) throws {
        var request: [String: Any] = ["operation": operation, "input": input.path]
        if let output { request["output"] = output.path }
        if let sourcePin { request["source_pin"] = sourcePin }
        if let snapshotRoot { request["snapshot_root"] = snapshotRoot.path }
        // Paired extract/pack opt-in. Rust owns the same-process snapshot and
        // byte-identity checks; absent stays legacy for every other caller.
        if reuseCompressedEntries && (operation == "extract" || operation == "pack") {
            request["reuse_compressed_entries"] = true
        }
        // Fast uses ZIP STORE; explicit standard/maximum still use deflate.
        // The opt-in flag keeps legacy absent/zero Rust requests compatible.
        if operation == "pack" {
            let level = compressionLevel ?? MirsaSigningSettings.compressionLevel.rustLevel
            request["compression_level"] = level
            request["store_entries"] = level == 0
        }
        if let cancellation { request["cancellation_path"] = cancellation.path }
        if let executable { request["executable"] = executable }
        request["libraries"] = libraries.map(\.path)
        if newFirst { request["new_first"] = true }
        if let injections { request["injections"] = injections.map(\.json) }
        if let order { request["order"] = order }
        if useLoader { request["use_loader"] = true }
        if replaceCollisions { request["replace_collisions"] = true }
        if let options = signingOptions {
            request["existing_library_edits"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(options.existingLibraryEdits))
            request["remove_extensions"] = options.removeExtensions
            request["remove_watch"] = options.removeWatchApp
            request["remove_app_clips"] = options.removeAppClips
        }
        let data = try JSONSerialization.data(withJSONObject: request)
        guard let text = String(data: data, encoding: .utf8),
              let response = text.withCString({ al_ipa_editor_run($0) }) else {
            throw SideloadError.message(archiveError("IPA editor did not respond."))
        }
        defer { al_string_free(response) }
        let resultData = Data(String(cString: response).utf8)
        // Rust timing summaries travel with this exact synchronous request,
        // including failures. Console output alone never reaches the processing log.
        if let payload = try? JSONSerialization.jsonObject(with: resultData) as? [String: Any],
           let lines = payload["diagnostics"] as? [String] {
            for line in lines { RuntimeOriginalIPA.diagnosticLine(line) }
        }
        guard let result = try RuntimeOriginalIPA.diagnosticParse(stage: "ffi-\(operation)-response-json", file: "<ffi-response>", { try JSONSerialization.jsonObject(with: resultData) }) as? [String: Any],
              result["ok"] as? Bool == true else {
            let result = try? JSONSerialization.jsonObject(with: resultData) as? [String: Any]
            let detail = result?["error"] as? String ?? "IPA editor failed."
            if operation == "tweak_import" { throw SideloadError.message(IPATweakImportText.error(detail)) }
            if let collided = InjectionCollisionPlan.collidingNames(from: detail) {
                throw SigningCollisionError(names: collided)
            }
            let archiveOperation = ["extract", "extract_inspection", "deb", "package_roots"].contains(operation)
            throw SideloadError.message(archiveOperation ? archiveError(detail) : editingError(detail))
        }
    }

    static func editingError(_ detail: String, language: AppLanguage = AppLanguageStore.snapshot) -> String {
        if let collided = InjectionCollisionPlan.collidingNames(from: detail) {
            return InjectionCollisionPlan.promptMessage(names: collided, language: language)
        }
        if let message = limitError(detail, language: language) { return message }
        if let message = existingLibraryError(detail, language: language) { return message }
        let lower = detail.lowercased()
        if let message = hookEngineError(detail, language: language) { return message }
        // Rust's stable code for an arm64e binary: the app can still be
        // inspected; injection/editing supports generic arm64 only.
        if lower.contains("arm64e_injection_unsupported") {
            switch language {
            case .english: return "This app is arm64e. You can inspect it, but this injection style supports arm64 only."
            case .arabic: return "هذا التطبيق arm64e؛ فيك تفحصه، بس نمط الحقن هاد بيدعم arm64 فقط."
            case .german: return "Diese App ist arm64e. Du kannst sie prüfen, aber dieser Injektionsstil unterstützt nur arm64."
            case .kurmanji: return "Ev sepan arm64e ye. Tu dikarî wê kontrol bikî, lê ev şêwaza derzîkirinê tenê arm64 piştgirî dike."
            case .sorani: return "ئەم ئەپە arm64eـە؛ دەتوانیت بپشکنیت، بەڵام ئەم شێوازی تێخستنە تەنها arm64 پشتگیری دەکات."
            }
        }
        guard lower.contains("mach-o"), lower.contains("limit") || lower.contains("editing storage") || lower.contains("editing mapping") else { return detail }
        switch language {
        case .english: return "Cannot safely edit this app binary. The supported size is up to 1.5 GB; make sure enough free storage is available, then try again."
        case .arabic: return "ما قدرت أعدّل ملف التطبيق بأمان. الحجم المدعوم لحد 1.5 GB؛ تأكد من وجود مساحة فاضية كافية وجرّب مرة تانية."
        case .german: return "Diese App-Datei kann nicht sicher bearbeitet werden. Unterstützt werden bis zu 1,5 GB. Sorge für genügend freien Speicher und versuche es erneut."
        case .kurmanji: return "Ev dosyeya sepanê bi ewlehî nayê guherandin. Mezinahiya piştgirîkirî heta 1.5 GB ye; cihê vala yê têr peyda bike û dîsa biceribîne."
        case .sorani: return "ناتوانرێت فایلی ئەپەکە بە سەلامەتی دەستکاری بکرێت. قەبارەی پشتگیریکراو تا 1.5 GB ـە؛ دڵنیابە شوێنی بەتاڵی پێویست هەیە و دووبارە هەوڵ بدە."
        }
    }

    /// Actionable, localized errors from the existing-libraries removal planner.
    /// Rust sends the exact owning binary and load command after " -> " so the user
    /// can see which file still depends on the selected library.
    static func existingLibraryError(_ detail: String, language: AppLanguage) -> String? {
        func text(_ en: String, _ ar: String, _ de: String, _ kmr: String, _ ckb: String) -> String {
            switch language {
            case .english: return en
            case .arabic: return ar
            case .german: return de
            case .kurmanji: return kmr
            case .sorani: return ckb
            }
        }
        func clean(_ raw: String) -> String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let mapped = trimmed.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : String($0) }.joined()
            return String(mapped.prefix(240))
        }
        func pair(_ rest: String) -> (String, String)? {
            guard let range = rest.range(of: " -> ") else { return nil }
            let owner = clean(String(rest[..<range.lowerBound]))
            let load = clean(String(rest[range.upperBound...]))
            guard !owner.isEmpty, !load.isEmpty else { return nil }
            return (owner, load)
        }
        let symbolPrefix = "Linked symbols still bind to the selected library: "
        if detail.hasPrefix(symbolPrefix), let (owner, load) = pair(String(detail.dropFirst(symbolPrefix.count))) {
            return text("Cannot remove this library: \(owner) still binds symbols to \(load). Keep it, or rebuild the app without this dependency.",
                        "ما فينا نشيل هاي المكتبة: الملف \(owner) لسا مربوط برموز (symbols) على \(load). لازم تخليها أو تعيد بناء التطبيق بدون هاي الاعتمادية.",
                        "Diese Bibliothek kann nicht entfernt werden: \(owner) bindet noch Symbole an \(load). Behalte sie oder baue die App ohne diese Abhängigkeit neu.",
                        "Ev pirtûkxane nayê rakirin: \(owner) hîn jî sembolên xwe bi \(load) ve girê dide. Wê bihêle an sepanê bêyî vê girêdanê ji nû ve ava bike.",
                        "ئەم کتێبخانە لابردنی ناکرێت: \(owner) هێشتا هێماکان بە \(load) دەبەستێت. بیھێڵە یان ئەپەکە بەبێ ئەم پێداویستییە دووبارە دروست بکە.")
        }
        let unresolvedPrefix = "Unresolved dependency prevents safe binary removal: "
        if detail.hasPrefix(unresolvedPrefix), let (owner, load) = pair(String(detail.dropFirst(unresolvedPrefix.count))) {
            return text("Cannot remove safely: \(owner) still has an unresolved load entry for \(load). Check this file or keep the library.",
                        "ما فينا نشيل بأمان: الملف \(owner) لسا فيه مدخل تحميل غير محلول باسم \(load). افحص هالملف أو خلي المكتبة.",
                        "Sicheres Entfernen nicht möglich: \(owner) hat noch einen unaufgelösten Ladeeintrag für \(load). Prüfe diese Datei oder behalte die Bibliothek.",
                        "Rakirina ewle nîne: \(owner) hîn jî têketineke barkirinê ya neçareserkirî ji bo \(load) heye. Vê pelê kontrol bike an pirtûkxaneyê bihêle.",
                        "لابردنی بە سەلامەتی ناکرێت: \(owner) هێشتا تۆمارێکی بارکردنی چارەسەرنەکراوی هەیە بۆ \(load). ئەم فایلە بپشکنە یان کتێبخانەکە بیھێڵە.")
        }
        let remainingPrefix = "A remaining dependency still loads the selected library: "
        if detail.hasPrefix(remainingPrefix), let (owner, load) = pair(String(detail.dropFirst(remainingPrefix.count))) {
            return text("Cannot remove: \(owner) still loads the selected library (\(load)).",
                        "ما فينا نشيل: الملف \(owner) لسا يحمّل المكتبة المختارة (\(load)).",
                        "Entfernen nicht möglich: \(owner) lädt die gewählte Bibliothek weiterhin (\(load)).",
                        "Rakirin nabe: \(owner) hîn jî pirtûkxaneya hilbijartî bar dike (\(load)).",
                        "لابردن ناکرێت: \(owner) هێشتا کتێبخانەی هەڵبژێردراو بار دەکات (\(load)).")
        }
        let ambiguousPrefix = "Unresolved dependency matches more than one selected library: "
        if detail.hasPrefix(ambiguousPrefix), let (owner, load) = pair(String(detail.dropFirst(ambiguousPrefix.count))) {
            return text("Cannot remove safely: \(owner) has an inherited load entry for \(load) that matches more than one selected library. Deselect one of them and try again.",
                        "ما فينا نشيل بأمان: الملف \(owner) فيه مدخل تحميل موروث (\(load)) يطابق أكتر من مكتبة مختارة. ألغِ اختيار واحدة وجرّب مرة تانية.",
                        "Sicheres Entfernen nicht möglich: \(owner) hat einen geerbten Ladeeintrag für \(load), der zu mehr als einer gewählten Bibliothek passt. Wähle eine ab und versuche es erneut.",
                        "Rakirina ewle nîne: \(owner) têketineke barkirinê ya mîrasî ji bo \(load) heye ku bi zêdetir ji pirtûkxaneyek hilbijartî re tê. Yekê hilbijartinê betal bike û dîsa biceribîne.",
                        "لابردنی بە سەلامەتی ناکرێت: \(owner) تۆمارێکی بارکردنی بۆماوەیی هەیە بۆ \(load) کە لەگەڵ زیاتر لە کتێبخانەیەکی هەڵبژێردراو دەگونجێت. یەکێک لە هەڵبژاردنەکان لابەرە و دووبارە هەوڵ بدە.")
        }
        let dynamicPrefix = "Detectable dynamic loading may reference selected library: "
        if detail.hasPrefix(dynamicPrefix), let (owner, load) = pair(String(detail.dropFirst(dynamicPrefix.count))) {
            return text("Cannot remove: \(owner) may load the selected library dynamically (\(load)).",
                        "ما فينا نشيل: الملف \(owner) ممكن يحمّل المكتبة المختارة ديناميكياً (\(load)).",
                        "Entfernen nicht möglich: \(owner) lädt die gewählte Bibliothek möglicherweise dynamisch (\(load)).",
                        "Rakirin nabe: \(owner) dibe ku pirtûkxaneya hilbijartî bi awayekî dînamîk bar bike (\(load)).",
                        "لابردن ناکرێت: \(owner) ڕەنگە کتێبخانەی هەڵبژێردراو بە دینامیکی بار بکات (\(load)).")
        }
        if detail.contains("This library still has linked symbols. Removing it would break the app") {
            return text("This library still has linked symbols. Removing it would break the app; keep it or rebuild the app without this dependency.",
                        "هاي المكتبة لسا فيها رموز مرتبطة. شيلها بيكسر التطبيق؛ خليها أو أعد بناء التطبيق بدون هاي الاعتمادية.",
                        "Diese Bibliothek enthält noch verknüpfte Symbole. Ihr Entfernen würde die App beschädigen; behalte sie oder baue die App ohne diese Abhängigkeit neu.",
                        "Ev pirtûkxane hîn jî sembolên girêdayî heye. Rakirina wê sepanê bigihîne; wê bihêle an sepanê bêyî vê girêdanê ji nû ve ava bike.",
                        "ئەم کتێبخانە هێشتا هێمای گرێدراوی هەیە. لابردنی ئەپەکە تێکدەدات؛ بیھێڵە یان ئەپەکە بەبێ ئەم پێداویستییە دووبارە دروست بکە.")
        }
        return nil
    }

    /// Extract only bounded size/unit data from Rust limit messages, never archive paths.
    static func limitError(_ detail: String, language: AppLanguage) -> String? {
        guard detail.lowercased().hasPrefix("limit exceeded:") else { return nil }
        let pattern = #"^Limit exceeded: [^\r\n]{1,400}? (?:is )?([0-9]{1,20}(?:\.[0-9]{1,3})? (?:B|KiB|MiB|GiB|TiB)) (?:\(limit ([0-9]{1,20}(?:\.[0-9]{1,3})? (?:B|KiB|MiB|GiB|TiB))\)|is over the ([0-9]{1,20}(?:\.[0-9]{1,3})? (?:B|KiB|MiB|GiB|TiB)) limit)$"#
        var sizes: (String, String)?
        if detail.utf16.count <= 512,
           let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
           let match = regex.firstMatch(in: detail, range: NSRange(detail.startIndex..., in: detail)),
           let actual = Range(match.range(at: 1), in: detail),
           let limit = Range(match.range(at: match.range(at: 2).location == NSNotFound ? 3 : 2), in: detail) {
            sizes = (String(detail[actual]), String(detail[limit]))
        }
        if let (actual, limit) = sizes {
            switch language {
            case .english: return "Size limit exceeded. Size: \(actual). Limit: \(limit). Choose a smaller file or reduce the app contents."
            case .arabic: return "الحجم تجاوز الحد المسموح. الحجم: \(actual). الحد: \(limit). اختار ملف أصغر أو خفّف محتويات التطبيق."
            case .german: return "Größenlimit überschritten. Größe: \(actual). Limit: \(limit). Wähle eine kleinere Datei oder reduziere den App-Inhalt."
            case .kurmanji: return "Sînorê mezinahiyê derbas bû. Mezinahî: \(actual). Sînor: \(limit). Pelekî biçûktir hilbijêre an naveroka sepanê kêm bike."
            case .sorani: return "قەبارە لە سنوور زیاترە. قەبارە: \(actual). سنوور: \(limit). فایلێکی بچووکتر هەڵبژێرە یان ناوەڕۆکی ئەپ کەم بکەرەوە."
            }
        }
        // An unrecognized limit format must not expose backend prose or archive paths.
        switch language {
        case .english: return "Size limit exceeded. Choose a smaller file or reduce the app contents."
        case .arabic: return "الحجم تجاوز الحد المسموح. اختار ملف أصغر أو خفّف محتويات التطبيق."
        case .german: return "Größenlimit überschritten. Wähle eine kleinere Datei oder reduziere den App-Inhalt."
        case .kurmanji: return "Sînorê mezinahiyê derbas bû. Pelekî biçûktir hilbijêre an naveroka sepanê kêm bike."
        case .sorani: return "قەبارە لە سنوور زیاترە. فایلێکی بچووکتر هەڵبژێرە یان ناوەڕۆکی ئەپ کەم بکەرەوە."
        }
    }

    /// No raw symbol names or archive-controlled paths in user-facing hook failures.
    static func hookEngineError(_ detail: String, language: AppLanguage) -> String? {
        let lower = detail.lowercased()
        func text(_ en: String, _ ar: String, _ de: String, _ kmr: String, _ ckb: String) -> String {
            switch language {
            case .english: return en
            case .arabic: return ar
            case .german: return de
            case .kurmanji: return kmr
            case .sorani: return ckb
            }
        }
        if lower.contains("missing dependency") {
            return text("A required library is missing. Import a compatible copy with the tweak. Supported hook dependencies are added automatically.",
                        "في مكتبة لازمة ناقصة. استورد نسخة متوافقة معها. مكتبات الهوك المدعومة بتنضاف لحالها.",
                        "Eine benötigte Bibliothek fehlt. Importiere eine kompatible Kopie mit dem Tweak. Unterstützte Hook-Abhängigkeiten werden automatisch ergänzt.",
                        "Pirtûkxaneyeke pêwîst kêm e. Kopiyeke lihevhatî bi tweakê re bîne. Girêdayiyên hook ên piştgirîkirî bixweber tên zêdekirin.",
                        "کتێبخانەیەکی پێویست کەمە. کۆپییەکی گونجاو لەگەڵ تویکسەکە هاوردە بکە. پێداویستییە پشتگیریکراوەکانی hook خۆکار زیاد دەکرێن.")
        }
        guard lower.contains("hook engine") else { return nil }
        if lower.contains("unsupported") {
            return text("This tweak needs hook APIs that Mirsa does not support. Objective-C replacement and eligible imported-function pointers are supported, not inline hooks.",
                        "هالتويك بده وظائف هوك مو مدعومة بمرسى. المدعوم تبديل دوال Objective-C ومؤشرات الدوال المستوردة المتوافقة، مو تعديل تعليمات الدوال مباشرة.",
                        "Dieser Tweak benötigt nicht unterstützte Hook-APIs. Unterstützt werden Objective-C-Ersetzungen und geeignete importierte Funktionszeiger, keine Inline-Hooks.",
                        "Ev tweak pêdivî bi APIyên hook ên nepiştgirîkirî heye. Guherandina Objective-C û nîşankerên fonksiyonên împortkirî yên guncaw tên piştgirîkirin, ne hookên inline.",
                        "ئەم تویکسە پێویستی بە APIی hookی پشتگیرینەکراو هەیە. گۆڕینی Objective-C و نیشاندەرە گونجاوەکانی فەنکشنی هاوردەکراو پشتگیری دەکرێن، نەک hookی inline.")
        }
        if lower.contains("conflict") || lower.contains("collid") || lower.contains("reserved") {
            return text("An existing hook library conflicts with Mirsa's compatibility engine. The original app has not been changed. Use a copy without the conflicting library.",
                        "في تعارض بين مكتبة هوك موجودة ومحرك التوافق بمرسى. التطبيق الأصلي ما تغيّر. استخدم نسخة بدون المكتبة المتعارضة.",
                        "Eine vorhandene Hook-Bibliothek steht mit Mirsas Kompatibilitätsmodul in Konflikt. Die Original-App bleibt unverändert. Verwende eine Kopie ohne diese Bibliothek.",
                        "Pirtûkxaneya hook ya heyî bi motora lihevhatinê ya Mirsa re li hev dikeve. Sepana orîjînal neguherî. Kopiyeke bê pirtûkxaneya nakok bikar bîne.",
                        "کتێبخانەی hookی هەبوو لەگەڵ بزوێنەری گونجانی مرسى ناکۆکە. ئەپی ئەسڵی نەگۆڕاوە. کۆپییەک بەبێ کتێبخانە ناکۆکەکە بەکاربهێنە.")
        }
        return text("Could not safely prepare the hook compatibility engine. The original app has not been changed. Try again with the latest Mirsa version.",
                    "ما قدرت جهّز محرك توافق الهوك بأمان. التطبيق الأصلي ما تغيّر. جرّب بأحدث نسخة من مرسى.",
                    "Das Hook-Kompatibilitätsmodul konnte nicht sicher vorbereitet werden. Die Original-App bleibt unverändert. Versuche es mit der neuesten Mirsa-Version.",
                    "Motora lihevhatina hook bi ewlehî nehat amadekirin. Sepana orîjînal neguherî. Bi guhertoya herî nû ya Mirsa dîsa biceribîne.",
                    "نەتوانرا بزوێنەری گونجانی hook بە سەلامەتی ئامادە بکرێت. ئەپی ئەسڵی نەگۆڕاوە. بە نوێترین وەشانی مرسى دووبارە هەوڵ بدە.")
    }

    static func injectionNotice(language: AppLanguage = AppLanguageStore.snapshot) -> String {
        switch language {
        case .english: return "Injected code can read the app's data. Only use code you trust. Compatible unencrypted arm64 binaries need spare header space; original files stay unchanged. Mirsa adds its own limited hook compatibility engine when needed. Objective-C replacement and eligible imported pointers are supported, not inline hooks or arbitrary jailbreak tweaks."
        case .arabic: return "الكود المحقون بيقدر يقرأ بيانات التطبيق. اختار بس كود بتثق فيه. الدعم لملفات arm64 المتوافقة غير المشفّرة وفيها مساحة بالهيدر، والأصل ما بيتغيّر. مرسى بيضيف محرك توافق الهوك الخاص فيه عند الحاجة. بيدعم تبديل دوال Objective-C ومؤشرات الدوال المستوردة المتوافقة، مو تعديل تعليمات الدوال مباشرة ولا كل تويكس الجيلبريك."
        case .german: return "Injizierter Code kann App-Daten lesen. Verwende nur vertrauenswürdigen Code. Kompatible unverschlüsselte arm64-Dateien brauchen freien Header-Platz; Originale bleiben unverändert. Mirsa ergänzt bei Bedarf ein eigenes eingeschränktes Hook-Kompatibilitätsmodul. Unterstützt werden Objective-C-Ersetzungen und geeignete importierte Zeiger, keine Inline-Hooks oder beliebigen Jailbreak-Tweaks."
        case .kurmanji: return "Koda têxistî dikare daneyên sepanê bixwîne. Tenê koda pêbawer bikar bîne. Pelên arm64 yên lihevhatî û neşîfrekirî cihê vala di headerê de dixwazin; orîjînal naguherin. Mirsa dema pêwîst be motora xwe ya hook a sînordar zêde dike. Guherandina Objective-C û nîşankerên împortkirî yên guncaw tên piştgirîkirin, ne hookên inline an hemû tweakên jailbreak."
        case .sorani: return "کۆدی تێخراو دەتوانێت داتای ئەپ بخوێنێتەوە. تەنها کۆدی متمانەپێکراو بەکاربهێنە. فایلە گونجاوەکانی arm64ی کۆدنەکراو شوێنی بەتاڵ لە header پێویستە؛ ئەسڵەکان ناگۆڕدرێن. مرسى لە کاتی پێویستدا بزوێنەری سنوورداری hookی خۆی زیاد دەکات. گۆڕینی Objective-C و نیشاندەرە گونجاوە هاوردەکراوەکان پشتگیری دەکرێن، نەک hookی inline یان هەموو تویکسەکانی جەیلبرەیک."
        }
    }

    /// Do not expose backend English or file paths from untrusted archives.
    static func archiveError(_ detail: String, language: AppLanguage = AppLanguageStore.snapshot) -> String {
        func text(_ en: String, _ ar: String, _ ckb: String, _ kmr: String) -> String {
            switch language {
            case .english: return en
            case .german: return MirsaTr.deByEnglish[en] ?? en
            case .arabic: return ar
            case .sorani: return ckb
            case .kurmanji: return kmr
            }
        }
        let lower = detail.lowercased()
        if let message = limitError(detail, language: language) { return message }
        if lower.contains("size limit") || lower.contains("too large") || lower.contains("exceeds") {
            return text("This IPA exceeds the safe extraction limits. Choose a smaller IPA.",
                        "حجم هالـ IPA أكبر من حد فك الضغط الآمن. اختار ملف أصغر.",
                        "قەبارەی ئەم IPA لە سنووری سەلامەتی زیاترە. فایلێکی بچووکتر هەڵبژێرە.",
                        "Ev IPA ji sînorê ewle yê vekirinê mezintir e. Dosyayeke biçûktir hilbijêre.")
        }
        if lower.contains("ratio") || lower.contains("too many") {
            return text("This archive expands beyond safe limits and cannot be opened.",
                        "هالأرشيف بيتجاوز حدود فك الضغط الآمن وما فينا نفتحه.",
                        "ئەم ئەرشیفە لە سنووری سەلامەتی دەردەچێت و ناکرێتەوە.",
                        "Ev arşîv ji sînorên ewle derdikeve û nayê vekirin.")
        }
        if lower.contains("path") || lower.contains("link") || lower.contains("collision") || lower.contains("duplicate") {
            return text("This IPA contains unsafe or conflicting file paths. Choose another IPA.",
                        "هالـ IPA فيه مسارات ملفات غير آمنة أو متعارضة. اختار ملف تاني.",
                        "ئەم IPA ڕێڕەوی ناسەلامەت یان ناکۆکی تێدایە. فایلێکی تر هەڵبژێرە.",
                        "Di vê IPA de rêyên dosyayan ne ewle ne an li hev dikevin. IPAyeke din hilbijêre.")
        }
        return text("Could not read this IPA. It may be damaged or missing app files.",
                    "ما قدرت أقرأ هالـ IPA. ممكن يكون تالف أو ناقصه ملفات التطبيق.",
                    "نەتوانرا ئەم IPA بخوێندرێتەوە. ڕەنگە خراپ بێت یان فایلی کەم بێت.",
                    "Ev IPA nehat xwendin. Dibe ku xerab be an dosyeyên appê kêm bin.")
    }

    /// Lists injection targets of an extracted .app (main, frameworks, extensions); thin arm64 only.
    /// A pristine, source-pin keyed import snapshot, never the editable clone.
    /// Pin and extraction are synchronous worker work, not a SwiftUI body operation.
    @discardableResult static func extractWorkspace(input: URL, output: URL) throws -> String {
        let pin = try RuntimeOriginalIPA.pin(input)
        let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MirsaSigningSnapshots62", isDirectory: true)
        try run("extract", input: input, output: output, reuseCompressedEntries: true,
                sourcePin: pin, snapshotRoot: cache)
        return pin
    }

    static func targets(app: URL, scratch: URL, cancellation: URL? = nil) throws -> [(id: String, kind: String, label: String)] {
        let out = scratch.appendingPathComponent("targets-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: out) }
        try run("targets", input: app, output: out, cancellation: cancellation)
        guard let list = try RuntimeOriginalIPA.diagnosticParse(stage: "read-injection-targets", file: "targets.json", { try JSONSerialization.jsonObject(with: Data(contentsOf: out)) }) as? [[String: Any]] else { return [] }
        return list.compactMap { d in
            guard let id = d["id"] as? String, let kind = d["kind"] as? String else { return nil }
            return (id, kind, d["label"] as? String ?? id)
        }
    }

    /// Read-only backend capability inspection of an extracted .app. `entries` (id + library + main target) make the backend probe each component separately.
    static func injectionCapabilities(app: URL, scratch: URL, entries: [InjectionPlanEntry], cancellation: URL? = nil) throws -> InjectionCapabilities {
        let out = scratch.appendingPathComponent("injcaps-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: out) }
        try run("injection_capabilities", input: app, output: out, injections: entries, cancellation: cancellation)
        guard let size = try? out.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 4 * 1024 * 1024,
              let caps = InjectionCapabilities.parse(try Data(contentsOf: out)) else {
            throw SideloadError.message(archiveError("IPA editor failed."))
        }
        return caps
    }

    /// Dylib load-command names of the main executable (read-only).
    static func dependencies(of executable: URL) throws -> [String] {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("deps-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: out) }
        try run("dependencies", input: executable, output: out)
        guard let size = try? out.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 1_000_000,
              let list = try RuntimeOriginalIPA.diagnosticParse(stage: "read-dependencies-json", file: "dependencies.json", { try JSONSerialization.jsonObject(with: Data(contentsOf: out)) }) as? [String] else { return [] }
        return list
    }

    /// Patch #73 (S-4) — every Mach-O's loads in the app, in ONE FFI call:
    /// {relative_path: [loads]}. capture()/verify() used to call dependencies(of:)
    /// once per binary (hundreds of FFI calls for TikTok). One call replaces them.
    static func dependenciesAll(in app: URL) throws -> [String: [String]] {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("deps-all-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: out) }
        try run("dependencies_all", input: app, output: out)
        guard let size = try? out.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 16 * 1024 * 1024,
              let map = try RuntimeOriginalIPA.diagnosticParse(stage: "read-dependencies-all-json", file: "dependencies-all.json", { try JSONSerialization.jsonObject(with: Data(contentsOf: out)) }) as? [String: [String]] else { return [:] }
        return map
    }

    /// Removal is explicit and strict. Legacy reorder/disable choices remain signing-only.
    static func applyExistingLibraryEdits(_ edits: [ExistingLibraryEdit], to app: URL) throws {
        let removals = edits.filter { !$0.removed.isEmpty }.map { ExistingLibraryEdit(owner: $0.owner, removed: $0.removed, expectedTargets: $0.expectedTargets) }
        if !removals.isEmpty {
            var plan = PersonalProjectOptions()
            plan.existingLibraryEdits = removals
            try run("remove_existing_library_binaries", input: app, signingOptions: plan)
        }
        let remaining = edits.compactMap { edit -> ExistingLibraryEdit? in
            let order = edit.order.filter { !edit.removed.contains($0) }
            let disabled = (edit.disabled ?? []).filter { !edit.removed.contains($0) }
            guard !order.isEmpty || !disabled.isEmpty else { return nil }
            return ExistingLibraryEdit(owner: edit.owner, order: order, disabled: disabled.isEmpty ? nil : disabled)
        }
        if !remaining.isEmpty {
            var plan = PersonalProjectOptions()
            plan.existingLibraryEdits = remaining
            try run("edit_existing_libraries", input: app, signingOptions: plan)
        }
    }

    static func existingLibraries(in app: URL) throws -> [ExistingProjectLibrary] {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("libraries-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: out) }
        try run("existing_libraries", input: app, output: out)
        guard let size = try out.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 16 * 1024 * 1024 else {
            throw SideloadError.message("Library inspection exceeds safe limits.")
        }
        return try RuntimeOriginalIPA.diagnosticParse(stage: "read-existing-libraries", file: "libraries.json") {
            try JSONDecoder().decode([ExistingProjectLibrary].self, from: Data(contentsOf: out))
        }
    }

    static func injectedDylibs(in app: URL) throws -> [ExistingProjectLibrary] {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("injected-dylibs-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: out) }
        try run("injected_dylibs", input: app, output: out)
        guard let size = try out.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 16 * 1024 * 1024 else {
            throw SideloadError.message("Injected dylib inspection exceeds safe limits.")
        }
        return try RuntimeOriginalIPA.diagnosticParse(stage: "read-injected-dylibs", file: "injected.json") {
            try JSONDecoder().decode([ExistingProjectLibrary].self, from: Data(contentsOf: out))
        }
    }

    static func detectedEmbeddedTweaks(in app: URL) throws -> [ExistingProjectLibrary] {
        let injected = (try? injectedDylibs(in: app)) ?? []
        if let strict = try? existingLibraries(in: app) {
            return ExistingLibraryPlan.mergedDetected(existing: strict, injected: injected)
        }
        if !injected.isEmpty { return injected }
        return try existingLibraries(in: app)
    }

    /// Export a bundled file from a fresh, unmodified extraction. Never follow paths outside the app.
    static func exportExistingLibrary(_ library: ExistingProjectLibrary, from ipa: URL) throws -> URL {
        let fm = FileManager.default
        guard let relative = library.bundledPath, !relative.isEmpty,
              !relative.hasPrefix("/"), !relative.split(separator: "/").contains("..") else {
            throw SideloadError.message(archiveError("Invalid file path."))
        }
        let work = fm.temporaryDirectory.appendingPathComponent("library-export-" + UUID().uuidString)
        let extracted = work.appendingPathComponent("extracted")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        do {
            try run("extract", input: ipa, output: extracted)
            let root = try app(in: extracted).resolvingSymlinksInPath().standardizedFileURL
            let file = root.appendingPathComponent(relative).resolvingSymlinksInPath().standardizedFileURL
            guard file.path.hasPrefix(root.path + "/"),
                  try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw SideloadError.message(archiveError("Invalid file path."))
            }
            let output = work.appendingPathComponent(file.lastPathComponent)
            try fm.copyItem(at: file, to: output)
            try fm.removeItem(at: extracted)
            return output
        } catch {
            try? fm.removeItem(at: work)
            throw error
        }
    }

    static func validBundleID(_ value: String) -> Bool {
        value.count <= 255 &&
        value.range(of: #"^[A-Za-z0-9][A-Za-z0-9-]*(\.[A-Za-z0-9][A-Za-z0-9-]*)+$"#, options: .regularExpression) != nil
    }

    static func app(in extraction: URL) throws -> URL {
        let payload = extraction.appendingPathComponent("Payload", isDirectory: true)
        let apps = try FileManager.default.contentsOfDirectory(at: payload, includingPropertiesForKeys: [.isDirectoryKey])
            .filter { $0.pathExtension == "app" && (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        guard apps.count == 1 else { throw SideloadError.message(archiveError("IPA must contain exactly one Payload app.")) }
        return apps[0]
    }

    static func info(in app: URL) throws -> [String: Any] {
        try RuntimeOriginalIPA.diagnosticParse(stage: "read-main-info-plist", file: app.lastPathComponent + "/Info.plist") {
            let plistURL = app.appendingPathComponent("Info.plist")
            guard (try plistURL.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0 <= 4 * 1024 * 1024 else {
                throw SideloadError.message(archiveError("App Info.plist exceeds 4 MiB."))
            }
            let data = try Data(contentsOf: plistURL)
            guard let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let id = info["CFBundleIdentifier"] as? String, validBundleID(id),
                  let executable = info["CFBundleExecutable"] as? String,
                  !executable.isEmpty, !executable.contains("/"), !executable.contains("\\"),
                  executable != ".", executable != ".." else {
                throw SideloadError.message(archiveError("Invalid app metadata, bundle identifier or executable path."))
            }
            return info
        }
    }

    /// Copy the *unmodified extraction* every time. Reopening the editor never
    /// injects twice or accumulates stale names/icons from earlier previews.
    static func prepare(_ pending: PendingImport, options: IPAEditOptions, libraries: [URL]) throws -> IPAEditedResult {
        let fm = FileManager.default
        let sourceRoot = pending.workDir.appendingPathComponent("x", isDirectory: true)
        let stage = pending.workDir.appendingPathComponent("edit-\(UUID().uuidString)", isDirectory: true)
        let output = pending.workDir.appendingPathComponent("edited-\(UUID().uuidString).ipa")
        do {
            try fm.copyItem(at: sourceRoot, to: stage)
            let app = try self.app(in: stage)
            var info = try self.info(in: app)
            guard let executable = info["CFBundleExecutable"] as? String, !executable.isEmpty else {
                throw SideloadError.message("The app is missing a valid executable name.")
            }
            try run("validate", input: app.appendingPathComponent(executable))
            guard let originalID = info["CFBundleIdentifier"] as? String, !originalID.isEmpty else {
                throw SideloadError.message("The app is missing a valid bundle identifier.")
            }
            if let expected = pending.replacingContainerID, options.bundleID != expected || originalID != expected {
                throw SideloadError.message("Container re-signing must keep the existing bundle identifier.")
            }
            let displayName = options.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            let version = options.version.trimmingCharacters(in: .whitespacesAndNewlines)
            let newID = options.bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !displayName.isEmpty, displayName.count <= 100, !version.isEmpty, version.count <= 64 else {
                throw SideloadError.message("Enter a display name and version.")
            }
            guard validBundleID(newID) else { throw SideloadError.message("Use a valid reverse-domain bundle ID, for example com.example.app.") }
            info["CFBundleDisplayName"] = displayName
            info["CFBundleName"] = displayName
            info["CFBundleShortVersionString"] = version
            // Bundle versions are deliberately separate from the public version.
            info["CFBundleIdentifier"] = newID
            if newID != originalID {
                try updateNestedBundleIDs(app: app, old: originalID, new: newID)
            }
            switch options.minimumOS {
            case .keep: break
            case .remove: info.removeValue(forKey: "MinimumOSVersion")
            case .lower:
                let requested = options.minimumVersion.trimmingCharacters(in: .whitespacesAndNewlines)
                guard requested.range(of: #"^[0-9]{1,2}(\.[0-9]{1,2}){0,2}$"#, options: .regularExpression) != nil else {
                    throw SideloadError.message("Use an iOS version such as 15.0.")
                }
                if let old = info["MinimumOSVersion"] as? String,
                   requested.compare(old, options: .numeric) == .orderedDescending {
                    throw SideloadError.message("This control only lowers MinimumOSVersion.")
                }
                info["MinimumOSVersion"] = requested
            }
            if let png = options.iconPNG {
                try installIcon(png: png, in: app, info: &info)
            }
            let plistURL = app.appendingPathComponent("Info.plist")
            try write(info, to: plistURL)
            // Localized CFBundleDisplayName overrides the root plist, including
            // on real installation. Remove only name overrides, not translations.
            for language in try fm.contentsOfDirectory(at: app, includingPropertiesForKeys: nil) where language.pathExtension == "lproj" {
                let strings = language.appendingPathComponent("InfoPlist.strings")
                guard let values = try? strings.resourceValues(forKeys: [.fileSizeKey]),
                      (values.fileSize ?? 0) <= 4 * 1024 * 1024,
                      let d = try? Data(contentsOf: strings),
                      var localized = (try? PropertyListSerialization.propertyList(from: d, format: nil)) as? [String: Any] else { continue }
                localized.removeValue(forKey: "CFBundleDisplayName")
                localized.removeValue(forKey: "CFBundleName")
                try write(localized, to: strings)
            }
            try SigningSoundStore.apply(options.soundReplacements, to: app)
            if !options.existingLibraryEdits.isEmpty {
                try applyExistingLibraryEdits(options.existingLibraryEdits, to: app)
            }
            if !libraries.isEmpty {
                try run("inject", input: app, executable: info["CFBundleExecutable"] as? String, libraries: libraries, replaceCollisions: options.replaceCollisions)
            }
            // Repack *before* swapping PendingImport. Real installs, moves and
            // refreshes use this same edited originalIPA, not an old source.
            try run("pack", input: stage, output: output)
            let size = (try fm.attributesOfItem(atPath: output.path)[.size] as? NSNumber)?.int64Value ?? 0
            return IPAEditedResult(app: app, ipa: output, info: info, size: size, stage: stage)
        } catch {
            try? fm.removeItem(at: stage)
            try? fm.removeItem(at: output)
            throw error
        }
    }

    private static func write(_ info: [String: Any], to url: URL) throws {
        try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0).write(to: url, options: .atomic)
    }

    private static func updateNestedBundleIDs(app: URL, old: String, new: String) throws {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: app, includingPropertiesForKeys: nil) else { return }
        while let url = e.nextObject() as? URL {
            guard url.lastPathComponent == "Info.plist", url.deletingLastPathComponent() != app else { continue }
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
                  (values.fileSize ?? 0) <= 4 * 1024 * 1024,
                  let data = try? Data(contentsOf: url),
                  var info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else { continue }
            var changed = false
            if let id = info["CFBundleIdentifier"] as? String, id.hasPrefix(old + ".") {
                info["CFBundleIdentifier"] = new + String(id.dropFirst(old.count)); changed = true
            }
            if var attrs = info["NSExtension"] as? [String: Any],
               var nested = attrs["NSExtensionAttributes"] as? [String: Any],
               let containing = nested["WKAppBundleIdentifier"] as? String, containing == old || containing.hasPrefix(old + ".") {
                nested["WKAppBundleIdentifier"] = new + String(containing.dropFirst(old.count))
                attrs["NSExtensionAttributes"] = nested; info["NSExtension"] = attrs; changed = true
            }
            if let id = info["WKCompanionAppBundleIdentifier"] as? String, id == old || id.hasPrefix(old + ".") {
                info["WKCompanionAppBundleIdentifier"] = new + String(id.dropFirst(old.count)); changed = true
            }
            if changed { try write(info, to: url) }
        }
    }

    static func installIcon(png: Data, in app: URL, info: inout [String: Any]) throws {
        guard png.count <= 16 * 1024 * 1024,
              let image = UIImage(data: png), image.size.width > 0, image.size.height > 0 else {
            throw SideloadError.message("Choose a valid PNG or JPEG icon.")
        }
        let sizes: [(CGFloat, Int)] = [(60, 2), (60, 3), (76, 1), (76, 2), (83.5, 2)]
        var files: [String] = []
        for (points, scale) in sizes {
            let format = UIGraphicsImageRendererFormat()
            format.scale = CGFloat(scale); format.opaque = true
            let name = "MirsaEditedIcon\(Int(points * 10))@\(scale)x"
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: points, height: points), format: format)
            let data = renderer.pngData { ctx in
                UIColor.black.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: points, height: points))
                image.draw(in: CGRect(x: 0, y: 0, width: points, height: points))
            }
            try data.write(to: app.appendingPathComponent(name + ".png"), options: .atomic)
            files.append(name)
        }
        let primary: [String: Any] = ["CFBundleIconFiles": files, "UIPrerenderedIcon": true]
        info["CFBundleIcons"] = ["CFBundlePrimaryIcon": primary]
        info["CFBundleIcons~ipad"] = ["CFBundlePrimaryIcon": primary]
        info.removeValue(forKey: "CFBundleIcons~iphone")
        info.removeValue(forKey: "CFBundleIconFiles~iphone")
        info.removeValue(forKey: "CFBundleIconFiles~ipad")
        info.removeValue(forKey: "CFBundleIconName~iphone")
        info.removeValue(forKey: "CFBundleIconName~ipad")
        info["CFBundleIconFiles"] = files
        info.removeValue(forKey: "CFBundleIconName")
        info.removeValue(forKey: "CFBundleIconFile")
    }
}

enum IPAMinimumOS: String, CaseIterable, Sendable { case keep, lower, remove }
struct IPAEditOptions: Sendable {
    var displayName: String
    var version: String
    var bundleID: String
    var minimumOS: IPAMinimumOS = .keep
    var minimumVersion: String = ""
    var iconPNG: Data?
    var tweakIDs: Set<UUID> = []
    var existingLibraryEdits: [ExistingLibraryEdit] = []
    var replaceCollisions: Bool = false
    /// Canonical choice, never temporary editor paths. Baked into both extracted copy and refresh IPA.
    var soundReplacements: [SigningSoundReplacement] = []
}
struct IPAEditedResult {
    let app: URL
    let ipa: URL
    let info: [String: Any]
    let size: Int64
    let stage: URL
}
