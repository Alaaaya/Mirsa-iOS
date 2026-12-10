import Foundation
import SwiftUI

// MARK: - App data backups
// Installed development-signed apps use paired HouseArrest VendContainer, not
// Mirsa's local managed folder. ZIPs are published only after complete transfers.
// Close the target app first. Neither AFC nor local ZIPs are live DB snapshots.
struct DataBackup: Identifiable, Hashable {
    var id: URL { url }
    let url: URL
    let date: Date
    let size: Int64
}

extension AppsStore {
    static let keepBackups = 5
    private static var dataTransferInFlight = false

    static var backupsRoot: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Backups", isDirectory: true)
    }
    static func backupDir(_ id: String) -> URL { backupsRoot.appendingPathComponent(id, isDirectory: true) }
    private static func validBackupID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 255 && id.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty }
            && id.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 46 || $0 == 45 }
    }
    private func backupFolder(_ app: ManagedApp) -> URL {
        let root = Self.backupDir(app.id)
        return app.location == .real ? root.appendingPathComponent("Installed", isDirectory: true) : root
    }
    func backups(for app: ManagedApp) -> [DataBackup] {
        guard Self.validBackupID(app.id) else { return [] }
        let keys: Set<URLResourceKey> = [.creationDateKey, .fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: backupFolder(app), includingPropertiesForKeys: Array(keys))) ?? []
        return files.compactMap { u in
            guard u.pathExtension == "zip", let v = try? u.resourceValues(forKeys: keys),
                  v.isRegularFile == true, v.isSymbolicLink != true else { return nil }
            return DataBackup(url: u, date: v.creationDate ?? .distantPast, size: Int64(v.fileSize ?? 0))
        }.sorted { $0.date > $1.date }
    }
    private func newBackupURL(_ app: ManagedApp, safety: Bool = false) throws -> URL {
        guard Self.validBackupID(app.id) else { throw SideloadError.message("Invalid app identifier") }
        let dir = backupFolder(app)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("\(safety ? "safety" : "backup")-\(UUID().uuidString).zip")
    }
    private func pruneDataBackups(_ app: ManagedApp, preserving: URL? = nil) {
        // Keep the newest safety snapshot even when newer manual copies exist.
        let list = backups(for: app)
        let safety = list.first { $0.url.lastPathComponent.hasPrefix("safety-") }?.url
        for old in list.dropFirst(Self.keepBackups) where old.url != preserving && old.url != safety {
            try? FileManager.default.removeItem(at: old.url)
        }
    }
    private func requireComplete(_ result: Any?) throws {
        guard let receipt = result as? [String: Any], receipt["complete"] as? Bool == true else {
            throw SideloadError.message(tr("The data transfer was not confirmed. Nothing was reported as backed up.", "نقل البيانات ما تأكد. ما اعتبرنا النسخة ناجحة."))
        }
    }
    private func createDataBackup(_ app: ManagedApp, safety: Bool = false) async throws -> URL {
        try Task.checkCancellation()
        let destination = try newBackupURL(app, safety: safety)
        if app.location == .real {
            guard let bundle = app.installedBundleID, Self.validBackupID(bundle) else {
                throw SideloadError.message(tr("Installed signing identity is unknown. Backup is unavailable.", "هوية التطبيق المثبت مو معروفة. النسخ غير متاح."))
            }
            let result = try await Task.detached {
                try SideloadService.devTool("app_data_backup", arg: bundle, outPath: destination.path)
            }.value
            try requireComplete(result)
        } else {
            let data = Self.dataDir(app.id)
            try Self.validateLocalTree(data)
            let partial = destination.deletingLastPathComponent().appendingPathComponent(".partial-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: partial) }
            try await Task.detached {
                var coordinatorError: NSError?
                var copyError: Error?
                var copied = false
                NSFileCoordinator().coordinate(readingItemAt: data, options: .forUploading, error: &coordinatorError) { zip in
                    do { try FileManager.default.copyItem(at: zip, to: partial); copied = true }
                    catch { copyError = error }
                }
                if let e = copyError { throw e }
                if let e = coordinatorError { throw e }
                guard copied else { throw SideloadError.message("Backup coordinator returned no archive") }
                try FileManager.default.moveItem(at: partial, to: destination)
            }.value
        }
        return destination
    }
    @discardableResult
    func backupData(_ app: ManagedApp, quiet: Bool = false) async -> URL? {
        guard !Self.dataTransferInFlight else {
            error = tr("Another data transfer is in progress.", "في نقل بيانات شغال هلّق."); return nil
        }
        Self.dataTransferInFlight = true
        let previousBusy = busy
        if !quiet { busy = tr("Backing up…", "عم ياخد نسخة…") }
        defer { Self.dataTransferInFlight = false; if !quiet { busy = previousBusy } }
        do {
            let result = try await createDataBackup(app)
            pruneDataBackups(app)
            return result
        } catch { self.error = error.localizedDescription; return nil }
    }
    /// Existing installed apps must have a confirmed real-container snapshot
    /// before re-sign/reinstall. Failure stops the install, never uninstalls.
    func prepareInstalledDataBackup(_ app: ManagedApp) async throws {
        guard app.location == .real else { return }
        guard !Self.dataTransferInFlight else { throw SideloadError.message("Another app data transfer is in progress") }
        Self.dataTransferInFlight = true
        defer { Self.dataTransferInFlight = false }
        _ = try await createDataBackup(app)
        try Task.checkCancellation()
        pruneDataBackups(app)
    }
    /// Nondeleting merge restore. Existing files absent from the ZIP remain.
    /// A verified safety snapshot is mandatory before the first modification.
    func restoreData(_ app: ManagedApp, from backup: DataBackup) async {
        guard !Self.dataTransferInFlight else { error = tr("Another data transfer is in progress.", "في نقل بيانات شغال هلّق."); return }
        guard backups(for: app).contains(where: { $0.url == backup.url }) else { error = tr("Backup is unavailable.", "النسخة مو متاحة."); return }
        Self.dataTransferInFlight = true
        let previousBusy = busy
        busy = tr("Restoring…", "عم يرجّع النسخة…")
        defer { Self.dataTransferInFlight = false; busy = previousBusy }
        do {
            if app.location == .real {
                guard let bundle = app.installedBundleID, Self.validBackupID(bundle) else { throw SideloadError.message("Installed signing identity is unknown") }
                let safety = try newBackupURL(app, safety: true)
                let request = try JSONSerialization.data(withJSONObject: ["bundle_id": bundle, "archive_path": backup.url.path])
                guard let arg = String(data: request, encoding: .utf8) else { throw SideloadError.message("Invalid restore request") }
                let result = try await Task.detached {
                    try SideloadService.devTool("app_data_restore", arg: arg, outPath: safety.path)
                }.value
                try requireComplete(result)
            } else {
                let fm = FileManager.default
                let tmp = fm.temporaryDirectory.appendingPathComponent("restore-\(UUID().uuidString)", isDirectory: true)
                try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
                defer { try? fm.removeItem(at: tmp) }
                let request = try JSONSerialization.data(withJSONObject: ["bundle_id": app.id, "archive_path": backup.url.path])
                guard let arg = String(data: request, encoding: .utf8) else { throw SideloadError.message("Invalid restore request") }
                let result = try await Task.detached {
                    try SideloadService.devTool("app_data_stage_local", arg: arg, outPath: tmp.path)
                }.value
                try requireComplete(result)
                _ = try await createDataBackup(app, safety: true)
                try Task.checkCancellation()
                try Self.mergeLocalData(from: tmp, into: Self.dataDir(app.id))
            }
            pruneDataBackups(app, preserving: backup.url)
        } catch {
            self.error = tr("Restore stopped. Keep the safety snapshot; some files may already have been restored. ", "وقف الاسترجاع. احتفظ بنسخة الأمان؛ ممكن بعض الملفات رجعت. ") + error.localizedDescription
        }
    }
    private static func localItems(_ root: URL) throws -> [URL] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        let rootInfo = try root.resourceValues(forKeys: Set(keys))
        guard rootInfo.isDirectory == true, rootInfo.isSymbolicLink != true else { throw SideloadError.message("Unsafe local data root") }
        var failure: Error?
        guard let scan = fm.enumerator(at: root, includingPropertiesForKeys: keys, errorHandler: { _, e in failure = e; return false }) else { throw SideloadError.message("Local data is unavailable") }
        var result: [URL] = []; var total: Int64 = 0
        for case let u as URL in scan {
            let v = try u.resourceValues(forKeys: Set(keys))
            guard v.isSymbolicLink != true, v.isDirectory == true || v.isRegularFile == true,
                  u.pathComponents.count <= root.pathComponents.count + 32, result.count < 20_000 else { throw SideloadError.message("Unsafe or oversized local data") }
            if v.isRegularFile == true {
                let attrs = try fm.attributesOfItem(atPath: u.path)
                guard (attrs[.referenceCount] as? NSNumber)?.intValue == 1 else { throw SideloadError.message("Linked local data is not supported") }
                let size = Int64(v.fileSize ?? 0); total += size
                guard size <= 256 * 1024 * 1024, total <= 2 * 1024 * 1024 * 1024 else { throw SideloadError.message("Local data exceeds backup limits") }
            }
            result.append(u)
        }
        if let failure { throw failure }
        return result
    }
    private static func validateLocalTree(_ root: URL) throws { _ = try localItems(root) }
    private static func mergeLocalData(from source: URL, into destination: URL) throws {
        let fm = FileManager.default
        try validateLocalTree(destination)
        // Validate the supplied root before canonicalizing, preserving symlink rejection.
        try validateLocalTree(source)
        let source = source.resolvingSymlinksInPath()
        let items = try localItems(source).sorted { $0.pathComponents.count < $1.pathComponents.count }
        // Foundation may enumerate /var through /private/var on Darwin.
        // Compare canonical components instead of slicing differently spelled paths.
        func relativePath(_ item: URL) throws -> String {
            let base = source.pathComponents
            let components = item.resolvingSymlinksInPath().pathComponents
            guard components.count > base.count, components.starts(with: base) else {
                throw SideloadError.message("Local data escaped restore root")
            }
            return components.dropFirst(base.count).joined(separator: "/")
        }
        // Preflight all collisions before touching any live data.
        for item in items {
            let relative = try relativePath(item)
            let target = destination.appendingPathComponent(relative)
            if fm.fileExists(atPath: target.path) {
                let old = try target.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                let new = try item.resourceValues(forKeys: [.isDirectoryKey])
                guard old.isSymbolicLink != true, old.isDirectory == new.isDirectory else { throw SideloadError.message("Restore file type conflict") }
            }
        }
        for item in items {
            let relative = try relativePath(item)
            let target = destination.appendingPathComponent(relative)
            if try item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
            } else {
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                let temporary = target.deletingLastPathComponent().appendingPathComponent(".mirsa-restore-\(UUID().uuidString)")
                defer { try? fm.removeItem(at: temporary) }
                try fm.copyItem(at: item, to: temporary)
                guard rename(temporary.path, target.path) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            }
        }
    }
}

