import Foundation

/// Static advisory only. No dlopen, execution, signing, modification or network access.
enum AddonCompatibility {
    struct Report {
        var warnings: [String] = []
        var inspected = 0
        var incomplete = false
        var needsReview: Bool { incomplete || !warnings.isEmpty }
        var summary: String {
            var lines = Array(warnings.prefix(40))
            if warnings.count > 40 { lines.append(personalText("More warnings omitted.", "في تنبيهات إضافية مو ظاهرة.")) }
            if incomplete { lines.append(personalText("Some add-on checks are unavailable or exceeded inspection limits.", "بعض فحوص الإضافات غير متاحة أو تجاوزت حدود الفحص.")) }
            lines.append(personalText("Static compatibility advice, not a runtime or safety guarantee. Class symbols can be imports, not hooks.", "فحص توافق ثابت، مو ضمان تشغيل أو أمان. أسماء الكلاسات ممكن تكون مراجع فقط، مو دليل هوك."))
            return lines.joined(separator: "\n")
        }
    }
    struct Binary {
        let url: URL
        let path: String
        let slices: [MachOSliceReport]
    }
    struct Target {
        let slices: [MachOSliceReport]
        let minimumOS: String?
        let paths: Set<String>
        let classes: Set<String>?
        let incomplete: Bool
    }
    static func newer(_ version: String, than other: String) -> Bool {
        let left = version.split(separator: ".").compactMap { Int($0) }
        let right = other.split(separator: ".").compactMap { Int($0) }
        for index in 0..<max(left.count, right.count) {
            let a = index < left.count ? left[index] : 0
            let b = index < right.count ? right[index] : 0
            if a != b { return a > b }
        }
        return false
    }
    private static func device(_ slice: MachOSliceReport) -> Bool {
        ["arm64", "arm64 (v8)", "arm64e"].contains(slice.arch) && (slice.platform == nil || slice.platform == "iOS")
    }
    private static func arch(_ name: String) -> String { name == "arm64 (v8)" ? "arm64" : name }

