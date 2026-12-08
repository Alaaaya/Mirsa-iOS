import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

/// Persistent, passive input only. Nothing is executed, signed or installed by this inbox.
enum PortableBackup43Inbox {
    struct Item: Codable, Identifiable {
        let id: UUID
        let filename: String
        let storageName: String
        let bytes: Int
        let sha256: String
    }
    struct Batch: Codable { let version: Int; let id: UUID; let files: [Item] }
    struct Pending: Identifiable { let batchID: UUID; let item: Item; let url: URL; var id: UUID { item.id } }
    struct Rejected: Identifiable { let id: String; let reason: String }
    struct Scan { let pending: [Pending]; let rejected: [Rejected] }
    final class CommitFence {
        private let lock = NSLock()
        private var cancelled = false, committed = false
        /// True means cancellation won. A published batch must be reported as saved, not cancelled.
        func cancel() -> Bool { lock.lock(); defer { lock.unlock() }; if committed { return false }; cancelled = true; return true }
        func publish(_ body: () throws -> Void) throws {
            lock.lock(); defer { lock.unlock() }
            guard !cancelled else { throw CocoaError(.userCancelled) }
            try body(); committed = true
        }
    }
    typealias FileDigest = (URL) throws -> String
    static let maxCount = 25
    static let maxFile = 128 * 1024 * 1024
    static let maxBatch = 256 * 1024 * 1024
    static let maxInbox = 512 * 1024 * 1024
    static let fm = FileManager.default
    static let allowed: Set<String> = ["ipa", "tipa", "dylib", "deb", "zip", "p12", "mobileprovision", "mirsabackup"]

