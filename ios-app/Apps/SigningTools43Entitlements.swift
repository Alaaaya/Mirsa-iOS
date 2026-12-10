import Foundation

/// Shared original-bundle choice for Apple ID and certificate installs from the app library.
/// Project attempts use their own immutable draft snapshot instead.
enum SigningEntitlementsPrefs {
    private static let key = "mirsa.signing.mergeEntitlements.bundles"
    static func isOn(_ bundleID: String, defaults: UserDefaults = .standard) -> Bool {
        (defaults.stringArray(forKey: key) ?? []).contains(bundleID)
    }
    static func set(_ on: Bool, bundleID: String, defaults: UserDefaults = .standard) {
        var bundles = Set(defaults.stringArray(forKey: key) ?? [])
        if on { bundles.insert(bundleID) } else { bundles.remove(bundleID) }
        defaults.set(bundles.sorted(), forKey: key)
    }
}

/// Requests only. Provisioning and the operating system remain authoritative.
struct SigningTools43EntitlementPresets: Codable, Equatable, Sendable {
    var debugger = false
    var increasedMemory = false
    var debuggingMemory = false
    var communicationNotifications = false

    var requestedKeys: [String] {
        var keys: [String] = []
        if debugger { keys.append("get-task-allow") }
        if increasedMemory { keys.append("com.apple.developer.kernel.increased-memory-limit") }
        if debuggingMemory { keys.append("com.apple.developer.kernel.increased-debugging-memory-limit") }
        if communicationNotifications { keys.append("com.apple.developer.usernotifications.communication") }
        return keys
    }

    /// Never edits the imported data. Turning a preset off restores its imported value.
    func merging(custom: Data?) throws -> Data? {
        guard !requestedKeys.isEmpty else { return custom }
        var values: [String: Any] = [:]
        if let custom {
            guard custom.count <= 65_536,
                  let parsed = try PropertyListSerialization.propertyList(from: custom, options: [], format: nil) as? [String: Any] else {
                throw PresetError.invalidCustomEntitlements
            }
            values = parsed
        }
        for key in requestedKeys { values[key] = true }
        let result = try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0)
        guard result.count <= 65_536 else { throw PresetError.invalidCustomEntitlements }
        return result
    }

    enum PresetError: LocalizedError {
        case invalidCustomEntitlements
        var errorDescription: String? {
            personalText("Cannot merge entitlement presets: custom entitlements must be a dictionary plist of at most 64 KB.",
                         "ما قدرت أدمج الصلاحيات. الملف المخصص لازم يكون قاموس plist وحجمه ما يتجاوز 64KB.")
        }
    }
}
