import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Pre-signing dry-run compatibility inspector.
/// Pure local read-only checks on an unpacked `.app` bundle + draft options before signing.
/// Does not modify the bundle, access network, or touch certificates/credentials.
enum MirsaPreflightEngine {
    enum Severity: String, Codable, Sendable, CaseIterable {
        case blocker
        case warning
        case info
        case ok

        var sortRank: Int {
            switch self {
            case .blocker: return 0
            case .warning: return 1
            case .info: return 2
            case .ok: return 3
            }
        }
    }

    struct Finding: Identifiable, Codable, Equatable, Sendable {
        let id: String
        let severity: Severity
        let title: String
        let detail: String
    }

    struct Report: Codable, Equatable, Sendable {
        let bundleID: String
        let minimumOS: String?
        let deviceOS: String
        let architecture: String
        let extensionCount: Int
        let hasWatchApp: Bool
        let hasArabicLocalization: Bool
        let findings: [Finding]

        var hasBlockers: Bool { findings.contains { $0.severity == .blocker } }
        var warningCount: Int { findings.filter { $0.severity == .warning }.count }
        var blockerCount: Int { findings.filter { $0.severity == .blocker }.count }
        var overallSeverity: Severity {
            if hasBlockers { return .blocker }
            if warningCount > 0 { return .warning }
            return .ok
        }
    }

    private static let builtInAddonMap: [(name: String, dylib: String, enabled: (PersonalProjectDraft) -> Bool)] = [
        ("App Lock", "MirsaAppLock.dylib", { $0.appLock == true }),
        ("Long Shot", "MirsaLongShot.dylib", { $0.longShot == true }),
        ("Keyboard Bar", "MirsaKeyboardBar.dylib", { $0.keyboardBar == true }),
        ("List Motion", "MirsaListMotion.dylib", { $0.listMotion == true }),
        ("Ad Block", "MirsaAdBlock.dylib", { $0.adBlock == true }),
        ("Inspector", "MirsaInspector.dylib", { $0.inspector == true }),
        ("Live Edit", "MirsaLiveEdit.dylib", { $0.liveEdit == true }),
    ]

    /// Inspects an unpacked `.app` bundle directory against the draft settings and current OS version.
    static func inspect(
        appURL: URL,
        draft: PersonalProjectDraft,
        deviceOS: String = currentDeviceOS()
    ) -> Report {
        let fm = FileManager.default
        var findings: [Finding] = []

        // 1. Load Info.plist
        let infoURL = appURL.appendingPathComponent("Info.plist")
        let info: [String: Any]
        if let data = try? Data(contentsOf: infoURL),
           let plist = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any] {
            info = plist
        } else {
            findings.append(Finding(
                id: "plist-missing",
                severity: .blocker,
                title: tr5("Info.plist missing or unreadable", "ملف Info.plist مفقود أو غير قابل للقراءة",
                           de: "Info.plist fehlt oder ist unlesbar", ckb: "Info.plist نەدۆزرایەوە یان ناخوێنرێتەوە", kmr: "Info.plist tune ye an nayê xwendin"),
                detail: tr5("The app bundle cannot be signed without a valid Info.plist.",
                            "لا يمكن توقيع التطبيق بدون ملف Info.plist صالح.",
                            de: "Die App kann ohne gültige Info.plist nicht signiert werden.",
                            ckb: "بێ Info.plistـی دروست ئەپەکە واژۆ ناکرێت.",
                            kmr: "Bêyî Info.plist a derbasdar sepan nayê îmzekirin.")
            ))
            return Report(bundleID: draft.bundleID, minimumOS: nil, deviceOS: deviceOS,
                          architecture: "unknown", extensionCount: 0, hasWatchApp: false,
                          hasArabicLocalization: false, findings: findings)
        }

