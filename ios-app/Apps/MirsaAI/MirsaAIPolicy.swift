import CryptoKit
import Foundation

// MARK: - Audit log model

enum MirsaMCPAuditResult: String, Codable, CaseIterable, Sendable {
    case succeeded = "succeeded"
    case denied = "denied"
    case failed = "failed"
    case revokedToken = "revoked_token"
    case disabled = "disabled"
    case pendingApproval = "pending_approval"
    case timedOut = "timed_out"
    case skipped = "skipped"

    var title: String {
        switch self {
        case .succeeded:
            return tr5("Succeeded", "نجح", de: "Erfolgreich", ckb: "سەرکەوتوو", kmr: "Serkeftî")
        case .denied:
            return tr5("Denied", "مرفوض", de: "Abgelehnt", ckb: "ڕەتکراوە", kmr: "Redkirî")
        case .failed:
            return tr5("Failed", "فشل", de: "Fehlgeschlagen", ckb: "شکستخوارد", kmr: "Têkçû")
        case .revokedToken:
            return tr5("Revoked token", "توكن ملغى", de: "Widerrufener Token", ckb: "تۆکنی هەڵوەشاوە", kmr: "Token betalkirî")
        case .disabled:
            return tr5("Disabled", "موقّف", de: "Deaktiviert", ckb: "ناچالاککراوە", kmr: "Neçalak")
        case .pendingApproval:
            return tr5("Waiting approval", "بانتظار موافقتك", de: "Wartet auf Freigabe", ckb: "چاوەڕێی پەسەندکردن", kmr: "Li benda pejirandinê")
        case .timedOut:
            return tr5("Timed out", "انتهى الوقت", de: "Zeitüberschreitung", ckb: "کات بەسەرچوو", kmr: "Dem borî")
        case .skipped:
            return tr5("Skipped", "متخطّى", de: "Übersprungen", ckb: "تێپەڕێندرا", kmr: "Derbasbû")
        }
    }
}

/// Full audit entry: who (member name/id), what (tool + redacted summary),
/// when (timestamp) and result.
struct MirsaMCPAuditRecord: Codable, Identifiable, Equatable, Sendable {
    var id: UUID = UUID()
    var timestamp: Date
    var memberID: String?
    var memberName: String
    var tool: String
    var summary: String
    var result: MirsaMCPAuditResult
}

// MARK: - Expiry alert (48 hours, never auto-renews)

struct MirsaAIExpiryItem: Codable, Equatable, Identifiable, Sendable {
    var name: String
    var bundleID: String?
    var kind: String          // "app" | "certificate"
    var expiresAt: Date

    var id: String { "\(kind):\(bundleID ?? name)" }
}

enum MirsaAIExpiryAlert {
    static let windowSeconds: TimeInterval = 48 * 3600

    /// Any certificate or installed app expiring within 2 days (48 hours).
    /// Already-expired items are included (they are still urgent); items beyond
    /// 48 hours stay silent.
    static func dueItems(_ items: [MirsaAIExpiryItem], now: Date) -> [MirsaAIExpiryItem] {
        items.filter { $0.expiresAt.timeIntervalSince(now) <= windowSeconds }
            .sorted { $0.expiresAt < $1.expiresAt }
    }

    static func hoursLeft(_ item: MirsaAIExpiryItem, now: Date) -> Int {
        Int(floor(item.expiresAt.timeIntervalSince(now) / 3600))
    }

    static func fingerprint(_ items: [MirsaAIExpiryItem]) -> String {
        let joined = items.map { "\($0.kind):\($0.bundleID ?? $0.name):\(Int($0.expiresAt.timeIntervalSince1970))" }.joined(separator: "|")
        return MirsaAIProtocol.sha256Hex(joined)
    }

    /// Redacted payload for the team via the relay. Metadata only; `autoRenew` is
    /// always false because renewal waits for explicit owner approval on iPhone.
    static func payload(_ items: [MirsaAIExpiryItem], now: Date) -> [String: Any] {
        [
            "autoRenew": false,
            "windowHours": 48,
            "generatedAt": MirsaAIJSON.iso(now),
            "items": items.map { item -> [String: Any] in
                var row: [String: Any] = [
                    "name": item.name,
                    "kind": item.kind,
                    "expiresAt": MirsaAIJSON.iso(item.expiresAt),
                    "hoursLeft": hoursLeft(item, now: now),
                ]
                if let bundleID = item.bundleID { row["bundleID"] = bundleID }
                return row
            },
        ]
    }

    static func summary(_ items: [MirsaAIExpiryItem], now: Date) -> String {
        let names = items.prefix(3).map { "\($0.name) (\(hoursLeft($0, now: now))h)" }.joined(separator: ", ")
        return "\(items.count) expiring within 48h: \(names)"
    }
}

// MARK: - IPA snapshot, risk scanner, version diff, summary

struct MirsaAIIPASnapshot: Codable, Equatable, Sendable {
    var bundleID: String
    var name: String
    var version: String
    var build: String
    var sizeBytes: Int64
    var frameworkNames: [String]
    var extensionNames: [String]
    var dylibNames: [String]
    var privacyKeys: [String]
    var allowsArbitraryLoads: Bool
    var backgroundModes: [String]
    var urlSchemeCount: Int
    var entitlements: [String: Bool]
    var hasProvisioningProfile: Bool

    var allEmbeddedNames: [String] { frameworkNames + dylibNames }

    var tweakStatus: String {
        let hits = MirsaAIIPARisk.suspiciousNames(in: allEmbeddedNames)
        return hits.isEmpty ? "clean" : "injected"
    }
}

enum MirsaAIIPARisk {
    enum Severity: String, Codable, Sendable { case warning, notice }

    struct Finding: Codable, Equatable, Identifiable, Sendable {
        var code: String
        var severity: Severity
        var title: String
        var detail: String
        var id: String { code }
    }

    struct Report: Codable, Equatable, Sendable {
        var findings: [Finding]
        var warningCount: Int { findings.filter { $0.severity == .warning }.count }
        var noticeCount: Int { findings.filter { $0.severity == .notice }.count }
        var isRisky: Bool { warningCount > 0 }
    }

    /// Known tweak / injection loader markers.
    static let suspiciousMarkers: [String] = [
        "substrate", "substitute", "cycript", "frida", "libhooker", "ellekit",
        "tweak.dylib", "satella", "choicy", "blackjack", "rocketbootstrap",
    ]

