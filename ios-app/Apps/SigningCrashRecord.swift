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
    /// Resident footprint (phys_footprint) in MiB at the last update, if
    /// readable (#38). Optional so records written before #38 still decode.
    var memoryMB: Int? = nil
    /// Bytes the system reported as available, in MiB, at the last update.
    var availableMB: Int? = nil

    var displayStep: String {
        switch step {
        case "packaging": return MirsaTr.lit("Packaging")
        case "installing": return MirsaTr.lit("Installing")
        default: return MirsaTr.lit("Signing")
        }
    }
}

/// Process memory readings for the crash record (#38).
enum SigningMemoryFootprint {
    /// Resident footprint (phys_footprint) in MiB, or nil when unreadable.
    static var residentMB: Int? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return Int(info.phys_footprint) / 1_048_576
    }
    /// Bytes the system reports as available, in MiB, or nil when unreadable.
    static var availableMB: Int? {
        let bytes = os_proc_available_memory()
        guard bytes > 0 else { return nil }
        return Int(bytes) / 1_048_576
    }
}

enum SigningCrashRecordStore {
    /// Serializes the sampler's memory refreshes against step updates so a
    /// concurrent read-modify-write can never resurrect an old step (#38).
    private static let ioLock = NSLock()

    static var fileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MirsaSigningInProgress.json")
    }

    /// Write the record before the heavy step. Returns it for later updates.
    @discardableResult
    static func begin(operation: String, appName: String, bundleId: String, step: String) -> SigningCrashRecord {
        var record = SigningCrashRecord(id: UUID().uuidString, version: 1, operation: operation,
                                        appName: appName, bundleId: bundleId, step: step, startedAt: Date())
        record.memoryMB = SigningMemoryFootprint.residentMB
        record.availableMB = SigningMemoryFootprint.availableMB
        ioLock.lock(); defer { ioLock.unlock() }
        saveLocked(record)
        return record
    }

    /// Move the record to the next step (signing -> packaging -> installing).
    /// Refreshes the memory reading at the same time.
    static func update(_ record: SigningCrashRecord, step: String) {
        var next = record
        next.step = step
        next.memoryMB = SigningMemoryFootprint.residentMB
        next.availableMB = SigningMemoryFootprint.availableMB
        ioLock.lock(); defer { ioLock.unlock() }
        saveLocked(next)
    }

    /// Refresh only the memory readings of the record on disk (sampler,
    /// #38). Keeps the step and every other field untouched; a no-op when
    /// there is no record, or when the file belongs to a newer operation.
    static func updateMemory(_ record: SigningCrashRecord) {
        ioLock.lock(); defer { ioLock.unlock() }
        guard var current = readLocked(), current.id == record.id else { return }
        current.memoryMB = SigningMemoryFootprint.residentMB
        current.availableMB = SigningMemoryFootprint.availableMB
        saveLocked(current)
    }

    /// Normal exit (success or handled error): nothing crashed, drop it.
    static func clear() {
        ioLock.lock(); defer { ioLock.unlock() }
        try? FileManager.default.removeItem(at: fileURL)
    }

    /// Next launch: read the record left by a dead process and delete it so
    /// it is reported exactly once. Returns nil when there is none.
    static func consumeStale() -> SigningCrashRecord? {
        ioLock.lock(); defer { ioLock.unlock() }
        let url = fileURL
        defer { try? FileManager.default.removeItem(at: url) }
        guard let record = readLocked(), record.version == 1 else { return nil }
        return record
    }

    /// Read the record on disk. Caller must hold ioLock.
    private static func readLocked() -> SigningCrashRecord? {
        guard let data = try? Data(contentsOf: fileURL),
              let record = try? JSONDecoder().decode(SigningCrashRecord.self, from: data) else { return nil }
        return record
    }

    /// Atomic write: temp file in the same directory, then rename over the
    /// previous record. A crash mid-write leaves either the old record or
    /// the new one, never a half-written file. Caller must hold ioLock.
    private static func saveLocked(_ record: SigningCrashRecord) {
        guard let data = try? JSONEncoder().encode(record) else { return }
        let fm = FileManager.default
        var url = fileURL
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
