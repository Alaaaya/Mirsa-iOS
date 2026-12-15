import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Read-only, bounded storage inventory primitives. No deletion or cleanup.
enum MirsaStorageScanIO {
    /// Shared across every category and metadata stage of one inventory.
    final class Budget: @unchecked Sendable {
        private let lock = NSLock()
        private var entries = 0
        private var bytes: Int64 = 0
        private var retainedBytes = 0
        private var retainedRows = 0
        private var aggregateRetainedBytes = 0
        private var retentionExhausted = false
        func retainRecord(bytes cost: Int) throws {
            try check()
            lock.lock()
            defer { lock.unlock() }
            guard cost >= 0, cost <= 64 * 1024 * 1024 - aggregateRetainedBytes else {
                retentionExhausted = true
                throw failure("Storage inventory incomplete: aggregate retained-byte budget reached")
            }
            aggregateRetainedBytes += cost
        }
        // Whole-scan conservative accounting includes URLs, row strings, selection
        // identities, sorting scratch and allocator overhead. Not an RSS estimate.
        func retain(path: String) throws {
            try check()
            lock.lock()
            defer { lock.unlock() }
            let cost = 2048 + path.utf8.count * 8
            guard retainedRows < 12_000, cost <= 16 * 1024 * 1024 - retainedBytes else {
                retentionExhausted = true
                throw failure("Storage inventory incomplete: retained-row/byte budget reached")
            }
            guard cost <= 64 * 1024 * 1024 - aggregateRetainedBytes else {
                retentionExhausted = true
                throw failure("Storage inventory incomplete: aggregate retained-byte budget reached")
            }
            retainedRows += 1
            retainedBytes += cost
            aggregateRetainedBytes += cost
        }
        private let maximumEntries: Int
        private let maximumBytes: Int64
        private let deadline: UInt64
        init(entries: Int = 100_000, bytes: Int64 = 512 * 1024 * 1024, seconds: Double = 8) {
            maximumEntries = entries
            maximumBytes = bytes
            deadline = DispatchTime.now().uptimeNanoseconds + UInt64(max(0, seconds) * 1_000_000_000)
        }
        func readCapacity(_ requested: Int) throws -> Int {
            try check()
            lock.lock()
            defer { lock.unlock() }
            guard bytes < maximumBytes else { throw failure("Storage inventory incomplete: read-byte budget reached") }
            return min(requested, Int(maximumBytes - bytes))
        }
        func check(entries added: Int = 0, bytes read: Int64 = 0) throws {
            try Task.checkCancellation()
            lock.lock()
            defer { lock.unlock() }
            guard !retentionExhausted else {
                throw failure("Storage inventory incomplete: retained-row/byte budget exhausted")
            }
            guard DispatchTime.now().uptimeNanoseconds < deadline else {
                throw failure("Storage inventory incomplete: time budget reached")
            }
            guard added <= maximumEntries - entries, read <= maximumBytes - bytes else {
                throw failure("Storage inventory incomplete: entry or read-byte budget reached")
            }
            entries += added
            bytes += read
        }
    }
    @TaskLocal static var budget: Budget?
    static func checkpoint(entries: Int = 0, bytes: Int64 = 0) throws {
        try Task.checkCancellation()
        try budget?.check(entries: entries, bytes: bytes)
    }

    /// Pin the sandbox anchor, then reject symlinks at every descendant component.
    /// System aliases in the trusted home prefix are resolved only for that anchor.
    private static func openDirectory(_ url: URL) throws -> Int32 {
        try checkpoint()
        let home = URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL
        let target = url.standardizedFileURL
        let inside = target.path == home.path || target.path.hasPrefix(home.path + "/")
        let anchor = inside ? home.resolvingSymlinksInPath().path : "/"
        let relative = inside ? String(target.path.dropFirst(home.path.count)) : target.path
        var fd = open(anchor, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw posix(url) }
        for part in relative.split(separator: "/") {
            do { try checkpoint() } catch { close(fd); throw error }
            let next = openat(fd, String(part), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if next < 0 { let error = posix(url); close(fd); throw error }
            close(fd)
            fd = next
        }
        return fd
    }

    static let entryLimit = 100_000
    static let depthLimit = 64
    static let chunkSize = 256 * 1024

    static func pooled<T>(_ body: () throws -> T) rethrows -> T {
        #if canImport(ObjectiveC)
        return try autoreleasepool(invoking: body)
        #else
        return try body()
        #endif
    }

    /// Structured child: cancellation reaches synchronous filesystem loops.
    /// Unlike a detached task, the parent cannot finish before this worker exits.
    static func background<T: Sendable>(budget scanBudget: Budget? = nil, _ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask(priority: .utility) {
                try checkpoint()
                return try $budget.withValue(scanBudget) { try work() }
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw CancellationError() }
            return result
        }
    }

