import Foundation

// MARK: - User-facing branding
//
// Every user-facing string (chat bubbles, summaries, notifications, alerts) speaks
// only as «مرسى AI» / «Mirsa AI». Internal member names, team, relay and MCP wording
// stay strictly inside the private Audit Log.

enum MirsaAIBranding {
    static let latinForbidden = ["muse", "kat", "dirgham", "relay", "mcp", "team"]
    static let arabicForbidden = ["ميوز", "كات", "درغام", "الفريق", "فريق"]

    static func containsForbidden(_ text: String) -> Bool {
        let lower = text.lowercased()
        for token in latinForbidden {
            let pattern = "\\b" + NSRegularExpression.escapedPattern(for: token) + "\\b"
            if let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
               re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil { return true }
            if lower.contains(token) && token.count <= 3 {
                // short tokens like "kat"/"mcp" only match as whole words above
            }
        }
        for token in arabicForbidden where text.contains(token) { return true }
        return false
    }

    static func sanitizeUserFacing(_ text: String) -> String {
        var out = text
        for token in latinForbidden {
            let pattern = "\\b" + NSRegularExpression.escapedPattern(for: token) + "\\b"
            if let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                out = re.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: "")
            }
        }
        for token in arabicForbidden {
            out = out.replacingOccurrences(of: token, with: "")
        }
        out = out.replacingOccurrences(of: "\\s{2,}", with: " ", options: .regularExpression)
        out = out.replacingOccurrences(of: " ,", with: ",")
        out = out.replacingOccurrences(of: " ،", with: "،")
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Muse coordinator (under the hood: relay member «ميوز»)

enum MirsaAIMuse {
    static let name = "ميوز"
}

struct MirsaAIMuseTask: Codable, Identifiable, Equatable, Sendable {
    var taskId: String
    var batchID: UUID
    var assigneeName: String
    var assigneeID: String?
    var tool: String?
    var instruction: String
    var status: String        // "pending" | "succeeded" | "failed"
    var summary: String
    var createdAt: Date
    var completedAt: Date?

    var id: String { taskId }
}

enum MirsaAIMusePlanner {
    static let preferredRenew = "درغام"
    static let preferredStorage = "كات"
    static let fallbackOrder = ["كات", "درغام"]

    /// Deterministic planner: parses an owner request (AR/EN) into subtasks and assigns
    /// each to a team relay member (prefers كات for storage/backups, درغام for renew/scan).
    static func plan(for text: String, members: [MirsaAIMember], now: Date = Date()) -> [MirsaAIMuseTask] {
        guard !members.isEmpty else { return [] }
        let n = MirsaAICommandRouter.normalize(text)
        let url = MirsaAICommandRouter.firstHTTPSURL(in: text)
        func hit(_ words: [String]) -> Bool { words.contains(where: { n.contains($0) }) }
        var specs: [(tool: String, instruction: String, preferred: String)] = []
        let allWords = ["كلشي", "كل شي", "الكل", "كلهم", "all", "everything"]
        let mirsaWords = ["مرسى", "مرسي", "mirsa"]

        if url != nil, hit(["ثبت", "ثب", "نزل", "install", "سطب"]) {
            specs.append((MirsaAITools.installIPA, "install IPA", preferredRenew))
        }
        if url != nil, hit(["افحص", "فحص", "xray", "x-ray", "قارن", "مقارنة", "compare", "diff"]) {
            specs.append((MirsaAITools.xrayIPA, "inspect IPA", preferredRenew))
        }
        if hit(["جدد", "جدّد", "renew", "refresh"]) {
            if hit(mirsaWords) && !hit(allWords) {
                specs.append((MirsaAITools.renewApps, "renew mirsa", preferredRenew))
            } else if let bundle = bundleIDToken(in: text) {
                specs.append((MirsaAITools.renewApps, "renew " + bundle, preferredRenew))
            } else {
                specs.append((MirsaAITools.renewApps, "renew all", preferredRenew))
            }
        }
        if hit(["مساحة", "تخزين", "storage", "space", "كاش", "cache"]) {
            specs.append((MirsaAITools.storageInspect, "storage breakdown", preferredStorage))
        }
        if hit(["نسخ", "نسخة", "نسخه", "backup", "backups", "استرجاع", "رجّع"]) && !hit(["جدد", "renew"]) {
            specs.append((MirsaAITools.backupContainer, "list backups", preferredStorage))
        }
        if hit(["انهار", "انهيار", "عطل", "crash", "اعطال", "أعطال"]) {
            specs.append((MirsaAITools.crashDiagnose, "diagnose crashes", preferredRenew))
        }
        if hit(["تقرير", "صباح", "morning", "report"]) {
            specs.append((MirsaAITools.listContainers, "morning report", preferredStorage))
        }
        if specs.isEmpty {
            switch MirsaAICommandRouter.route(text) {
            case .listContainers:
                specs.append((MirsaAITools.listContainers, "list containers", preferredStorage))
            case .auditLog:
                specs.append((MirsaAITools.listContainers, "audit summary", preferredStorage))
            default:
                return []
            }
        }
        var seen = Set<String>()
        var unique: [(tool: String, instruction: String, preferred: String)] = []
        for spec in specs where seen.insert(spec.tool + "|" + spec.instruction).inserted && unique.count < 4 {
            unique.append(spec)
        }
        let batch = UUID()
        return unique.map { spec in
            let member = pick(preferred: spec.preferred, from: members)
            let taskID = "task-" + String(UUID().uuidString.prefix(8)).lowercased()
            return MirsaAIMuseTask(
                taskId: taskID, batchID: batch,
                assigneeName: member?.name ?? "", assigneeID: member?.id.uuidString,
                tool: spec.tool, instruction: spec.instruction,
                status: "pending", summary: "", createdAt: now, completedAt: nil
            )
        }
    }

