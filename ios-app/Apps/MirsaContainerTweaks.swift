import Foundation

/// Folder configuration is inert. Only the existing guest launcher loads code.
/// Each import is a package so private dependencies retain their relative paths.
enum MirsaContainerTweaks {
    struct Item: Identifiable, Equatable {
        let id: UUID
        let name: String
        let enabled: Bool
        let issue: String?
        init(id: UUID, name: String, enabled: Bool, issue: String? = nil) {
            self.id = id; self.name = name; self.enabled = enabled; self.issue = issue
        }
    }
    struct Metadata: Codable { let name: String }
    enum Failure: LocalizedError {
        case unsafePath, invalidPackage, tooMany
        var errorDescription: String? {
            switch self {
            case .unsafePath: return "The tweak folder contains an unsafe path. Nothing was changed."
            case .invalidPackage: return "The tweak package is incomplete. Import it again."
            case .tooMany: return "This folder supports at most 64 tweak packages."
            }
        }
    }
    static let entry = "Tweak.dylib"
    static func isEnabledName(_ name: String) -> Bool {
        name.hasSuffix(".dylib") && !name.hasPrefix(".")
    }
    /// Check lexical traversal without Foundation standardization: on Darwin that
    /// may rewrite /private/var to the symlink alias /var. Only that OS alias is
    /// mapped back; caller-controlled links remain forbidden at every component.
    static func validationPath(_ url: URL, darwinAliases: Bool) throws -> String {
        let path = url.path
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost",
              path.hasPrefix("/"), !path.utf8.contains(0),
              !path.split(separator: "/", omittingEmptySubsequences: false)
                .contains(where: { $0 == "." || $0 == ".." }) else { throw Failure.unsafePath }
        if darwinAliases && (path == "/var" || path.hasPrefix("/var/")) {
            return "/private" + path
        }
        return path
    }
    static func validate(_ url: URL) throws {
        #if canImport(Darwin)
        let darwinAliases = true
        #else
        let darwinAliases = false
        #endif
        let path = try validationPath(url, darwinAliases: darwinAliases)
        var current = URL(fileURLWithPath: "/", isDirectory: true)
        for part in path.split(separator: "/") {
            current.appendPathComponent(String(part))
            do {
                let a = try FileManager.default.attributesOfItem(atPath: current.path)
                guard a[.type] as? FileAttributeType != .typeSymbolicLink else { throw Failure.unsafePath }
            } catch let e as CocoaError where e.code == .fileReadNoSuchFile { return }
        }
    }
    static func folder(_ root: URL, create: Bool) throws -> URL {
        try validate(root)
        if create { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
        try validate(root)
        return root
    }
    static func items(at root: URL) throws -> [Item] {
        try validate(root)
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        let urls = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        let packages = urls.filter { UUID(uuidString: $0.lastPathComponent) != nil }
        guard packages.count <= 512 else { throw Failure.tooMany }
        return packages.map { package in
            do {
            try validate(package)
            let info = package.appendingPathComponent("metadata.json")
            try validate(info)
            let size = (try FileManager.default.attributesOfItem(atPath: info.path)[.size] as? NSNumber)?.int64Value ?? Int64.max
            guard size <= 4096 else { throw Failure.invalidPackage }
            let data = try Data(contentsOf: info)
            guard data.count <= 4096 else { throw Failure.invalidPackage }
            let meta = try JSONDecoder().decode(Metadata.self, from: data)
            let code = package.appendingPathComponent("Frameworks").appendingPathComponent(entry)
            let off = code.appendingPathExtension("disabled")
            try validate(code); try validate(off)
            let onExists = FileManager.default.fileExists(atPath: code.path)
            let offExists = FileManager.default.fileExists(atPath: off.path)
            guard onExists != offExists else { throw Failure.invalidPackage }
            let chosen = onExists ? code : off
            guard try FileManager.default.attributesOfItem(atPath: chosen.path)[.type] as? FileAttributeType == .typeRegular else {
                throw Failure.invalidPackage
            }
            return Item(id: UUID(uuidString: package.lastPathComponent)!, name: meta.name, enabled: onExists)
            } catch {
                return Item(id: UUID(uuidString: package.lastPathComponent)!, name: "Damaged tweak package", enabled: false, issue: error.localizedDescription)
            }
        }.sorted { $0.id.uuidString < $1.id.uuidString }
    }
    static func setEnabled(_ enabled: Bool, item: Item, root: URL) throws {
        let latest = try items(at: root)
        guard let saved = latest.first(where: { $0.id == item.id }), saved.issue == nil else { throw Failure.invalidPackage }
        if saved.enabled == enabled { return }
        let code = root.appendingPathComponent(item.id.uuidString).appendingPathComponent("Frameworks").appendingPathComponent(entry)
        let off = code.appendingPathExtension("disabled")
        try FileManager.default.moveItem(at: enabled ? off : code, to: enabled ? code : off)
    }
    static func remove(_ item: Item, root: URL) throws {
        try validate(root)
        let package = root.appendingPathComponent(item.id.uuidString, isDirectory: true)
        try validate(package)
        guard FileManager.default.fileExists(atPath: package.path) else { throw Failure.invalidPackage }
        try FileManager.default.removeItem(at: package)
    }
    /// Publishes a fully prepared and signed package atomically, disabled by default.
    /// The caller owns the staging directory and must never pass the live guest.
    static func publish(frameworks: URL, name: String, root: URL) throws {
        let fm = FileManager.default
        _ = try folder(root, create: true)
        guard try items(at: root).count < 64 else { throw Failure.tooMany }
        try validate(frameworks)
        let binary = frameworks.appendingPathComponent(entry)
        let attrs = try fm.attributesOfItem(atPath: binary.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular else { throw Failure.invalidPackage }
        try validate(binary)
        guard let tree = fm.enumerator(at: frameworks, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey]) else {
            throw Failure.invalidPackage
        }
        var count = 0
        var bytes: Int64 = 0
        for case let child as URL in tree {
            count += 1
            guard count <= 512 else { throw Failure.invalidPackage }
            try validate(child)
            let a = try fm.attributesOfItem(atPath: child.path)
            let kind = a[.type] as? FileAttributeType
            guard kind == .typeRegular || kind == .typeDirectory else { throw Failure.unsafePath }
            if kind == .typeRegular { bytes += (a[.size] as? NSNumber)?.int64Value ?? 0 }
            guard bytes <= 256 * 1024 * 1024 else { throw Failure.invalidPackage }
        }
        let id = UUID().uuidString
        let pending = root.appendingPathComponent(".pending-" + id, isDirectory: true)
        try fm.createDirectory(at: pending, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: pending) }
        let copied = pending.appendingPathComponent("Frameworks", isDirectory: true)
        try fm.copyItem(at: frameworks, to: copied)
        let staged = copied.appendingPathComponent(entry)
        try fm.moveItem(at: staged, to: staged.appendingPathExtension("disabled"))
        let safeName = String(name.prefix(160))
        try JSONEncoder().encode(Metadata(name: safeName)).write(to: pending.appendingPathComponent("metadata.json"), options: .atomic)
        try fm.moveItem(at: pending, to: root.appendingPathComponent(id, isDirectory: true))
    }
}