    static func suspiciousNames(in names: [String]) -> [String] {
        names.filter { name in
            let lower = name.lowercased()
            return suspiciousMarkers.contains(where: { lower.contains($0) })
        }.sorted()
    }

    static func scan(_ snapshot: MirsaAIIPASnapshot) -> Report {
        var findings: [Finding] = []

        let suspicious = suspiciousNames(in: snapshot.allEmbeddedNames)
        if !suspicious.isEmpty {
            findings.append(Finding(
                code: "suspicious-dylib",
                severity: .warning,
                title: tr5("Suspicious injected libraries (\(suspicious.count))", "مكتبات محقونة مشبوهة (\(suspicious.count))", de: "Verdächtige eingeschleuste Bibliotheken (\(suspicious.count))", ckb: "کتێبخانەی گومانلێکراوی تێخستوو (\(suspicious.count))", kmr: "Pirtûkxaneyên injected gumanbar (\(suspicious.count))"),
                detail: suspicious.prefix(12).joined(separator: ", ")
            ))
        }

        if !snapshot.dylibNames.isEmpty {
            findings.append(Finding(
                code: "embedded-dylibs",
                severity: .notice,
                title: tr5("Embedded dynamic libraries (\(snapshot.dylibNames.count))", "مكتبات ديناميكية مضمّنة (\(snapshot.dylibNames.count))", de: "Eingebettete dynamische Bibliotheken (\(snapshot.dylibNames.count))", ckb: "کتێبخانە داینامیکییە تێخستووەکان (\(snapshot.dylibNames.count))", kmr: "Pirtûkxaneyên dînamîk ên injected (\(snapshot.dylibNames.count))"),
                detail: snapshot.dylibNames.prefix(12).joined(separator: ", ")
            ))
        }

        if snapshot.entitlements["get-task-allow"] == true {
            findings.append(Finding(
                code: "get-task-allow",
                severity: .warning,
                title: tr5("Debug entitlement get-task-allow", "صلاحية التصحيح get-task-allow", de: "Debug-Berechtigung get-task-allow", ckb: "دەسەڵاتی دیباگ get-task-allow", kmr: "Destûra debug get-task-allow"),
                detail: tr5("Another process can attach a debugger to this app. Normally reserved for development builds.", "أي عملية تانية تقدر تربط ديباغر عالتطبيق. عادةً بس بنسخ التطوير.", de: "Ein anderer Prozess kann einen Debugger anhängen. Normalerweise nur Entwicklungsbuilds.", ckb: "پڕۆسەیەکی تر دەتوانێت دیباگەرەکە ببەستێتەوە. بەزۆری تەنها بۆ دروستکردنەکانی گەشەپێدانە.", kmr: "Pêvajoyeke din dikare debuggerê ve girêbide. Bi gelemperî tenê ji bo versiyonên pêşkeftinê ye.")
            ))
        }

        let privateKeys = snapshot.entitlements.filter { $0.value && ($0.key.hasPrefix("com.apple.private.") || $0.key == "platform-application") }.keys.sorted()
        if !privateKeys.isEmpty {
            findings.append(Finding(
                code: "private-entitlements",
                severity: .warning,
                title: tr5("Private Apple entitlements (\(privateKeys.count))", "صلاحيات Apple خاصة (\(privateKeys.count))", de: "Private Apple-Berechtigungen (\(privateKeys.count))", ckb: "دەسەڵاتە تایبەتەکانی Apple (\(privateKeys.count))", kmr: "Destûrên taybet ên Apple (\(privateKeys.count))"),
                detail: privateKeys.prefix(10).joined(separator: ", ")
            ))
        }

        if snapshot.backgroundModes.count > 2 {
            findings.append(Finding(
                code: "broad-background-modes",
                severity: .warning,
                title: tr5("Broad background modes (\(snapshot.backgroundModes.count))", "أوضاع خلفية واسعة (\(snapshot.backgroundModes.count))", de: "Umfangreiche Hintergrundmodi (\(snapshot.backgroundModes.count))", ckb: "دۆخەکانی باکگراوندی فراوان (\(snapshot.backgroundModes.count))", kmr: "Modên paşnavê yên berfireh (\(snapshot.backgroundModes.count))"),
                detail: snapshot.backgroundModes.joined(separator: ", ")
            ))
        }

        if snapshot.allowsArbitraryLoads {
            findings.append(Finding(
                code: "ats-arbitrary",
                severity: .warning,
                title: tr5("Allows unencrypted HTTP", "يسمح باتصالات HTTP غير مشفّرة", de: "Erlaubt unverschlüsseltes HTTP", ckb: "ڕێگە بە HTTPی نەشیفرەکراو دەدات", kmr: "Destûrê dide HTTP ya neşîfrekirî"),
                detail: tr5("NSAllowsArbitraryLoads is enabled in Info.plist.", "خيار NSAllowsArbitraryLoads مفعّل داخل Info.plist.", de: "NSAllowsArbitraryLoads ist in Info.plist aktiviert.", ckb: "NSAllowsArbitraryLoads لە Info.plist چالاککراوە.", kmr: "NSAllowsArbitraryLoads di Info.plist de çalak e.")
            ))
        }

        return Report(findings: findings)
    }
}

struct MirsaAIVersionDiff: Codable, Equatable, Sendable {
    var sameBundle: Bool
    var oldVersion: String
    var newVersion: String
    var oldBuild: String
    var newBuild: String
    var oldSizeBytes: Int64
    var newSizeBytes: Int64
    var sizeDeltaBytes: Int64
    var addedDylibs: [String]
    var removedDylibs: [String]
    var addedFrameworks: [String]
    var removedFrameworks: [String]
    var addedExtensions: [String]
    var removedExtensions: [String]
    var addedPrivacyKeys: [String]
    var removedPrivacyKeys: [String]
    var addedEntitlements: [String]
    var removedEntitlements: [String]
    var atsChangedToUnsafe: Bool

    var hasChanges: Bool {
        !addedDylibs.isEmpty || !removedDylibs.isEmpty || !addedFrameworks.isEmpty || !removedFrameworks.isEmpty ||
        !addedExtensions.isEmpty || !removedExtensions.isEmpty || !addedPrivacyKeys.isEmpty || !removedPrivacyKeys.isEmpty ||
        !addedEntitlements.isEmpty || !removedEntitlements.isEmpty || atsChangedToUnsafe ||
        oldVersion != newVersion || oldBuild != newBuild || oldSizeBytes != newSizeBytes
    }
}