    static func add(_ a: Int64, _ b: Int64) throws -> Int64 {
        let (value, overflow) = a.addingReportingOverflow(b)
        guard !overflow, b >= 0 else { throw failure("Storage size overflow") }
        return value
    }

    static func failure(_ message: String) -> NSError {
        NSError(domain: "MirsaStorageScan", code: 1,
                userInfo: [NSLocalizedDescriptionKey: message])
    }

    private static func posix(_ url: URL) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(errno),
                userInfo: [NSFilePathErrorKey: url.path])
    }

    /// opendir streams entries instead of materializing an unbounded directory.
    /// Symlink entries and symlink roots are never traversed.
    private static func entries(_ root: URL, visit: (URL, Bool, Int64) throws -> Void) throws {
        try checkpoint()
        let fd: Int32
        do { fd = try openDirectory(root) }
        catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) { return }
        guard let directory = fdopendir(fd) else {
            let error = posix(root)
            close(fd)
            throw error
        }
        defer { closedir(directory) }
        var visited = 0
        while true {
            try checkpoint()
            errno = 0
            guard let entry = readdir(directory) else {
                if errno != 0 { throw posix(root) }
                break
            }
            try pooled {
                let name = withUnsafePointer(to: &entry.pointee.d_name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: entry.pointee.d_name)) {
                        String(cString: $0)
                    }
                }
                guard name != ".", name != ".." else { return }
                try checkpoint(entries: 1)
                visited += 1
                guard visited <= entryLimit else { throw failure("Storage directory entry limit reached: \(root.path)") }
                let child = root.appendingPathComponent(name)
                var info = stat()
                guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw posix(child) }
                let kind = info.st_mode & mode_t(S_IFMT)
                if kind == mode_t(S_IFDIR) { try visit(child, true, 0) }
                else if kind == mode_t(S_IFREG) { try visit(child, false, Int64(info.st_size)) }
            }
        }
    }

    static func children(_ root: URL, directories: Bool) throws -> [URL] {
        var result: [URL] = []
        // Also bound direct callers without a task-local whole-scan budget.
        let retention = budget ?? Budget()
        try entries(root) { url, isDirectory, _ in
            guard isDirectory == directories else { return }
            try retention.retain(path: url.path)
            result.append(url)
        }
        return result
    }

    static func walk(_ root: URL, visit: (URL, Int64) throws -> Void) throws {
        var count = 0
        func descend(_ directory: URL, depth: Int) throws {
            try checkpoint()
            guard depth <= depthLimit else { throw failure("Storage traversal depth limit reached") }
            // Depth-first streaming retains at most depthLimit directory handles,
            // not every full path in a wide directory or a pending-directory stack.
            try entries(directory) { url, isDirectory, bytes in
                try checkpoint()
                count += 1
                guard count <= entryLimit else { throw failure("Storage traversal entry limit reached") }
                if isDirectory { try descend(url, depth: depth + 1) }
                else { try pooled { try visit(url, bytes) } }
            }
        }
        try descend(root, depth: 0)
    }

    /// Indexes are optional display labels, bounded before allocation/decode.
    /// Sixteen MiB accommodates large libraries without unbounded JSON work.
    static let indexByteLimit = 16 * 1024 * 1024

    static func optionalIndex<T: Decodable & Identifiable>(_ url: URL) throws -> [T] {
        try checkpoint()
        // Open parent separately so a symlinked bucket cannot redirect this read.
        let parent = url.deletingLastPathComponent()
        let directory: Int32
        do { directory = try openDirectory(parent) }
        catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) { return [] }
        defer { close(directory) }
        let fd = openat(directory, url.lastPathComponent, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        if fd < 0 {
            if errno == ENOENT { return [] }
            throw posix(url)
        }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw posix(url) }
        guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
            throw failure("Storage index is not a regular file: \(url.path)")
        }
        guard info.st_size >= 0, info.st_size <= Int64(indexByteLimit) else {
            throw failure("Storage index exceeds the 16 MiB limit: \(url.path)")
        }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        while true {
            try checkpoint()
            let capacity = try budget?.readCapacity(buffer.count) ?? buffer.count
            let count = read(fd, &buffer, capacity)
            if count < 0 {
                if errno == EINTR { continue }
                throw posix(url)
            }
            if count == 0 { break }
            try checkpoint(bytes: Int64(count))
            guard count <= indexByteLimit - data.count else {
                throw failure("Storage index exceeds the 16 MiB limit: \(url.path)")
            }
            data.append(contentsOf: buffer[0..<count])
        }
        try checkpoint()
        let decoded = try pooled { try JSONDecoder().decode(MirsaStorageMetadataArray<T>.self, from: data).values }
        try checkpoint()
        guard Set(decoded.map(\.id)).count == decoded.count else {
            throw failure("Storage display metadata contains duplicate IDs: \(url.path)")
        }
        return decoded
    }

    /// Fixed-size POSIX buffer avoids FileHandle/NSData autorelease accumulation.
    static func readChunks(_ url: URL, consume: (Data) throws -> Void) throws {
        try checkpoint()
        let directory = try openDirectory(url.deletingLastPathComponent())
        defer { close(directory) }
        let fd = openat(directory, url.lastPathComponent, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw posix(url) }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw posix(url) }
        guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
            throw failure("Storage digest requires a regular file")
        }
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        while true {
            try checkpoint()
            let capacity = try budget?.readCapacity(buffer.count) ?? buffer.count
            let count = read(fd, &buffer, capacity)
            if count < 0 {
                if errno == EINTR { continue }
                throw posix(url)
            }
            if count == 0 { break }
            try checkpoint(bytes: Int64(count))
            try pooled { try consume(Data(buffer[0..<count])) }
        }
    }
}

