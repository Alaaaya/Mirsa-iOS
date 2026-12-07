import Foundation

/// One canonical way to list and count a project directory. The count shown
/// on a folder row and the listing behind it both come from this scan of the
/// SAME root, so they cannot disagree. IO failures are thrown, never turned
/// into an empty result. Symbolic links are never followed; they are
/// reported in `skippedLinks` instead of silently vanishing.
enum ProjectDirectoryScan {
    struct Listing: Equatable {
        var entries: [URL]
        var skippedLinks: Int
    }

    static func list(_ directory: URL) throws -> Listing {
        let fm = FileManager.default
        let rootValues = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard rootValues.isDirectory == true, rootValues.isSymbolicLink != true else { throw CocoaError(.fileReadNoPermission) }
        let keys: [URLResourceKey] = [.isSymbolicLinkKey, .isDirectoryKey]
        let all = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
        var kept: [URL] = []
        var skipped = 0
        for url in all {
            let values = try url.resourceValues(forKeys: Set(keys))
            if values.isSymbolicLink == true { skipped += 1; continue }
            kept.append(url)
        }
        kept.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        return Listing(entries: kept, skippedLinks: skipped)
    }

    /// Recursive regular-file count with the same rules as `list`
    /// (hidden files skipped, links not followed). Throws on any unreadable
    /// directory so a failure is never reported as 0.
    static func recursiveFileCount(_ root: URL) throws -> Int {
        var count = 0
        var stack = [root]
        while let dir = stack.popLast() {
            let listing = try list(dir)
            for url in listing.entries {
                if try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true { stack.append(url) }
                else { count += 1 }
            }
        }
        return count
    }

    /// Direct child count (same rules), throwing on failure.
    static func childCount(_ directory: URL) throws -> Int { try list(directory).entries.count }
}

/// Number, size and file-name formatting for the project screens. Western
/// digits and a "." decimal everywhere (the app's convention), each value
/// wrapped in a left-to-right isolate so Arabic text around it can never
/// reorder "98.5 MB" or "2,300".
enum ProjectDisplayFormat {
    private static let lri = "\u{2066}", pdi = "\u{2069}"

    static func isolated(_ s: String) -> String { lri + s + pdi }

    static func decimal(_ n: Int) -> String {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.numberStyle = .decimal
        f.usesGroupingSeparator = true
        return f.string(from: NSNumber(value: n)) ?? "\(n)"
    }

    /// Decimal (SI) units like Files: 98.5 MB. Always Latin units so a value
    /// never splits into digits and a broken Arabic abbreviation.
    static func size(_ bytes: Int64) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = Double(max(0, bytes)), i = 0
        while value >= 1000, i < units.count - 1 { value /= 1000; i += 1 }
        let text: String
        if i == 0 { text = "\(Int(value)) B" }
        else {
            let f = NumberFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.numberStyle = .decimal
            f.minimumFractionDigits = 0
            f.maximumFractionDigits = value < 10 ? 2 : 1
            text = (f.string(from: NSNumber(value: value)) ?? "\(value)") + " " + units[i]
        }
        return isolated(text)
    }

    static func joined(_ parts: [String?]) -> String {
        parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// Verified display name only. Mirsa stores imports as <UUID>.ipa, so a
    /// stored UUID name is never shown and a name is never invented from the
    /// project name. `original` is the filename recorded at import, if any.
    static func cleanImportName(_ raw: String) -> String? {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name == (name as NSString).lastPathComponent,
              !name.contains("\\"), !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || (0x202A...0x202E).contains($0.value) || (0x2066...0x2069).contains($0.value) }),
              name.lowercased().hasSuffix(".ipa"),
              UUID(uuidString: (name as NSString).deletingPathExtension) == nil else { return nil }
        return name
    }

    static func displayFileName(stored: URL, original: String?) -> String? {
        if let original, let clean = cleanImportName(original) { return clean }
        let base = stored.deletingPathExtension().lastPathComponent
        if UUID(uuidString: base) == nil, !base.isEmpty { return stored.lastPathComponent }
        return nil
    }
}
