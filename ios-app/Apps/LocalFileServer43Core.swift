import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
@_silgen_name("renameat2")
private func localFilesRename43(_ old: Int32, _ oldName: UnsafePointer<CChar>, _ new: Int32, _ newName: UnsafePointer<CChar>, _ flags: UInt32) -> Int32
#endif

struct LocalFileServer43Failure: Error {
    let status: Int
    init(_ status: Int) { self.status = status }
}

/// Synchronous request-scoped leases bridge the socket queue and native main-actor
/// ownership. Exclusive entry never waits on a socket or holds a lock across await.
final class LocalFileServer43NativeFence {
    static let shared = LocalFileServer43NativeFence()
    private let lock = NSLock()
    private var exclusive = false
    private var writers = 0
    func beginMutation() throws {
        lock.lock(); defer { lock.unlock() }
        guard !exclusive else { throw LocalFileServer43Failure(423) }
        writers += 1
    }
    func endMutation() { lock.lock(); writers -= 1; lock.unlock() }
    func beginExclusive() throws {
        lock.lock(); defer { lock.unlock() }
        guard !exclusive, writers == 0 else { throw LocalFileServer43Failure(423) }
        exclusive = true
    }
    func endExclusive() { lock.lock(); exclusive = false; lock.unlock() }
}

/// Share user folders, never native state or an ancestor exposing that state.
/// Resolve aliases on BOTH sides, with path components rather than string prefixes.
enum LocalFileServer43RootPolicy {
    static var protectedRoots: [URL] {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)
        let documents = fm.urls(for: .documentDirectory, in: .userDomainMask)
        guard !support.isEmpty, !documents.isEmpty else { return [] }
        return support + documents.flatMap { base in
            ["Projects", "PortableFiles43"].map { base.appendingPathComponent($0) }
        }
    }
    private static func canonicalComponents(_ url: URL) throws -> [String] {
        var cursor = url.standardizedFileURL
        var missing: [String] = []
        while true {
            if let resolved = realpath(cursor.path, nil) {
                defer { free(resolved) }
                return URL(fileURLWithPath: String(cString: resolved)).pathComponents + missing.reversed()
            }
            // Missing future roots are still protected. Never accept an unreadable,
            // dangling or cyclic link as merely a nonexistent tail.
            guard errno == ENOENT else { throw LocalFileServer43Failure(403) }
            var info = stat()
            guard lstat(cursor.path, &info) != 0, errno == ENOENT,
                  cursor.path != "/" else { throw LocalFileServer43Failure(403) }
            missing.append(cursor.lastPathComponent)
            cursor.deleteLastPathComponent()
        }
    }
    static func validate(_ root: URL, protectedRoots: [URL] = protectedRoots) throws {
        guard root.isFileURL, !protectedRoots.isEmpty else { throw LocalFileServer43Failure(403) }
        let selected = try canonicalComponents(root)
        for protected in protectedRoots {
            guard protected.isFileURL else { throw LocalFileServer43Failure(403) }
            let native = try canonicalComponents(protected)
            guard !selected.starts(with: native), !native.starts(with: selected) else {
                throw LocalFileServer43Failure(403)
            }
        }
    }
}

/// Revocation is visible immediately, even while the serial socket queue is busy copying.
/// The same lock fences final publication against invalidate returning.
final class LocalFileServer43Lifetime {
    private let lock = NSLock()
    private var valid = true
    var active: Bool { lock.lock(); defer { lock.unlock() }; return valid }
    func invalidate() { lock.lock(); valid = false; lock.unlock() }
    func check() throws {
        guard active else { throw LocalFileServer43Failure(410) }
    }
    func publish(_ operation: () throws -> Void) throws {
        lock.lock(); defer { lock.unlock() }
        guard valid else { throw LocalFileServer43Failure(410) }
        try operation()
    }
}

