import Foundation

/// Advisory metadata checks only. Does not detect malware or promise runtime compatibility.
enum SigningTools43Preflight {
    struct Finding: Equatable, Sendable {
        var path: String
        var reason: String
    }
    struct Report: Sendable {
        var findings: [Finding] = []
        var inspected = 0
        var incomplete = false

        var needsReview: Bool { incomplete || !findings.isEmpty }
        var summary: String {
            var lines = findings.prefix(30).map { $0.path + ": " + $0.reason }
            if findings.count > 30 { lines.append(personalText("More findings omitted from this preview.", "في نتائج إضافية مو ظاهرة بهالمعاينة.")) }
            if incomplete { lines.append(personalText("Some files could not be inspected. This scan is incomplete.", "في ملفات ما قدرت أفحصها. الفحص مو كامل.")) }
            lines.append(personalText("Limited metadata advisory only, not a safety certificate. Signing does not decrypt files or repair these traits.", "فحص محدود للبيانات فقط، مو شهادة أمان. التوقيع ما بيفك تشفير الملفات ولا بيصلّح هالمشاكل."))
            return lines.joined(separator: "\n")
        }
    }

    static func assess(_ slices: [MachOSliceReport], path: String) -> [Finding] {
        var reasons: [String] = []
        if slices.contains(where: { $0.encrypted }) {
            reasons.append(personalText("Encrypted executable slice. Re-signing does not decrypt it.", "شريحة تنفيذية مشفّرة. إعادة التوقيع ما بتفك تشفيرها."))
        }
        if slices.contains(where: { $0.platform == "iOS Simulator" || $0.platform == "Mac Catalyst" || $0.platform == "macOS" }) {
            reasons.append(personalText("Contains a simulator or desktop slice, not an iPhone device slice.", "في شريحة للمحاكي أو الكمبيوتر، مو لجهاز iPhone."))
        }
        if !slices.contains(where: { $0.arch == "arm64" || $0.arch == "arm64 (v8)" || $0.arch == "arm64e" }) {
            reasons.append(personalText("No supported iPhone 64-bit device architecture was found.", "ما لقيت معمارية جهاز iPhone ‏64 بت معروفة."))
        }
        return reasons.map { Finding(path: path, reason: $0) }
    }

    /// Operates on the same native extraction pipeline as signing, in a disposable copy.
    static func scan(ipa: URL) throws -> Report {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sign-preflight-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try IPAEditorService.run("extract", input: ipa, output: root)
        return try scanBundle(try IPAEditorService.app(in: root))
    }

    static func scanBundle(_ root: URL) throws -> Report {
        let fm = FileManager.default
        let rootValues = try root.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard rootValues.isDirectory == true, rootValues.isSymbolicLink != true else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        let canonical = root.resolvingSymlinksInPath().standardizedFileURL
        var report = Report()
        guard let entries = fm.enumerator(at: canonical, includingPropertiesForKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey],
                                          errorHandler: { _, _ in report.incomplete = true; return true }) else {
            report.incomplete = true
            return report
        }
        var count = 0
        for case let file as URL in entries {
            count += 1
            if count > 20_000 { report.incomplete = true; break }
            let values: URLResourceValues
            do { values = try file.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey]) }
            catch { report.incomplete = true; entries.skipDescendants(); continue }
            // Never follow or open links, including symlinked frameworks.
            if values.isSymbolicLink == true { report.incomplete = true; entries.skipDescendants(); continue }
            guard values.isRegularFile == true else { continue }
            guard file.resolvingSymlinksInPath().path.hasPrefix(canonical.path + "/") else {
                report.incomplete = true; continue
            }
            let path = String(file.path.dropFirst(canonical.path.count + 1))
            do {
                let handle = try FileHandle(forReadingFrom: file)
                let magic: Data
                do { magic = try handle.read(upToCount: 4) ?? Data(); try handle.close() }
                catch { try? handle.close(); throw error }
                guard isMachO(magic) else { continue }
                if report.inspected >= 4096 { report.incomplete = true; break }
                let slices = try MachOViewer.report(for: file)
                report.inspected += 1
                report.findings += assess(slices, path: path)
            } catch { report.incomplete = true }
        }
        // A package with no recognized executable is not a clean scan.
        if report.inspected == 0 { report.incomplete = true }
        return report
    }

    static func isMachO(_ bytes: Data) -> Bool {
        let b = Array(bytes)
        return [[0xcf, 0xfa, 0xed, 0xfe], [0xce, 0xfa, 0xed, 0xfe],
                [0xfe, 0xed, 0xfa, 0xcf], [0xfe, 0xed, 0xfa, 0xce],
                [0xca, 0xfe, 0xba, 0xbe], [0xbe, 0xba, 0xfe, 0xca],
                [0xca, 0xfe, 0xba, 0xbf], [0xbf, 0xba, 0xfe, 0xca]].contains(b.map(Int.init))
    }
}