enum MirsaAIVersionDiffEngine {
    static func compare(old: MirsaAIIPASnapshot, new: MirsaAIIPASnapshot) -> MirsaAIVersionDiff {
        func delta(_ a: [String], _ b: [String]) -> (added: [String], removed: [String]) {
            let oldSet = Set(a), newSet = Set(b)
            return (newSet.subtracting(oldSet).sorted(), oldSet.subtracting(newSet).sorted())
        }
        let dylibs = delta(old.dylibNames, new.dylibNames)
        let frameworks = delta(old.frameworkNames, new.frameworkNames)
        let extensions = delta(old.extensionNames, new.extensionNames)
        let privacy = delta(old.privacyKeys, new.privacyKeys)
        let oldEnt = Set(old.entitlements.filter { $0.value }.keys)
        let newEnt = Set(new.entitlements.filter { $0.value }.keys)
        return MirsaAIVersionDiff(
            sameBundle: old.bundleID == new.bundleID,
            oldVersion: old.version, newVersion: new.version,
            oldBuild: old.build, newBuild: new.build,
            oldSizeBytes: old.sizeBytes, newSizeBytes: new.sizeBytes,
            sizeDeltaBytes: new.sizeBytes - old.sizeBytes,
            addedDylibs: dylibs.added, removedDylibs: dylibs.removed,
            addedFrameworks: frameworks.added, removedFrameworks: frameworks.removed,
            addedExtensions: extensions.added, removedExtensions: extensions.removed,
            addedPrivacyKeys: privacy.added, removedPrivacyKeys: privacy.removed,
            addedEntitlements: newEnt.subtracting(oldEnt).sorted(), removedEntitlements: oldEnt.subtracting(newEnt).sorted(),
            atsChangedToUnsafe: !old.allowsArbitraryLoads && new.allowsArbitraryLoads
        )
    }

    static func summary(_ diff: MirsaAIVersionDiff) -> String {
        let size = ByteCountFormatter.string(fromByteCount: abs(diff.sizeDeltaBytes), countStyle: .file)
        let direction = diff.sizeDeltaBytes >= 0 ? "+" : "-"
        var parts: [String] = ["\(diff.oldVersion) (\(diff.oldBuild)) → \(diff.newVersion) (\(diff.newBuild))", "\(direction)\(size)"]
        if !diff.addedDylibs.isEmpty { parts.append("+dylibs: \(diff.addedDylibs.joined(separator: ", "))") }
        if !diff.removedDylibs.isEmpty { parts.append("-dylibs: \(diff.removedDylibs.joined(separator: ", "))") }
        if !diff.addedFrameworks.isEmpty { parts.append("+frameworks: \(diff.addedFrameworks.count)") }
        if !diff.removedFrameworks.isEmpty { parts.append("-frameworks: \(diff.removedFrameworks.count)") }
        if !diff.addedPrivacyKeys.isEmpty { parts.append("+privacy: \(diff.addedPrivacyKeys.joined(separator: ", "))") }
        if !diff.addedEntitlements.isEmpty { parts.append("+entitlements: \(diff.addedEntitlements.joined(separator: ", "))") }
        if diff.atsChangedToUnsafe { parts.append("ATS weakened") }
        return parts.joined(separator: " · ")
    }
}

enum MirsaAISummary {
    /// Two-sentence pre-install summary (AR/EN + de/ckb/kmr) of an IPA snapshot.
    static func twoSentence(_ snapshot: MirsaAIIPASnapshot) -> String {
        let size = ByteCountFormatter.string(fromByteCount: snapshot.sizeBytes, countStyle: .file)
        let title = snapshot.name.isEmpty ? snapshot.bundleID : snapshot.name
        let first = tr5(
            "«\(title)» (\(snapshot.bundleID)) is version \(snapshot.version) (build \(snapshot.build)), \(size).",
            "«\(title)» (\(snapshot.bundleID)) الإصدار \(snapshot.version) (بناء \(snapshot.build))، الحجم \(size).",
            de: "«\(title)» (\(snapshot.bundleID)) ist Version \(snapshot.version) (Build \(snapshot.build)), \(size).",
            ckb: "«\(title)» (\(snapshot.bundleID)) وەشانی \(snapshot.version) (بنیات \(snapshot.build))، قەبارە \(size).",
            kmr: "«\(title)» (\(snapshot.bundleID)) guhertoya \(snapshot.version) (build \(snapshot.build)) ye, \(size)."
        )
        let tweak: String
        let hits = MirsaAIIPARisk.suspiciousNames(in: snapshot.allEmbeddedNames)
        if !hits.isEmpty {
            tweak = tr5("tweak libraries found (\(hits.prefix(4).joined(separator: ", ")))",
                        "فيها مكتبات تويك (\(hits.prefix(4).joined(separator: ", ")))",
                        de: "Tweak-Bibliotheken gefunden (\(hits.prefix(4).joined(separator: ", ")))",
                        ckb: "کتێبخانەی تویک دۆزرایەوە (\(hits.prefix(4).joined(separator: ", ")))",
                        kmr: "pirtûkxaneyên tweak hatin dîtin (\(hits.prefix(4).joined(separator: ", ")))")
        } else {
            tweak = tr5("no injected tweak libraries", "ما فيها مكتبات تويك محقونة", de: "keine eingeschleusten Tweak-Bibliotheken", ckb: "هیچ کتێبخانەی تویکی تێخستوو نییە", kmr: "tu pirtûkxaneya tweak a injected tune")
        }
        let second = tr5(
            "It has \(snapshot.frameworkNames.count) frameworks, \(snapshot.extensionNames.count) extensions and \(snapshot.dylibNames.count) dylibs; \(tweak).",
            "فيها \(snapshot.frameworkNames.count) إطار و\(snapshot.extensionNames.count) امتداد و\(snapshot.dylibNames.count) مكتبة ديناميكية؛ \(tweak).",
            de: "Sie enthält \(snapshot.frameworkNames.count) Frameworks, \(snapshot.extensionNames.count) Erweiterungen und \(snapshot.dylibNames.count) Dylibs; \(tweak).",
            ckb: "\(snapshot.frameworkNames.count) چوارچێوە، \(snapshot.extensionNames.count) پێوەکراو و \(snapshot.dylibNames.count) کتێبخانەی داینامیکی هەیە؛ \(tweak).",
            kmr: "\(snapshot.frameworkNames.count) çarçove, \(snapshot.extensionNames.count) pêvek û \(snapshot.dylibNames.count) dylib hene; \(tweak)."
        )
        return first + " " + second
    }
}