    static func bundleIDToken(in text: String) -> String? {
        for token in text.split(whereSeparator: { $0.isWhitespace }) {
            let cleaned = token.trimmingCharacters(in: CharacterSet(charactersIn: "،,.)(«»\"'"))
            let parts = cleaned.split(separator: ".")
            if parts.count >= 3, parts.allSatisfy({ part in
                !part.isEmpty && part.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
            }) {
                return cleaned
            }
        }
        return nil
    }

    static func pick(preferred: String, from members: [MirsaAIMember]) -> MirsaAIMember? {
        if let named = members.first(where: { $0.name == preferred || $0.name.contains(preferred) }) { return named }
        for name in fallbackOrder {
            if let member = members.first(where: { $0.name.contains(name) }) { return member }
        }
        return members.first
    }
}

enum MirsaAIMuseSummarizer {
    static func title(for tool: String?) -> String {
        guard let tool, let def = MirsaAITools.definition(tool) else {
            return tr5("Task", "مهمة", de: "Aufgabe", ckb: "ئەرک", kmr: "Erk")
        }
        return def.localizedTitle
    }

    /// User-facing plan notice. Never shows assignee or member names.
    static func planNotice(request: String, tasks: [MirsaAIMuseTask]) -> String {
        let titles = tasks.map { title(for: $0.tool) }.joined(separator: "، ")
        let raw = tr5(
            "Mirsa AI is working on your request: \(titles). Anything that changes your device asks for your approval on the iPhone first.",
            "مرسى AI عم تشتغل على طلبك: \(titles). أي شي يغيّر جهازك بيطلب موافقتك على الآيفون أول.",
            de: "Mirsa AI arbeitet an deiner Anfrage: \(titles). Alles, was dein Gerät ändert, fragt zuerst auf dem iPhone nach deiner Freigabe.",
            ckb: "Mirsa AI لەسەر داواکارییەکەت کار دەکات: \(titles). هەر شتێک ئامێرەکەت بگۆڕێت سەرەتا لە ئایفۆن پەسەندکردنت داوا دەکات.",
            kmr: "Mirsa AI li ser daxwaza te dixebite: \(titles). Her tiştê amûra te biguherîne pêşî li iPhone pejirandina te dixwaze."
        )
        return MirsaAIBranding.sanitizeUserFacing(raw)
    }

    /// Clean summary posted back into the مرسى AI chat stream.
    static func chatSummary(request: String, tasks: [MirsaAIMuseTask], now: Date) -> String {
        let done = tasks.filter { $0.status == "succeeded" }.count
        let failed = tasks.count - done
        let scope = String(request.prefix(60))
        let lines = tasks.map { task -> String in
            let mark = task.status == "succeeded" ? "✓" : "✗"
            let detail = task.summary.isEmpty
                ? tr5("done", "تم", de: "erledigt", ckb: "تەواو بوو", kmr: "qediya")
                : task.summary
            return "\(mark) \(title(for: task.tool)): \(detail)"
        }.joined(separator: "\n")
        let head = tr5(
            "Mirsa AI summary for «\(scope)»: \(done) done, \(failed) failed.",
            "ملخص مرسى AI لطلب «\(scope)»: \(done) نجح، \(failed) فشل.",
            de: "Mirsa AI Zusammenfassung für «\(scope)»: \(done) erledigt, \(failed) fehlgeschlagen.",
            ckb: "پوختەی Mirsa AI بۆ «\(scope)»: \(done) تەواو، \(failed) شکستخوارد.",
            kmr: "Kurteya Mirsa AI ji bo «\(scope)»: \(done) qediya, \(failed) têkçû."
        )
        return MirsaAIBranding.sanitizeUserFacing(head + "\n" + lines)
    }
}

