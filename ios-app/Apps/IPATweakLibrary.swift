import Foundation
import SwiftUI

struct IPATweak: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    let roots: [String] // paths relative to this item's private directory
    let addedAt: Date
    var contentID: String? = nil
    let packageOnlyCode: Bool
    /// Declared bundle filters only. Nil/empty never authorizes automatic matching.
    var targetBundleIDs: [String]? = nil

    /// A package's filter is not part of its executable fingerprint. Reusing a
    /// binary with different filters would silently route the new import using
    /// the older package's targets. Keep those inert sources independently.
    func hasSameImportIdentity(as other: IPATweak) -> Bool {
        guard let contentID, contentID == other.contentID else { return false }
        return targetBundleIDs.map { Set($0) } == other.targetBundleIDs.map { Set($0) }
    }
}

/// Owns the synchronous picker-to-async-import boundary used by the production editor.
@MainActor
final class PersonalProjectIntake: ObservableObject {
    @Published private(set) var queued = false
    func requireReady(loaded: Bool, library: IPATweakLibrary) throws {
        guard loaded, !queued, !library.importing else {
            throw SideloadError.message(personalText("Wait for the project and addition import to finish.", "استنّى ليكتمل تحميل المشروع واستيراد الإضافة."))
        }
    }
    @discardableResult
    func beginImport(_ url: URL, library: IPATweakLibrary, completion: @escaping (Result<IPATweak, Error>) -> Void) -> Task<Void, Never> {
        queued = true
        return Task {
            defer { queued = false }
            do { completion(.success(try await library.addFile(url, allowSelection: true))) }
            catch { completion(.failure(error)) }
        }
    }
}

/// User-supplied code is stored inertly until explicitly selected in the editor.
/// No package scripts, system installation or automatic third-party downloads.
@MainActor
final class IPATweakLibrary: ObservableObject {
    static let shared = IPATweakLibrary()
    @Published private(set) var items: [IPATweak] = []
    @Published private(set) var loadError: String?
    @Published var importing = false
    @Published var pendingImport: IPATweakImportChoice?
    private var selectionContinuation: CheckedContinuation<[String]?, Never>?
    private var activeCancellation: URL?

    #if DEBUG
    var importBarrierForTesting: (() async -> Void)?
    /// Inert UI screenshot fixture, never imported or executed.
    func projectThemesScreenshotFixture() -> UUID {
        let id = UUID(uuidString: "D8A35F00-0000-4000-8000-000000000001")!
        if !items.contains(where: { $0.id == id }) {
            items.append(IPATweak(id: id,
                name: "Mirsa Long Package Name For Verifying Multiline Tweak Titles Without Truncation",
                roots: ["LongFixture.dylib"], addedAt: Date(), packageOnlyCode: true))
        }
        return id
    }
    #endif

    func finishImportSelection(_ ids: [String]?) {
        let continuation = selectionContinuation
        selectionContinuation = nil
        pendingImport = nil
        continuation?.resume(returning: ids)
    }
    func cancelImport() {
        if let url = activeCancellation { try? Data().write(to: url) }
        finishImportSelection(nil)
    }


