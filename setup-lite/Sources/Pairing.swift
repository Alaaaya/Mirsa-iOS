import Foundation

/// Pairing receipt only. The pairing file is delivered by the iSH installer; Setup never creates one.
enum Pairing {
    static var docs: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    static var filePath: String { docs.appendingPathComponent("aircard_pairing.plist").path }

    private static func valid(_ p: String) -> Bool {
        guard let a = try? FileManager.default.attributesOfItem(atPath: p),
              (a[.type] as? FileAttributeType) == .typeRegular,
              let n = a[.size] as? Int, n > 0, n <= 1 << 20,
              let d = FileManager.default.contents(atPath: p) else { return false }
        return (try? PropertyListSerialization.propertyList(from: d, format: nil)) != nil
    }

    /// aircard_pairing.plist, else legacy airlift_pairing.plist (copied to the canonical path).
    static var hasFile: Bool {
        if valid(filePath) { return true }
        let alt = docs.appendingPathComponent("airlift_pairing.plist").path
        guard valid(alt), let d = FileManager.default.contents(atPath: alt) else { return false }
        return (try? d.write(to: URL(fileURLWithPath: filePath), options: [.atomic, .completeFileProtection])) != nil
    }
}

enum SetupError: LocalizedError {
    case msg(String)
    var errorDescription: String? { if case .msg(let m) = self { return m }; return nil }
}