        // 2. Bundle ID check
        let originalID = (info["CFBundleIdentifier"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let draftID = draft.bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveID = draftID.isEmpty ? originalID : draftID
        if effectiveID.isEmpty || !isValidBundleID(effectiveID) {
            findings.append(Finding(
                id: "bundle-id-invalid",
                severity: .blocker,
                title: tr5("Invalid bundle identifier", "معرّف الحزمة غير صالح",
                           de: "Ungültige Bundle-ID", ckb: "ناسنامەی پاکەت نادروستە", kmr: "Nasnameya pakêtê nederbasdar e"),
                detail: tr5("Use a reverse-domain ID like com.example.app.",
                            "استخدم معرّف بصيغة com.example.app.",
                            de: "Verwende eine Reverse-Domain-ID wie com.example.app.",
                            ckb: "ناسنامەیەک وەک com.example.app بەکاربهێنە.",
                            kmr: "Nasnameyeke wek com.example.app bi kar bîne.")
            ))
        } else if draft.linkedDeviceNotifications == true {
            let linkedID = effectiveID.hasSuffix(".mirsa") ? effectiveID : effectiveID + ".mirsa"
            if linkedID.count > 120 {
                findings.append(Finding(
                    id: "linked-id-length",
                    severity: .warning,
                    title: tr5("Linked-device bundle ID is very long", "معرّف النسخة المرتبطة طويل جداً",
                               de: "Bundle-ID für verknüpfte Kopie ist sehr lang", ckb: "ناسنامەی وەشانی بەستراوە زۆر درێژە", kmr: "Nasnameya kopiya girêdayî pir dirêj e"),
                    detail: tr5("Some provisioning profiles reject IDs longer than 120 characters.",
                                "بعض البروفايلات ترفض المعرّفات الأطول من 120 حرف.",
                                de: "Manche Profile lehnen IDs über 120 Zeichen ab.",
                                ckb: "هەندێک پرۆفایل ناسنامەی لە 120 پیت درێژتر ڕەتدەکەنەوە.",
                                kmr: "Hin profîl nasnameyên ji 120 tîpan dirêjtir red dikin.")
                ))
            }
        }

        // 3. Minimum OS version compatibility
        let plistMinOS = (info["MinimumOSVersion"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let draftMinOS = draft.minimumOS.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveMinOS = draftMinOS.isEmpty ? plistMinOS : draftMinOS
        if let minOS = effectiveMinOS, !minOS.isEmpty {
            if compareVersion(minOS, deviceOS) == .orderedDescending {
                findings.append(Finding(
                    id: "minos-too-new",
                    severity: .blocker,
                    title: tr5("App requires a newer iOS", "التطبيق يتطلب إصدار iOS أحدث",
                               de: "App benötigt neueres iOS", ckb: "ئەپەکە پێویستی بە iOSـی نوێترە", kmr: "Sepan iOS a nûtir dixwaze"),
                    detail: String(format: tr5("Requires iOS %@, this device runs iOS %@.",
                                               "يتطلب iOS %@، جهازك يعمل على iOS %@.",
                                               de: "Benötigt iOS %@, dieses Gerät nutzt iOS %@.",
                                               ckb: "پێویستی بە iOS %@ـە، ئەم ئامێرە لەسەر iOS %@ـە.",
                                               kmr: "iOS %@ dixwaze, ev cîhaz li ser iOS %@ ye."), minOS, deviceOS)
                ))
            } else {
                findings.append(Finding(
                    id: "minos-ok",
                    severity: .ok,
                    title: tr5("iOS version compatible", "إصدار iOS متوافق",
                               de: "iOS-Version kompatibel", ckb: "وەشانی iOS گونجاوە", kmr: "Guhertoya iOS lihevhatî ye"),
                    detail: String(format: tr5("Minimum iOS %@ fits device iOS %@.",
                                               "الحد الأدنى iOS %@ متوافق مع iOS %@.",
                                               de: "Minimum iOS %@ passt zu iOS %@.",
                                               ckb: "کەمترین iOS %@ لەگەڵ iOS %@ دەگونجێت.",
                                               kmr: "Kêmtirîn iOS %@ bi iOS %@ re li hev tê."), minOS, deviceOS)
                ))
            }
        }

        // 4. Executable & Mach-O header check
        let execName = (info["CFBundleExecutable"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var arch = "unknown"
        if execName.isEmpty {
            findings.append(Finding(
                id: "exec-missing-key",
                severity: .blocker,
                title: tr5("Missing executable name", "اسم الملف التنفيذي مفقود",
                           de: "Name der ausführbaren Datei fehlt", ckb: "ناوی فایلی جێبەجێکار نەدۆزرایەوە", kmr: "Navê pelê xebitandinê tune ye"),
                detail: tr5("Info.plist does not declare CFBundleExecutable.",
                            "ملف Info.plist لا يحدّد CFBundleExecutable.",
                            de: "Info.plist enthält kein CFBundleExecutable.",
                            ckb: "Info.plist ناوی CFBundleExecutable دیاری ناکات.",
                            kmr: "Info.plist CFBundleExecutable diyar nake.")
            ))
        } else {
            let execURL = appURL.appendingPathComponent(execName)
            let header = readHeader(execURL, count: 8)
            if let header {
                arch = detectMachO(header)
                if arch == "invalid" {
                    findings.append(Finding(
                        id: "exec-not-macho",
                        severity: .blocker,
                        title: tr5("Main binary is not Mach-O", "الملف التنفيذي ليس بصيغة Mach-O",
                                   de: "Hauptbinärdatei ist kein Mach-O", ckb: "فایلی سەرەکی Mach-O نییە", kmr: "Pelê sereke ne Mach-O ye"),
                        detail: tr5("Re-import a valid decrypted iOS IPA.",
                                    "أعد استيراد ملف IPA صالح ومفكوك التشفير.",
                                    de: "Importiere eine gültige entschlüsselte iOS-IPA neu.",
                                    ckb: "IPAـیەکی دروست و بێ کۆد دووبارە بهێنەوە.",
                                    kmr: "IPAyeke derbasdar dîsa bîne.")
                    ))
                } else if arch == "x86_64-only" || arch == "arm32-only" {
                    findings.append(Finding(
                        id: "exec-unsupported-arch",
                        severity: .blocker,
                        title: tr5("Unsupported CPU architecture", "معمارية المعالج غير مدعومة",
                                   de: "Nicht unterstützte Architektur", ckb: "مێماری پرۆسێسەر پشتگیری ناکرێت", kmr: "Mîmariya CPU nayê piştgirîkirin"),
                        detail: tr5("Modern iPhones require an arm64 executable slice.",
                                    "أجهزة iPhone الحديثة تتطلب معمارية arm64.",
                                    de: "Moderne iPhones benötigen eine arm64-Slice.",
                                    ckb: "iPhoneـە نوێکان پێویستیان بە arm64 هەیە.",
                                    kmr: "iPhoneên nû arm64 dixwazin.")
                    ))
                } else if arch == "fat" {
                    findings.append(Finding(
                        id: "exec-fat",
                        severity: .info,
                        title: tr5("Multi-architecture (FAT) binary", "ملف تنفيذي متعدد المعماريات",
                                   de: "Multi-Architektur-Binary (FAT)", ckb: "فایلی فرە-مێماری (FAT)", kmr: "Pelê pir-mîmarî (FAT)"),
                        detail: tr5("Mirsa will extract the arm64 slice during signing if needed.",
                                    "سيقوم مرسى باستخلاص شريحة arm64 أثناء التوقيع إذا لزم.",
                                    de: "Mirsa nutzt beim Signieren automatisch den arm64-Teil.",
                                    ckb: "مرسى لە کاتی واژۆکردن بەشی arm64 بەکاردێنێت.",
                                    kmr: "Mirsa di dema îmzekirinê de beşa arm64 bi kar tîne.")
                    ))
                }
            } else {
                findings.append(Finding(
                    id: "exec-unreadable",
                    severity: .blocker,
                    title: tr5("Executable file missing", "الملف التنفيذي غير موجود",
                               de: "Ausführbare Datei fehlt", ckb: "فایلی جێبەجێکار نەدۆزرایەوە", kmr: "Pelê xebitandinê tune ye"),
                    detail: tr5("The declared binary could not be read from the bundle.",
                                "تعذّرت قراءة الملف التنفيذي داخل الحزمة.",
                                de: "Die angegebene Binärdatei konnte nicht gelesen werden.",
                                ckb: "نەتوانرا فایلی سەرەکی لە ناو پاکەتەکە بخوێنرێتەوە.",
                                kmr: "Pelê sereke ji pakêtê nehat xwendin.")
                ))
            }
        }

        // 5. Device family check (iPad-only warning)
        if let families = info["UIDeviceFamily"] as? [Int], families == [2] {
            findings.append(Finding(
                id: "ipad-only",
                severity: .warning,
                title: tr5("iPad-only app", "تطبيق مخصّص للآيباد فقط",
                           de: "Nur für iPad", ckb: "ئەپەکە تەنها بۆ iPadـە", kmr: "Sepan tenê ji bo iPadê ye"),
                detail: tr5("This bundle lists only UIDeviceFamily 2 (iPad).",
                            "الحزمة تحدد عائلة الجهاز iPad فقط.",
                            de: "Diese App unterstützt laut Info.plist nur iPad.",
                            ckb: "ئەم پاکەتە تەنها iPad دیاری دەکات.",
                            kmr: "Ev pakêt tenê iPad diyar dike.")
            ))
        }

        // 6. Extensions / PlugIns & WatchApp inventory
        let plugInsURL = appURL.appendingPathComponent("PlugIns")
        let plugInNames = ((try? fm.contentsOfDirectory(atPath: plugInsURL.path)) ?? [])
            .filter { $0.hasSuffix(".appex") }
            .sorted()
        let extensionCount = plugInNames.count
        var mismatchedExtensions = 0
        for extName in plugInNames where !originalID.isEmpty {
            let extInfoURL = plugInsURL.appendingPathComponent(extName).appendingPathComponent("Info.plist")
            if let data = try? Data(contentsOf: extInfoURL),
               let extInfo = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any],
               let extID = extInfo["CFBundleIdentifier"] as? String,
               !extID.hasPrefix(originalID + ".") {
                mismatchedExtensions += 1
            }
        }
        if extensionCount > 0 && draft.removeExtensions != true {
            if mismatchedExtensions > 0 {
                findings.append(Finding(
                    id: "ext-prefix-mismatch",
                    severity: .warning,
                    title: tr5("Extension bundle ID mismatch", "تعارض في معرّف الإضافات",
                               de: "Abweichende Extension-Bundle-ID", ckb: "ناسنامەی پێوەکراو ناگونجێت", kmr: "Nasnameya pêvekê li hev nayê"),
                    detail: String(format: tr5("%d extension(s) do not share the main app prefix. Signing may need wildcard or matching profiles.",
                                               "%d إضافة لا تشترك بنفس بادئة التطبيق. قد تحتاج بروفايل wildcard أو مطابقة.",
                                               de: "%d Extension(s) weichen vom App-Präfix ab.",
                                               ckb: "%d پێوەکراو هەمان پێشگری ئەپەکەی نییە.",
                                               kmr: "%d pêvek heman pêşgirê sepanê parve nake."), mismatchedExtensions)
                ))
            } else {
                findings.append(Finding(
                    id: "ext-inventory",
                    severity: .info,
                    title: String(format: tr5("%d app extension(s) detected", "تم رصد %d إضافة للتطبيق",
                                              de: "%d App-Extension(s) erkannt", ckb: "%d پێوەکراوی ئەپ دۆزرایەوە", kmr: "%d pêveka sepanê hat dîtin"), extensionCount),
                    detail: tr5("Extensions require compatible entitlements or can be removed before signing.",
                                "الإضافات تحتاج صلاحيات متوافقة أو يمكن إزالتها قبل التوقيع.",
                                de: "Extensions brauchen passende Berechtigungen oder können entfernt werden.",
                                ckb: "پێوەکراوەکان مۆڵەتی گونجاویان دەوێت یان دەکرێ لاببرێن.",
                                kmr: "Pêvek mafên lihevhatî dixwazin an dikarin berî îmzekirinê bên rakirin.")
                ))
            }
        }

        let hasWatchApp = fm.fileExists(atPath: appURL.appendingPathComponent("Watch").path)
        if hasWatchApp && draft.removeWatchApp != true {
            findings.append(Finding(
                id: "watch-present",
                severity: .info,
                title: tr5("Watch app included", "يحتوي تطبيق ساعة",
                           de: "Watch-App enthalten", ckb: "ئەپی کاتژمێر لەخۆدەگرێت", kmr: "Sepana saetê tê de heye"),
                detail: tr5("Removing Watch app reduces signing failures with single-app profiles.",
                            "إزالة تطبيق الساعة تقلّل أخطاء التوقيع مع البروفايلات العادية.",
                            de: "Das Entfernen der Watch-App reduziert Signierfehler.",
                            ckb: "لابردنی ئەپی کاتژمێر هەڵەی واژۆکردن کەم دەکاتەوە.",
                            kmr: "Rakirina sepana saetê çewtiyên îmzekirinê kêm dike.")
            ))
        }

        // 7. Built-in add-on collision check
        let frameworksNames = Set(((try? fm.contentsOfDirectory(atPath: appURL.appendingPathComponent("Frameworks").path)) ?? []).map { $0.lowercased() })
        let collisions = builtInAddonMap.filter { $0.enabled(draft) && frameworksNames.contains($0.dylib.lowercased()) }.map(\.name)
        if !collisions.isEmpty {
            findings.append(Finding(
                id: "addon-collision",
                severity: .warning,
                title: tr5("Add-on already present in bundle", "إضافة موجودة مسبقاً داخل الحزمة",
                           de: "Add-on bereits im Bundle vorhanden", ckb: "زیادکراو پێشتر لە پاکەتەکەدا هەیە", kmr: "Pêvek berê di pakêtê de heye"),
                detail: collisions.joined(separator: ", ")
            ))
        }

        // 8. Arabic localization readiness
        let hasArabic = fm.fileExists(atPath: appURL.appendingPathComponent("ar.lproj").path)
        if draft.translateArabic == true && hasArabic {
            findings.append(Finding(
                id: "arabic-exists",
                severity: .info,
                title: tr5("App already includes Arabic", "التطبيق يحتوي اللغة العربية مسبقاً",
                           de: "App enthält bereits Arabisch", ckb: "ئەپەکە پێشتر زمانی عەرەبی تێدایە", kmr: "Sepan berê erebî tê de heye"),
                detail: tr5("ar.lproj is present; runtime translation can stay off if not needed.",
                            "مجلد ar.lproj موجود؛ يمكنك إيقاف الترجمة الفورية إذا لم تعد لازمة.",
                            de: "ar.lproj ist vorhanden; Laufzeit-Übersetzung ist optional.",
                            ckb: "فۆڵدەری ar.lproj هەیە؛ وەرگێڕانی کاتی کارکردن پێویست نییە.",
                            kmr: "ar.lproj heye; wergera dema xebatê ne pêwîst e.")
            ))
        }

        // 9. Background modes notice
        if let modes = info["UIBackgroundModes"] as? [String], modes.contains("remote-notification"),
           draft.backgroundNotifications != true {
            findings.append(Finding(
                id: "bg-push-mode",
                severity: .info,
                title: tr5("App declares remote notifications", "التطبيق يطلب إشعارات بعيدة",
                           de: "App nutzt Push-Benachrichtigungen", ckb: "ئەپەکە ئاگادارکردنەوەی دوور بەکاردێنێت", kmr: "Sepan agahdariyên dûr bi kar tîne"),
                detail: tr5("Personal profiles may disable push unless enabled by your signing profile.",
                            "البروفايلات الشخصية قد تعطل الإشعارات ما لم يدعمها البروفايل.",
                            de: "Persönliche Profile unterstützen Push nur wenn freigeschaltet.",
                            ckb: "پرۆفایلی کەسی لەوانەیە ئاگادارکردنەوە ناچالاک بکات ئەگەر پشتگیری نەکرێت.",
                            kmr: "Profîla kesane dibe ku agahdariyan neçalak bike heke piştgirî neke.")
            ))
        }

        findings.sort { $0.severity.sortRank < $1.severity.sortRank }
        return Report(
            bundleID: effectiveID,
            minimumOS: effectiveMinOS,
            deviceOS: deviceOS,
            architecture: arch,
            extensionCount: extensionCount,
            hasWatchApp: hasWatchApp,
            hasArabicLocalization: hasArabic,
            findings: findings
        )
    }

    static func currentDeviceOS() -> String {
        #if canImport(UIKit)
        return UIDevice.current.systemVersion
        #else
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
        #endif
    }

    static func isValidBundleID(_ id: String) -> Bool {
        let parts = id.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return false }
        return parts.allSatisfy { part in
            !part.isEmpty && part.unicodeScalars.allSatisfy {
                CharacterSet.alphanumerics.contains($0) || $0 == "-"
            }
        }
    }

    static func compareVersion(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let a = lhs.split(separator: ".").compactMap { Int($0) }
        let b = rhs.split(separator: ".").compactMap { Int($0) }
        let count = max(a.count, b.count)
        for i in 0..<count {
            let av = i < a.count ? a[i] : 0
            let bv = i < b.count ? b[i] : 0
            if av < bv { return .orderedAscending }
            if av > bv { return .orderedDescending }
        }
        return .orderedSame
    }

    private static func readHeader(_ url: URL, count: Int) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount: count)
    }

    private static func detectMachO(_ header: Data) -> String {
        guard header.count >= 4 else { return "invalid" }
        let b = [UInt8](header)
        let le = UInt32(b[0]) | (UInt32(b[1]) << 8) | (UInt32(b[2]) << 16) | (UInt32(b[3]) << 24)
        let be = (UInt32(b[0]) << 24) | (UInt32(b[1]) << 16) | (UInt32(b[2]) << 8) | UInt32(b[3])
        if le == 0xFEEDFACF {
            // 64-bit Mach-O: check cputype at bytes 4..8 if present.
            if b.count >= 8 {
                let cpu = UInt32(b[4]) | (UInt32(b[5]) << 8) | (UInt32(b[6]) << 16) | (UInt32(b[7]) << 24)
                if cpu == 0x0100000C { return "arm64" }
                if cpu == 0x01000007 { return "x86_64-only" }
            }
            return "arm64"
        }
        if be == 0xCAFEBABE || be == 0xCAFEBABF { return "fat" }
        if le == 0xFEEDFACE { return "arm32-only" }
        return "invalid"
    }
}

/// Standalone SwiftUI card ready to embed in Project Detail / pre-signing flow.
struct MirsaPreflightCard: View {
    let appURL: URL?
    let draft: PersonalProjectDraft
    @State private var report: MirsaPreflightEngine.Report?
    @State private var running = false