    nonisolated static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MirsaTweakLibrary", isDirectory: true)
    }
    private init() {
        NotificationCenter.default.addObserver(forName: Notification.Name("MirsaStorageDeletedTweaks"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in try? self?.reloadFromDisk() }
        }
        do { try reloadFromDisk() }
        catch { loadError = error.localizedDescription; return }
        Task { await normalizeSavedItems() }
    }
    func reloadFromDisk() throws {
        do {
            try PortableBackup43Ownership.shared.requireRecovered()
            try FileManager.default.createDirectory(at: Self.root, withIntermediateDirectories: true)
            let index = Self.root.appendingPathComponent("index.json")
            let saved = FileManager.default.fileExists(atPath: index.path)
                ? try JSONDecoder().decode([IPATweak].self, from: Data(contentsOf: index)) : []
            guard Set(saved.map(\.id)).count == saved.count,
                  saved.allSatisfy({ item in
                      !item.roots.isEmpty && item.roots.allSatisfy { Self.safeRelative($0) } &&
                      item.roots.allSatisfy { FileManager.default.fileExists(atPath: Self.root.appendingPathComponent(item.id.uuidString).appendingPathComponent($0).path) }
                  }) else { throw CocoaError(.fileReadCorruptFile) }
            items = saved
            loadError = nil
        } catch {
            loadError = error.localizedDescription
            throw error
        }
    }
    /// Upgrade labels/hashes without erasing durable project references.
    private func normalizeSavedItems() async {
        let ownership = PortableBackup43Ownership.shared
        guard loadError == nil, let mutation = try? ownership.beginMutation() else { return }
        defer { ownership.endMutation(mutation) }

        let snapshot = items
        let updated = await Task.detached { snapshot.map { original -> IPATweak in
            var item = original
            let roots = item.roots.map { Self.root.appendingPathComponent(item.id.uuidString).appendingPathComponent($0) }
            if let hash = try? IPATweakIdentity.fingerprint(roots) {
                item.contentID = hash
                item.name = IPATweakIdentity.name(preferred: item.name, roots: roots, fingerprint: hash)
            }
            return item
        } }.value
        let byID = Dictionary(updated.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // UUIDs are durable project references. Hash-equivalent legacy entries
        // may belong to different drafts, so normalization must not erase them.
        // New, unpublished imports still deduplicate in addFile below.
        items = items.map { byID[$0.id] ?? $0 }
        try? save()
    }
    nonisolated private static func safeRelative(_ p: String) -> Bool {
        !p.isEmpty && !p.hasPrefix("/") && !p.contains("\\") && !p.contains("\0") &&
        !p.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0.isEmpty || $0 == "." || $0 == ".." })
    }
    private func save() throws {
        let ownership = PortableBackup43Ownership.shared
        let mutation = try ownership.beginMutation()
        defer { ownership.endMutation(mutation) }
        guard loadError == nil else { throw CocoaError(.fileWriteNoPermission) }

        try JSONEncoder().encode(items).write(to: Self.root.appendingPathComponent("index.json"), options: .atomic)
    }
    func delete(_ item: IPATweak) throws {
        let ownership = PortableBackup43Ownership.shared
        let mutation = try ownership.beginMutation()
        defer { ownership.endMutation(mutation) }
        guard loadError == nil else { throw CocoaError(.fileWriteNoPermission) }

        // Revalidate the authoritative tweak index before touching either copy.
        let index = Self.root.appendingPathComponent("index.json")
        let info = try MirsaStorageScanIO.inspectSymlinkFreePath(index)
        guard info.exists, info.isRegularFile else { throw CocoaError(.fileReadCorruptFile) }
        let saved = try JSONDecoder().decode([IPATweak].self, from: Data(contentsOf: index))
        guard Set(saved.map(\.id)).count == saved.count,
              saved == items,
              saved.contains(where: { $0.id == item.id }) else { throw CocoaError(.fileReadCorruptFile) }
        let projects = PersonalAppsLibrary.shared
        let leases = try projects.beginReferencedTweakDeletion([item.id])
        defer { for lease in leases.values { projects.mutationFence.end(lease) } }
        // Invalidate before publication, also conservative if persistence fails.
        for lease in leases.values { try projects.mutationFence.invalidateQueued(lease) }
        let previous = items
        items.removeAll { $0.id == item.id }
        do { try save() } catch { items = previous; throw error }
        try? FileManager.default.removeItem(at: Self.root.appendingPathComponent(item.id.uuidString))
    }
    /// Stable per-component id: package UUID + normalized root-relative path.
    static func componentID(_ item: IPATweak, _ root: String) -> String { item.id.uuidString + ":" + root }
    /// Like urls(for:) but skips components the user excluded; order of roots is kept.
    func urls(for id: UUID, excluding excluded: Set<String>) throws -> [URL] {
        guard let item = items.first(where: { $0.id == id }) else {
            throw SideloadError.message(personalText("A selected tweak is missing. Select it again.", "إضافة مختارة مو موجودة. اختارها من جديد."))
        }
        return item.roots.filter { !excluded.contains(Self.componentID(item, $0)) }.map {
            Self.root.appendingPathComponent(item.id.uuidString).appendingPathComponent($0)
        }
    }
    func urls(for ids: Set<UUID>) throws -> [URL] {
        guard ids.isSubset(of: Set(items.map(\.id))) else {
            throw SideloadError.message(personalText("A selected tweak is missing. Select it again.", "إضافة مختارة مو موجودة. اختارها من جديد."))
        }
        return items.filter { ids.contains($0.id) }.flatMap { item in
            item.roots.map { Self.root.appendingPathComponent(item.id.uuidString).appendingPathComponent($0) }
        }
    }

    /// A single result is automatic; archives with several roots require explicit selection.
    @discardableResult
    func addFile(_ url: URL, allowSelection: Bool = false, displayName: String? = nil) async throws -> IPATweak {
        let ownership = PortableBackup43Ownership.shared
        let mutation = try ownership.beginMutation()
        defer { ownership.endMutation(mutation) }
        guard loadError == nil else { throw CocoaError(.fileWriteNoPermission) }

        guard !importing else { throw SideloadError.message(IPATweakImportText.error("busy")) }
        importing = true
        defer { importing = false }
        #if DEBUG
        if let barrier = importBarrierForTesting { await barrier() }
        #endif
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let session = try MirsaManagedTmp.begin("tweak-import")
        defer { activeCancellation = nil; MirsaManagedTmp.end(session) }
        let cancellation = session.appendingPathComponent("cancel")
        activeCancellation = cancellation
        let candidates = try await withTaskCancellationHandler(operation: {
            try await Task.detached {
                do { return try Self.prepare(url, session: session, cancellation: cancellation) }
                catch is CancellationError { throw CancellationError() }
                catch { throw SideloadError.message(IPATweakImportText.error("corrupt")) }
            }.value
        }, onCancel: { try? Data().write(to: cancellation) })
        try Task.checkCancellation()
        let chosen: [IPATweakImportCandidate]
        if candidates.count == 1 { chosen = candidates }
        else {
            guard allowSelection else { throw SideloadError.message(IPATweakImportText.error("selection_required")) }
            let ids: [String]? = await withTaskCancellationHandler(operation: {
                await withCheckedContinuation { continuation in
                    selectionContinuation = continuation
                    pendingImport = IPATweakImportChoice(candidates: candidates)
                }
            }, onCancel: { Task { @MainActor in self.cancelImport() } })
            guard let ids else { throw CancellationError() }
            chosen = candidates.filter { ids.contains($0.id) }
            guard !chosen.isEmpty, chosen.count == Set(ids).count,
                  Set(chosen.map(\.identity)).count == chosen.count else {
                throw SideloadError.message(IPATweakImportText.error("collision"))
            }
        }
        try Task.checkCancellation()
        let item = try await withTaskCancellationHandler(operation: {
            try await Task.detached { try Self.commit(chosen, session: session, cancellation: cancellation, name: displayName ?? url.lastPathComponent) }.value
        }, onCancel: { try? Data().write(to: cancellation) })
        if Task.isCancelled || FileManager.default.fileExists(atPath: cancellation.path) {
            try? FileManager.default.removeItem(at: Self.root.appendingPathComponent(item.id.uuidString))
            throw CancellationError()
        }
        // Normalization and content hashing run off the UI thread, including
        // legacy entries with no stored hash. The import lock serializes adds.
        await normalizeSavedItems()
        if let existing = items.first(where: { $0.hasSameImportIdentity(as: item) }) {
            try? FileManager.default.removeItem(at: Self.root.appendingPathComponent(item.id.uuidString))
            if IPATweakIdentity.cleanName(existing.name) == nil || existing.name.hasPrefix("Tweak ") {
                if let index = items.firstIndex(where: { $0.id == existing.id }) {
                    items[index].name = item.name
                    try save()
                    return items[index]
                }
            }
            return existing
        }
        items.insert(item, at: 0)
        do { try save() } catch {
            items.removeAll { $0.id == item.id }
            try? FileManager.default.removeItem(at: Self.root.appendingPathComponent(item.id.uuidString))
            throw error
        }
        return item
    }

    nonisolated private static func prepare(_ source: URL, session: URL, cancellation: URL) throws -> [IPATweakImportCandidate] {
        let fm = FileManager.default
        guard ["zip", "deb", "dylib", "framework"].contains(source.pathExtension.lowercased()), safeRelative(source.lastPathComponent) else {
            throw SideloadError.message(IPATweakImportText.error("unsupported"))
        }
        let input = session.appendingPathComponent("input", isDirectory: true)
        try fm.createDirectory(at: input, withIntermediateDirectories: false)
        let snapshot = input.appendingPathComponent(source.lastPathComponent)
        try copyValidated(source, to: snapshot, cancellation: cancellation)
        try IPAEditorService.run("tweak_import", input: snapshot, output: session, cancellation: cancellation)
        let manifest = session.appendingPathComponent("candidates.json")
        guard let size = try manifest.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 2_000_000 else {
            throw SideloadError.message(IPATweakImportText.error("limits"))
        }
        let candidates = try JSONDecoder().decode([IPATweakImportCandidate].self, from: Data(contentsOf: manifest))
        guard !candidates.isEmpty, candidates.count <= 256, candidates.allSatisfy({ safeRelative($0.path) && $0.id == $0.path }) else {
            throw SideloadError.message(IPATweakImportText.error("corrupt"))
        }
        // Read metadata only from the native importer's private, validated tree.
        // Never inspect a file-provider sibling or infer app targets from names.
        return candidates.map { candidate in
            var candidate = candidate
            candidate.targetBundleIDs = TweakBundleMetadata.read(candidate, session: session)
            return candidate
        }
    }

    nonisolated private static func commit(_ candidates: [IPATweakImportCandidate], session: URL, cancellation: URL, name: String) throws -> IPATweak {
        let fm = FileManager.default, id = UUID()
        let folder = root.appendingPathComponent(id.uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            var roots: [String] = []
            for (index, candidate) in candidates.enumerated() {
                guard safeRelative(candidate.path), safeRelative(candidate.name), !candidate.name.contains("/") else { throw CocoaError(.fileReadCorruptFile) }
                let group = folder.appendingPathComponent(String(index), isDirectory: true)
                try fm.createDirectory(at: group, withIntermediateDirectories: false)
                let target = group.appendingPathComponent(candidate.name)
                try copyValidated(session.appendingPathComponent(candidate.path), to: target, cancellation: cancellation)
                roots.append(String(index) + "/" + candidate.name)
            }
            let urls = roots.map { folder.appendingPathComponent($0) }
            let hash = try IPATweakIdentity.fingerprint(urls)
            let title = IPATweakIdentity.name(preferred: name, roots: urls, fingerprint: hash)
            return IPATweak(id: id, name: title, roots: roots, addedAt: Date(), contentID: hash, packageOnlyCode: candidates.contains { $0.origin.hasPrefix("deb") },
                            targetBundleIDs: TweakBundleMetadata.commonTargets(candidates.map(\.targetBundleIDs)))
        } catch { try? fm.removeItem(at: folder); throw error }
    }

    func addURL(_ string: String) async throws {
        let ownership = PortableBackup43Ownership.shared
        let mutation = try ownership.beginMutation()
        defer { ownership.endMutation(mutation) }
        guard loadError == nil else { throw CocoaError(.fileWriteNoPermission) }

        guard !importing else { throw SideloadError.message("Wait for the current library import.") }
        guard let url = URL(string: string.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https", url.host != nil, url.user == nil, url.password == nil,
              ["dylib", "deb"].contains(url.pathExtension.lowercased()) else {
            throw SideloadError.message("Enter a direct HTTPS URL ending in .dylib or .deb. Import .framework folders from Files.")
        }
        let temporary = try await IPATweakDownload.fetch(url)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let folder = try MirsaManagedTmp.begin("tweak-url")
        defer { MirsaManagedTmp.end(folder) }
        let named = folder.appendingPathComponent(url.lastPathComponent)
        try FileManager.default.moveItem(at: temporary, to: named)
        try await addFile(named, allowSelection: true)
    }

    /// Validate before copying, then stream with a second actual-byte quota and cancellation.
    /// Framework symlinks are deliberately unsupported, never recreated or followed.
    nonisolated static func copyValidated(_ source: URL, to dest: URL, cancellation: URL? = nil) throws {
        let fm = FileManager.default
        var entries = [source], count = 0
        var declared: Int64 = 0, actual: Int64 = 0
        let sourceValues = try source.resourceValues(forKeys: [.isDirectoryKey])
        if sourceValues.isDirectory == true {
            guard let e = fm.enumerator(at: source, includingPropertiesForKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey, .fileSizeKey]) else { throw CocoaError(.fileReadCorruptFile) }
            while let url = e.nextObject() as? URL {
                entries.append(url)
                if entries.count > 10_000 { throw SideloadError.message(IPATweakImportText.error("limits")) }
                if (try url.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink == true { e.skipDescendants(); throw SideloadError.message(IPATweakImportText.error("links")) }
            }
        }
        func checkCancellation() throws {
            if let cancellation, fm.fileExists(atPath: cancellation.path) { throw CancellationError() }
        }
        for url in entries {
            try checkCancellation(); count += 1
            let value = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey, .fileSizeKey])
            guard count <= 10_000, url.pathComponents.count - source.pathComponents.count <= 64,
                  value.isSymbolicLink != true, value.isRegularFile == true || value.isDirectory == true else {
                throw SideloadError.message(IPATweakImportText.error("links"))
            }
            let size = Int64(value.fileSize ?? 0)
            if value.isRegularFile == true {
                guard size <= 128 * 1024 * 1024 else { throw SideloadError.message(IPATweakImportText.error("limits")) }
                declared += size
                guard declared <= 256 * 1024 * 1024 else { throw SideloadError.message(IPATweakImportText.error("limits")) }
            }
        }
        let available = try dest.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity ?? 0
        guard Int64(available) > declared + 16 * 1024 * 1024 else { throw SideloadError.message(IPATweakImportText.error("disk")) }
        for url in entries {
            try checkCancellation()
            let suffix = url == source ? "" : String(url.path.dropFirst(source.path.count + 1))
            guard suffix.isEmpty || safeRelative(suffix) else { throw CocoaError(.fileReadCorruptFile) }
            let target = suffix.isEmpty ? dest : dest.appendingPathComponent(suffix)
            let value = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey])
            guard value.isSymbolicLink != true else { throw CocoaError(.fileReadCorruptFile) }
            if value.isDirectory == true { try fm.createDirectory(at: target, withIntermediateDirectories: true); continue }
            guard value.isRegularFile == true, !fm.fileExists(atPath: target.path) else { throw CocoaError(.fileReadCorruptFile) }
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard fm.createFile(atPath: target.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
            let reader = try FileHandle(forReadingFrom: url), writer = try FileHandle(forWritingTo: target)
            defer { try? reader.close(); try? writer.close() }
            var fileBytes: Int64 = 0
            while true {
                try checkCancellation()
                let chunk = try reader.read(upToCount: 65536) ?? Data()
                if chunk.isEmpty { break }
                fileBytes += Int64(chunk.count); actual += Int64(chunk.count)
                guard fileBytes <= 128 * 1024 * 1024, actual <= 256 * 1024 * 1024,
                      fileBytes <= Int64(value.fileSize ?? 0) else { throw SideloadError.message(IPATweakImportText.error("limits")) }
                try writer.write(contentsOf: chunk)
            }
            guard fileBytes == Int64(value.fileSize ?? 0) else { throw CocoaError(.fileReadCorruptFile) }
        }
    }
}