// MARK: - Smart crash diagnostics

enum MirsaAIInsights {
    static let tweakMarkers: [String] = [
        "substrate", "substitute", "cycript", "frida", "tweak.dylib", "libhooker",
        "ellekit", "satella", "rocketbootstrap", "choicy", "blackjack",
    ]

    static func isSuspiciousImage(_ name: String) -> Bool {
        let lower = name.lowercased()
        return tweakMarkers.contains(where: { lower.contains($0) })
    }

    /// First image (crashed thread frames first) that looks like an injected tweak/dylib.
    static func offendingImage(in report: MirsaCrashReport) -> String? {
        for frame in report.frames {
            if let image = frame.image, isSuspiciousImage(image) { return image }
        }
        for frame in report.frames {
            if let symbol = frame.symbol, isSuspiciousImage(symbol) { return symbol }
        }
        return nil
    }

    /// Deterministic offline explanation of a redacted crash report.
    static func diagnose(_ report: MirsaCrashReport) -> [String] {
        var lines: [String] = []
        if let offender = offendingImage(in: report) {
            lines.append(tr5(
                "Likely cause: the injected tweak/dylib \(offender) is in the crashed thread. Launch once in Safe Mode to disable tweaks for that launch.",
                "السبب الأرجح: التويك/الدايليب المحقون \(offender) موجود بالخيط اللي انهار. شغّله مرة واحدة بالوضع الآمن لتعطيل التويكات لهالتشغيل.",
                de: "Wahrscheinliche Ursache: Die eingeschleuste Tweak/Dylib \(offender) liegt im abgestürzten Thread. Einmal im Sicherheitsmodus starten, um Tweaks für diesen Start zu deaktivieren.",
                ckb: "هۆکاری ئەگەری: تویک/دایلیبی تێخستووی \(offender) لە بەشی داڕووخاوە. جارێک لە دۆخی سەلامەت دەستپێبکە بۆ ناچالاککردنی تویکەکان بۆ ئەو دەستپێکردنە.",
                kmr: "Sedema gengaz: tweak/dyliba injected \(offender) di têla qewimî de ye. Carekê di Moda Ewle de dest pê bike da tweak ji bo wî destpêkirinê neçalak bibin."
            ))
        }
        let reason = report.readableReason.lowercased()
        let symbols = report.frames.compactMap(\.symbol).map { $0.lowercased() }
        if reason.contains("library not loaded") || reason.contains("dyld") || symbols.contains(where: { $0.contains("dyld") }) {
            lines.append(tr5(
                "A required library was not loaded: the build likely targets a different iOS version or depends on a missing dylib. Try a build signed for this iOS version or remove the injected dylib.",
                "مكتبة مطلوبة ما تحمّلت: يمكن النسخة مستهدفة إصدار iOS مختلف أو فيها اعتماد على دايليب ناقص. جرّب نسخة موقّعة لإصدار iOS هادا أو شيل الدايليب المحقون.",
                de: "Eine benötigte Bibliothek wurde nicht geladen: Der Build zielt vermutlich auf eine andere iOS-Version oder braucht eine fehlende Dylib.",
                ckb: "کتێبخانەیەکی پێویست بار نەکرا: ڕەنگە بیلدەکە ئامانجی وەشانێکی تری iOS بکات یان دایلیبێکی ون پێویستە.",
                kmr: "Pirtûkxaneyek pêwîst nehat barkirin: dibe ku build ji bo guhertoya iOS a din e an dylibek wenda pêwîst e."
            ))
        }
        if reason.contains("0x8badf00d") || reason.contains("watchdog") || reason.contains("failed to launch") || reason.contains("launch") {
            lines.append(tr5(
                "The system killed the launch for taking too long (watchdog). Disable tweaks with Safe Mode and try launching again.",
                "النظام قتل التشغيل لأنه أخذ وقت طويل (watchdog). عطّل التويكات بالوضع الآمن وجرّب تشغّله مرة تانية.",
                de: "Das System hat den Start wegen Zeitüberschreitung beendet (Watchdog). Tweaks im Sicherheitsmodus deaktivieren und erneut starten.",
                ckb: "سیستەم دەستپێکردنەکەی کوشت چونکە زۆر خایاند (watchdog). تویکەکان بە دۆخی سەلامەت ناچالاک بکە و دووبارە هەوڵ بدە.",
                kmr: "Sîstem destpêkirin ji ber dirêjbûna demê kuşt (watchdog). Tweakan bi Moda Ewle neçalak bike û dîsa biceribîne."
            ))
        }
        if reason.contains("jetsam") || reason.contains("terminated") || reason.contains("oom") || reason.contains("memory") {
            lines.append(tr5(
                "The system terminated the app for memory or energy pressure. Close other apps, then launch it again.",
                "النظام وقّف التطبيق بسبب ضغط الذاكرة أو الطاقة. سكّر التطبيقات التانية وبعدين شغّله.",
                de: "Das System hat die App wegen Speicher- oder Energiedruck beendet. Andere Apps schließen und erneut starten.",
                ckb: "سیستەم ئەپەکەی ڕاگرت بەهۆی فشارى یادەوەری یان وزە. ئەپەکانی تر دابخە و دووبارە دەستپێبکە.",
                kmr: "Sîstem ji ber zexta bîrî an enerjiyê app rawestand. Appên din bigire û dîsa dest pê bike."
            ))
        }
        if reason.contains("bad_access") || reason.contains("segv") || reason.contains("bus_error") || reason.contains("sigbus") || reason.contains("sigabrt") || reason.contains("abort") {
            lines.append(tr5(
                "Invalid memory access / abort. If there is no tweak in the stack, this is likely an app bug; update the app or check its crash log.",
                "وصول غير صالح للذاكرة / إحباط. إذا ما في تويك بالستاك، الأرجح أنه خطأ بالتطبيق نفسه؛ حدّثه أو راجع سجل الانهيار.",
                de: "Ungültiger Speicherzugriff / Abbruch. Ohne Tweak im Stack ist es wahrscheinlich ein App-Fehler; App aktualisieren.",
                ckb: "دەستگەیشتنی نادروستی یادەوەری / پچڕان. ئەگەر تویک لە ستەکدا نییە، ئەگەری زۆرە هەڵەی ئەپەکە بێت.",
                kmr: "Gihîştina bîrî ya nederbasdar / rawestan. Heke tweak di stêkê de tune, dibe ku xeletiya appê be."
            ))
        }
        if report.frames.isEmpty {
            lines.append(tr5(
                "The report has no stack frames, so no specific image can be blamed. Re-import a complete .ips file if you have one.",
                "التقرير ما فيه ستاك فريمز، فما فينا نلوم صورة معيّنة. استورد ملف .ips كامل إذا عندك واحد.",
                de: "Der Bericht enthält keine Stack-Frames, daher kann kein Image beschuldigt werden.",
                ckb: "تۆمارەکە هیچ ستەک فرەیمێکی تێدا نییە، بۆیە ناتوانرێت وێنەیەک تاوانبار بکرێت.",
                kmr: "Tîmar çu frameên stêkê tune ye, ji ber vê yekê wêneyek nikare were sûcdarkirin."
            ))
        }
        if lines.isEmpty {
            lines.append(tr5(
                "No specific signature matched. Review the reason and the top frames of the crashed thread.",
                "ما تطابق أي توقيع معيّن. راجع السبب وأول فريمات بالخيط اللي انهار.",
                de: "Keine spezifische Signatur gefunden. Prüfe Grund und oberste Frames des abgestürzten Threads.",
                ckb: "هیچ واژۆیەکی تایبەت نەدۆزرایەوە. هۆکارەکە و فرەیمەکانی سەرەوەی بەشی داڕووخاوەکە بپشکنە.",
                kmr: "Çu îmzeyeke taybet nehat dîtin. Sedem û frameên jorîn ên têla qewimî kontrol bike."
            ))
        }
        return lines
    }
}