    /// Reject links at every level, and bound enumeration before opening untrusted files.
    static func binaries(in root: URL, prefix: String = "") throws -> (items: [Binary], paths: Set<String>, incomplete: Bool) {
        let fm = FileManager.default
        let values = try root.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey])
        guard values.isSymbolicLink != true else { throw CocoaError(.fileReadNoPermission) }
        let canonical = root.resolvingSymlinksInPath().standardizedFileURL
        guard canonical.path == root.standardizedFileURL.path else { throw CocoaError(.fileReadNoPermission) }
        var files: [URL] = [], incomplete = false
        if values.isRegularFile == true { files = [root] }
        else if values.isDirectory == true {
            guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey, .isRegularFileKey], errorHandler: { _, _ in incomplete = true; return true }) else { throw CocoaError(.fileReadUnknown) }
            var count = 0
            for case let file as URL in enumerator {
                count += 1
                if count > 20_000 { incomplete = true; break }
                guard let v = try? file.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey]), v.isSymbolicLink != true else {
                    incomplete = true; enumerator.skipDescendants(); continue
                }
                if v.isRegularFile == true { files.append(file) }
            }
        } else { throw CocoaError(.fileReadUnknown) }
        var result: [Binary] = [], paths = Set<String>()
        for file in files {
            // Darwin enumerators may spell /var as /private/var. Compare
            // resolved components before deriving a relative path, never offsets
            // from differently spelled absolute paths.
            let resolved = file.resolvingSymlinksInPath().standardizedFileURL
            let base = canonical.pathComponents
            let parts = resolved.pathComponents
            guard parts.count >= base.count, Array(parts.prefix(base.count)) == base else {
                incomplete = true; continue
            }
            let relative = values.isRegularFile == true ? "" : parts.dropFirst(base.count).joined(separator: "/")
            let path = [prefix, relative].filter { !$0.isEmpty }.joined(separator: "/")
            paths.insert(path)
            do {
                let h = try FileHandle(forReadingFrom: file)
                let magic: Data
                do { magic = try h.read(upToCount: 4) ?? Data(); try h.close() }
                catch { try? h.close(); throw error }
                guard SigningTools43Preflight.isMachO(magic) else { continue }
                if result.count >= 512 { incomplete = true; break }
                result.append(Binary(url: file, path: path, slices: try MachOViewer.report(for: file)))
            } catch { incomplete = true }
        }
        return (result, paths, incomplete)
    }
    static func target(app: URL) throws -> Target {
        let info = try IPAEditorService.info(in: app)
        guard let executable = info["CFBundleExecutable"] as? String, !executable.isEmpty,
              executable != ".", executable != "..", !executable.contains("/"), !executable.contains("\\") else { throw CocoaError(.fileReadCorruptFile) }
        let inventory = try binaries(in: app)
        guard let main = inventory.items.first(where: { $0.path == executable }) else { throw CocoaError(.fileReadCorruptFile) }
        return Target(slices: main.slices, minimumOS: info["MinimumOSVersion"] as? String,
                      paths: Set(inventory.items.map(\.path)), classes: classSymbols(main.url), incomplete: inventory.incomplete)
    }
    /// Cheap bounded symbol hints, intentionally not a class dump or a hook detector.
    static func classSymbols(_ url: URL) -> Set<String>? {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 64 * 1024 * 1024,
              let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        guard let data = try? h.read(upToCount: 8 * 1024 * 1024) else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        guard let regex = try? NSRegularExpression(pattern: #"_OBJC_CLASS_\$_([A-Za-z_][A-Za-z0-9_]{0,199})"#) else { return nil }
        let ns = text as NSString
        var names = Set<String>()
        regex.enumerateMatches(in: text, range: NSRange(location: 0, length: ns.length)) { match, _, stop in
            if let match { names.insert(ns.substring(with: match.range(at: 1))) }
            if names.count >= 2000 { stop.pointee = true }
        }
        return names
    }
    private static func expanded(_ value: String, loader: String) -> String? {
        if value == "@loader_path" { return loader }
        if value.hasPrefix("@loader_path/") { return (loader.isEmpty ? "" : loader + "/") + value.dropFirst(13) }
        if value == "@executable_path" { return "" }
        if value.hasPrefix("@executable_path/") { return String(value.dropFirst(17)) }
        return nil
    }
    private static func normalized(_ path: String) -> String? {
        guard !path.hasPrefix("/") else { return nil }
        var parts: [Substring] = []
        for part in path.split(separator: "/") {
            if part == "." { continue }
            if part == ".." { guard !parts.isEmpty else { return nil }; parts.removeLast() }
            else { parts.append(part) }
        }
        return parts.joined(separator: "/")
    }
    static func assess(_ binaries: [Binary], target: Target, deviceOS: String? = nil) -> Report {
        var report = Report(incomplete: target.incomplete)
        let available = target.paths.union(binaries.map(\.path))
        let targetArches = Set(target.slices.filter(device).map { arch($0.arch) })
        for binary in binaries {
            report.inspected += 1
            func warn(_ en: String, _ ar: String) { report.warnings.append(binary.path + "\n" + personalText(en, ar)) }
            let compatible = binary.slices.filter { device($0) && targetArches.contains(arch($0.arch)) }
            if compatible.isEmpty { warn("No matching iPhone architecture in the target executable.", "ما في معمارية iPhone مطابقة لملف التطبيق التنفيذي.") }
            if binary.slices.contains(where: { $0.encrypted }) { warn("Contains encrypted code; signing does not decrypt it.", "في كود مشفّر، التوقيع ما بيفك تشفيره.") }
            if !binary.slices.contains(where: { $0.fileType == "Dynamic library" }) { warn("Not a dynamic library.", "الملف مو مكتبة ديناميكية.") }
            let loader = (binary.path as NSString).deletingLastPathComponent
            for slice in compatible {
                if let minimum = slice.minOS {
                    if let declared = target.minimumOS, newer(minimum, than: declared) { warn("Requires iOS \(minimum), above the app minimum \(declared).", "بتحتاج iOS \(minimum)، أعلى من حد التطبيق \(declared).") }
                    if let deviceOS, newer(minimum, than: deviceOS) { warn("Requires iOS \(minimum), above this device's \(deviceOS).", "بتحتاج iOS \(minimum)، أعلى من إصدار جهازك \(deviceOS).") }
                } else { report.incomplete = true }
                for library in slice.libraries where library.kind != "weak" && library.kind != "lazy" {
                    let name = library.name
                    if name.hasPrefix("/System/Library/") || name.hasPrefix("/usr/lib/") { continue }
                    var candidates: [String] = []
                    if name.hasPrefix("@rpath/") {
                        let suffix = String(name.dropFirst(7))
                        let own = slice.rpaths.compactMap { expanded($0, loader: loader) }
                        let main = target.slices.flatMap(\.rpaths).compactMap { expanded($0, loader: "") }
                        candidates = (own + main).map { $0.isEmpty ? suffix : $0 + "/" + suffix }
                    } else if let path = expanded(name, loader: loader) { candidates = [path] }
                    if !candidates.compactMap(normalized).contains(where: available.contains) {
                        warn("Dependency not resolved by static run paths: \(name)", "مكتبة مطلوبة ما انحلت بمسارات التحميل الثابتة، \(name)")
                    }
                }
            }
            if let own = classSymbols(binary.url), let targetClasses = target.classes {
                let unresolved = own.subtracting(targetClasses).sorted()
                if !unresolved.isEmpty {
                    warn("Class symbols not observed in the target executable (may be system/framework classes or add-on definitions, not proof of missing hooks): " + unresolved.prefix(8).joined(separator: ", "),
                         "أسماء كلاسات ما ظهرت بالملف التنفيذي للتطبيق (ممكن تكون كلاسات النظام أو مكتبات التطبيق أو تعريفات الإضافة، مو دليل على هوكات مفقودة)، " + unresolved.prefix(8).joined(separator: "، "))
                }
            }
        }
        var seen = Set<String>()
        report.warnings = report.warnings.filter { seen.insert($0).inserted }
        return report
    }
    static func scan(ipa: URL, addons: [URL], inspectExecutables: Bool, deviceOS: String?) throws -> String? {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("addon-preflight-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try IPAEditorService.run("extract", input: ipa, output: root)
        let app = try IPAEditorService.app(in: root)
        var reviews: [String] = []
        if !addons.isEmpty {
            let report = try scanBundle(app, addons: addons, deviceOS: deviceOS)
            if report.needsReview { reviews.append(report.summary) }
        }
        if inspectExecutables {
            let report = try SigningTools43Preflight.scanBundle(app)
            if report.needsReview { reviews.append(report.summary) }
        }
        return reviews.isEmpty ? nil : reviews.joined(separator: "\n\n")
    }
    static func scanBundle(_ app: URL, addons: [URL], deviceOS: String? = nil) throws -> Report {
        let context = try target(app: app)
        var binaries: [Binary] = [], incomplete = false
        for addon in addons.prefix(100) {
            do {
                let inventory = try self.binaries(in: addon, prefix: "Frameworks/" + addon.lastPathComponent)
                binaries += inventory.items
                incomplete = incomplete || inventory.incomplete || inventory.items.isEmpty
            } catch { incomplete = true }
        }
        var report = assess(binaries, target: context, deviceOS: deviceOS)
        report.incomplete = report.incomplete || incomplete || addons.count > 100
        return report
    }
}