    static func root(in group: URL) throws -> URL {
        try PortableBackup43.checkedRoot(group)
        let root = group.appendingPathComponent("ShareInbox43", isDirectory: true)
        if !fm.fileExists(atPath: root.path) {
            try fm.createDirectory(at: root, withIntermediateDirectories: false)
        }
        try PortableBackup43.checkedRoot(root)
        return root
    }
    static func locked<T>(_ root: URL, _ body: () throws -> T) throws -> T {
        let file = root.appendingPathComponent("inbox.lock")
        let fd = open(file.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        guard fd >= 0 else { throw PortableBackup43.Failure.forbidden }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1,
              flock(fd, LOCK_EX) == 0 else { throw PortableBackup43.Failure.forbidden }
        defer { flock(fd, LOCK_UN) }
        return try body()
    }
    /// Includes incomplete batches in the quota. Never purge someone else's in-flight share.
    static func usage(_ root: URL) throws -> Int {
        let walker = fm.enumerator(at: root, includingPropertiesForKeys: nil)
        var count = 0, bytes = 0
        while let file = walker?.nextObject() as? URL {
            count += 1
            guard count <= 1024 else { throw PortableBackup43.Failure.limit }
            let attrs = try fm.attributesOfItem(atPath: file.path)
            guard let type = attrs[.type] as? FileAttributeType, type == .typeRegular || type == .typeDirectory else { throw PortableBackup43.Failure.forbidden }
            if type == .typeRegular { bytes += (attrs[.size] as? NSNumber)?.intValue ?? maxInbox }
            guard bytes <= maxInbox else { throw PortableBackup43.Failure.limit }
        }
        return bytes
    }
    /// Copy while a provider callback still owns its URL. Bounded streaming avoids loading an IPA into extension RAM.
    static func copy(_ source: URL, to target: URL, maxBytes: Int) throws -> Int {
        let fd = try PortableBackup43.regularDescriptor(source)
        let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? input.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1,
              info.st_size > 0, info.st_size <= maxBytes else { throw PortableBackup43.Failure.limit }
        let outFD = open(target.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        guard outFD >= 0 else { throw PortableBackup43.Failure.forbidden }
        let output = FileHandle(fileDescriptor: outFD, closeOnDealloc: true)
        var total = 0
        do {
            while true {
                let chunk = try input.read(upToCount: 65536) ?? Data()
                if chunk.isEmpty { break }
                guard chunk.count <= maxBytes - total else { throw PortableBackup43.Failure.limit }
                total += chunk.count
                try output.write(contentsOf: chunk)
            }
            guard total == info.st_size else { throw PortableBackup43.Failure.integrity }
            try output.synchronize(); try output.close()
            return total
        } catch { try? output.close(); try? fm.removeItem(at: target); throw error }
    }
    static func enqueue(_ sources: [URL], in group: URL, digest: FileDigest, fence: CommitFence? = nil) throws -> UUID {
        guard !sources.isEmpty, sources.count <= maxCount else { throw PortableBackup43.Failure.limit }
        let inbox = try root(in: group)
        return try locked(inbox) {
            try reclaim(inbox)
            let existing = try usage(inbox)
            let children = try fm.contentsOfDirectory(atPath: inbox.path).filter { $0.hasPrefix("ready-") || $0.hasPrefix("partial-") }
            guard children.count < 8 else { throw PortableBackup43.Failure.limit }
            let id = UUID(), partial = inbox.appendingPathComponent("partial-" + UUID().uuidString)
            try fm.createDirectory(at: partial, withIntermediateDirectories: false)
            defer { try? fm.removeItem(at: partial) }
            var files: [Item] = [], total = 0
            for source in sources {
                let name = source.lastPathComponent, ext = source.pathExtension.lowercased()
                guard PortableBackup43.safePath(name), !name.contains("/"), allowed.contains(ext) else { throw PortableBackup43.Failure.forbidden }
                let fileID = UUID(), storage = fileID.uuidString + "." + ext
                let destination = partial.appendingPathComponent(storage)
                let size = try copy(source, to: destination, maxBytes: min(maxFile, maxBatch - total, maxInbox - existing - total - 65536))
                total += size
                guard total + existing + 65536 <= maxInbox else { throw PortableBackup43.Failure.limit }
                let hash = try digest(destination)
                guard validHash(hash) else { throw PortableBackup43.Failure.integrity }
                files.append(Item(id: fileID, filename: name, storageName: storage, bytes: size, sha256: hash))
            }
            let batch = Batch(version: 1, id: id, files: files)
            try JSONEncoder().encode(batch).write(to: partial.appendingPathComponent("manifest.json"), options: .atomic)
            try protect(partial)
            let publish = { try fm.moveItem(at: partial, to: inbox.appendingPathComponent("ready-" + id.uuidString)) }
            if let fence { try fence.publish(publish) } else { try publish() }
            return id
        }
    }
    static func validHash(_ hash: String) -> Bool {
        hash.utf8.count == 64 && hash.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    static func readBatch(_ directory: URL) throws -> Batch {
        try PortableBackup43.checkedRoot(directory)
        let data = try PortableBackup43.regularData(directory.appendingPathComponent("manifest.json"), limit: 65536)
        let batch = try JSONDecoder().decode(Batch.self, from: data)
        guard batch.version == 1, batch.files.count <= maxCount,
              directory.lastPathComponent == "ready-" + batch.id.uuidString,
              Set(batch.files.map(\.id)).count == batch.files.count else { throw PortableBackup43.Failure.invalid }
        var total = 0
        for item in batch.files {
            let ext = URL(fileURLWithPath: item.filename).pathExtension.lowercased()
            guard PortableBackup43.safePath(item.filename), !item.filename.contains("/"), allowed.contains(ext),
                  item.storageName == item.id.uuidString + "." + ext, validHash(item.sha256),
                  item.bytes > 0, item.bytes <= maxFile else { throw PortableBackup43.Failure.invalid }
            total += item.bytes
            guard total <= maxBatch else { throw PortableBackup43.Failure.limit }
        }
        return batch
    }
    /// Caller presents persistent pending items and acknowledges only after successful native import.
    /// Acknowledging merely on opening a sheet would lose the selection after a crash.
    /// The exclusive inbox lock proves no live producer owns a partial directory.
    static func reclaim(_ inbox: URL) throws {
        let directories = try fm.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil)
        guard directories.count <= 1024 else { throw PortableBackup43.Failure.limit }
        for directory in directories {
            if directory.lastPathComponent.hasPrefix("partial-") {
                try fm.removeItem(at: directory)
            } else if directory.lastPathComponent.hasPrefix("ready-"), let batch = try? readBatch(directory) {
                let expected = Set(batch.files.map(\.storageName) + ["manifest.json"])
                for file in try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) where !expected.contains(file.lastPathComponent) {
                    // Only remove UUID payloads from an interrupted manifest-first acknowledgement.
                    if UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil,
                       allowed.contains(file.pathExtension.lowercased()) { try fm.removeItem(at: file) }
                }
            }
        }
    }
    static func scan(in group: URL, digest: FileDigest) throws -> Scan {
        let inbox = try root(in: group)
        return try locked(inbox) {
            try reclaim(inbox)
            var result: [Pending] = [], rejected: [Rejected] = []
            for directory in try fm.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where directory.lastPathComponent.hasPrefix("ready-") {
                do {
                    let batch = try readBatch(directory)
                    var healthy: [Pending] = []
                    for item in batch.files {
                        let url = directory.appendingPathComponent(item.storageName)
                        let fd = try PortableBackup43.regularDescriptor(url)
                        var info = stat(); let valid = fstat(fd, &info) == 0 && info.st_nlink == 1 && (info.st_mode & S_IFMT) == S_IFREG && info.st_size == item.bytes
                        close(fd)
                        guard valid, try digest(url) == item.sha256 else { throw PortableBackup43.Failure.integrity }
                        healthy.append(Pending(batchID: batch.id, item: item, url: url))
                    }
                    result += healthy
                } catch { rejected.append(Rejected(id: directory.lastPathComponent, reason: error.localizedDescription)) }
            }
            return Scan(pending: result, rejected: rejected)
        }
    }
    /// Strict compatibility API for callers/tests that require an entirely healthy inbox.
    static func pending(in group: URL, digest: FileDigest) throws -> [Pending] {
        let result = try scan(in: group, digest: digest)
        guard result.rejected.isEmpty else { throw PortableBackup43.Failure.integrity }
        return result.pending
    }
    static func discardBatch(_ name: String, in group: URL) throws {
        guard name.hasPrefix("ready-"), UUID(uuidString: String(name.dropFirst(6))) != nil else { throw PortableBackup43.Failure.invalid }
        let inbox = try root(in: group)
        try locked(inbox) { try fm.removeItem(at: inbox.appendingPathComponent(name)) }
    }
    static func acknowledge(batchID: UUID, itemID: UUID, in group: URL) throws {
        let inbox = try root(in: group)
        try locked(inbox) {
            let directory = inbox.appendingPathComponent("ready-" + batchID.uuidString)
            let before = try readBatch(directory)
            guard let item = before.files.first(where: { $0.id == itemID }) else { return }
            let remaining = before.files.filter { $0.id != itemID }
            if remaining.isEmpty { try fm.removeItem(at: directory); return }
            // Manifest first: a crash can leave only an orphan input, never a missing pending input.
            try JSONEncoder().encode(Batch(version: 1, id: batchID, files: remaining)).write(to: directory.appendingPathComponent("manifest.json"), options: .atomic)
            try? fm.removeItem(at: directory.appendingPathComponent(item.storageName))
        }
    }
    static func protect(_ directory: URL) throws {
        // Complete data protection is supported by iOS-family platforms, not macOS.
        // Keep errors fatal on supported platforms rather than publishing unprotected input.
        #if os(iOS) || os(tvOS) || os(watchOS) || os(visionOS)
        try fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: directory.path)
        guard let walker = fm.enumerator(at: directory, includingPropertiesForKeys: nil) else { throw PortableBackup43.Failure.invalid }
        for case let url as URL in walker { try fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path) }
        #endif
        // Backup exclusion remains enabled on macOS independently of data protection.
        #if !os(Linux)
        var url = directory, values = URLResourceValues(); values.isExcludedFromBackup = true
        try url.setResourceValues(values)
        #endif
    }
}