// MARK: - Safe Mode (one-time launch flag)

enum MirsaAISafeMode {
    static let oncePrefix = "mirsa.ai.safeMode.once."
    static let lastLaunchKey = "mirsa.ai.safeMode.lastLaunch"

    static func onceKey(_ bundleID: String) -> String { oncePrefix + bundleID }

    /// Arms a one-time Safe Mode launch for this container. GuestLoader.m reads
    /// and clears the same key, skipping the tweak/dylib load for that launch only.
    static func arm(bundleID: String, defaults: UserDefaults = .standard) {
        guard !bundleID.isEmpty else { return }
        defaults.set(true, forKey: onceKey(bundleID))
    }

    static func isArmed(bundleID: String, defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: onceKey(bundleID))
    }

    /// Consumes the flag exactly once (mirrors GuestLoader.m) and records the launch.
    @discardableResult
    static func consumeAtLaunch(bundleID: String, defaults: UserDefaults = .standard, now: Date = Date()) -> Bool {
        guard isArmed(bundleID: bundleID, defaults: defaults) else { return false }
        defaults.removeObject(forKey: onceKey(bundleID))
        defaults.set(["bundleID": bundleID, "at": now.timeIntervalSince1970], forKey: lastLaunchKey)
        return true
    }

    static func clear(bundleID: String, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: onceKey(bundleID))
    }

    static func lastSafeLaunch(defaults: UserDefaults = .standard) -> (bundleID: String, at: Date)? {
        guard let dict = defaults.dictionary(forKey: lastLaunchKey),
              let bundleID = dict["bundleID"] as? String,
              let at = dict["at"] as? Double else { return nil }
        return (bundleID, Date(timeIntervalSince1970: at))
    }

    static func offendingImage(in report: MirsaCrashReport) -> String? {
        MirsaAIInsights.offendingImage(in: report)
    }
}

// MARK: - Arabic & English command router (text + voice-friendly)

enum MirsaAICommand: Equatable, Sendable {
    case listContainers
    case renewAll
    case renewMirsa
    case renewApp(String)
    case backups(String?)
    case storage(String?)
    case xray(URL?)
    case install(URL?)
    case auditLog
    case schedule
    case morningReport
    case crashDiagnose
    case unknown

    var isMutating: Bool {
        switch self {
        case .renewAll, .renewMirsa, .renewApp, .install: return true
        default: return false
        }
    }

    var toolName: String? {
        switch self {
        case .listContainers: return MirsaAITools.listContainers
        case .renewAll, .renewMirsa, .renewApp: return MirsaAITools.renewApps
        case .storage: return MirsaAITools.storageInspect
        case .xray: return MirsaAITools.xrayIPA
        case .install: return MirsaAITools.installIPA
        case .crashDiagnose: return MirsaAITools.crashDiagnose
        default: return nil
        }
    }
}

enum MirsaAICommandRouter {
    /// Lowercase, no Arabic diacritics/tatweel, collapsed whitespace.
    static func normalize(_ text: String) -> String {
        let diacritics = Set<Character>(["َ", "ً", "ُ", "ٌ", "ِ", "ٍ", "ْ", "ّ", "ـ"])
        let stripped = String(text.map { diacritics.contains($0) ? " " : $0 })
        let collapsed = stripped.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        return collapsed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func firstHTTPSURL(in text: String) -> URL? {
        let tokens = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        for token in tokens {
            let cleaned = token.trimmingCharacters(in: CharacterSet(charactersIn: "،,.\u{29}\u{5D}»”\"'"))
            if let url = URL(string: cleaned), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http", url.host != nil {
                return url
            }
        }
        return nil
    }