/// Localized user-facing notices. Brand = مرسى AI only.
enum MirsaAIMuseText {
    static var unavailableNotice: String {
        tr5("Mirsa AI is not available right now. Continuing directly with your request.",
            "مرسى AI مش متاحة هلّق. عم نكمّل طلبك مباشرة.",
            de: "Mirsa AI ist gerade nicht verfügbar. Wir machen direkt mit deiner Anfrage weiter.",
            ckb: "Mirsa AI ئێستا بەردەست نییە. ڕاستەوخۆ بەردەوام دەبین لەسەر داواکارییەکەت.",
            kmr: "Mirsa AI niha berdest nîne. Em rasterast bi daxwaza te re berdewam dikin.")
    }

    static var timeoutNotice: String {
        tr5("Mirsa AI did not answer in time. Continuing directly with your request.",
            "مرسى AI ما ردّت بالوقت. عم نكمّل طلبك مباشرة.",
            de: "Mirsa AI hat nicht rechtzeitig geantwortet. Wir machen direkt mit deiner Anfrage weiter.",
            ckb: "Mirsa AI بە کاتی وەڵامی نەدایەوە. ڕاستەوخۆ بەردەوام دەبین لەسەر داواکارییەکەت.",
            kmr: "Mirsa AI bi demê bersiv neda. Em rasterast bi daxwaza te re berdewam dikin.")
    }

    static var crashSentNotice: String {
        tr5("The redacted crash log was sent after your approval.",
            "سجل الانهيار المنقّح انبعت بعد موافقتك.",
            de: "Das redigierte Absturzprotokoll wurde nach deiner Freigabe gesendet.",
            ckb: "تۆماری داڕووخانی پاککراوە دوای پەسەندکردنت نێردرا.",
            kmr: "Tîmara qewimînê ya paqijkirî piştî pejirandina te hat şandin.")
    }
}

// MARK: - Two-way Liwan room sync (over the same outbound TLS relay only)

enum MirsaAILiwan {
    struct InboundMessage: Equatable, Sendable {
        let id: String
        let roomID: String
        let sender: String
        let text: String
    }

    /// Strict redaction: emails, paths, tokens, passwords, URLs, UUIDs never cross.
    static func redact(_ text: String) -> String {
        var out = MirsaRedactor.redact(text)
        let extra: [(String, String)] = [
            ("mmcp_[A-Za-z0-9_-]{8,}", "<token>"),
            ("(?i)\\b(p12|mobileprovision|provisioning profile|password|passwd|secret|bearer|authorization|api[_-]?key|token)\\b\\s*[:=]?\\s*[^\\s,;]+", "<redacted>"),
            ("/private/var/[^\\s]+", "<path>"),
            ("/var/mobile/[^\\s]+", "<path>"),
            ("/Users/[^\\s]+", "<path>"),
            ("/(Library|Documents|Caches|tmp)/[^\\s]+", "<path>"),
            ("[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}", "<email>"),
        ]
        for (pattern, replacement) in extra {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                out = regex.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: replacement)
            }
        }
        return String(out.prefix(4000))
    }

    static func outboundPayload(messageID: String, roomID: String, text: String, now: Date) -> [String: Any] {
        [
            "id": messageID,
            "room": roomID,
            "text": redact(text),
            "sender": "mirsa-ai",
            "direction": "outbound",
            "at": MirsaAIJSON.iso(now),
        ]
    }

    static func parseInbound(_ payload: [String: Any]) -> InboundMessage? {
        guard let id = payload["id"] as? String, !id.isEmpty, id.count <= 128,
              let text = payload["text"] as? String, !text.isEmpty else { return nil }
        let room = (payload["room"] as? String) ?? (payload["roomId"] as? String) ?? ""
        let sender = (payload["sender"] as? String) ?? "Mirsa AI"
        return InboundMessage(id: id, roomID: String(room.prefix(120)), sender: String(sender.prefix(40)), text: String(text.prefix(2000)))
    }

    /// Chat line for an inbound Liwan message. Brand-only prefix; text is redacted.
    static func chatLineText(for message: InboundMessage) -> String {
        let safe = redact(message.text)
        let raw = tr5("Mirsa AI · \(safe)", "مرسى AI · \(safe)", de: "Mirsa AI · \(safe)", ckb: "Mirsa AI · \(safe)", kmr: "Mirsa AI · \(safe)")
        return MirsaAIBranding.sanitizeUserFacing(raw)
    }
}
