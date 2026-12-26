import Foundation
import LocalAuthentication

// MARK: - #8 Container Trash / Recycle Bin (7 days)

struct MirsaAITrashEntry: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var appID: String
    var appName: String
    var deletedAt: Date
    var expiresAt: Date
    /// Local backup file name kept on this device for a restore before expiry.
    var backupFileName: String?

    var idString: String { id.uuidString }
}

/// Soft-delete ledger: a deleted container moves here for 7 days and can be
/// restored before expiry; entries past expiry are purged together with their
/// local backup file. Only names and local file references are stored here.
@MainActor
final class MirsaAITrashStore: ObservableObject {
    static let shared = MirsaAITrashStore()
    static let key = "mirsa.ai.trash.v1"
    static let retentionDays = 7

    private let defaults: UserDefaults
    @Published private(set) var entries: [MirsaAITrashEntry] = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key),
           let decoded = try? JSONDecoder().decode([MirsaAITrashEntry].self, from: data) {
            entries = decoded
        }
    }

    nonisolated static func expiryDate(deletedAt: Date, calendar: Calendar = .current) -> Date {
        calendar.date(byAdding: .day, value: retentionDays, to: deletedAt) ?? deletedAt.addingTimeInterval(Double(retentionDays) * 86_400)
    }

    @discardableResult
    func softDelete(appID: String, appName: String, backupFileName: String?, now: Date = Date(), calendar: Calendar = .current) -> MirsaAITrashEntry {
        let entry = MirsaAITrashEntry(
            id: UUID(), appID: appID, appName: appName, deletedAt: now,
            expiresAt: Self.expiryDate(deletedAt: now, calendar: calendar), backupFileName: backupFileName
        )
        entries.removeAll { $0.appID == appID }
        entries.insert(entry, at: 0)
        persist()
        return entry
    }

    /// Restores (removes) a non-expired entry. Returns nil when missing or expired.
    @discardableResult
    func restore(id: UUID, now: Date = Date()) -> MirsaAITrashEntry? {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return nil }
        guard entries[index].expiresAt > now else { return nil }
        let entry = entries.remove(at: index)
        persist()
        return entry
    }

    /// Removes entries older than the 7-day window and returns them so the caller
    /// can delete their local backup files.
    @discardableResult
    func purgeExpired(now: Date = Date()) -> [MirsaAITrashEntry] {
        let expired = entries.filter { $0.expiresAt <= now }
        guard !expired.isEmpty else { return [] }
        entries.removeAll { $0.expiresAt <= now }
        persist()
        return expired
    }

    func activeEntries(now: Date = Date()) -> [MirsaAITrashEntry] {
        entries.filter { $0.expiresAt > now }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(entries) { defaults.set(data, forKey: Self.key) }
    }
}

// MARK: - #15 Source Update Watcher (alert only, never auto-installs)

struct MirsaAISourceWatchItem: Codable, Equatable, Sendable {
    var name: String
    var bundleID: String
    var installedVersion: String
    var availableVersion: String
    var sourceName: String

    var id: String { bundleID }
}

enum MirsaAISourceWatcher {
    /// Dotted numeric version comparison ("1.4.2" > "1.4.10"? no: numeric per part).
    static func isNewer(available: String, than installed: String) -> Bool {
        let a = parts(available)
        let b = parts(installed)
        guard !a.isEmpty, !b.isEmpty else { return false }
        let count = max(a.count, b.count)
        for index in 0..<count {
            let lhs = index < a.count ? a[index] : 0
            let rhs = index < b.count ? b[index] : 0
            if lhs != rhs { return lhs > rhs }
        }
        return false
    }

    private static func parts(_ version: String) -> [Int] {
        let digits = version.split(whereSeparator: { $0 == "." || $0 == "-" || $0 == " " })
        return digits.compactMap { Int($0.prefix(9)) }
    }

    /// Installed apps: (name, bundleID, version). Feed: (name, bundleID, version, sourceName).
    static func alerts(installed: [(name: String, bundleID: String, version: String)],
                       feed: [(name: String, bundleID: String, version: String, sourceName: String)]) -> [MirsaAISourceWatchItem] {
        var best: [String: (name: String, version: String, source: String)] = [:]
        for item in feed {
            guard let current = best[item.bundleID] else {
                best[item.bundleID] = (item.name, item.version, item.sourceName)
                continue
            }
            if isNewer(available: item.version, than: current.version) {
                best[item.bundleID] = (item.name, item.version, item.sourceName)
            }
        }
        return installed.compactMap { app -> MirsaAISourceWatchItem? in
            guard let candidate = best[app.bundleID], isNewer(available: candidate.version, than: app.version) else { return nil }
            return MirsaAISourceWatchItem(
                name: app.name.isEmpty ? candidate.name : app.name,
                bundleID: app.bundleID,
                installedVersion: app.version,
                availableVersion: candidate.version,
                sourceName: candidate.sourceName
            )
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func payload(_ items: [MirsaAISourceWatchItem], now: Date) -> [String: Any] {
        [
            "autoInstall": false,
            "generatedAt": MirsaAIJSON.iso(now),
            "items": items.map { item -> [String: Any] in
                ["name": item.name, "bundleID": item.bundleID, "installedVersion": item.installedVersion,
                 "availableVersion": item.availableVersion, "source": item.sourceName]
            },
        ]
    }

    static func summary(_ items: [MirsaAISourceWatchItem]) -> String {
        let names = items.prefix(3).map { "\($0.name) \($0.installedVersion)→\($0.availableVersion)" }.joined(separator: ", ")
        return "\(items.count) source update(s): \(names)"
    }
}

// MARK: - #17 Face ID / biometric lock for sensitive actions

protocol MirsaAIBiometricAuthenticator: AnyObject {
    func authenticate(reason: String) async -> Bool
}

/// Production: LocalAuthentication with biometrics only (deviceOwnerAuthenticationWithBiometrics).
final class MirsaAILocalAuthBiometric: MirsaAIBiometricAuthenticator {
    func authenticate(reason: String) async -> Bool {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else { return false }
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason) { success, _ in
                continuation.resume(returning: success)
            }
        }
    }
}

