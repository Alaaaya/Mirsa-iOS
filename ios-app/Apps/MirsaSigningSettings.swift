import Foundation

/// Patch #66 — global signing settings, stored in UserDefaults so both the
/// views (@AppStorage on the same keys) and the signer read one source.
/// Defaults: fast compression, no auto-install, no auto-delete, and the
/// "[name]_[version]-Mirsa" filename template.
enum MirsaCompressionLevel: String, CaseIterable, Codable {
    case fast
    case standard
    case maximum

    var title: String {
        switch self {
        case .fast: return tr("Fast", "سريع")
        case .standard: return tr("Standard", "قياسي")
        case .maximum: return tr("Maximum", "الحد الأقصى")
        }
    }

    var subtitle: String {
        switch self {
        case .fast: return tr("No compression, faster export, larger file", "بدون ضغط، تصدير أسرع وملف أكبر")
        case .standard: return tr("Balanced size and speed", "توازن بين الحجم والسرعة")
        case .maximum: return tr("Best compression, slowest pack", "أفضل ضغط، أبطأ تعبئة")
        }
    }

    /// STORE / standard deflate / maximum deflate for the existing ZIP writer.
    /// The Swift BundleZip has no level API, so fast stores everything there.
    var rustLevel: Int64 {
        switch self {
        case .fast: return 0
        case .standard: return 6
        case .maximum: return 9
        }
    }
}

enum MirsaSigningSettings {
    static let compressionLevelKey = "mirsa.signing.compressionLevel"
    static let installAfterSigningKey = "mirsa.signing.installAfterSigning"
    static let deleteAfterInstallKey = "mirsa.signing.deleteAfterInstall"
    static let filenameTemplateKey = "mirsa.signing.filenameTemplate"
    static let defaultFilenameTemplate = "[name]_[version]-Mirsa"

    static var compressionLevel: MirsaCompressionLevel {
        get {
            MirsaCompressionLevel(rawValue: UserDefaults.standard.string(forKey: compressionLevelKey) ?? "") ?? .fast
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: compressionLevelKey) }
    }

    static var installAfterSigning: Bool {
        get { UserDefaults.standard.bool(forKey: installAfterSigningKey) }
        set { UserDefaults.standard.set(newValue, forKey: installAfterSigningKey) }
    }

    static var deleteAfterInstall: Bool {
        get { UserDefaults.standard.bool(forKey: deleteAfterInstallKey) }
        set { UserDefaults.standard.set(newValue, forKey: deleteAfterInstallKey) }
    }

    static var filenameTemplate: String {
        get {
            let saved = UserDefaults.standard.string(forKey: filenameTemplateKey) ?? ""
            return saved.isEmpty ? defaultFilenameTemplate : saved
        }
        set { UserDefaults.standard.set(newValue, forKey: filenameTemplateKey) }
    }

    /// Expands a filename template. Variables (all optional in the text):
    /// [name] [displayName] [bundleId] [version] [timestamp]
    /// {yyyyMMdd} {HHmm} (current date/time). The result is sanitised for
    /// use as a file name (no / \ : or control characters, max 120 chars);
    /// an empty result falls back to the default template expansion.
    static func expandFilename(template: String, name: String, displayName: String,
                               bundleID: String, version: String, date: Date = Date()) -> String {
        let clean = { (value: String) -> String in
            value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let name = clean(name)
        let displayName = clean(displayName).isEmpty ? name : clean(displayName)
        let bundleID = clean(bundleID)
        let version = clean(version)
        let day = Self.dayFormatter.string(from: date)
        let time = Self.timeFormatter.string(from: date)
        var out = template
        out = out.replacingOccurrences(of: "[name]", with: name)
        out = out.replacingOccurrences(of: "[displayName]", with: displayName)
        out = out.replacingOccurrences(of: "[bundleId]", with: bundleID)
        out = out.replacingOccurrences(of: "[bundleID]", with: bundleID)
        out = out.replacingOccurrences(of: "[version]", with: version)
        out = out.replacingOccurrences(of: "[timestamp]", with: String(Int(date.timeIntervalSince1970)))
        out = out.replacingOccurrences(of: "{yyyyMMdd}", with: day)
        out = out.replacingOccurrences(of: "{HHmm}", with: time)
        // Sanitise for a file name: no path separators, no colon, no
        // control characters; keep the name readable and bounded.
        let bad = CharacterSet(charactersIn: "/\\:").union(.controlCharacters)
        out = out.unicodeScalars.map { bad.contains($0) ? "-" : String($0) }.joined()
        out = out.trimmingCharacters(in: .whitespacesAndNewlines)
        while out.hasPrefix("-") { out.removeFirst() }
        while out.hasSuffix("-") { out.removeLast() }
        if out.count > 120 { out = String(out.prefix(120)) }
        if out.isEmpty {
            // The template produced nothing usable (e.g. only unknown
            // variables): fall back to the default template.
            return expandFilename(template: defaultFilenameTemplate, name: name, displayName: displayName,
                                  bundleID: bundleID, version: version, date: date)
        }
        return out
    }

    /// Sample values for the live preview in the settings sheet.
    static func previewFilename(template: String) -> String {
        expandFilename(template: template, name: "ExampleApp", displayName: "Example App",
                       bundleID: "com.example.app", version: "1.0")
    }

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd"
        return f
    }()

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HHmm"
        return f
    }()
}
