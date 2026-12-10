import Foundation

/// Only created at the source selection boundary. A local file is never attributed by bundle ID.
struct SourceAppProvenance: Codable, Hashable, Sendable {
    let sourceURL: String
    let bundleID: String
    let importedVersion: String
    let downloadURL: URL

    init?(sourceURL: String, bundleID: String, importedVersion: String, downloadURL: URL) {
        guard let source = URL(string: sourceURL),
              ["https", "http"].contains(source.scheme?.lowercased() ?? ""),
              source.host != nil, !bundleID.isEmpty, !importedVersion.isEmpty,
              downloadURL.scheme?.lowercased() == "https", downloadURL.host != nil else { return nil }
        self.sourceURL = sourceURL
        self.bundleID = bundleID
        self.importedVersion = importedVersion
        self.downloadURL = downloadURL
    }

    var key: String { sourceURL + "\n" + bundleID }
}

enum SourceLibraryUpdateError: LocalizedError {
    case identityMismatch, unavailable, busy, missingCertificate
    var errorDescription: String? {
        switch self {
        case .identityMismatch: return "هوية التحديث ما بتطابق التطبيق. ما انحذف أي تطبيق."
        case .unavailable: return "ما قدرت أثبت تحديث أحدث من نفس المصدر. حدّث القائمة وجرّب من جديد."
        case .busy: return "في عملية شغّالة. جرّب بعد ما تخلص."
        case .missingCertificate: return "شهادة التوقيع الأصلية مو متاحة. استورد نفس الشهادة لتحديث التطبيق."
        }
    }
}

struct SourceLibraryCandidate: Equatable, Sendable {
    let provenance: SourceAppProvenance
    let version: String
    let downloadURL: URL

    func validatesDownloaded(bundleID: String?, version: String?) -> Bool {
        guard bundleID == provenance.bundleID, let version else { return false }
        return SourceLibraryVersion.matches(version, self.version)
    }

    static func select(origin: SourceAppProvenance, currentVersion: String,
                       entries: [SourceLibraryCandidate]) -> SourceLibraryCandidate? {
        let matches = entries.filter {
            $0.provenance.sourceURL == origin.sourceURL && $0.provenance.bundleID == origin.bundleID
        }
        guard matches.count == 1, let latest = matches.first,
              SourceLibraryVersion.isNewer(latest.version, than: currentVersion) else { return nil }
        return latest
    }
}

enum SourceLibraryVersion {
    /// Numeric dotted versions with optional prerelease. Unknown labels fail closed, not lexicographic upgrades.
    private static func parse(_ value: String) -> ([String], String?)? {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let bare = text.hasPrefix("v") || text.hasPrefix("V") ? String(text.dropFirst()) : text
        let buildless = bare.split(separator: "+", maxSplits: 1, omittingEmptySubsequences: false)[0]
        let pieces = buildless.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        var core = pieces[0].split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard !core.isEmpty, core.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return nil }
        core = core.map { let s = $0.drop(while: { $0 == "0" }); return s.isEmpty ? "0" : String(s) }
        while core.count > 1 && core.last == "0" { core.removeLast() }
        if pieces.count == 2 && pieces[1].isEmpty { return nil }
        return (core, pieces.count == 2 ? String(pieces[1]) : nil)
    }

    static func matches(_ a: String, _ b: String) -> Bool {
        guard let lhs = parse(a), let rhs = parse(b) else { return a == b }
        return lhs.0 == rhs.0 && lhs.1 == rhs.1
    }

    static func isNewer(_ candidate: String, than installed: String) -> Bool {
        guard let (left, lp) = parse(candidate), let (right, rp) = parse(installed) else { return false }
        for i in 0..<max(left.count, right.count) {
            let a = i < left.count ? left[i] : "0", b = i < right.count ? right[i] : "0"
            if a.count != b.count { return a.count > b.count }
            if a != b { return a > b }
        }
        switch (lp, rp) {
        case (nil, .some): return true
        case (.some, nil), (nil, nil): return false
        case let (.some(a), .some(b)):
            return a.compare(b, options: [.numeric, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX")) == .orderedDescending
        }
    }
}
