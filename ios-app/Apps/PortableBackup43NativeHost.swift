import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// The only live restore roots. Never includes accounts, the signing vault or a container parent.
enum PortableBackup43NativeStorage {
    static func trustedRoots() throws -> [PortableBackup43.Section: URL] {
        var roots = try PortableBackup43NativeSchema.trustedRoots()
        let support = PortableBackup43AppleFiles.systemURL(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0])
        let documents = PortableBackup43AppleFiles.systemURL(FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0])
        roots[.settings] = support.appendingPathComponent("MirsaPortableSettings43")
        roots[.files] = documents.appendingPathComponent("PortableFiles43")
        for root in roots.values {
            try PortableBackup43.checkedRoot(root.deletingLastPathComponent())
            if !FileManager.default.fileExists(atPath: root.path) {
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                    attributes: [.protectionKey: FileProtectionType.complete])
            }
            try PortableBackup43.checkedRoot(root)
        }
        return roots
    }
    /// Consumed after application, so an old restored preference cannot override later edits on every launch.
    static func applyPendingSettings() throws {
        let roots = try trustedRoots()
        let directory = roots[.settings]!
        let file = directory.appendingPathComponent("settings.json")
        if FileManager.default.fileExists(atPath: file.path) {
            let snapshot = try PortableBackup43Settings.read(directory)
            try PortableBackup43Settings.apply(snapshot)
            try FileManager.default.removeItem(at: file)
        }
    }
}

@MainActor
enum PortableBackup43Startup {
    private(set) static var failure: String?
    static func prepare() {
        do {
            try PortableBackup43Ownership.shared.configureStartupRecovery {
                try PortableBackup43.recoverTransactions(roots: PortableBackup43NativeStorage.trustedRoots())
                try PortableBackup43NativeStorage.applyPendingSettings()
            }
            try PortableBackup43Ownership.shared.requireRecovered()
        } catch { failure = error.localizedDescription }
    }
}

/// Selected IDs are export choices only. Restore IDs come from a verified incoming archive
/// and are displayed in its separate confirmation, allowing restore on a fresh installation.
@MainActor
final class PortableBackup43NativeHost: ObservableObject {
    enum HostError: LocalizedError {
        case selectProjects, selectAdditions, selectFiles, refreshFailed(String)
        var errorDescription: String? {
            switch self {
            case .selectProjects: return tr("Choose at least one project to export.", "اختار مشروع واحد عالأقل للتصدير.")
            case .selectAdditions: return tr("Choose at least one addition to export.", "اختار إضافة وحدة عالأقل للتصدير.")
            case .selectFiles: return tr("Choose ordinary files before exporting this section.", "اختار ملفات عادية قبل تصدير هالقسم.")
            case .refreshFailed(let detail): return tr("Files restored, but refreshing failed. Reopen Mirsa before editing.", "رجعت الملفات بس التحديث فشل. افتح مرسى من جديد قبل التعديل.") + "\n" + detail
            }
        }
    }
    @Published var projectIDs = Set<UUID>()
    @Published var additionIDs = Set<UUID>()
    @Published var notice: String?
    @Published private(set) var files: [URL] = []
    private var exportDirectory: URL?
    private var filesDirectory: URL?
    private var restoreProjectLeases: [PersonalProjectMutationFence.Lease] = []
    /// Root exclusivity remains held until store reload; release these only at
    /// the validated snapshot boundary or when abandoning the restore.
    private func endProjectRestore() {
        for lease in restoreProjectLeases { PersonalProjectMutationFence.shared.end(lease) }
        restoreProjectLeases = []
    }
    private func beginProjectRestore(_ sections: Set<PortableBackup43.Section>) throws {
        guard restoreProjectLeases.isEmpty else { throw PortableBackup43.Failure.invalid }
        guard sections.contains(.lists) || sections.contains(.workspaces) else { return }
        let library = PersonalAppsLibrary.shared
        guard library.loadError == nil else { throw PersonalProjectMutationFence.AccessError.unavailable }
        let existing = Set(library.apps.map(\.id))
        do {
            // Native schema merges unselected projects unchanged. Existing
            // incoming projects, however, are edits, never a lock bypass.
            for id in restoreProjects.intersection(existing).sorted(by: { $0.uuidString < $1.uuidString }) {
                restoreProjectLeases.append(try library.beginMutation(for: id, exclusive: true))
            }
        } catch { endProjectRestore(); throw error }
    }
    private var restoreProjects = Set<UUID>()
    private var restoreAdditions = Set<UUID>()
    private var restoreSections = Set<PortableBackup43.Section>()
    private var restorePaths: [PortableBackup43.Section: Set<String>] = [:]