/// Download tasks stream to disk. The delegate cancels oversized responses
/// during transfer instead of discovering a full-disk download afterwards.
private final class IPATweakDownload: NSObject, URLSessionDownloadDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    private var continuation: CheckedContinuation<URL, Error>?
    private var received: URL?
    private var downloadFailure: Error?
    private var session: URLSession?

    static func fetch(_ url: URL) async throws -> URL {
        let delegate = IPATweakDownload()
        return try await withCheckedThrowingContinuation { continuation in
            delegate.continuation = continuation
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 60
            config.timeoutIntervalForResource = 180
            let queue = OperationQueue()
            queue.maxConcurrentOperationCount = 1
            let session = URLSession(configuration: config, delegate: delegate, delegateQueue: queue)
            delegate.session = session
            session.downloadTask(with: url).resume()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard request.url?.scheme?.lowercased() == "https", request.url?.user == nil, request.url?.password == nil else {
            downloadFailure = SideloadError.message("Only HTTPS tweak redirects are allowed.")
            completionHandler(nil); task.cancel(); return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > IPAEditorService.maximumFileSize || totalBytesExpectedToWrite > IPAEditorService.maximumFileSize {
            downloadFailure = SideloadError.message("Tweak exceeds 512 MiB.")
            downloadTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        do {
            guard let http = downloadTask.response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  http.url?.scheme?.lowercased() == "https" else {
                throw SideloadError.message("The tweak URL did not return a successful HTTPS download.")
            }
            let size = (try location.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0
            guard size <= IPAEditorService.maximumFileSize else { throw SideloadError.message("Tweak exceeds 512 MiB.") }
            let retained = FileManager.default.temporaryDirectory.appendingPathComponent("tweak-download-\(UUID().uuidString)")
            try FileManager.default.moveItem(at: location, to: retained)
            received = retained
        } catch { downloadFailure = error }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let callback = continuation
        continuation = nil
        if let failure = downloadFailure ?? error {
            if let received { try? FileManager.default.removeItem(at: received) }
            callback?.resume(throwing: failure)
        } else if let received { callback?.resume(returning: received) }
        else { callback?.resume(throwing: SideloadError.message("Tweak download returned no file.")) }
        session.finishTasksAndInvalidate()
        self.session = nil
    }
}
