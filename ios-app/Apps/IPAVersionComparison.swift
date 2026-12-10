import Foundation

/// Read-only IPA comparison through the same bounded native extractor used by signing.
/// Entitlements describe the imported executable, never a promise of granted privileges.
enum IPAVersionComparison {
    struct Snapshot {
        let name: String
        let bundleID: String
        let version: String
        let bytes: Int64
        let minimumOS: String
        let entitlements: [String: String]?
        let frameworks: Set<String>
        let plugins: Set<String>
        let inventoryIncomplete: Bool
        let compatibility: AddonCompatibility.Report?
    }
    struct Change: Identifiable, Equatable {
        enum Kind { case added, removed, changed }
        let key: String
        let before: String?
        let after: String?
        var id: String { key }
        var kind: Kind { before == nil ? .added : after == nil ? .removed : .changed }
    }
    struct Result {
        let before: Snapshot
        let after: Snapshot
        var sizeDelta: Int64 { after.bytes - before.bytes }
        var sameApp: Bool { before.bundleID == after.bundleID }
        var entitlementChanges: [Change]? {
            guard let a = before.entitlements, let b = after.entitlements else { return nil }
            return changes(a, b)
        }
        var frameworkChanges: [Change] { changes(before.frameworks, after.frameworks) }
        var pluginChanges: [Change] { changes(before.plugins, after.plugins) }
    }
    private struct Entitlement: Decodable { let key: String; let value: String }
    private struct Signature: Decodable {
        let entitlements: [Entitlement]
        let entitlementsUnavailable: Bool?
    }
    static func changes(_ before: [String: String], _ after: [String: String]) -> [Change] {
        Set(before.keys).union(after.keys).sorted().compactMap { key in
            guard before[key] != after[key] else { return nil }
            return Change(key: key, before: before[key], after: after[key])
        }
    }
    static func changes(_ before: Set<String>, _ after: Set<String>) -> [Change] {
        changes(Dictionary(uniqueKeysWithValues: before.map { ($0, $0) }), Dictionary(uniqueKeysWithValues: after.map { ($0, $0) }))
    }
    static func inventories(_ paths: Set<String>) -> (frameworks: Set<String>, plugins: Set<String>) {
        var frameworks = Set<String>(), plugins = Set<String>()
        for path in paths {
            var prefix: [Substring] = []
            for part in path.split(separator: "/") {
                prefix.append(part)
                if part.hasSuffix(".framework") || part.hasSuffix(".dylib") { frameworks.insert(prefix.joined(separator: "/")) }
                if part.hasSuffix(".appex") { plugins.insert(prefix.joined(separator: "/")) }
            }
        }
        return (frameworks, plugins)
    }
    static func inspect(_ ipa: URL, addons: [URL], deviceOS: String?) throws -> Snapshot {
        try Task.checkCancellation()
        let fm = FileManager.default
        let values = try ipa.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size > 0, Int64(size) <= PersonalIPAURL.maximumBytes else { throw CocoaError(.fileReadCorruptFile) }
        let root = fm.temporaryDirectory.appendingPathComponent("ipa-compare-" + UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        try IPAEditorService.run("extract", input: ipa, output: root)
        try Task.checkCancellation()
        let app = try IPAEditorService.app(in: root)
        let info = try IPAEditorService.info(in: app)
        let inventory = try AddonCompatibility.binaries(in: app)
        let names = inventories(inventory.paths)
        let output = root.appendingPathComponent("comparison-signature.json")
        var entitlements: [String: String]?
        // Unknown is preserved, not presented as an empty/removed entitlement set.
        do {
            try IPAEditorService.run("incoming_preview", input: app, output: output)
            guard let bytes = try output.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes <= 2 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
            let signature = try JSONDecoder().decode(Signature.self, from: Data(contentsOf: output))
            if signature.entitlementsUnavailable != true {
                var parsed: [String: String] = [:]
                for item in signature.entitlements { parsed[item.key] = item.value }
                entitlements = parsed
            }
        } catch { entitlements = nil }
        try Task.checkCancellation()
        let compatibility = addons.isEmpty ? nil : try AddonCompatibility.scanBundle(app, addons: addons, deviceOS: deviceOS)
        let final = try ipa.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        guard final.fileSize == values.fileSize, final.contentModificationDate == values.contentModificationDate else { throw CocoaError(.fileReadUnknown) }
        let bundleID = info["CFBundleIdentifier"] as? String ?? "?"
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        return Snapshot(name: info["CFBundleDisplayName"] as? String ?? info["CFBundleName"] as? String ?? bundleID,
                        bundleID: bundleID, version: version + " (" + build + ")", bytes: Int64(size),
                        minimumOS: info["MinimumOSVersion"] as? String ?? "?", entitlements: entitlements,
                        frameworks: names.frameworks, plugins: names.plugins,
                        inventoryIncomplete: inventory.incomplete, compatibility: compatibility)
    }
    static func compare(_ before: URL, _ after: URL, addons: [URL], deviceOS: String?) throws -> Result {
        let a = try inspect(before, addons: addons, deviceOS: deviceOS)
        try Task.checkCancellation()
        let b = try inspect(after, addons: addons, deviceOS: deviceOS)
        return Result(before: a, after: b)
    }
}
