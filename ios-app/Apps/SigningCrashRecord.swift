import Foundation

/// Durable "signing in progress" record (#26).
///
/// Written just before the heavy personal-sign step and cleared on every
/// normal exit (success or handled error) via `defer` in the signer. Only a
/// process death — jetsam/OOM while signing a huge app such as TikTok —
/// leaves it behind, because a killed process never runs the defer. A record
/// found on the next launch therefore means the previous signing died
/// mid-step, and says which step it died in.
///
/// Storage follows the StoreResumeStore pattern: one JSON file in
/// Application Support, atomic write (temp file + rename), excluded from
/// backup. No key, token, profile or UDID is ever written here.
struct SigningCrashRecord: Codable, Identifiable {
    var id: String
    var version: Int
    var operation: String
    var appName: String
    var bundleId: String
    /// Raw step code: "signing" | "packaging" | "installing".
    var step: String
    var startedAt: Date

    var displayStep: String {
        switch step {
        case "packaging": return MirsaTr.lit("Packaging")
        case "installing": return MirsaTr.lit("Installing")
        default: return MirsaTr.lit("Signing")
        }
    }
}

enum SigningCrashRecordStore {
    static var fileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MirsaSigningInProgress.json")
    }

    /// Write the record before the heavy step. Returns it for later updates.
    @discardableResult
    static func begin(operation: String, appName: String, bundleId: String, step: String) -> SigningCrashRecord {
        let record = SigningCrashRecord(id: UUID().uuidString, version: 1, operation: operation,
                                        appName: appName, bundleId: bundleId, step: step, startedAt: Date())
        save(record)
        return record
    }

    /// Move the record to the next step (signing -> packaging -> installing).
    static func update(_ record: SigningCrashRecord, step: String) {
        var next = record
        next.step = step
        save(next)
    }

    /// Normal exit (success or handled error): nothing crashed, drop it.
    static func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }

    /// Next launch: read the record left by a dead process and delete it so
    /// it is reported exactly once. Returns nil when there is none.
    static func consumeStale() -> SigningCrashRecord? {
        let url = fileURL
        defer { try? FileManager.default.removeItem(at: url) }
        guard let data = try? Data(contentsOf: url),
              let record = try? JSONDecoder().decode(SigningCrashRecord.self, from: data),
              record.version == 1 else { return nil }
        return record
    }

    /// Atomic write: temp file in the same directory, then rename over the
    /// previous record. A crash mid-write leaves either the old record or
    /// the new one, never a half-written file.
    private static func save(_ record: SigningCrashRecord) {
        guard let data = try? JSONEncoder().encode(record) else { return }
        let fm = FileManager.default
        let url = fileURL
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = url.appendingPathExtension("tmp")
        do {
            try data.write(to: tmp, options: [])
            if fm.fileExists(atPath: url.path) {
                _ = try fm.replaceItemAt(url, withItemAt: tmp)
            } else {
                try fm.moveItem(at: tmp, to: url)
            }
            try? fm.removeItem(at: tmp)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
            #if os(iOS)
            try? fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                  ofItemAtPath: url.path)
            #endif
        } catch {
            try? fm.removeItem(at: tmp)
        }
    }
}
