import Foundation

/// Managed workspaces have explicit live leases. Container-wide legacy cleanup additionally
/// handles stale tmp/cache leftovers without touching current-process or persistent files.
enum MirsaManagedTmp {
    static let rootName = "mirsa-managed"
    static var root: URL {
        // Invalid capture must never select Foundation's possibly guest-bound temporary root.
        (MirsaContainerCleanup.hostRoot(0) ?? URL(fileURLWithPath: "/mirsa-cleanup-disabled"))
            .appendingPathComponent(rootName, isDirectory: true)
    }
    private static let lock = NSLock()
    private static var active = Set<String>()
    private static var served: [String: Date] = [:]
    private static var ending = Set<String>()
    private static var deletionWarnings = 0
    private static let maintenance = NSLock()
    private static let cleanupQueue = DispatchQueue(label: "mirsa.workspace.cleanup", qos: .utility)

    /// Owned by the enclosing install attempt. Workspaces remain active through
    /// installer handoff (or failure/cancellation), not merely through signing.
    final class CleanupBatch: @unchecked Sendable {
        private let lock = NSLock()
        private var pending: [(directory: URL, archiveReuseRoot: URL?)] = []
        private var finished = false
        func append(_ dir: URL, archiveReuseRoot: URL? = nil) {
            lock.lock()
            if finished { lock.unlock(); MirsaManagedTmp.endDeferred(dir, archiveReuseRoot: archiveReuseRoot); return }
            pending.append((dir, archiveReuseRoot))
            lock.unlock()
        }
        func finish() {
            lock.lock()
            guard !finished else { lock.unlock(); return }
            finished = true
            let dirs = pending; pending.removeAll()
            lock.unlock()
            cleanupQueue.async {
                for item in dirs { MirsaManagedTmp.end(item.directory, archiveReuseRoot: item.archiveReuseRoot) }
            }
        }
        deinit { finish() }
    }

    static func endDeferred(_ dir: URL, archiveReuseRoot: URL? = nil) {
        cleanupQueue.async { end(dir, archiveReuseRoot: archiveReuseRoot) }
    }
    // Foundation can expose the same iOS workspace through /var or /private/var.
    // Every registry lookup, including directory enumeration, needs the same key.
    private static func key(_ path: String) -> String {
        MirsaContainerCleanup.canonicalDarwinPath(URL(fileURLWithPath: path))
    }

    // Reject symlinks at every caller-controlled component, including the root itself.
    // Only the OS /var container alias is normalized; arbitrary parent links are rejected.
    private static func safeRoot(_ r: URL) -> URL? {
        guard r.isFileURL else { return nil }
        let u = MirsaContainerCleanup.canonicalHostContainerURL(r)
        guard u.path != "/" else { return nil }
        // A not-yet-created managed root is permitted only immediately under pinned tmp.
        if MirsaContainerCleanup.hostPathValid(u) { return u }
        if u.path == root.path, let tmp = MirsaContainerCleanup.hostRoot(0),
           u.deletingLastPathComponent().path == tmp.path,
           !FileManager.default.fileExists(atPath: u.path),
           (try? u.resourceValues(forKeys: [.isSymbolicLinkKey])) == nil { return u }
        return nil
    }

    private static func owned(_ dir: URL, base: URL) -> Bool {
        guard let checked = safeRoot(dir), checked.deletingLastPathComponent().path == base.path,
              (try? checked.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return false }
        return true
    }

    private static func validationError(_ stage: String) -> NSError {
        NSError(domain: NSCocoaErrorDomain, code: CocoaError.fileWriteInvalidFileName.rawValue,
                userInfo: [NSLocalizedDescriptionKey: "Workspace path validation failed (stage=\(stage)).",
                           "MirsaWorkspaceStage": stage])
    }

