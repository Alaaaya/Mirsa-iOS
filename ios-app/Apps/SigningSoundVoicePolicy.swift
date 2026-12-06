import Foundation

/// Value-only policy so ordering, language isolation and stored choices can be fixture tested.
enum SigningSoundVoicePolicy {
    struct Voice: Identifiable, Equatable {
        let id: String
        let name: String
        let language: String
        /// Default = 0, enhanced = 1, premium = 2.
        let quality: Int
    }

    /// Installed voice names are OS metadata, not Mirsa/provider labels. Never infer
    /// a human name from an identifier. Unsafe metadata gets a localized iOS label.
    static func systemDisplayName(_ name: String, identifier: String, fallback: String) -> String {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let folded = value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        let allowed = CharacterSet.letters.union(.nonBaseCharacters).union(.decimalDigits)
            .union(CharacterSet(charactersIn: " '-’()"))
        guard !value.isEmpty, value.count <= 80,
              !folded.contains("kat"), value != identifier,
              value.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return fallback }
        return value
    }

    static func language(_ code: String) -> String {
        let parts = code.lowercased().replacingOccurrences(of: "_", with: "-").split(separator: "-")
        let base = parts.first.map(String.init) ?? ""
        switch base {
        case "ku":
            // Bare ku and Latin ku are Kurmanji. Never conflate Sorani with it.
            return parts.contains("arab") ? "ckb" : "kmr"
        case "kur", "kmr": return "kmr"
        case "ckb": return "ckb"
        case "ara": return "ar"
        case "eng": return "en"
        case "deu", "ger": return "de"
        default: return base
        }
    }

    static func voices(_ available: [Voice], language code: String) -> [Voice] {
        available.filter { language($0.language) == language(code) }.sorted {
            if $0.quality != $1.quality { return $0.quality > $1.quality }
            let left = $0.name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            let right = $1.name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            if left != right { return left < right }
            if $0.language != $1.language { return $0.language < $1.language }
            return $0.id < $1.id
        }
    }

    static func selected(_ available: [Voice], language code: String, remembered: String?) -> Voice? {
        let matching = voices(available, language: code)
        if let remembered, let voice = matching.first(where: { $0.id == remembered }) { return voice }
        return matching.first
    }

    static func preferenceKey(_ code: String) -> String { "Mirsa.SoundVoice." + language(code) }

    static func selected(_ available: [Voice], language code: String, defaults: UserDefaults) -> Voice? {
        selected(available, language: code, remembered: defaults.string(forKey: preferenceKey(code)))
    }

    static func remember(_ id: String, available: [Voice], language code: String, defaults: UserDefaults) {
        guard voices(available, language: code).contains(where: { $0.id == id }) else { return }
        defaults.set(id, forKey: preferenceKey(code))
    }

    /// Short, uncertain or mixed text stays in the UI language. Confident unsupported
    /// languages stay unsupported, rather than silently speaking another language.
    static func textLanguage(_ text: String, fallback: String, hypotheses: [String: Double]) -> String {
        guard text.unicodeScalars.filter({ CharacterSet.letters.contains($0) }).count >= 4 else { return language(fallback) }
        var combined: [String: Double] = [:]
        for (code, probability) in hypotheses { combined[language(code), default: 0] += probability }
        let ranked = combined.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
        guard let best = ranked.first, best.key != "und", best.value >= 0.8,
              best.value - (ranked.dropFirst().first?.value ?? 0) >= 0.2 else { return language(fallback) }
        return best.key
    }
}
