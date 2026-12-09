import Foundation

/// Prepares only the disposable self-install copy. Native paired Lookup remains
/// authoritative for installed identity, groups and selected-profile permission.
enum SelfInstallIdentity44 {
    enum Failure: Error { case metadata, changedInventory, invalidID, write }
    static func valid(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 200 &&
        value.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) ||
            (48...57).contains($0) || $0 == 46 || $0 == 45 }
    }
    static func inventory(_ root: URL) throws -> [String: String] {
        let fm = FileManager.default
        var result = [String: String]()
        func visit(_ url: URL, _ relative: String) throws {
            let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
            guard values.isSymbolicLink != true, values.isDirectory == true else { throw Failure.metadata }
            let ext = url.pathExtension
            if relative.isEmpty || ext == "app" || ext == "appex" {
                guard let info = NSDictionary(contentsOf: url.appendingPathComponent("Info.plist")),
                      let id = info["CFBundleIdentifier"] as? String, valid(id),
                      !result.values.contains(id) else { throw Failure.metadata }
                result[relative] = id
            }
            for child in try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) {
                let v = try child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                // Do not traverse symlinks, including disguised executable bundles.
                if v.isSymbolicLink == true {
                    if ["app", "appex"].contains(child.pathExtension) { throw Failure.metadata }
                    continue
                }
                if v.isDirectory == true && child.pathExtension != "framework" {
                    try visit(child, relative.isEmpty ? child.lastPathComponent : relative + "/" + child.lastPathComponent)
                }
            }
        }
        try visit(root, "")
        return result
    }
    static func prepare(copy: URL, running: URL, runningID: String?, setup: Bool, team: String?) throws {
        let incoming = try inventory(copy)
        guard let source = incoming[""] else { throw Failure.metadata }
        var mapping = [String: String]()
        if setup {
            guard let team, valid(team), !team.contains(".") else { throw Failure.invalidID }
            let target = "com.alaa.mirsa." + team
            for (path, id) in incoming {
                guard id == source || id.hasPrefix(source + ".") else { throw Failure.invalidID }
                mapping[path] = target + id.dropFirst(source.count)
            }
        } else {
            guard let runningID, valid(runningID) else { throw Failure.invalidID }
            let actual = try inventory(running)
            guard actual[""] == runningID, Set(actual.keys) == Set(incoming.keys) else {
                throw Failure.changedInventory
            }
            // Exact relative bundle locations only. Never guess extension IDs
            // from the main prefix. Missing/renamed bundles need explicit review.
            mapping = actual
        }
        let ids = Dictionary(uniqueKeysWithValues: incoming.map { ($0.value, mapping[$0.key]!) })
        func rewrite(_ dictionary: [String: Any]) -> [String: Any] {
            var result = dictionary
            for (key, value) in dictionary {
                if ["CFBundleIdentifier", "WKCompanionAppBundleIdentifier", "WKAppBundleIdentifier",
                    "NSExtensionContainingAppBundleIdentifier"].contains(key),
                   let id = value as? String, let actual = ids[id] {
                    result[key] = actual
                } else if let nested = value as? [String: Any] { result[key] = rewrite(nested) }
                else if let array = value as? [[String: Any]] { result[key] = array.map(rewrite) }
            }
            return result
        }
        for (path, id) in mapping {
            let url = (path.isEmpty ? copy : copy.appendingPathComponent(path)).appendingPathComponent("Info.plist")
            let data = try Data(contentsOf: url)
            guard let original = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
                throw Failure.metadata
            }
            var info = rewrite(original)
            info["CFBundleIdentifier"] = id
            let output = try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
            try output.write(to: url, options: .atomic)
        }
    }
}