    @discardableResult
    static func begin(_ label: String, root r: URL? = nil) throws -> URL {
        guard let base = safeRoot(r ?? root) else { throw validationError("root-validation") }
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        guard let checked = safeRoot(base),
              checked.path == base.path
        else { throw validationError("post-create-validation") }
        let safe = String(label.filter { $0.isLetter || $0.isNumber || $0 == "-" }.prefix(24))
        let dir = base.appendingPathComponent(safe + "-" + UUID().uuidString, isDirectory: true)
        let path = key(dir.path)
        // Reserve BEFORE mkdir, so a simultaneous manual sweep cannot claim it.
        lock.lock(); active.insert(path); lock.unlock()
        do { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false) }
        catch { lock.lock(); active.remove(path); lock.unlock(); throw error }
        return dir
    }

    static func end(_ dir: URL, root r: URL? = nil, archiveReuseRoot: URL? = nil) {
        guard let base = safeRoot(r ?? root), owned(dir, base: base),
              let checked = safeRoot(dir) else { return }
        let path = key(checked.path)
        lock.lock()
        guard !ending.contains(path) else { lock.unlock(); return }
        ending.insert(path)
        lock.unlock()
        // Release the native private unlinked snapshot BEFORE root deletion,
        // while Rust can still canonicalize the exact workspace identity.
        // Signing callers provide this only through the utility cleanup queue.
        // This optimization is best-effort and must never mask the attempt error.
        if let archiveReuseRoot {
            try? IPAEditorService.run("release_archive_reuse", input: archiveReuseRoot)
        }
        // No traversal, recursive unlink or container scan under the registry lock.
        do {
            try FileManager.default.removeItem(at: checked)
            lock.lock()
            active.remove(path); served[path] = nil; ending.remove(path)
            lock.unlock()
        } catch {
            // Failed removal is still owned, never reported as freed or exposed to a sweep.
            lock.lock()
            active.insert(path); ending.remove(path)
            let warn = deletionWarnings < 3
            if warn { deletionWarnings += 1 }
            lock.unlock()
            if warn { NSLog("Mirsa workspace cleanup failed; ownership retained for retry (%@)", String(describing: type(of: error))) }
        }
    }

    /// Transfers active ownership to a bounded consumer lease. Expiry is separate from active work.
    static func markServed(_ dir: URL, until: Date, root r: URL? = nil) {
        guard let base = safeRoot(r ?? root), owned(dir, base: base), let checked = safeRoot(dir) else { return }
        let path = key(checked.path)
        lock.lock(); defer { lock.unlock() }
        guard !ending.contains(path) else { return }
        active.remove(path)
        served[path] = until
    }

    /// Successful producer hands ownership to its caller; caller must end after copying/consuming.
    /// This stays active, so even manual cleaning cannot remove an in-flight consumer.
    static func isActive(_ path: String) -> Bool {
        let path = key(path)
        lock.lock(); defer { lock.unlock() }
        return active.contains(path) || ending.contains(path) || (served[path].map { $0 > Date() } ?? false)
    }

    static func isOwned(_ dir: URL, root r: URL? = nil) -> Bool {
        guard let base = safeRoot(r ?? root) else { return false }
        return owned(dir, base: base)
    }

    @discardableResult
    static func sweep(maxAge: TimeInterval = 3600, now: Date = Date(), root r: URL? = nil,
                      includeLegacy: Bool = true) -> Int {
        // Serialize maintenance only, never block lease creation on a disk scan.
        maintenance.lock(); defer { maintenance.unlock() }
        guard let base = safeRoot(r ?? root),
              let items = try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: [.contentModificationDateKey]) else {
            return r == nil && includeLegacy ? containerScan(delete: true, maxAge: maxAge, now: now).removed : 0
        }
        var removed = 0
        for item in items {
            guard owned(item, base: base) else { continue }
            let path = key(item.path)
            let modified = (try? item.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? now
            guard now.timeIntervalSince(modified) > maxAge else { continue }
            lock.lock()
            guard !active.contains(path), !ending.contains(path),
                  !(served[path].map { $0 > now } ?? false) else { lock.unlock(); continue }
            ending.insert(path); served[path] = nil
            lock.unlock()
            do { try FileManager.default.removeItem(at: item); removed += 1 } catch {}
            lock.lock(); ending.remove(path); lock.unlock()
        }
        if r == nil && includeLegacy { removed += containerScan(delete: true, maxAge: maxAge, now: now).removed }
        return removed
    }

    /// Crash recovery is scoped strictly to our dedicated workspace root.
    /// Registry claims protect concurrent producers and unexpired OTA consumers.
    /// Unlike manual maintenance, launch never traverses legacy tmp/cache roots.
    @discardableResult
    static func recoverInterruptedWork(now: Date = Date(), root r: URL? = nil) -> Int {
        sweep(maxAge: 0, now: now, root: r, includeLegacy: false)
    }

    private static func containerScan(
        delete: Bool,
        maxAge: TimeInterval,
        now: Date,
        maxEntries: Int? = nil,
        deadline: Date? = nil
    ) -> MirsaContainerCleanup.Result {
        guard let tmp = MirsaContainerCleanup.hostRoot(0),
              let caches = MirsaContainerCleanup.hostRoot(1) else {
            return .init(bytes: 0, removed: 0, isPartial: true)
        }
        lock.lock()
        var blocked = active.union(ending).union(served.filter { $0.value > now }.map { $0.key })
        lock.unlock()
        // Managed workspaces are handled with per-path claims above. A legacy
        // scanner must not act on a stale lease snapshot of that subtree.
        blocked.insert(key(root.path))
        let cutoff = min(MirsaContainerCleanup.processStart.addingTimeInterval(-2),
                         now.addingTimeInterval(-max(0, maxAge)))
        var total = MirsaContainerCleanup.scan(root: tmp, scope: .temporary,
            delete: delete, cutoff: cutoff, protectedPaths: blocked, now: now,
            maxEntries: maxEntries, deadline: deadline)
        let cache = MirsaContainerCleanup.scan(root: caches, scope: .caches,
            delete: delete, cutoff: cutoff, protectedPaths: blocked, now: now,
            maxEntries: maxEntries, deadline: deadline)
        total.bytes += cache.bytes; total.removed += cache.removed
        total.isPartial = total.isPartial || cache.isPartial
        return total
    }

    struct BoundedSizeMeasurement: Equatable, Sendable {
        let bytes: Int64
        let isPartial: Bool
        let known: Bool

        var formattedText: String {
            let formatted = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            return isPartial ? "≥ " + formatted : formatted
        }
    }

    static func measureBoundedSize(
        maxEntries: Int = 20_000,
        maxSeconds: Double = 1.0,
        now: Date = Date(),
        root r: URL? = nil,
        includeLegacyCaches: Bool = true
    ) -> BoundedSizeMeasurement {
        let deadline = Date().addingTimeInterval(max(0.05, maxSeconds))
        var visited = 0
        var partial = false
        var bytes: Int64 = 0
        var managedKnown = false
        if let base = safeRoot(r ?? root) {
            managedKnown = true
            let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isDirectoryKey, .fileSizeKey, .isRegularFileKey]
            var pending = [base]
            while let directory = pending.popLast() {
                if visited >= maxEntries || Date() >= deadline {
                    partial = true
                    break
                }
                guard safeRoot(directory)?.path == directory.path,
                      let children = try? FileManager.default.contentsOfDirectory(
                        at: directory, includingPropertiesForKeys: Array(keys)) else { continue }
                for child in children {
                    visited += 1
                    if visited >= maxEntries || Date() >= deadline {
                        partial = true
                        break
                    }
                    guard let values = try? child.resourceValues(forKeys: keys),
                          values.isSymbolicLink == false else { continue }
                    if values.isDirectory == true { pending.append(child) }
                    else if values.isRegularFile == true { bytes += Int64(values.fileSize ?? 0) }
                }
            }
        }
        var legacyKnown = true
        if r == nil && includeLegacyCaches {
            if MirsaContainerCleanup.hostRoot(0) == nil || MirsaContainerCleanup.hostRoot(1) == nil {
                legacyKnown = false
            } else {
                let remaining = max(1, maxEntries - visited)
                let legacy = containerScan(delete: false, maxAge: 0, now: now, maxEntries: remaining, deadline: deadline)
                bytes += legacy.bytes
                if legacy.isPartial { partial = true }
            }
        }
        return BoundedSizeMeasurement(bytes: bytes, isPartial: partial, known: managedKnown && legacyKnown)
    }

    static func size(root r: URL? = nil) -> Int64 {
        if r == nil {
            // The legacy scanner excludes managed storage to avoid racing its
            // registry. Count it separately with the same no-symlink walk.
            return containerScan(delete: false, maxAge: 0, now: Date()).bytes + size(root: root)
        }
        guard let base = safeRoot(r ?? root) else { return 0 }
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isDirectoryKey, .fileSizeKey, .isRegularFileKey]
        var pending = [base]
        var bytes: Int64 = 0
        while let directory = pending.popLast() {
            guard safeRoot(directory)?.path == directory.path,
                  let children = try? FileManager.default.contentsOfDirectory(
                    at: directory, includingPropertiesForKeys: Array(keys)) else { continue }
            for child in children {
                guard let values = try? child.resourceValues(forKeys: keys),
                      values.isSymbolicLink == false else { continue }
                if values.isDirectory == true { pending.append(child) }
                else if values.isRegularFile == true { bytes += Int64(values.fileSize ?? 0) }
            }
        }
        return bytes
    }

    static var sizeText: String { measureBoundedSize().formattedText }
    @discardableResult
    static func cleanNow() -> Int { sweep(maxAge: -1) }
}