    var configuration: PortableBackup43Configuration {
        .init(available: Set(PortableBackup43.Section.allCases),
            beginExclusiveAccess: { try await PortableBackup43Ownership.shared.beginExclusiveAccess() },
            endExclusiveAccess: {
                if let directory = self.exportDirectory { try? FileManager.default.removeItem(at: directory) }
                self.exportDirectory = nil
                self.endProjectRestore()
                PortableBackup43Ownership.shared.endExclusiveAccess()
            },
            exportRoots: { sections in try await self.exportRoots(sections) },
            restoreRoots: { sections in
                try PortableBackup43Ownership.shared.requireExclusiveAccess()
                guard sections == self.restoreSections else { throw PortableBackup43.Failure.invalid }
                try self.beginProjectRestore(sections)
                return try PortableBackup43NativeStorage.trustedRoots().filter { sections.contains($0.key) }
            },
            makeValidator: { self.validation() },
            inspectRestore: { input, sections in try await self.inspectRestore(input, sections: sections) },
            didRestore: { try self.didRestore() })
    }

    private func exportRoots(_ sections: Set<PortableBackup43.Section>) async throws -> [PortableBackup43.Section: URL] {
        try PortableBackup43Ownership.shared.requireExclusiveAccess()
        try requireProjectPair(sections)
        let directory = PortableBackup43AppleFiles.systemURL(FileManager.default.temporaryDirectory)
            .appendingPathComponent("portable43-native-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
            attributes: [.protectionKey: FileProtectionType.complete])
        exportDirectory = directory
        let ids = sections.contains(.lists) ? projectIDs : []
        let additions = sections.contains(.staged) ? additionIDs : []
        if sections.contains(.lists), ids.isEmpty { throw HostError.selectProjects }
        if sections.contains(.staged), additions.isEmpty { throw HostError.selectAdditions }
        let selectedFiles = files
        let settings = PortableBackup43Settings.capture()
        return try await Task.detached {
            var roots = try PortableBackup43NativeSchema.snapshot(selectedProjectIDs: ids,
                selectedAdditionIDs: additions, sections: sections, destination: directory)
            var snapshotBytes = 0, snapshotFiles = 0
            func consume(_ count: Int) throws {
                guard count >= 0, count <= PortableBackup43.maxFile,
                      snapshotFiles < PortableBackup43.maxEntries,
                      count <= PortableBackup43.maxTotal - snapshotBytes else { throw PortableBackup43.Failure.limit }
                snapshotBytes += count; snapshotFiles += 1
            }
            for root in roots.values {
                for (_, file) in try PortableBackup43.walk(root) {
                    let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
                    guard let size = attributes[.size] as? NSNumber else { throw PortableBackup43.Failure.invalid }
                    try consume(size.intValue)
                }
            }
            if sections.contains(.settings) {
                try PortableBackup43Settings.validate(settings)
                let root = directory.appendingPathComponent("settings")
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
                let data = try JSONEncoder().encode(settings)
                try consume(data.count)
                try data.write(to: root.appendingPathComponent("settings.json"), options: .atomic)
                roots[.settings] = root
            }
            if sections.contains(.files) {
                guard !selectedFiles.isEmpty else { throw HostError.selectFiles }
                let root = directory.appendingPathComponent("files")
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
                for file in selectedFiles {
                    let data = try PortableBackup43.regularData(file)
                    try consume(data.count)
                    try data.write(to: root.appendingPathComponent(file.lastPathComponent), options: .withoutOverwriting)
                }
                roots[.files] = root
            }
            return roots
        }.value
    }

    private func requireProjectPair(_ sections: Set<PortableBackup43.Section>) throws {
        guard sections.contains(.lists) == sections.contains(.workspaces) else { throw PortableBackup43.Failure.invalid }
    }