/// Descriptor-relative operations never follow links, including intermediate directories.
/// A private serial session queue owns this object and all operations.
final class LocalFileServer43Storage {
    private let root: Int32
    let lifetime: LocalFileServer43Lifetime
    private let copyBudget: Int
    private let copySeconds: TimeInterval
    init(root url: URL, lifetime: LocalFileServer43Lifetime = LocalFileServer43Lifetime(),
         copyBudget: Int = LocalFileServer43Request.maximumBody, copySeconds: TimeInterval = 15) throws {
        self.lifetime = lifetime
        self.copyBudget = copyBudget
        self.copySeconds = copySeconds
        try LocalFileServer43RootPolicy.validate(url)
        let opened = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard opened >= 0 else { throw LocalFileServer43Failure(403) }
        do { try Self.validateRoot(opened) } catch { close(opened); throw error }
        root = opened
    }
    deinit { close(root) }

    /// Check the opened descriptor, not a stale selection URL. Renaming an idle
    /// shared directory into protected state must revoke the existing session too.
    private func validateRoot() throws { try Self.validateRoot(root) }
    private static func validateRoot(_ root: Int32) throws {
        let path: String
        #if canImport(Darwin)
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(root, F_GETPATH, &buffer) == 0 else { throw LocalFileServer43Failure(403) }
        path = String(cString: buffer)
        #else
        guard let actual = try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/fd/" + String(root)),
              !actual.hasSuffix(" (deleted)") else { throw LocalFileServer43Failure(403) }
        path = actual
        #endif
        try LocalFileServer43RootPolicy.validate(URL(fileURLWithPath: path))
        var opened = stat(), current = stat()
        guard fstat(root, &opened) == 0, lstat(path, &current) == 0,
              opened.st_dev == current.st_dev, opened.st_ino == current.st_ino,
              (current.st_mode & S_IFMT) == S_IFDIR else { throw LocalFileServer43Failure(403) }
    }
    private func beginMutation() throws {
        try LocalFileServer43NativeFence.shared.beginMutation()
        do { try validateRoot(); try lifetime.check() }
        catch { LocalFileServer43NativeFence.shared.endMutation(); throw error }
    }

    static func components(_ encoded: String) throws -> [String] {
        guard encoded.hasPrefix("/"), !encoded.contains("#"),
              let decoded = encoded.removingPercentEncoding,
              !decoded.contains("\\"), !decoded.contains("%"),
              !decoded.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else {
            throw LocalFileServer43Failure(400)
        }
        let parts = decoded.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !parts.contains(".") && !parts.contains(".."),
              parts.allSatisfy({ $0.utf8.count <= 255 }) else { throw LocalFileServer43Failure(403) }
        return parts
    }

