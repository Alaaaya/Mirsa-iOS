import Foundation
import SwiftUI

/// A separate identity prevents the form's keystrokes from rebuilding the
/// background. Keep exactly the same glass/colors; pause only during interaction.
struct PersonalProjectBackdrop: View, Equatable {
    let paused: Bool
    var body: some View { AuroraBackground(paused: paused) }
}

/// Coalesces draft persistence, not UI bindings or signing validation.
/// Flush synchronously at navigation/sign boundaries so the latest edit survives.
@MainActor
final class PersonalProjectDraftWriter: ObservableObject {
    private static let writers = NSHashTable<PersonalProjectDraftWriter>.weakObjects()
    private var pending: (PersonalProjectDraft, URL, PersonalProjectMutationFence.Ticket)?
    private var pendingProject: UUID?
    private let fence: PersonalProjectMutationFence
    private var task: Task<Void, Never>?
    private let delay: UInt64
    private let write: (Data, URL) throws -> Void
    init(delay: UInt64 = 350_000_000, fence: PersonalProjectMutationFence = .shared, write: @escaping (Data, URL) throws -> Void = {
        try $0.write(to: $1, options: [.atomic, .completeFileProtection])
    }) { self.delay = delay; self.fence = fence; self.write = write; Self.writers.add(self) }
    @discardableResult
    func schedule(_ draft: PersonalProjectDraft, to url: URL, project: UUID) -> Bool {
        // Capture now, never mint a fresh ticket after the debounce delay.
        guard let ticket = try? fence.ticket(for: project) else {
            pending = nil; pendingProject = nil; task?.cancel(); task = nil
            return false
        }
        let ownership = PortableBackup43Ownership.shared
        guard let mutation = try? ownership.beginMutation() else { return false }
        defer { ownership.endMutation(mutation) }

        pending = (draft, url, ticket)
        pendingProject = project
        task?.cancel()
        task = Task { [weak self, delay] in
            do { try await Task.sleep(nanoseconds: delay) } catch { return }
            self?.flush()
        }
        return true
    }
    func flush() { try? flushStrict() }
    func flushStrict() throws {
        task?.cancel(); task = nil
        guard let (draft, url, ticket) = pending else { return }
        let projectLease: PersonalProjectMutationFence.Lease
        do { projectLease = try fence.begin(ticket) }
        catch let error as PersonalProjectMutationFence.AccessError {
            // Invalid queued edits must not poison every later backup flush.
            switch error {
            case .unavailable, .locked, .archived, .stale:
                pending = nil; pendingProject = nil
                return
            case .busy: throw error
            }
        }
        defer { fence.end(projectLease) }
        let ownership = PortableBackup43Ownership.shared
        let mutation = try ownership.beginDraftFlush()
        defer { ownership.endMutation(mutation) }
        try write(JSONEncoder().encode(draft), url)
        pending = nil; pendingProject = nil
    }
    /// A policy change preserves this project's accepted edits without flushing
    /// unrelated projects or reviving their stale pending generations.
    static func flush(project: UUID) throws {
        for writer in writers.allObjects where writer.pendingProject == project {
            try writer.flushStrict()
        }
    }
    static func flushAll() throws {
        for writer in writers.allObjects { try writer.flushStrict() }
    }
}

/// UI metadata only. Never caches authorization, profiles, keys or signing
/// validation. Size/date/file identity invalidate replacement or changed inputs.
actor PersonalProjectInspection {
    struct Key: Hashable {
        let path: String
        let size: Int
        let modified: Date
        let identifier: String
        init(_ url: URL) throws {
            // URL caches resource values on the value itself. Reusing the same
            // URL after an in-place rewrite must read the filesystem again.
            var fresh = URL(fileURLWithPath: url.path)
            fresh.removeAllCachedResourceValues()
            let v = try fresh.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .fileResourceIdentifierKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard v.isRegularFile == true, v.isSymbolicLink != true,
                  let size = v.fileSize, let modified = v.contentModificationDate else { throw CocoaError(.fileReadCorruptFile) }
            self.path = url.standardizedFileURL.path
            self.size = size; self.modified = modified
            self.identifier = String(describing: v.fileResourceIdentifier)
        }
    }
    struct Result { let extensions: Int; let dependencies: [String]; let existingLibraries: [ExistingProjectLibrary] }
    static let shared = PersonalProjectInspection()
    private var cache: [Key: Result] = [:]
    private var pending: [Key: Task<Result?, Never>] = [:]

    func inspect(_ url: URL) async -> Result? {
        guard let key = try? Key(url) else { return nil }
        if let result = cache[key] { return result }
        if let task = pending[key] { return await task.value }
        let task = Task.detached(priority: .utility) { () -> Result? in
            let fm = FileManager.default
            let dir = fm.temporaryDirectory.appendingPathComponent("inspect-\(UUID().uuidString)")
            defer { try? fm.removeItem(at: dir) }
            do {
                defer { try? IPAEditorService.run("release_archive_reuse", input: dir) }
                try IPAEditorService.extractWorkspace(input: url, output: dir)
                let app = try IPAEditorService.app(in: dir)
                let info = try IPAEditorService.info(in: app)
                guard let executable = info["CFBundleExecutable"] as? String else { return nil }
                let extensions = (try? fm.contentsOfDirectory(atPath: app.appendingPathComponent("PlugIns").path))?
                    .filter { $0.hasSuffix(".appex") }.count ?? 0
                // The older dependency summary accepts fewer architectures than the all-slice
                // graph. An arm64e-only executable must not hide the new library controls.
                let dependencies = (try? IPAEditorService.dependencies(of: app.appendingPathComponent(executable))) ?? []
                return Result(extensions: extensions, dependencies: dependencies, existingLibraries: try IPAEditorService.detectedEmbeddedTweaks(in: app))
            } catch { return nil }
        }
        pending[key] = task
        let result = await task.value
        pending[key] = nil
        // Do not retain stale results if the source changed during extraction.
        guard (try? Key(url)) == key else { return nil }
        if let result {
            cache = cache.filter { $0.key.path != key.path }
            if cache.count >= 12 { cache.removeAll() }
            cache[key] = result
        }
        return result
    }
}