    static func route(_ text: String) -> MirsaAICommand {
        let n = normalize(text)
        guard !n.isEmpty else { return .unknown }
        let url = firstHTTPSURL(in: text)

        // Install / X-Ray with a link first.
        if let url {
            if contains(n, ["ثبت", "ثب", "نزل", "install", "سطب"]) { return .install(url) }
            if contains(n, ["افحص", "فحص", "xray", "x-ray", "scan", "inspect", "check"]) { return .xray(url) }
            if contains(n, ["قارن", "مقارنة", "compare", "diff"]) { return .xray(url) }
        }
        if contains(n, ["افحص", "فحص", "xray", "x-ray", "قارن", "compare"]) { return .xray(url) }
        if contains(n, ["ثبّت", "ثبت", "install", "سطب"]) { return .install(url) }

        if contains(n, ["انهيار", "عطل", "crash", "اعطال", "أعطال"]) { return .crashDiagnose }
        if contains(n, ["جدولة", "schedule", "موعد التجديد", "كل يوم", "اسبوعي", "أسبوعي"]) { return .schedule }
        if contains(n, ["تقرير", "صباح", "morning", "report"]) { return .morningReport }
        if contains(n, ["سجل", "audit", "log"]) && !contains(n, ["سجل انهيار", "سجلات الانهيار"]) { return .auditLog }

        if contains(n, ["نسخ", "نسخة", "نسخه", "backup", "backups", "استرجاع", "رجع"]) {
            return .backups(text)
        }
        if contains(n, ["مساحة", "ذاكرة", "تخزين", "storage", "space", "cache", "كاش"]) {
            return .storage(nil)
        }
        if contains(n, ["جدد", "جديد", "renew", "refresh"]) {
            if contains(n, ["كلشي", "كل شي", "كل ", "الكل", "all", "everything", "كلهم"]) { return .renewAll }
            if contains(n, ["mirsa"]) || contains(n, ["مرسى", "مرسي"]) { return .renewMirsa }
            let remainder = n.replacingOccurrences(of: "جدد", with: "").replacingOccurrences(of: "renew", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return remainder.isEmpty ? .renewAll : .renewApp(remainder)
        }
        if contains(n, ["تطبيقات", "حاويات", "apps", "list", "containers", "شو عندي"]) { return .listContainers }
        return .unknown
    }

    private static func contains(_ text: String, _ needles: [String]) -> Bool {
        needles.contains(where: { text.contains($0) })
    }

    static func describe(_ command: MirsaAICommand) -> String {
        switch command {
        case .listContainers:
            return tr5("List containers and installed apps", "عرض الحاويات والتطبيقات المثبّتة", de: "Container und installierte Apps auflisten", ckb: "لیستی کۆنتەینەر و ئەپەکانی دامەزراو", kmr: "Lîsteya konteyner û appên sazkirî")
        case .renewAll:
            return tr5("Renew all apps and Mirsa (needs your approval)", "تجديد كل التطبيقات ومرسى (بموافقتك)", de: "Alle Apps und Mirsa erneuern (mit deiner Freigabe)", ckb: "نوێکردنەوەی هەموو ئەپەکان و میرسا (بە پەسەندکردنت)", kmr: "Hemî appan û Mirsa nû bike (bi pejirandina te)")
        case .renewMirsa:
            return tr5("Renew Mirsa itself without reinstalling (needs your approval)", "تجديد مرسى نفسه بلا إعادة تثبيت (بموافقتك)", de: "Mirsa selbst ohne Neuinstallation erneuern (mit deiner Freigabe)", ckb: "نوێکردنەوەی میرسا خۆی بەبێ دامەزراندنەوە (بە پەسەندکردنت)", kmr: "Mirsa bi xwe bê sazkirina nû nû bike (bi pejirandina te)")
        case .renewApp(let name):
            return tr5("Renew \(name) (needs your approval)", "تجديد \(name) (بموافقتك)", de: "\(name) erneuern (mit deiner Freigabe)", ckb: "نوێکردنەوەی \(name) (بە پەسەندکردنت)", kmr: "\(name) nû bike (bi pejirandina te)")
        case .backups(let query):
            if let query, !query.isEmpty {
                return tr5("Search backups: \(query)", "بحث بالنسخ الاحتياطية: \(query)", de: "Sicherungen durchsuchen: \(query)", ckb: "گەڕان لە پاشەکەوتەکان: \(query)", kmr: "Li kopiyan bigere: \(query)")
            }
            return tr5("Show container backups", "عرض نسخ الحاويات", de: "Container-Sicherungen anzeigen", ckb: "پیشاندانی پاشەکەوتەکانی کۆنتەینەر", kmr: "Kopiyên konteyneran nîşan bide")
        case .storage:
            return tr5("Check container storage", "فحص مساحة الحاويات", de: "Container-Speicher prüfen", ckb: "پشکنینی هەڵگرتنی کۆنتەینەر", kmr: "Embarê konteyneran kontrol bike")
        case .xray(let url):
            return tr5("X-Ray an IPA\(url == nil ? "" : ": \(url!.absoluteString)")", "فحص IPA بـ X-Ray\(url == nil ? "" : ": \(url!.absoluteString)")", de: "IPA röntgen\(url == nil ? "" : ": \(url!.absoluteString)")", ckb: "پشکنینی IPA\(url == nil ? "" : ": \(url!.absoluteString)")", kmr: "IPA kontrol bike\(url == nil ? "" : ": \(url!.absoluteString)")")
        case .install(let url):
            return tr5("Install an IPA from a link (needs your approval)", "تثبيت IPA من رابط (بموافقتك)", de: "IPA von Link installieren (mit deiner Freigabe)", ckb: "دامەزراندنی IPA لە بەستەر (بە پەسەندکردنت)", kmr: "IPA ji girêdanê saz bike (bi pejirandina te)")
        case .auditLog:
            return tr5("Open the audit log", "فتح سجل التدقيق", de: "Audit-Protokoll öffnen", ckb: "کردنەوەی تۆماری وردبینی", kmr: "Tîmara auditê veke")
        case .schedule:
            return tr5("Open scheduled renewal", "فتح الجدولة", de: "Geplante Erneuerung öffnen", ckb: "کردنەوەی خشتەبەندی", kmr: "Nûkirina plansazkirî veke")
        case .morningReport:
            return tr5("Show the morning report", "عرض تقرير الصباح", de: "Morgenbericht anzeigen", ckb: "پیشاندانی ڕاپۆرتی بەیانی", kmr: "Rapora sibehê nîşan bide")
        case .crashDiagnose:
            return tr5("Diagnose container crash logs", "تشخيص سجلات انهيار الحاويات", de: "Container-Absturzprotokolle diagnostizieren", ckb: "دەستنیشانکردنی تۆماری داڕووخانی کۆنتەینەر", kmr: "Tîmarên qewimîna konteyneran teşhîs bike")
        case .unknown:
            return tr5("I did not understand the command. Try «renew all», «storage», «check» with a link, or «backups».",
                       "ما فهمت الأمر. جرّب «جدد كلشي»، «مساحة»، «افحص» مع رابط، أو «النسخ».",
                       de: "Befehl nicht verstanden. Versuche „Alles erneuern“, „Speicher“, „Prüfen“ mit Link oder „Sicherungen“.",
                       ckb: "فەرمانەکە تێنەگەیشتم. «هەموو نوێبکەرەوە»، «هەڵگرتن»، «پشکنین» لەگەڵ بەستەر، یان «پاشەکەوتەکان» تاقی بکەرەوە.",
                       kmr: "Ferman fam nakir. «Hemî nû bike», «embar», «kontrol» bi girêdanekê, an «kopî» biceribîne.")
        }
    }
}

// MARK: - Proactive suggestions + morning report

struct MirsaAISuggestion: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let detail: String
    let toolName: String
    let arguments: [String: String]
    let requiresApproval: Bool
}