    private func directory(_ parts: [String]) throws -> Int32 {
        try validateRoot()
        var fd = openat(root, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw LocalFileServer43Failure(500) }
        for part in parts {
            let next = openat(fd, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            close(fd)
            guard next >= 0 else { throw LocalFileServer43Failure(403) }
            fd = next
        }
        return fd
    }
    private func parent(_ parts: [String]) throws -> (Int32, String) {
        guard let name = parts.last else { throw LocalFileServer43Failure(403) }
        return (try directory(Array(parts.dropLast())), name)
    }
    func read(_ parts: [String]) throws -> FileHandle {
        let fd: Int32
        if parts.isEmpty { throw LocalFileServer43Failure(405) }
        let (dir, name) = try parent(parts)
        defer { close(dir) }
        fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw LocalFileServer43Failure(404) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            close(fd); throw LocalFileServer43Failure(403)
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }
    struct Entry {
        let name: String
        let directory: Bool
        let size: Int64
    }
    func entry(_ parts: [String]) throws -> Entry {
        try validateRoot()
        if parts.isEmpty { return Entry(name: "", directory: true, size: 0) }
        let (dir, name) = try parent(parts)
        defer { close(dir) }
        var info = stat()
        guard fstatat(dir, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw LocalFileServer43Failure(404) }
        let kind = info.st_mode & S_IFMT
        guard kind == S_IFDIR || kind == S_IFREG else { throw LocalFileServer43Failure(403) }
        return Entry(name: name, directory: kind == S_IFDIR, size: Int64(info.st_size))
    }
    func list(_ parts: [String]) throws -> [Entry] {
        let fd = try directory(parts)
        guard let stream = fdopendir(fd) else { close(fd); throw LocalFileServer43Failure(500) }
        defer { closedir(stream) }
        var entries: [Entry] = []
        while let item = readdir(stream) {
            try lifetime.check()
            let name = withUnsafePointer(to: &item.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) { String(cString: $0) }
            }
            if name == "." || name == ".." || name.hasPrefix(".mirsa-transfer-") { continue }
            if let info = try? entry(parts + [name]) { entries.append(info) }
            guard entries.count <= 10_000 else { throw LocalFileServer43Failure(507) }
        }
        return entries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    func mkdir(_ parts: [String]) throws {
        try beginMutation()
        defer { LocalFileServer43NativeFence.shared.endMutation() }
        let (fd, name) = try parent(parts)
        defer { close(fd) }
        try lifetime.publish {
            try validateRoot()
            guard mkdirat(fd, name, 0o700) == 0 else { throw LocalFileServer43Failure(409) }
        }
    }
    func put(_ parts: [String], source: URL) throws {
        try beginMutation()
        defer { LocalFileServer43NativeFence.shared.endMutation() }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        try atomicCopy(parts, input: input)
    }
    private func atomicCopy(_ parts: [String], input: FileHandle) throws {
        let deadline = ProcessInfo.processInfo.systemUptime + copySeconds
        func check() throws {
            try lifetime.check()
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw LocalFileServer43Failure(408) }
        }
        try check()
        let (fd, name) = try parent(parts)
        defer { close(fd) }
        let temporary = ".mirsa-transfer-" + UUID().uuidString
        let out = openat(fd, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard out >= 0 else { throw LocalFileServer43Failure(507) }
        defer { close(out); unlinkat(fd, temporary, 0) }
        var written = 0
        while true {
            try check()
            guard let data = try input.read(upToCount: 65_536), !data.isEmpty else { break }
            // Count actual bytes, never trust a size snapshot of a growing local file.
            guard data.count <= copyBudget - written else { throw LocalFileServer43Failure(507) }
            try data.withUnsafeBytes { buffer in
                var offset = 0
                while offset < buffer.count {
                    try check()
                    let count = write(out, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                    if count < 0 && errno == EINTR { continue }
                    guard count > 0 else { throw LocalFileServer43Failure(507) }
                    offset += count
                    written += count
                }
            }
        }
        try check()
        // Atomic no-overwrite publication and revocation are ordered by one lock.
        try lifetime.publish {
            try validateRoot()
            guard linkat(fd, temporary, fd, name, 0) == 0 else { throw LocalFileServer43Failure(412) }
        }
    }
    func remove(_ parts: [String]) throws {
        try beginMutation()
        defer { LocalFileServer43NativeFence.shared.endMutation() }
        let info = try entry(parts)
        let (fd, name) = try parent(parts)
        defer { close(fd) }
        // Collections must be empty. No recursive delete outside the visible selection.
        try lifetime.publish {
            try validateRoot()
            guard unlinkat(fd, name, info.directory ? AT_REMOVEDIR : 0) == 0 else { throw LocalFileServer43Failure(409) }
        }
    }
    func transfer(_ from: [String], to: [String], move: Bool) throws {
        try beginMutation()
        defer { LocalFileServer43NativeFence.shared.endMutation() }
        guard from != to, !to.starts(with: from) else { throw LocalFileServer43Failure(409) }
        try lifetime.check()
        let info = try entry(from)
        if move {
            let (source, sourceName) = try parent(from)
            defer { close(source) }
            let (destination, destinationName) = try parent(to)
            defer { close(destination) }
            try lifetime.publish {
            try validateRoot()
            #if canImport(Darwin)
            let result = renameatx_np(source, sourceName, destination, destinationName, UInt32(RENAME_EXCL))
            #else
            let result = localFilesRename43(source, sourceName, destination, destinationName, 1)
            #endif
            guard result == 0 else { throw LocalFileServer43Failure(412) }
            }
            return
        }
        // COPY supports ordinary files. Collections are never recursively followed.
        guard !info.directory else { throw LocalFileServer43Failure(405) }
        let input = try read(from)
        defer { try? input.close() }
        try atomicCopy(to, input: input)
    }
}

struct LocalFileServer43Request {
    let method: String
    let target: String
    let headers: [String: String]
    let length: Int
    static let maximumBody = 1_073_741_824
    static func parse(_ data: Data) throws -> Self {
        guard data.count <= 16_384, let text = String(data: data, encoding: .utf8) else { throw LocalFileServer43Failure(431) }
        let lines = text.components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ", omittingEmptySubsequences: false)
        guard first.count == 3, first[2] == "HTTP/1.1", first[1].hasPrefix("/"),
              !first[1].contains("#") else { throw LocalFileServer43Failure(400) }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard !line.isEmpty, line.first != " ", line.first != "\t",
                  let colon = line.firstIndex(of: ":") else { throw LocalFileServer43Failure(400) }
            let name = String(line[..<colon]).lowercased()
            guard !name.isEmpty, name.utf8.allSatisfy({ (97...122).contains($0) || $0 == 45 }),
                  headers[name] == nil else { throw LocalFileServer43Failure(400) }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !value.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else { throw LocalFileServer43Failure(400) }
            headers[name] = value
        }
        guard headers["host"] != nil, headers["transfer-encoding"] == nil,
              headers["expect"] == nil else { throw LocalFileServer43Failure(400) }
        let rawLength = headers["content-length"] ?? "0"
        guard !rawLength.isEmpty, rawLength.utf8.allSatisfy({ (48...57).contains($0) }),
              let length = Int(rawLength), length <= maximumBody else { throw LocalFileServer43Failure(413) }
        guard !(headers["content-type"] ?? "").lowercased().hasPrefix("multipart/") else {
            // Browser uploads use raw PUT or POST, never ambiguous multipart framing.
            throw LocalFileServer43Failure(415)
        }
        return Self(method: String(first[0]), target: String(first[1]), headers: headers, length: length)
    }
}

final class LocalFileServer43Session {
    let storage: LocalFileServer43Storage
    let token: String
    private let lifetime = LocalFileServer43Lifetime()
    var active: Bool { lifetime.active }
    var authority = ""
    init(root: URL, token: String) throws {
        storage = try LocalFileServer43Storage(root: root, lifetime: lifetime)
        self.token = token
    }
    func invalidate() { lifetime.invalidate() }
    func authorize(_ request: LocalFileServer43Request) throws -> String {
        guard active else { throw LocalFileServer43Failure(410) }
        guard !authority.isEmpty, request.headers["host"] == authority else { throw LocalFileServer43Failure(403) }
        if let origin = request.headers["origin"], origin != "http://" + authority { throw LocalFileServer43Failure(403) }
        if let fetch = request.headers["sec-fetch-site"], fetch != "same-origin" && fetch != "none" {
            throw LocalFileServer43Failure(403)
        }
        // The unpredictable URL capability also works with ordinary WebDAV clients.
        let prefix = "/s/" + token
        let path = request.target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)[0]
        guard path == prefix || path.hasPrefix(prefix + "/") else { throw LocalFileServer43Failure(401) }
        return String(path.dropFirst(prefix.count)).isEmpty ? "/" : String(path.dropFirst(prefix.count))
    }
    func destination(_ value: String) throws -> [String] {
        let path: String
        if value.hasPrefix("/") { path = value }
        else {
            guard let url = URLComponents(string: value), url.scheme == "http",
                  url.user == nil, url.password == nil, url.host != nil,
                  let base = URLComponents(string: "http://" + authority),
                  url.host == base.host, url.port == base.port, url.query == nil, url.fragment == nil else {
                throw LocalFileServer43Failure(403)
            }
            path = url.percentEncodedPath
        }
        let req = LocalFileServer43Request(method: "MOVE", target: path, headers: ["host": authority], length: 0)
        return try LocalFileServer43Storage.components(authorize(req))
    }
    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
    func href(_ parts: [String]) -> String {
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        return "/s/" + token + "/" + parts.map { $0.addingPercentEncoding(withAllowedCharacters: safe)! }.joined(separator: "/")
    }
}
