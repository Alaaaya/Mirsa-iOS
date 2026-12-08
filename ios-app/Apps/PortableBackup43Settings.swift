import Foundation

/// Exact non-secret preferences only. No dictionaryRepresentation, keychain or signing-vault traversal.
enum PortableBackup43Settings {
    static let stringKeys: Set<String> = ["mirsa.appLanguage", "mirsa.signing.compressionLevel", "mirsa.signing.filenameTemplate"]
    static let boolKeys: Set<String> = ["mirsa.signing.installAfterSigning", "mirsa.signing.deleteAfterInstall"]
    struct Snapshot: Codable { let version: Int; let strings: [String: String]; let bools: [String: Bool] }
    static func capture(_ defaults: UserDefaults = .standard) -> Snapshot {
        var strings: [String: String] = [:], bools: [String: Bool] = [:]
        for key in stringKeys { if let value = defaults.string(forKey: key) { strings[key] = value } }
        for key in boolKeys { if defaults.object(forKey: key) != nil { bools[key] = defaults.bool(forKey: key) } }
        return Snapshot(version: 1, strings: strings, bools: bools)
    }
    static func validate(_ snapshot: Snapshot) throws {
        guard snapshot.version == 1, Set(snapshot.strings.keys).isSubset(of: stringKeys),
              Set(snapshot.bools.keys).isSubset(of: boolKeys), snapshot.strings.values.allSatisfy({ $0.utf8.count <= 1024 }),
              snapshot.strings["mirsa.appLanguage"].map({ ["ar", "en", "de", "ckb", "kmr"].contains($0) }) ?? true,
              snapshot.strings["mirsa.signing.compressionLevel"].map({ ["fast", "standard", "maximum"].contains($0) }) ?? true else { throw PortableBackup43.Failure.invalid }
    }
    static func read(_ directory: URL) throws -> Snapshot {
        let input = try PortableBackup43.regularData(directory.appendingPathComponent("settings.json"), limit: 16384)
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: input)
        try validate(snapshot)
        return snapshot
    }
    static func write(to directory: URL, defaults: UserDefaults = .standard) throws {
        let snapshot = capture(defaults); try validate(snapshot)
        try JSONEncoder().encode(snapshot).write(to: directory.appendingPathComponent("settings.json"), options: .atomic)
    }
    /// Call only after a successful file transaction. Unselected and absent keys are never removed.
    static func apply(_ snapshot: Snapshot, defaults: UserDefaults = .standard) throws {
        try validate(snapshot)
        for (key, value) in snapshot.strings { defaults.set(value, forKey: key) }
        for (key, value) in snapshot.bools { defaults.set(value, forKey: key) }
    }
}