enum MirsaAIProactive {
    /// Actionable cards only; nothing executes without owner approval.
    static func suggestions(expiring: [MirsaAIExpiryItem], now: Date) -> [MirsaAISuggestion] {
        expiring.sorted { $0.expiresAt < $1.expiresAt }.prefix(6).map { item in
            let hours = MirsaAIExpiryAlert.hoursLeft(item, now: now)
            let when: String
            if hours < 0 {
                when = tr5("expired", "خلّص", de: "abgelaufen", ckb: "بەسەرچووە", kmr: "qediyaye")
            } else if hours <= 24 {
                when = tr5("expires tomorrow", "بيخلص بكرا", de: "läuft morgen ab", ckb: "سبەینێ بەسەردەچێت", kmr: "sibê diqede")
            } else {
                when = tr5("expires within 48h", "بيخلص خلال 48 ساعة", de: "läuft in 48 Std. ab", ckb: "لە 48 کاتژمێردا بەسەردەچێت", kmr: "di 48 saetan de diqede")
            }
            let title = tr5("\(item.name) \(when), renew it?", "\(item.name) \(when)، بدك تجدّدو؟", de: "\(item.name) \(when), erneuern?", ckb: "\(item.name) \(when)، نوێی بکەیتەوە؟", kmr: "\(item.name) \(when), nû bike?")
            let target: String
            if item.kind == "app", let bundleID = item.bundleID, !bundleID.isEmpty { target = bundleID } else { target = "mirsa" }
            return MirsaAISuggestion(
                id: "expiry:\(item.id)",
                title: title,
                detail: tr5("Renewal always waits for your approval on the iPhone.", "التجديد دايماً ينتظر موافقتك على الآيفون.", de: "Erneuerung wartet immer auf deine Freigabe auf dem iPhone.", ckb: "نوێکردنەوە هەمیشە چاوەڕێی پەسەندکردنت لە ئایفۆن دەکات.", kmr: "Nûkirin her tim li benda pejirandina te li iPhone ye."),
                toolName: MirsaAITools.renewApps,
                arguments: ["target": target],
                requiresApproval: true
            )
        }
    }
}

enum MirsaAIMorningReport {
    static func report(expiring: [MirsaAIExpiryItem], audit: [MirsaMCPAuditRecord], now: Date, calendar: Calendar = .current) -> String {
        let dayAgo = now.addingTimeInterval(-24 * 3600)
        let recent = audit.filter { $0.timestamp >= dayAgo }
        let renewed = recent.filter { $0.tool == MirsaAITools.renewApps && $0.result == .succeeded }.count
        let failed = recent.filter { $0.result == .failed }
        var lines: [String] = []
        let stamp = DateFormatter.localizedString(from: now, dateStyle: .medium, timeStyle: .short)
        lines.append(tr5("Mirsa AI morning report — \(stamp)", "تقرير مرسى AI الصباحي — \(stamp)", de: "Mirsa AI Morgenbericht — \(stamp)", ckb: "ڕاپۆرتی بەیانیانی Mirsa AI — \(stamp)", kmr: "Rapora sibehê ya Mirsa AI — \(stamp)"))
        if expiring.isEmpty {
            lines.append(tr5("• Nothing expires within 48 hours.", "• ما في شي بيخلص خلال 48 ساعة.", de: "• Nichts läuft in 48 Stunden ab.", ckb: "• هیچ شتێک لە 48 کاتژمێردا بەسەرناچێت.", kmr: "• Tiştek di 48 saetan de naqede."))
        } else {
            let detail = expiring.prefix(4).map { "\($0.name) (\(MirsaAIExpiryAlert.hoursLeft($0, now: now))h)" }.joined(separator: ", ")
            lines.append(tr5("• Expiring within 48 hours: \(detail). Renewal waits for your approval.", "• بيخلص خلال 48 ساعة: \(detail). التجديد ينتظر موافقتك.", de: "• Läuft in 48 Stunden ab: \(detail). Erneuerung wartet auf deine Freigabe.", ckb: "• لە 48 کاتژمێردا بەسەردەچێت: \(detail). نوێکردنەوە چاوەڕێی پەسەندکردنت دەکات.", kmr: "• Di 48 saetan de diqede: \(detail). Nûkirin li benda pejirandina te ye."))
        }
        lines.append(tr5("• Renewed in the last 24 hours: \(renewed).", "• تجدّدت آخر 24 ساعة: \(renewed).", de: "• In den letzten 24 Stunden erneuert: \(renewed).", ckb: "• لە 24 کاتژمێری ڕابردوودا نوێکرایەوە: \(renewed).", kmr: "• Di 24 saetên borî de nû bûn: \(renewed)."))
        if failed.isEmpty {
            lines.append(tr5("• No failed operations in the last 24 hours.", "• ما في عمليات فشلت آخر 24 ساعة.", de: "• Keine fehlgeschlagenen Vorgänge in den letzten 24 Stunden.", ckb: "• هیچ کردارێکی شکستخوارد لە 24 کاتژمێری ڕابردوودا نییە.", kmr: "• Di 24 saetên borî de çu operasyonên têkçû tune."))
        } else {
            let tools = failed.prefix(4).map { $0.tool }.joined(separator: ", ")
            lines.append(tr5("• Failed operations in the last 24 hours: \(failed.count) (\(tools)).", "• عمليات فشلت آخر 24 ساعة: \(failed.count) (\(tools)).", de: "• Fehlgeschlagene Vorgänge in den letzten 24 Stunden: \(failed.count) (\(tools)).", ckb: "• کردارە شکستخواردەکانی 24 کاتژمێری ڕابردوو: \(failed.count) (\(tools)).", kmr: "• Operasyonên têkçû yên 24 saetên borî: \(failed.count) (\(tools))."))
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Scheduled renewal (default OFF)

enum MirsaAIScheduleFrequency: String, Codable, CaseIterable, Identifiable, Sendable {
    case daily
    case everyNDays
    case weekly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .daily:
            return tr5("Daily", "كل يوم", de: "Täglich", ckb: "ڕۆژانە", kmr: "Rojane")
        case .everyNDays:
            return tr5("Every N days", "كل N يوم", de: "Alle N Tage", ckb: "هەر N ڕۆژ", kmr: "Her N rojan")
        case .weekly:
            return tr5("Weekly (7 days)", "أسبوعي (7 أيام)", de: "Wöchentlich (7 Tage)", ckb: "هەفتانە (7 ڕۆژ)", kmr: "Hefteyî (7 roj)")
        }
    }
}

struct MirsaAIScheduleSettings: Codable, Equatable, Sendable {
    var enabled: Bool = false
    var frequency: MirsaAIScheduleFrequency = .weekly
    var intervalDays: Int = 7
    var quietStartHour: Int = 2
    var quietEndHour: Int = 5
    var wifiOnly: Bool = true
    var requiresOwnerApproval: Bool = true
    var lastRunAt: Date?
    var lastOutcome: String?