/// Charge each retained record before decoding it, not after allocating the array.
private struct MirsaStorageMetadataArray<T: Decodable>: Decodable {
    let values: [T]
    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var records: [T] = []
        while !container.isAtEnd {
            try MirsaStorageScanIO.checkpoint(entries: 1)
            // Charge fixed DTO/array/set overhead before decode, then retained
            // display text before appending. Same ledger as every category URL.
            try MirsaStorageScanIO.budget?.retainRecord(bytes: 512)
            let record = try container.decode(T.self)
            let textBytes: Int
            if let app = record as? MirsaStorageAppMetadata {
                textBytes = app.name.utf8.count + app.bundleID.utf8.count
            } else if let tweak = record as? MirsaStorageTweakMetadata {
                textBytes = tweak.name.utf8.count
            } else { textBytes = 0 }
            try MirsaStorageScanIO.budget?.retainRecord(bytes: textBytes * 8)
            records.append(record)
        }
        values = records
    }
}

// Storage-private display records intentionally exclude filenames, project paths,
// tweak payload paths and all mutation authority.
struct MirsaStorageAppMetadata: Decodable, Identifiable, Sendable {
    let id: UUID
    let name: String
    let bundleID: String
}

struct MirsaStorageTweakMetadata: Decodable, Identifiable, Sendable {
    let id: UUID
    let name: String
    let rootCount: Int

    private enum CodingKeys: String, CodingKey { case id, name, roots }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        var roots = try values.nestedUnkeyedContainer(forKey: .roots)
        var count = 0
        while !roots.isAtEnd {
            try MirsaStorageScanIO.checkpoint(entries: 1)
            _ = try roots.decode(String.self)
            count += 1
        }
        rootCount = count
    }
}
