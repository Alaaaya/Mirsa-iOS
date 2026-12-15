import Foundation
import ZIPFoundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

#if canImport(Darwin) || MIRSA_HOST_ANCHOR_CONTRACT
@_silgen_name("MirsaHostHomeDupFD")
private func backup55HostDupFD() -> Int32
@_silgen_name("MirsaHostHomePath")
private func backup55HostPath() -> UnsafePointer<CChar>?
#endif

/// Manual backup only. Never use an omissions-bearing result as a deletion backup.
/// Paths are opened component-by-component, then all traversal and reads use pinned FDs.
enum GuestBackup55 {
    struct Omission: Codable, Equatable {
        let relativePath: String
        let reason: String
    }
    struct Outcome {
        let archive: URL
        let omissions: [Omission]
        var isComplete: Bool { omissions.isEmpty }
        func requireComplete() throws {
            guard isComplete else { throw Failure(message: "Partial backup cannot authorize deletion.") }
        }
    }
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
    // Test seams exercise actual production syscall paths, never substitute archive logic.
    struct Hooks {
        var beforeOpen: ((Int32, String) throws -> Void)?
        var beforeRead: ((Int32, String) throws -> Void)?
    }
    static func timestampsEqual(_ a: stat, _ b: stat) -> Bool {
#if canImport(Darwin)
        return a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec && a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec && a.st_ctimespec.tv_sec == b.st_ctimespec.tv_sec && a.st_ctimespec.tv_nsec == b.st_ctimespec.tv_nsec
#else
        return a.st_mtim.tv_sec == b.st_mtim.tv_sec && a.st_mtim.tv_nsec == b.st_mtim.tv_nsec && a.st_ctim.tv_sec == b.st_ctim.tv_sec && a.st_ctim.tv_nsec == b.st_ctim.tv_nsec
#endif
    }
    static func posix(_ operation: String) -> Error {
        Failure(message: operation + " failed (errno " + String(errno) + ").")
    }
    static func trustedDirectory(_ url: URL) throws -> Int32 {
        #if canImport(Darwin) || MIRSA_HOST_ANCHOR_CONTRACT
        guard let path = backup55HostPath() else { throw Failure(message: "Host capture unavailable.") }
        let home = String(cString: path)
        guard url.isFileURL, url.path == home || url.path.hasPrefix(home + "/") else {
            throw Failure(message: "Backup root is outside captured home.")
        }
        var fd = backup55HostDupFD()
        guard fd >= 0 else { throw Failure(message: "Host capture invalid.") }
        do {
            let relative = String(url.path.dropFirst(home.count))
            for part in relative.split(separator: "/") {
                guard part != ".", part != ".." else { throw Failure(message: "Invalid relative path.") }
                let next = openat(fd, String(part), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard next >= 0 else { throw posix("Open anchored directory") }
                close(fd); fd = next
            }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_uid == getuid() else {
                throw Failure(message: "Backup root ownership is not trusted.")
            }
            return fd
        } catch { close(fd); throw error }
        #else
        guard url.isFileURL, url.path.hasPrefix("/") else { throw Failure(message: "Invalid backup root.") }
        var fd = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw posix("Open root") }
        do {
            for component in url.path.split(separator: "/") {
                guard component != ".", component != ".." else { throw Failure(message: "Invalid root component.") }
                let next = openat(fd, String(component), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard next >= 0 else { throw posix("Open root component") }
                close(fd); fd = next
            }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_uid == getuid() else {
                throw Failure(message: "Backup root ownership is not trusted.")
            }
            return fd
        } catch { close(fd); throw error }
        #endif
    }

    /// Destination must be inside a newly created host-owned private directory.
    /// No source path is passed to ZIPFoundation's path-based APIs.
    static func create(root: URL, destination: URL, hooks: Hooks = Hooks()) throws -> Outcome {
        let rootFD = try trustedDirectory(root)
        defer { close(rootFD) }
        let parent = try trustedDirectory(destination.deletingLastPathComponent())
        defer { close(parent) }
        var parentInfo = stat()
        guard fstat(parent, &parentInfo) == 0, parentInfo.st_uid == getuid(),
              parentInfo.st_mode & 0o022 == 0 else {
            throw Failure(message: "Archive destination directory is not private.")
        }
        let name = destination.lastPathComponent
        guard !name.isEmpty, name != ".", name != "..", !name.utf8.contains(0) else {
            throw Failure(message: "Invalid destination name.")
        }
        let output = openat(parent, name, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard output >= 0 else { throw posix("Create anchored archive") }
        defer { close(output) }
        var outputInfo = stat()
        guard fstat(output, &outputInfo) == 0 else { throw posix("Inspect archive") }
        var success = false
        defer {
            if !success {
                var named = stat()
                if fstatat(parent, name, &named, AT_SYMLINK_NOFOLLOW) == 0,
                   named.st_dev == outputInfo.st_dev, named.st_ino == outputInfo.st_ino {
                    _ = unlinkat(parent, name, 0)
                }
            }
        }
        // Empty ZIP end record, then ZIPFoundation updates the already pinned file.
        // /dev/fd is the Darwin descriptor device, not an ancestry walk.
        let emptyZIP: [UInt8] = [0x50, 0x4b, 0x05, 0x06] + Array(repeating: 0, count: 18)
        guard emptyZIP.withUnsafeBytes({ write(output, $0.baseAddress, $0.count) }) == emptyZIP.count else {
            throw posix("Initialize archive")
        }
        #if canImport(Darwin)
        let descriptorPath = "/dev/fd/" + String(output)
        #else
        let descriptorPath = "/proc/self/fd/" + String(output)
        #endif
        let archive = try Archive(url: URL(fileURLWithPath: descriptorPath), accessMode: .update)
        var omissions: [Omission] = []
        var entryCount = 0
        do {
            try archive.addEntry(with: "data/", type: .directory, uncompressedSize: Int64(0), provider: { _, _ in Data() })
            func walk(_ fd: Int32, _ relative: String, _ depth: Int) throws {
                guard depth < 256 else { throw Failure(message: "Backup directory depth exceeds limit.") }
                let copy = dup(fd)
                guard copy >= 0 else { throw posix("Duplicate directory") }
                guard let dir = fdopendir(copy) else { close(copy); throw posix("Read directory") }
                defer { closedir(dir) }
                while true {
                    errno = 0
                    guard let entry = readdir(dir) else {
                        if errno != 0 { throw posix("Enumerate directory") }
                        break
                    }
                    let name = withUnsafePointer(to: &entry.pointee.d_name) {
                        $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: entry.pointee.d_name)) {
                            String(cString: $0)
                        }
                    }
                    if name == "." || name == ".." { continue }
                    entryCount += 1
                    guard entryCount <= 100000, omissions.count < 10000 else {
                        throw Failure(message: "Backup entry or omissions limit exceeded.")
                    }
                    let path = relative.isEmpty ? name : relative + "/" + name
                    try hooks.beforeOpen?(fd, name)
                    let child = openat(fd, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
                    if child < 0 {
                        let failure = errno
                        if failure == ENOENT {
                            omissions.append(Omission(relativePath: path, reason: "vanished-before-open"))
                            continue
                        }
                        if failure == ELOOP {
                            omissions.append(Omission(relativePath: path, reason: "symbolic-link-not-followed"))
                            continue
                        }
                        throw posix("Open backup entry")
                    }
                    do {
                        defer { close(child) }
                        var info = stat()
                        guard fstat(child, &info) == 0 else { throw posix("Inspect entry") }
                        guard info.st_uid == getuid() else { throw Failure(message: "Untrusted backup entry owner.") }
                        let kind = info.st_mode & mode_t(S_IFMT)
                        if kind == mode_t(S_IFDIR) {
                            try archive.addEntry(with: "data/" + path + "/", type: .directory,
                                                 uncompressedSize: Int64(0), provider: { _, _ in Data() })
                            try walk(child, path, depth + 1)
                        } else if kind == mode_t(S_IFREG) {
                            guard info.st_nlink == 1, info.st_size >= 0 else {
                                throw Failure(message: "Hard-linked or invalid backup entry.")
                            }
                            try hooks.beforeRead?(child, path)
                            try archive.addEntry(with: "data/" + path, type: .file,
                                                 uncompressedSize: Int64(info.st_size), compressionMethod: .deflate,
                                                 bufferSize: 65536) { offset, count in
                                var bytes = Data(count: count)
                                let n = bytes.withUnsafeMutableBytes {
                                    pread(child, $0.baseAddress, count, off_t(offset))
                                }
                                guard n == count else { throw Failure(message: "Backup read failed or file changed.") }
                                return bytes
                            }
                            var after = stat()
                            guard fstat(child, &after) == 0, after.st_size == info.st_size,
                                  timestampsEqual(after, info) else {
                                throw Failure(message: "Backup file changed during read.")
                            }
                        } else {
                            throw Failure(message: "Unsupported backup entry type.")
                        }
                    }
                }
            }
            try walk(rootFD, "", 0)
            guard fsync(output) == 0 else { throw posix("Sync archive") }
            var named = stat()
            guard fstatat(parent, name, &named, AT_SYMLINK_NOFOLLOW) == 0,
                  named.st_dev == outputInfo.st_dev, named.st_ino == outputInfo.st_ino else {
                throw Failure(message: "Archive destination changed.")
            }
            success = true
            return Outcome(archive: destination, omissions: omissions)
        } catch {
            // Only the newly created private work product, never source data.
            // Deferred inode-checked unlinkat only, never path-based removal.
            throw error
        }
    }
}