// MARK: - View

struct BackupsSheet: View {
    let app: ManagedApp
    @ObservedObject var store = AppsStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var list: [DataBackup] = []
    @State private var confirm: DataBackup?

    var body: some View {
        NavigationStack {
            Form { Group {
                Section {
                    Button {
                        Task { await store.backupData(app); list = store.backups(for: app) }
                    } label: { Label(tr("Back up now", "خذ نسخة هلّق"), systemImage: "externaldrive.badge.plus") }
                } footer: {
                    Text(app.location == .real
                        ? tr("Close the app first. Documents and Library are copied over the paired connection. Development-signed apps only; denied access stops the operation.", "سكّر التطبيق أول. مننسخ Documents وLibrary عبر الاقتران. للتطبيقات الموقعة للتطوير فقط؛ إذا النظام رفض الوصول منوقف.")
                        : MirsaTr.f("backups", AppsStore.keepBackups))
                }
                if !list.isEmpty {
                    Section(tr("Backups", "النسخ")) {
                        ForEach(list) { b in
                            Button { confirm = b } label: {
                                HStack {
                                    Text(b.date.formatted(date: .abbreviated, time: .shortened))
                                    Spacer()
                                    Text(ByteCountFormatter.string(fromByteCount: b.size, countStyle: .file))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .onDelete { idx in
                            for i in idx { try? FileManager.default.removeItem(at: list[i].url) }
                            list = store.backups(for: app)
                        }
                    }
                }
            }.listRowBackground(MirsaPalette.row) }
            .disabled(store.busy != nil)
            .navigationTitle(app.name)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button(tr("Done", "تم")) { dismiss() } } }
            .confirmationDialog(tr("Restore this backup? Close the app first. A safety snapshot is required. Matching files are replaced; other files stay.",
                                   "ترجّع هالنسخة؟ سكّر التطبيق أول. منحفظ نسخة أمان، ومنستبدل الملفات المطابقة بدون حذف الباقي."),
                                isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
                                titleVisibility: .visible) {
                Button(tr("Restore", "رجّعها")) {
                    if let b = confirm { Task { await store.restoreData(app, from: b); list = store.backups(for: app) } }
                }
            }
            .onAppear { list = store.backups(for: app) }
            .mirsaScreen()
        }
    }
}
