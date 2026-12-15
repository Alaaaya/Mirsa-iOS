import Foundation
import Darwin
import SwiftUI

// MARK: - Container app data backups
//
// Backups live in Documents/Backups/<bundle id>/<date>.zip, so they also show
// in the Files app under Mirsa. One is made automatically before an app is
// updated or deleted; the newest few per app are kept.

struct DataBackup: Identifiable, Hashable {
    var id: URL { url }
    let url: URL
    let date: Date
    let size: Int64
}

extension AppsStore {
    static let keepBackups = 5

    static var backupsRoot: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Backups", isDirectory: true)
    }

    static func backupDir(_ id: String) -> URL { backupsRoot.appendingPathComponent(id, isDirectory: true) }

    func backups(for app: ManagedApp) -> [DataBackup] {
        let fm = FileManager.default
        let dir = Self.backupDir(app.id)
        let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.creationDateKey, .fileSizeKey])) ?? []
        return files.filter { $0.pathExtension == "zip" }.map { u in
            let v = try? u.resourceValues(forKeys: [.creationDateKey, .fileSizeKey])
            return DataBackup(url: u, date: v?.creationDate ?? .distantPast, size: Int64(v?.fileSize ?? 0))
        }.sorted { $0.date > $1.date }
    }

    /// Compatibility API: only a complete archive qualifies as success.
    /// In particular quiet callers never receive a partial archive URL.
    @discardableResult
    func backupData(_ app: ManagedApp, quiet: Bool = false) async -> URL? {
        guard let outcome = await backupDataResult(app, quiet: quiet), outcome.isComplete else { return nil }
        return outcome.archive
    }

    /// Explicit manual result. Partial ZIPs are restorable but cannot authorize deletion.
    @discardableResult
    func backupDataResult(_ app: ManagedApp, quiet: Bool = false) async -> GuestBackup55.Outcome? {
        guard let activity = beginBackupActivity55() else { return nil }
        defer { endBackupActivity55(activity) }
        let fm = FileManager.default
        // Canonicalize only the OS-provided host home, never guest ancestry.
        let data = Self.hostSandboxRoot.appendingPathComponent("Library/Application Support/AirCardApps/Container/Data", isDirectory: true)
            .appendingPathComponent(app.id, isDirectory: true)
        if !quiet { busy = tr("Backing up…", "عم ياخد نسخة…") }
        defer { if !quiet { busy = nil } }
        do {
            // Same validated host-owned ancestry as the fail-closed deletion path.
            let dir = try GuestDeletionSafety.backupDirectory(sandbox: Self.hostSandboxRoot, id: app.id)
            let work = dir.appendingPathComponent("work-" + UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: work) }
            let temp = work.appendingPathComponent("backup.zip")
            let result = try await Task.detached {
                try GuestBackup55.create(root: data, destination: temp)
            }.value
            let suffix = result.isComplete ? ".zip" : ".partial.zip"
            let dest = dir.appendingPathComponent("manual-" + UUID().uuidString + suffix)
            // Omissions metadata contains only relative paths and fixed reason codes.
            if !result.isComplete {
                let report = try JSONEncoder().encode(result.omissions)
                try report.write(to: dest.appendingPathExtension("omissions.json"), options: .atomic)
            }
            try fm.moveItem(at: temp, to: dest)
            let outcome = GuestBackup55.Outcome(archive: dest, omissions: result.omissions)
            if !quiet && !outcome.isComplete {
                error = tr("Partial backup saved. Some symbolic links or vanished entries were omitted. See the omissions report beside the ZIP. This backup cannot be used for safe deletion.",
                           "انحفظت نسخة جزئية. تم تخطي روابط رمزية أو ملفات اختفت. تفاصيلها بملف التقرير جنب النسخة. هالنسخة ما بتسمح بالحذف الآمن.")
            }
            return outcome
        } catch {
            if !quiet { self.error = error.localizedDescription }
            return nil
        }
    }

    /// Strict deletion-only backup gate. No data is treated differently from an
    /// unreadable directory; the latter must stop deletion, including quiet mode.
    func backupDataForDeletion(_ app: ManagedApp) async throws {
        guard let activity = beginBackupActivity55() else {
            throw GuestDeletionSafety.Failure(message: "Close Instagram recovery before backing up for deletion. Nothing was deleted.")
        }
        defer { endBackupActivity55(activity) }
        let data = Self.dataDir(app.id)
        guard let before = try GuestDeletionSafety.identity(data) else { return }
        guard before.type == UInt32(S_IFDIR) else {
            throw GuestDeletionSafety.Failure(message: "Backup blocked: guest data is not a directory.")
        }
        let items = try FileManager.default.contentsOfDirectory(atPath: data.path)
        guard !items.isEmpty else { return }
        // Do not reuse the legacy backup path containing untrusted display names,
        // and do not prune older backups while preparing an explicit deletion.
        let directory = try GuestDeletionSafety.backupDirectory(sandbox: Self.hostSandboxRoot, id: app.id)
        let parents = [Self.hostSandboxRoot, Self.hostSandboxRoot.appendingPathComponent("Documents", isDirectory: true),
                       directory.deletingLastPathComponent(), directory]
        let ancestry = try parents.map { path -> GuestDeletionSafety.Identity in
            guard let identity = try GuestDeletionSafety.identity(path), identity.type == UInt32(S_IFDIR),
                  path.resolvingSymlinksInPath().path == path.path else {
                throw GuestDeletionSafety.Failure(message: "Backup blocked: backup ancestry changed.")
            }
            return identity
        }
        let archive = directory.appendingPathComponent("delete-" + UUID().uuidString + ".zip")
        try await Task.detached {
            var coordinationError: NSError?
            var copyError: Error?
            var copied = false
            NSFileCoordinator().coordinate(readingItemAt: data, options: .forUploading, error: &coordinationError) { zip in
                do {
                    try FileManager.default.copyItem(at: zip, to: archive)
                    copied = true
                } catch { copyError = error }
            }
            if let failure = coordinationError ?? copyError { throw failure }
            guard copied else {
                throw GuestDeletionSafety.Failure(message: "Backup coordinator did not produce an archive.")
            }
        }.value
        for (path, expected) in zip(parents, ancestry) {
            guard try GuestDeletionSafety.identity(path) == expected,
                  path.resolvingSymlinksInPath().path == path.path else {
                throw GuestDeletionSafety.Failure(message: "Backup ancestry changed during backup. Nothing was deleted.")
            }
        }
        guard let archiveID = try GuestDeletionSafety.identity(archive),
              archiveID.type == UInt32(S_IFREG), archiveID.links == 1,
              archive.resolvingSymlinksInPath().path == archive.path,
              let size = try FileManager.default.attributesOfItem(atPath: archive.path)[.size] as? NSNumber,
              size.int64Value > 0,
              try GuestDeletionSafety.identity(data) == before else {
            throw GuestDeletionSafety.Failure(message: "A verified data backup could not be created. Nothing was deleted.")
        }
    }

    /// Replaces the app's data with a backup. The current data is backed up first.
    func restoreData(_ app: ManagedApp, from backup: DataBackup) async {
        guard let activity = beginBackupActivity55() else { return }
        defer { endBackupActivity55(activity) }
        let fm = FileManager.default
        busy = tr("Restoring…", "عم يرجّع النسخة…")
        defer { busy = nil }
        await backupData(app, quiet: true)
        let tmp = fm.temporaryDirectory.appendingPathComponent("restore-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tmp) }
        try? fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        let ok = await Task.detached { SideloadService.unzip(backup.url.path, to: tmp.path) }.value
        guard ok else { error = tr("Couldn't open the backup.", "ما قدرت افتح النسخة."); return }
        // The zip holds one top-level folder (the data folder itself).
        let top = (try? fm.contentsOfDirectory(at: tmp, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        let src: URL
        if top.count == 1, (try? top[0].resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            src = top[0]
        } else {
            src = tmp
        }
        let data = Self.dataDir(app.id)
        try? fm.removeItem(at: data)
        do { try fm.moveItem(at: src, to: data) } catch { self.error = error.localizedDescription }
    }
}

// MARK: - View

struct BackupsSheet: View {
    let app: ManagedApp
    @ObservedObject var store = AppsStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var list: [DataBackup] = []
    @State private var confirm: DataBackup?
    @State private var lastBackupOutcome: GuestBackup55.Outcome?

    var body: some View {
        NavigationStack {
            Form { Group {
                Section {
                    Button {
                        Task { lastBackupOutcome = await store.backupDataResult(app); list = store.backups(for: app) }
                    } label: { Label(tr("Back up now", "خذ نسخة هلّق"), systemImage: "externaldrive.badge.plus") }
                } footer: {
                    Text(MirsaTr.f("backups", AppsStore.keepBackups))
                }
                if let outcome = lastBackupOutcome, !outcome.isComplete {
                    Section(tr("Partial backup saved", "انحفظت نسخة جزئية")) {
                        Label(tr("Not a complete safety backup", "مو نسخة أمان كاملة"), systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                        Text(tr("Symbolic links were not followed. Vanished entries were skipped. The full relative-path report is saved beside the ZIP.",
                                "الروابط الرمزية ما تم اتباعها والملفات اللي اختفت تم تخطيها. التقرير الكامل بالمسارات النسبية محفوظ جنب النسخة."))
                            .font(.footnote)
                        ForEach(Array(outcome.omissions.prefix(20).enumerated()), id: \.offset) { _, omission in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(omission.relativePath).font(.caption).textSelection(.enabled)
                                Text(omission.reason).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                if !list.isEmpty {
                    Section(tr("Backups", "النسخ")) {
                        ForEach(list) { b in
                            Button { confirm = b } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(b.date.formatted(date: .abbreviated, time: .shortened))
                                        if b.url.lastPathComponent.hasSuffix(".partial.zip") {
                                            Label(tr("Partial backup", "نسخة جزئية"), systemImage: "exclamationmark.triangle")
                                                .font(.caption).foregroundStyle(.orange)
                                        }
                                    }
                                    Spacer()
                                    Text(ByteCountFormatter.string(fromByteCount: b.size, countStyle: .file))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .onDelete { idx in
                            guard let activity = store.beginBackupActivity55() else { return }
                            defer { store.endBackupActivity55(activity) }
                            for i in idx { try? FileManager.default.removeItem(at: list[i].url) }
                            list = store.backups(for: app)
                        }
                    }
                }
            }.listRowBackground(MirsaPalette.row) }
            .navigationTitle(app.name)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button(tr("Done", "تم")) { dismiss() } } }
            .confirmationDialog(confirm?.url.lastPathComponent.hasSuffix(".partial.zip") == true
                                ? tr("This backup is partial. Omitted files will not be restored. Replace the current data?",
                                     "هالنسخة جزئية. الملفات المتخطاة ما رح ترجع. تستبدل البيانات الحالية؟")
                                : tr("Restore this backup? The current data is backed up first.",
                                     "ترجّع هالنسخة؟ البيانات الحالية بتنحفظ أول."),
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
