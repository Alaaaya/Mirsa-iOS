import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Read-only, bounded storage inventory primitives. No deletion or cleanup.
enum MirsaStorageScanIO {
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
    static func background<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask(priority: .utility) {
                try Task.checkCancellation()
                return try work()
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
    private static func entries(_ root: URL) throws -> [(URL, Bool, Int64)] {
        try Task.checkCancellation()
        let fd = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 {
            if errno == ENOENT { return [] } // Optional bucket not created yet.
            throw posix(root)
        }
        guard let directory = fdopendir(fd) else {
            let error = posix(root)
            close(fd)
            throw error
        }
        defer { closedir(directory) }
        var result: [(URL, Bool, Int64)] = []
        var visited = 0
        while true {
            try Task.checkCancellation()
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
                visited += 1
                guard visited <= entryLimit else { throw failure("Storage directory entry limit reached: \(root.path)") }
                let child = root.appendingPathComponent(name)
                var info = stat()
                guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw posix(child) }
                let kind = info.st_mode & mode_t(S_IFMT)
                if kind == mode_t(S_IFDIR) { result.append((child, true, 0)) }
                else if kind == mode_t(S_IFREG) { result.append((child, false, Int64(info.st_size))) }
            }
        }
        return result
    }

    static func children(_ root: URL, directories: Bool) throws -> [URL] {
        try entries(root).filter { $0.1 == directories }.map { $0.0 }
    }

    static func walk(_ root: URL, visit: (URL, Int64) throws -> Void) throws {
        var stack = [(root, 0)]
        var count = 0
        while let (directory, depth) = stack.popLast() {
            try Task.checkCancellation()
            guard depth <= depthLimit else { throw failure("Storage traversal depth limit reached") }
            for (url, isDirectory, bytes) in try entries(directory) {
                try Task.checkCancellation()
                count += 1
                guard count <= entryLimit else { throw failure("Storage traversal entry limit reached") }
                if isDirectory { stack.append((url, depth + 1)) }
                else { try pooled { try visit(url, bytes) } }
            }
        }
    }

    /// Indexes are optional display labels, bounded before allocation/decode.
    /// Sixteen MiB accommodates large libraries without unbounded JSON work.
    static let indexByteLimit = 16 * 1024 * 1024

    static func optionalIndex<T: Decodable & Identifiable>(_ url: URL) throws -> [T] {
        try Task.checkCancellation()
        // Open parent separately so a symlinked bucket cannot redirect this read.
        let parent = url.deletingLastPathComponent()
        let directory = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if directory < 0 {
            if errno == ENOENT { return [] }
            throw posix(parent)
        }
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
            try Task.checkCancellation()
            let count = read(fd, &buffer, buffer.count)
            if count < 0 {
                if errno == EINTR { continue }
                throw posix(url)
            }
            if count == 0 { break }
            guard count <= indexByteLimit - data.count else {
                throw failure("Storage index exceeds the 16 MiB limit: \(url.path)")
            }
            data.append(contentsOf: buffer[0..<count])
        }
        try Task.checkCancellation()
        let decoded = try pooled { try JSONDecoder().decode([T].self, from: data) }
        try Task.checkCancellation()
        guard Set(decoded.map(\.id)).count == decoded.count else {
            throw failure("Storage display metadata contains duplicate IDs: \(url.path)")
        }
        return decoded
    }

    /// Fixed-size POSIX buffer avoids FileHandle/NSData autorelease accumulation.
    static func readChunks(_ url: URL, consume: (Data) throws -> Void) throws {
        try Task.checkCancellation()
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw posix(url) }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw posix(url) }
        guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else {
            throw failure("Storage digest requires a regular file")
        }
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        while true {
            try Task.checkCancellation()
            let count = read(fd, &buffer, buffer.count)
            if count < 0 {
                if errno == EINTR { continue }
                throw posix(url)
            }
            if count == 0 { break }
            try pooled { try consume(Data(buffer[0..<count])) }
        }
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
            try Task.checkCancellation()
            _ = try roots.decode(String.self)
            count += 1
        }
        rootCount = count
    }
}