    private func inspectRestore(_ input: URL, sections: Set<PortableBackup43.Section>) async throws -> String {
        try requireProjectPair(sections)
        let result = try await Task.detached { try PortableBackup43.inspect(from: input, digest: PortableBackup43AppleFiles.hash) }.value
        let present = Set(result.manifest.entries.map(\.section))
        guard sections.isSubset(of: present) else { throw PortableBackup43.Failure.invalid }
        var names: [String] = []
        var projects = Set<UUID>(), additions = Set<UUID>()
        if sections.contains(.lists) {
            guard let data = result.indexes[.lists] else { throw PortableBackup43.Failure.invalid }
            let records = try JSONDecoder().decode([PersonalLibraryApp].self, from: data)
            guard !records.isEmpty, records.count <= 2000 else { throw PortableBackup43.Failure.limit }
            projects = Set(records.map(\.id))
            guard projects.count == records.count else { throw PortableBackup43.Failure.invalid }
            names += records.map { String($0.name.prefix(100)) }
        }
        if sections.contains(.staged) {
            guard let data = result.indexes[.staged] else { throw PortableBackup43.Failure.invalid }
            let records = try JSONDecoder().decode([IPATweak].self, from: data)
            guard !records.isEmpty, records.count <= 2000 else { throw PortableBackup43.Failure.limit }
            additions = Set(records.map(\.id))
            guard additions.count == records.count else { throw PortableBackup43.Failure.invalid }
            names += records.map { String($0.name.prefix(100)) }
        }
        restoreProjects = projects; restoreAdditions = additions; restoreSections = sections
        restorePaths = Dictionary(grouping: result.manifest.entries, by: \.section).mapValues { Set($0.map(\.path)) }
        return tr("Projects and additions in this backup", "المشاريع والإضافات بهالنسخة") + "\n" +
            (names.isEmpty ? tr("Selected settings and ordinary files only.", "بس الإعدادات والملفات العادية المختارة.") : names.prefix(25).joined(separator: "\n")) +
            (names.count > 25 ? "\n…" : "")
    }

    func validation() -> (PortableBackup43.Section, URL, Set<String>) throws -> Void {
        let projects = restoreProjects, additions = restoreAdditions, expected = restorePaths
        return { section, directory, paths in
            guard expected[section] == paths else { throw PortableBackup43.Failure.invalid }
            switch section {
            case .settings:
                guard paths == ["settings.json"] else { throw PortableBackup43.Failure.invalid }
                _ = try PortableBackup43Settings.read(directory)
            case .files:
                guard paths.allSatisfy({ PortableBackup43.permitted($0) && !$0.contains("/") }) else { throw PortableBackup43.Failure.forbidden }
                for path in paths { _ = try PortableBackup43.regularData(directory.appendingPathComponent(path)) }
            default:
                try PortableBackup43NativeSchema.validateStaged(section: section, directory: directory,
                    incomingPaths: paths, selectedProjectIDs: projects, selectedAdditionIDs: additions)
            }
        }
    }

    private func didRestore() throws {
        do {
            try PortableBackup43NativeStorage.applyPendingSettings()
            let raw = UserDefaults.standard.string(forKey: AppLanguageStore.key) ?? "ar"
            if let language = AppLanguage(rawValue: raw) { AppLanguageStore.shared.set(language) }
            // No await between releasing old-generation project leases and
            // replacing the fence snapshot. The root remains exclusive.
            endProjectRestore()
            try PersonalAppsLibrary.shared.reloadFromDisk()
            try IPATweakLibrary.shared.reloadFromDisk()
            NotificationCenter.default.post(name: .mirsaPortableRestored43, object: nil)
        } catch {
            PortableBackup43Ownership.shared.failClosedAfterRestore()
            throw HostError.refreshFailed(error.localizedDescription)
        }
    }

    func selectFiles(_ urls: [URL]) async throws {
        guard urls.count <= 25 else { throw PortableBackup43.Failure.limit }
        let directory = PortableBackup43AppleFiles.systemURL(FileManager.default.temporaryDirectory)
            .appendingPathComponent("portable43-selected-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
            attributes: [.protectionKey: FileProtectionType.complete])
        do {
            var result: [URL] = [], names = Set<String>(), total = 0
            for url in urls {
                let name = url.lastPathComponent
                guard PortableBackup43.permitted(name), names.insert(name.lowercased()).inserted else { throw PortableBackup43.Failure.forbidden }
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let destination = directory.appendingPathComponent(name)
                let count = try await Task.detached {
                    var error: NSError?, failure: Error?, count = 0
                    NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { readable in
                        do { count = try PortableBackup43Inbox.copy(PortableBackup43AppleFiles.systemURL(readable), to: destination, maxBytes: PortableBackup43.maxFile) }
                        catch { failure = error }
                    }
                    if let failure = failure ?? error { throw failure }
                    return count
                }.value
                total += count
                guard total <= PortableBackup43.maxTotal else { throw PortableBackup43.Failure.limit }
                result.append(destination)
            }
            if let previous = filesDirectory { try? FileManager.default.removeItem(at: previous) }
            filesDirectory = directory; files = result
        } catch { try? FileManager.default.removeItem(at: directory); throw error }
    }
    func cleanup() {
        if let directory = filesDirectory { try? FileManager.default.removeItem(at: directory) }
        filesDirectory = nil; files = []
    }
}
