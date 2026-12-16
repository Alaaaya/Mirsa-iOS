import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

#if canImport(Darwin) || MIRSA_HOST_ANCHOR_CONTRACT
@_silgen_name("MirsaHostHomeDupFD")
private func inventory55HostDupFD() -> Int32
@_silgen_name("MirsaHostHomePath")
private func inventory55HostPath() -> UnsafePointer<CChar>?
#endif

/// Metadata only. Never opens a regular input file, follows a link, or claims a
/// missing path proves a dangling link. Output is JSON Lines streamed to a private FD.
enum MirsaGuestFileInventory55 {
    struct Failure: Error { let operation: String; let code: Int32 }
    struct Limits {
        var entries = 100_000
        var seconds = 8.0
        var outputBytes = 16 * 1024 * 1024
        var depth = 64
        var pathBytes = 4096
        var linkBytes = 4096
    }
    #if MIRSA_INVENTORY55_TESTING
    static var beforeStat: ((Int32, String) -> Void)?
    static var beforeDirectoryOpen: ((Int32, String) -> Void)?
    #endif
    private static let guestParts = ["Library", "Application Support", "AirCardApps", "Container", "Data"]
    private static func sensitive(_ text: String) -> Bool {
        let value = text.lowercased()
        return ["cookie", "keychain", "preferences", "credential", "password",
                "passwd", "token", "oauth", "auth", "session", "secret", "login",
                "account"].contains { value.contains($0) }
    }
    private static func errorKind(_ code: Int32) -> String {
        code == ENOENT || code == ENOTDIR ? "vanished" :
            (code == EACCES || code == EPERM ? "permission_error" : "io_error")
    }
    private static func directory(_ parent: Int32, _ component: String) throws -> Int32 {
        let fd = openat(parent, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Failure(operation: "open_directory", code: errno) }
        return fd
    }
    private static func capturedHome() throws -> URL {
        #if canImport(Darwin) || MIRSA_HOST_ANCHOR_CONTRACT
        guard let path = inventory55HostPath() else { throw Failure(operation: "host_capture_unavailable", code: EPERM) }
        return URL(fileURLWithPath: String(cString: path))
        #else
        throw Failure(operation: "explicit_fixture_home_required", code: EPERM)
        #endif
    }
    private static func pinHome(_ path: String) throws -> Int32 {
        #if canImport(Darwin) || MIRSA_HOST_ANCHOR_CONTRACT
        guard let captured = inventory55HostPath(), path == String(cString: captured) else {
            throw Failure(operation: "host_capture_mismatch", code: EPERM)
        }
        let fd = inventory55HostDupFD()
        guard fd >= 0 else { throw Failure(operation: "host_capture_invalid", code: EPERM) }
        return fd
        #else
        guard path.hasPrefix("/"), !path.utf8.contains(0) else {
            throw Failure(operation: "invalid_home", code: EINVAL)
        }
        var fd = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Failure(operation: "open_root", code: errno) }
        do {
            for part in path.split(separator: "/", omittingEmptySubsequences: true) {
                guard part != ".", part != ".." else { throw Failure(operation: "invalid_home", code: EINVAL) }
                let next = try directory(fd, String(part))
                close(fd); fd = next
            }
            return fd
        } catch { close(fd); throw error }
        #endif
    }
    private static func pin(_ home: Int32, _ parts: [String]) throws -> Int32 {
        var fd = dup(home)
        guard fd >= 0 else { throw Failure(operation: "dup", code: errno) }
        do {
            for part in parts {
                let next = try directory(fd, part)
                close(fd); fd = next
            }
            return fd
        } catch { close(fd); throw error }
    }
    static func export(bundleID: String, guestRoot: URL,
                       trustedHome: URL? = nil) throws -> URL {
        try export(bundleID: bundleID, guestRoot: guestRoot, trustedHome: try trustedHome ?? capturedHome(), limits: Limits())
    }
    // Internal overload enables deterministic bounded fixtures, not caller-controlled UI budgets.
    static func export(bundleID: String, guestRoot: URL, trustedHome: URL, limits: Limits) throws -> URL {
        guard !bundleID.isEmpty, bundleID.utf8.count <= 255,
              bundleID != ".", bundleID != "..",
              bundleID.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) ||
                  (48...57).contains($0) || $0 == 46 || $0 == 45 || $0 == 95 }),
              !sensitive(bundleID),
              limits.entries > 0, limits.seconds > 0, limits.outputBytes >= 2048,
              limits.depth > 0, limits.pathBytes > 0, limits.linkBytes > 0,
              limits.entries <= 100_000, limits.seconds <= 8,
              limits.outputBytes <= 16 * 1024 * 1024, limits.depth <= 64,
              limits.pathBytes <= 4096, limits.linkBytes <= 4096 else {
            throw Failure(operation: "invalid_input", code: EINVAL)
        }
        let homePath = trustedHome.path
        let parts = guestParts + [bundleID]
        let expected = homePath + "/" + parts.joined(separator: "/")
        guard guestRoot.path == expected, expected.utf8.count <= 4096 else {
            throw Failure(operation: "guest_root_not_exact", code: EINVAL)
        }
        let home = try pinHome(homePath)
        defer { close(home) }
        // Pin the guest before creating any output. Missing/symlink ancestors fail closed.
        let guest = try pin(home, parts)
        defer { close(guest) }
        if mkdirat(home, "Documents", 0o700) != 0 && errno != EEXIST {
            throw Failure(operation: "mkdir_documents", code: errno)
        }
        let documents = try directory(home, "Documents")
        defer { close(documents) }
        if mkdirat(documents, "Diagnostics", 0o700) != 0 && errno != EEXIST {
            throw Failure(operation: "mkdir_diagnostics", code: errno)
        }
        let diagnostics = try directory(documents, "Diagnostics")
        defer { close(diagnostics) }
        var outputDirectory = stat()
        guard fstat(diagnostics, &outputDirectory) == 0,
              outputDirectory.st_uid == geteuid(),
              outputDirectory.st_mode & 0o022 == 0 else {
            throw Failure(operation: "unsafe_diagnostics", code: EPERM)
        }
        let filename = "guest-inventory55-" + UUID().uuidString + ".jsonl"
        let output = openat(diagnostics, filename, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard output >= 0 else { throw Failure(operation: "create_output", code: errno) }
        defer { close(output) }
        let writer = Writer(fd: output, limits: limits)
        try writer.emit(["record": "header", "format": "Mirsa guest metadata 55",
                         "paths": "relative to trusted host home", "contents": "never read",
                         "link_policy": "never followed; target metadata unverified",
                         "ownership": "host-root ownership is not inferred"], terminal: true)
        try writer.walk(fd: guest, path: parts.joined(separator: "/"), depth: 0, hostRoot: false)
        if !writer.stopped {
            let appParts = ["Library", "Application Support", "AirCardApps", "Container", "Applications", bundleID + ".app"]
            do {
                let appFD = try pin(home, appParts)
                defer { close(appFD) }
                try writer.walk(fd: appFD, path: appParts.joined(separator: "/"), depth: 0, hostRoot: false)
            } catch let failure as Failure where failure.code != ENOENT {
                try writer.emit(["record": "error", "path": appParts.joined(separator: "/"),
                                 "classification": errorKind(failure.code), "errno": Int(failure.code)])
            } catch {}
        }
        for root in [["Library", "Application Support"], ["Library", "Caches"], ["tmp"]] {
            if writer.stopped { break }
            do {
                let fd = try pin(home, root)
                defer { close(fd) }
                try writer.walk(fd: fd, path: root.joined(separator: "/"), depth: 0, hostRoot: true)
            } catch let failure as Failure {
                try writer.emit(["record": "error", "path": root.joined(separator: "/"),
                                 "classification": errorKind(failure.code), "errno": Int(failure.code)])
            }
        }
        try writer.emit(["record": "summary", "entries": writer.entries, "truncated": !writer.reasons.isEmpty,
                         "truncated_reasons": writer.reasons.sorted(), "output_byte_limit": limits.outputBytes,
                         "entry_limit": limits.entries, "depth_limit": limits.depth,
                         "elapsed_seconds": ProcessInfo.processInfo.systemUptime - writer.started], terminal: true)
        guard fsync(output) == 0 else { throw Failure(operation: "fsync", code: errno) }
        return trustedHome.appendingPathComponent("Documents/Diagnostics/" + filename)
    }

    private final class Writer {
        let fd: Int32
        let limits: Limits
        let started = ProcessInfo.processInfo.systemUptime
        var entries = 0
        var bytes = 0
        var reasons = Set<String>() // Fixed vocabulary only, never one reason per path.
        var stopped = false
        init(fd: Int32, limits: Limits) { self.fd = fd; self.limits = limits }
        func budget() -> Bool {
            if ProcessInfo.processInfo.systemUptime - started >= limits.seconds {
                reasons.insert("time_limit"); stopped = true
            }
            if entries >= limits.entries { reasons.insert("entry_limit"); stopped = true }
            return !stopped
        }
        func emit(_ record: [String: Any], terminal: Bool = false) throws {
            let data = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
            // Reserve space for an explicit terminal summary even after output truncation.
            if !terminal && bytes + data.count + 1 > limits.outputBytes - 1536 {
                reasons.insert("output_byte_limit"); stopped = true; return
            }
            guard bytes + data.count + 1 <= limits.outputBytes else {
                throw Failure(operation: "terminal_output_limit", code: EFBIG)
            }
            var line = data; line.append(10)
            try line.withUnsafeBytes { raw in
                var offset = 0
                while offset < raw.count {
                    let n = write(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                    if n < 0 && errno == EINTR { continue }
                    guard n > 0 else { throw Failure(operation: "write_output", code: errno) }
                    offset += n
                }
            }
            bytes += line.count
        }
        func walk(fd: Int32, path: String, depth: Int, hostRoot: Bool) throws {
            guard budget() else { return }
            let copy = dup(fd)
            guard copy >= 0 else { try report(path, errno); return }
            guard let stream = fdopendir(copy) else { let code = errno; close(copy); try report(path, code); return }
            defer { closedir(stream) }
            while budget() {
                errno = 0
                guard let entry = readdir(stream) else {
                    if errno != 0 { try report(path, errno) }
                    break
                }
                let name: String? = withUnsafePointer(to: &entry.pointee.d_name) { pointer in
                    pointer.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: entry.pointee.d_name)) {
                        String(validatingUTF8: $0)
                    }
                }
                guard let name = name else { reasons.insert("non_utf8_path"); continue }
                if name == "." || name == ".." || sensitive(name) { continue }
                if hostRoot && name == "AirCardApps" { continue }
                let relative = path + "/" + name
                if relative.utf8.count > limits.pathBytes { reasons.insert("path_byte_limit"); continue }
                entries += 1
                #if MIRSA_INVENTORY55_TESTING
                MirsaGuestFileInventory55.beforeStat?(fd, name)
                #endif
                var metadata = stat()
                guard fstatat(fd, name, &metadata, AT_SYMLINK_NOFOLLOW) == 0 else {
                    try report(relative, errno); continue
                }
                let kind = metadata.st_mode & mode_t(S_IFMT)
                #if canImport(Darwin)
                let seconds = metadata.st_mtimespec.tv_sec
                let nanos = metadata.st_mtimespec.tv_nsec
                #else
                let seconds = metadata.st_mtim.tv_sec
                let nanos = metadata.st_mtim.tv_nsec
                #endif
                var record: [String: Any] = ["record": "entry", "path": relative,
                    "type": kind == mode_t(S_IFLNK) ? "symlink" : (kind == mode_t(S_IFDIR) ? "directory" : (kind == mode_t(S_IFREG) ? "file" : "other")),
                    "size_bytes": metadata.st_size, "mtime_seconds": seconds, "mtime_nanoseconds": nanos]
                if kind == mode_t(S_IFLNK) {
                    record["classification"] = "target_metadata_unverified"
                    var buffer = [CChar](repeating: 0, count: limits.linkBytes + 1)
                    let length = readlinkat(fd, name, &buffer, buffer.count)
                    if length < 0 {
                        record["link_read_errno"] = Int(errno)
                        record["link_read_status"] = MirsaGuestFileInventory55.errorKind(errno)
                    } else if length > limits.linkBytes {
                        record["link_target"] = "[redacted: link byte limit]"
                        reasons.insert("link_byte_limit")
                    } else {
                        let target = buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }
                        if let text = String(bytes: target, encoding: .utf8) {
                            // External/escaping/URL/query text may itself contain credentials.
                            if sensitive(text) || text.hasPrefix("/") || text.contains("..") ||
                                text.contains(":") || text.contains("?") || text.contains("#") ||
                                text.contains("=") || text.utf8.contains(where: { $0 < 32 }) {
                                record["link_target"] = "[redacted: sensitive or unconfined target]"
                            } else { record["link_target"] = text }
                        } else { record["link_target"] = "[redacted: non UTF-8 target]" }
                    }
                    var after = stat()
                    if fstatat(fd, name, &after, AT_SYMLINK_NOFOLLOW) != 0 ||
                        after.st_ino != metadata.st_ino || after.st_dev != metadata.st_dev ||
                        after.st_mode != metadata.st_mode {
                        record["link_target"] = "[redacted: entry changed]"
                        record["link_read_status"] = "entry_changed"
                    }
                }
                try emit(record)
                if stopped { return }
                if kind == mode_t(S_IFDIR) {
                    if depth + 1 >= limits.depth { reasons.insert("depth_limit"); continue }
                    do {
                        #if MIRSA_INVENTORY55_TESTING
                        MirsaGuestFileInventory55.beforeDirectoryOpen?(fd, name)
                        #endif
                        let child = try directory(fd, name)
                        defer { close(child) }
                        var actual = stat()
                        guard fstat(child, &actual) == 0, actual.st_ino == metadata.st_ino,
                              actual.st_dev == metadata.st_dev else {
                            try emit(["record": "error", "path": relative, "classification": "entry_changed"]); continue
                        }
                        try walk(fd: child, path: relative, depth: depth + 1, hostRoot: hostRoot)
                    } catch let failure as Failure { try report(relative, failure.code) }
                }
            }
        }
        func report(_ path: String, _ code: Int32) throws {
            try emit(["record": "error", "path": path,
                      "classification": MirsaGuestFileInventory55.errorKind(code), "errno": Int(code)])
        }
    }
}