    private var dir: LayoutDirection {
        (AppLanguageStore.snapshot == .arabic || AppLanguageStore.snapshot == .sorani) ? .rightToLeft : .leftToRight
    }

    var body: some View {
        VStack(alignment: .leading, spacing: MirsaSpacing.s) {
            HStack(spacing: MirsaSpacing.s) {
                Image(systemName: headerIcon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(headerColor)
                Text(tr5("Pre-Signing Check", "فحص التوافق قبل التوقيع",
                         de: "Prüfung vor Signierung", ckb: "پشکنینی پێش واژۆکردن", kmr: "Kontrola berî îmzekirinê"))
                    .font(MirsaFont.sectionTitle)
                    .foregroundStyle(MirsaPalette.textPrimary)
                Spacer()
                Button { runCheck() } label: {
                    if running {
                        ProgressView().scaleEffect(0.8)
                    } else {
                        Text(tr5("Run", "فحص", de: "Prüfen", ckb: "پشکنین", kmr: "Kontrol"))
                            .font(.subheadline.weight(.semibold))
                    }
                }
                .disabled(running || appURL == nil)
                .accessibilityIdentifier("mirsa-preflight-run")
            }

            if let report {
                HStack(spacing: MirsaSpacing.s) {
                    statPill(report.architecture.uppercased(), color: .blue)
                    if let minOS = report.minimumOS {
                        statPill("iOS \(minOS)+", color: report.hasBlockers ? .red : .green)
                    }
                    if report.extensionCount > 0 {
                        statPill(String(format: tr5("%d ext", "%d إضافة", de: "%d Ext.", ckb: "%d پێوەکراو", kmr: "%d pêvek"), report.extensionCount), color: .orange)
                    }
                }
                ForEach(report.findings) { item in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: icon(for: item.severity))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(color(for: item.severity))
                            .padding(.top, 2)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(MirsaPalette.textPrimary)
                            Text(item.detail)
                                .font(.caption)
                                .foregroundStyle(MirsaPalette.textSecondary)
                        }
                    }
                }
            } else {
                Text(tr5("Checks architecture, minimum iOS, extensions, bundle ID, and add-on collisions locally before signing.",
                         "يفحص المعمارية وأدنى إصدار iOS والإضافات ومعرّف الحزمة وتعارضات الأدوات محلياً قبل التوقيع.",
                         de: "Prüft Architektur, iOS-Minimum, Extensions, Bundle-ID und Add-on-Konflikte lokal.",
                         ckb: "پێش واژۆکردن مێماری و iOS و پێوەکراوەکان و ناسنامە بە شێوەی ناوخۆیی دەپشکنێت.",
                         kmr: "Berî îmzekirinê mîmarî, iOS, pêvek û nasnameyê bi awayekî herêmî kontrol dike."))
                    .font(.caption)
                    .foregroundStyle(MirsaPalette.textSecondary)
            }
        }
        .padding(MirsaSpacing.m)
        .mirsaCard()
        .environment(\.layoutDirection, dir)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mirsa-preflight-card")
    }

    private func runCheck() {
        guard let appURL else { return }
        let draftCopy = draft
        let deviceOS = MirsaPreflightEngine.currentDeviceOS()
        running = true
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                MirsaPreflightEngine.inspect(appURL: appURL, draft: draftCopy, deviceOS: deviceOS)
            }.value
            report = result
            running = false
        }
    }

    private var headerIcon: String {
        guard let report else { return "checkmark.shield" }
        return icon(for: report.overallSeverity)
    }

    private var headerColor: Color {
        guard let report else { return MirsaPalette.textSecondary }
        return color(for: report.overallSeverity)
    }

    private func icon(for severity: MirsaPreflightEngine.Severity) -> String {
        switch severity {
        case .blocker: return "xmark.octagon.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .info: return "info.circle.fill"
        case .ok: return "checkmark.circle.fill"
        }
    }

    private func color(for severity: MirsaPreflightEngine.Severity) -> Color {
        switch severity {
        case .blocker: return .red
        case .warning: return .orange
        case .info: return .blue
        case .ok: return .green
        }
    }

    private func statPill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold).monospacedDigit())
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.14), in: Capsule())
    }
}