    var effectiveIntervalDays: Int {
        switch frequency {
        case .daily: return 1
        case .weekly: return 7
        case .everyNDays: return max(1, min(30, intervalDays))
        }
    }
}

struct MirsaAINetworkSnapshot: Equatable, Sendable {
    var isConnected: Bool
    var isWiFi: Bool
    var isExpensive: Bool
    var isConstrained: Bool

    static let unknown = MirsaAINetworkSnapshot(isConnected: false, isWiFi: false, isExpensive: false, isConstrained: false)
    static let wifi = MirsaAINetworkSnapshot(isConnected: true, isWiFi: true, isExpensive: false, isConstrained: false)
    static let cellular = MirsaAINetworkSnapshot(isConnected: true, isWiFi: false, isExpensive: true, isConstrained: false)
}

enum MirsaAIScheduleSkip: String, Equatable, Sendable {
    case disabled
    case notWifi = "not_wifi"
    case outsideWindow = "outside_window"
    case notDue = "not_due"

    var title: String {
        switch self {
        case .disabled:
            return tr5("skipped: disabled or kill switch is on", "متخطّى: موقّف أو قاطع الطوارئ شغّال", de: "übersprungen: deaktiviert oder Not-Aus aktiv", ckb: "تێپەڕێندرا: ناچالاک یان قۆتەعە شغڵە", kmr: "derbas: neçalak an qutkera lezgîn çalak")
        case .notWifi:
            return tr5("skipped: Wi-Fi only", "متخطّى: وايفاي بس", de: "übersprungen: nur WLAN", ckb: "تێپەڕێندرا: تەنها وایفای", kmr: "derbas: tenê Wi-Fi")
        case .outsideWindow:
            return tr5("skipped: outside the quiet window", "متخطّى: برّا الوقت الهادئ", de: "übersprungen: außerhalb des Ruhefensters", ckb: "تێپەڕێندرا: دەرەوەی کاتی هێمن", kmr: "derbas: li derveyî pencereya aram")
        case .notDue:
            return tr5("not due yet", "لسا مو وقته", de: "noch nicht fällig", ckb: "هێشتا کاتی نییە", kmr: "hê ne gav e")
        }
    }
}

enum MirsaAIScheduleVerdict: Equatable, Sendable {
    case idle
    case due
    case skip(MirsaAIScheduleSkip)
}

enum MirsaAISchedulePolicy {
    /// Allowed hours from startHour up to endHour; handles overnight wrap, e.g. 23 to 5.
    /// start == end means "no restricted window" (always allowed).
    static func isWithinQuietWindow(_ date: Date, startHour: Int, endHour: Int, calendar: Calendar = .current) -> Bool {
        let hour = calendar.component(.hour, from: date)
        let start = ((startHour % 24) + 24) % 24
        let end = ((endHour % 24) + 24) % 24
        if start == end { return true }
        if start < end { return hour >= start && hour < end }
        return hour >= start || hour < end
    }

    static func isDue(now: Date, lastRunAt: Date?, settings: MirsaAIScheduleSettings, calendar: Calendar = .current) -> Bool {
        guard let lastRunAt else { return true }
        guard let next = calendar.date(byAdding: .day, value: settings.effectiveIntervalDays, to: lastRunAt) else { return true }
        return now >= next
    }

    static func nextDueDate(after lastRunAt: Date?, settings: MirsaAIScheduleSettings, calendar: Calendar = .current) -> Date? {
        guard let lastRunAt else { return nil }
        return calendar.date(byAdding: .day, value: settings.effectiveIntervalDays, to: lastRunAt)
    }

    /// Wi-Fi only skips cellular, expensive (personal hotspot) and constrained networks, and offline.
    static func networkAllows(wifiOnly: Bool, _ snapshot: MirsaAINetworkSnapshot) -> Bool {
        guard snapshot.isConnected else { return false }
        guard wifiOnly else { return true }
        return snapshot.isWiFi && !snapshot.isExpensive && !snapshot.isConstrained
    }

    static func evaluate(settings: MirsaAIScheduleSettings, aiEnabled: Bool, now: Date,
                         network: MirsaAINetworkSnapshot, calendar: Calendar = .current) -> MirsaAIScheduleVerdict {
        guard settings.enabled else { return .idle }
        guard aiEnabled else { return .skip(.disabled) }
        guard isDue(now: now, lastRunAt: settings.lastRunAt, settings: settings, calendar: calendar) else { return .idle }
        guard isWithinQuietWindow(now, startHour: settings.quietStartHour, endHour: settings.quietEndHour, calendar: calendar) else { return .skip(.outsideWindow) }
        guard networkAllows(wifiOnly: settings.wifiOnly, network) else { return .skip(.notWifi) }
        return .due
    }
}

// MARK: - Storage buckets (pure)

enum MirsaAIStorageBuckets {
    /// Maps a top-level relative path inside a container data directory to its bucket.
    static func bucket(forRelativePath path: String) -> String {
        let parts = path.split(separator: "/").map(String.init)
        let first = parts.first ?? ""
        switch first {
        case "Documents": return "Documents"
        case "tmp": return "tmp"
        case "Library":
            return path.contains("Library/Caches") ? "Caches" : "Library"
        default: return "Other"
        }
    }

    static let cleanableBuckets: Set<String> = ["Caches", "tmp"]
}