/// Sensitive tools that always require biometric confirmation in addition to approval.
enum MirsaAIBiometricPolicy {
    static let sensitiveTools: Set<String> = [
        MirsaAITools.installIPA, MirsaAITools.deleteContainer, MirsaAITools.restoreBackup,
        MirsaAITools.cleanupCaches, MirsaAITools.transferContainer,
    ]
    static func requiresBiometric(tool: String) -> Bool { sensitiveTools.contains(tool) }
}

// MARK: - #20 Export / Import Mirsa AI settings JSON (secrets never exported)

enum MirsaAISettingsTransferError: Error, Equatable, LocalizedError {
    case invalidJSON, unsupportedSchema, containsSecretMaterial

    var errorDescription: String? {
        switch self {
        case .invalidJSON:
            return tr5("This is not a valid Mirsa AI settings file.", "هاد مو ملف إعدادات مرسى AI صحيح.", de: "Das ist keine gültige Mirsa AI Einstellungsdatei.", ckb: "ئەمە فایلی ڕێکخستنی Mirsa AI ی دروست نییە.", kmr: "Ev pelê mîhengên Mirsa AI yê derbasdar nîne.")
        case .unsupportedSchema:
            return tr5("Unsupported settings file version.", "إصدار ملف الإعدادات غير مدعوم.", de: "Nicht unterstützte Version der Einstellungsdatei.", ckb: "وەشانی فایلی ڕێکخستن پشتگیرینەکراوە.", kmr: "Guhertoya pelê mîhengan nayê piştgirîkirin.")
        case .containsSecretMaterial:
            return tr5("This file looks like it contains secrets. Mirsa AI never exports tokens or certificates.", "هالملف شكله فيه أسرار. مرسى AI ما بتصدّر توكنات أو شهادات أبداً.", de: "Diese Datei scheint Geheimnisse zu enthalten. Mirsa AI exportiert nie Token oder Zertifikate.", ckb: "وایە ئەم فایلە نهێنی تێدایە. Mirsa AI هەرگیز تۆکن یان بڕوانامە هەناردە ناکات.", kmr: "Xuya ye ev pel nehniyan dihewîne. Mirsa AI qet token an sertîfîka hinarde nake.")
        }
    }
}

/// Whitelisted, non-secret settings only: preferences, schedule, watchlist and room name.
/// Keychain tokens, member secrets, certificates, .p12 files and container data are
/// never part of this struct, and imports are rejected if secret material is present.
struct MirsaAISettingsExport: Codable, Equatable, Sendable {
    var schema: Int = 1
    var exportedAt: Date
    var preferences: MirsaAIPreferences
    var schedule: MirsaAIScheduleSettings
    var sourceWatchlist: [String] = []
    var expiryAlertHours: Int = 48
    var liwanRoomID: String = ""
}

enum MirsaAISettingsTransfer {
    static let schema = 1
    static let forbiddenMarkers = ["mmcp_", "\"token\"", "\"tokens\"", "\"secret\"", "\"secrets\"", "\"password\"",
                                   "\"p12\"", "\"certificate\"", "begin certificate", "begin private key", "mobileprovision",
                                   "\"privatekey\"", "\"keychain\""]

    static func containsSecretMaterial(_ text: String) -> Bool {
        let lower = text.lowercased()
        return forbiddenMarkers.contains(where: { lower.contains($0) })
    }

    static func export(preferences: MirsaAIPreferences, schedule: MirsaAIScheduleSettings,
                       liwanRoomID: String, watchlist: [String] = [], now: Date = Date()) -> Data? {
        var prefs = preferences
        prefs.autoBackupBeforeChanges = true
        prefs.alwaysAskApproval = true
        let payload = MirsaAISettingsExport(
            schema: schema, exportedAt: now, preferences: prefs, schedule: schedule,
            sourceWatchlist: Array(watchlist.prefix(120)), expiryAlertHours: 48, liwanRoomID: liwanRoomID
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(payload), let text = String(data: data, encoding: .utf8) else { return nil }
        guard !containsSecretMaterial(text) else { return nil }
        return data
    }

    static func importData(_ data: Data) -> Result<MirsaAISettingsExport, MirsaAISettingsTransferError> {
        guard data.count <= 64 * 1024, let text = String(data: data, encoding: .utf8) else { return .failure(.invalidJSON) }
        if containsSecretMaterial(text) { return .failure(.containsSecretMaterial) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let payload = try? decoder.decode(MirsaAISettingsExport.self, from: data) else { return .failure(.invalidJSON) }
        guard payload.schema == schema else { return .failure(.unsupportedSchema) }
        var clean = payload
        clean.preferences.autoBackupBeforeChanges = true
        clean.preferences.alwaysAskApproval = true
        clean.schedule.intervalDays = max(1, min(30, clean.schedule.intervalDays))
        clean.schedule.quietStartHour = ((clean.schedule.quietStartHour % 24) + 24) % 24
        clean.schedule.quietEndHour = ((clean.schedule.quietEndHour % 24) + 24) % 24
        return .success(clean)
    }
}
