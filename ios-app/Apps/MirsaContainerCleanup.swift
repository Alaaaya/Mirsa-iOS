import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@_silgen_name("MirsaHostRoot") private func capturedHostRoot(_ kind: Int32) -> UnsafePointer<CChar>?
@_silgen_name("MirsaHostPathValid") private func capturedHostPathValid(_ path: UnsafePointer<CChar>) -> Int32

/// Descriptor-relative cleanup of disposable container storage, never persistent Library/Documents.
/// Unknown current-process files fail closed: only unchanged files from BEFORE this process are
/// eligible. This preserves legacy operations that have not migrated to managed workspaces yet.
enum MirsaContainerCleanup {
    static func hostRoot(_ kind: Int32) -> URL? {
        guard let path = capturedHostRoot(kind) else { return nil }
        return URL(fileURLWithPath: String(cString: path), isDirectory: true)
    }
    /// Pure lexical spelling conversion for the one OS container alias. Never realpath
    /// caller-controlled descendants, and never broaden this to arbitrary symlinks.
    static func canonicalHostContainerPath(_ path: String, darwinAliases: Bool) -> String {
        guard darwinAliases else { return path }
        if path == "/var" || path.hasPrefix("/var/") { return "/private" + path }
        return path
    }
    static func canonicalHostContainerURL(_ url: URL) -> URL {
        #if canImport(Darwin)
        let darwinAliases = true
        #else
        let darwinAliases = false
        #endif
        return URL(fileURLWithPath: canonicalHostContainerPath(url.standardizedFileURL.path,
                                                              darwinAliases: darwinAliases), isDirectory: true)
    }
    static func hostPathValid(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        return canonicalHostContainerURL(url).path.withCString { capturedHostPathValid($0) != 0 }
    }
    static var processStart = Date()
    static func captureProcessStart() { processStart = Date() }

    enum Scope { case temporary, caches }
    struct Result { var bytes: Int64 = 0; var removed = 0; var isPartial = false }
    private struct Identity: Equatable {
        let device: dev_t
        let inode: ino_t
        let mode: mode_t
        let size: off_t
        let modifiedSeconds: Int
        let modifiedNanos: Int
        let changedSeconds: Int
        let changedNanos: Int
        let bornSeconds: Int
        let bornNanos: Int
        init(_ s: stat) {
            device = s.st_dev; inode = s.st_ino; mode = s.st_mode; size = s.st_size
#if canImport(Darwin)
            modifiedSeconds = Int(s.st_mtimespec.tv_sec); modifiedNanos = Int(s.st_mtimespec.tv_nsec)
            changedSeconds = Int(s.st_ctimespec.tv_sec); changedNanos = Int(s.st_ctimespec.tv_nsec)
            bornSeconds = Int(s.st_birthtimespec.tv_sec); bornNanos = Int(s.st_birthtimespec.tv_nsec)
#else
            modifiedSeconds = Int(s.st_mtim.tv_sec); modifiedNanos = Int(s.st_mtim.tv_nsec)
            changedSeconds = Int(s.st_ctim.tv_sec); changedNanos = Int(s.st_ctim.tv_nsec)
            bornSeconds = Int(s.st_ctim.tv_sec); bornNanos = Int(s.st_ctim.tv_nsec)
#endif
        }
        var born: TimeInterval { Double(bornSeconds) + Double(bornNanos) / 1_000_000_000 }
        var changed: TimeInterval { Double(changedSeconds) + Double(changedNanos) / 1_000_000_000 }
    }
    private struct Link { let parent: Int32; let name: String; let identity: Identity }

    // Saved imports/exports and system-owned stores are never disposable, even if a legacy
    // version happened to put one beneath tmp or Caches. Inbox can exist before cold launch.
    private static func protected(_ name: String) -> Bool {
        let n = name.lowercased()
        return n.hasSuffix("-inbox") || n == "inbox" || n.hasPrefix("com.apple.") ||
            n.hasPrefix("com.apple-") || n.hasPrefix(".com.apple") ||
            n.hasPrefix("cfnetworkdownload") || n.hasPrefix("nsurlsession") ||
            n.hasPrefix("nsird_") || n.hasPrefix(".nsird_") || n == "webkit" || n == "snapshots" ||
            n == "temporaryitems" || n.contains("document being saved") ||
            n.hasPrefix("cache.db") || n.hasSuffix(".db") || n.hasSuffix(".db-wal") ||
            n.hasSuffix(".db-shm") ||
            ["documents", "library", "application support", "projects", "mirsa-projects",
             "personalprojects", "mirsapersonalprojects", "savedipas", "saved-ipas", "savedipa",
             "downloads", "originals", "backups", "mirsasignedexports", "aircardapps",
             "mirsaforge", "ipatweaklibrary",
             "mirsa-tweak-library", "mirsatweaklibrary", "mirsabundlefiles", "personalappslibrary", "mirsapersonalapps", "download inbox"].contains(n)
    }

    // Caches is disposable regardless of a producer's filename. Persistent stores
    // and system-owned databases remain protected by the denylist above.

    private static func info(_ parent: Int32, _ name: String) -> stat? {
        var s = stat()
        guard fstatat(parent, name, &s, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
        return s
    }
    private static func sameNode(_ a: stat, _ b: Identity) -> Bool {
        a.st_dev == b.device && a.st_ino == b.inode && (a.st_mode & S_IFMT) == (b.mode & S_IFMT)
    }
    private static func intact(_ chain: [Link]) -> Bool {
        chain.allSatisfy { link in
            guard let s = info(link.parent, link.name) else { return false }
            return sameNode(s, link.identity)
        }
    }

    /// Use the same spelling for Darwin's known aliases in roots, leases and race fixtures.
    /// Foundation may resolve /private/var back to /var, so resolvingSymlinks alone is not enough.
    /// This is lexical normalization only; openRoot still validates every actual component.
    static func canonicalDarwinPath(_ url: URL) -> String {
        var parts = url.standardizedFileURL.pathComponents.dropFirst().map { $0 }
        #if canImport(Darwin)
        if parts.first == "var" || parts.first == "tmp" { parts.insert("private", at: 0) }
        #endif
        return "/" + parts.joined(separator: "/")
    }

    /// Open EVERY path component without following links, not merely the last component.
    /// Resolve only Darwin's known /var and /tmp aliases. Arbitrary ancestor links fail closed.
    private static func openRoot(_ url: URL) -> (Int32, [Int32], [Link], String)? {
        guard url.isFileURL else { return nil }
        let canonical = canonicalDarwinPath(url)
        guard let tmp = hostRoot(0), let cache = hostRoot(1),
              canonical == canonicalDarwinPath(tmp) || canonical == canonicalDarwinPath(cache),
              hostPathValid(URL(fileURLWithPath: canonical)) else { return nil }
        let fd = open(canonical, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        var opened = stat(), named = stat()
        guard fstat(fd, &opened) == 0, lstat(canonical, &named) == 0,
              sameNode(named, Identity(opened)), hostPathValid(URL(fileURLWithPath: canonical)) else {
            close(fd); return nil
        }
        return (fd, [fd], [Link(parent: AT_FDCWD, name: canonical, identity: Identity(opened))], canonical)
    }

    /// Caller serializes this with managed begin/end/leases. No recursive removeItem, no
    /// symlink traversal, no directory removals, no unregistered new-file deletion.
    /// beforeDelete is a deterministic race fixture hook; production always leaves it nil.
    static func scan(root: URL, scope: Scope, delete: Bool, cutoff: Date,
                     protectedPaths: Set<String>, now: Date = Date(),
                     maxEntries: Int? = nil, deadline: Date? = nil,
                     beforeDelete: ((URL) -> Void)? = nil) -> Result {
        guard let (fd, descriptors, initialChain, canonical) = openRoot(root) else { return Result() }
        defer { descriptors.forEach { close($0) } }
        let blocked = protectedPaths.map { canonicalDarwinPath(URL(fileURLWithPath: $0)) }
        var result = Result()
        var visited = 0
        var rootStat = stat()
        guard fstat(fd, &rootStat) == 0 else { return result }
        let rootDevice = rootStat.st_dev
        let limit = cutoff.timeIntervalSince1970
        let openNodes = delete ? openFileNodes() : Set<String>()

        func leased(_ path: String) -> Bool {
            blocked.contains { path == $0 || path.hasPrefix($0 + "/") || $0.hasPrefix(path + "/") }
        }
        func budgetExhausted() -> Bool {
            if let maxEntries, visited >= maxEntries {
                result.isPartial = true
                return true
            }
            if let deadline, Date() >= deadline {
                result.isPartial = true
                return true
            }
            return false
        }
        func walk(_ directory: Int32, path: String, chain: [Link], depth: Int) {
            guard depth < 48, hostPathValid(root), intact(chain), !budgetExhausted() else { return }
            // dup shares directory offsets, but each descriptor is enumerated exactly once.
            let copy = dup(directory)
            guard copy >= 0 else { return }
            guard let stream = fdopendir(copy) else { close(copy); return }
            defer { closedir(stream) }
            while let entry = readdir(stream) {
                if budgetExhausted() { break }
                let name = withUnsafePointer(to: &entry.pointee.d_name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: entry.pointee.d_name)) { String(cString: $0) }
                }
                guard name != ".", name != "..", !name.contains("/") else { continue }
                visited += 1
                guard !protected(name), let s = info(directory, name), s.st_dev == rootDevice else { continue }
                let current = path + "/" + name
                let identity = Identity(s)
                let type = s.st_mode & S_IFMT
                if type == S_IFDIR {
                    let child = openat(directory, name, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
                    guard child >= 0 else { continue }
                    var opened = stat()
                    if fstat(child, &opened) == 0, sameNode(opened, identity) {
                        walk(child, path: current, chain: chain + [Link(parent: directory, name: name, identity: identity)], depth: depth + 1)
                    }
                    close(child)
                } else if type == S_IFREG {
                    result.bytes += max(0, Int64(s.st_size))
                    // ctime, NOT mtime: copied/unzipped files can preserve an ancient mtime.
                    // Also avoid unlinking a still-open URLSession/legacy file.
                    guard delete, let openNodes, now.timeIntervalSince1970 >= limit,
                          identity.changed < limit, identity.born < limit, !leased(current) else { continue }
                    let file = openat(directory, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
                    guard file >= 0 else { continue }
                    var opened = stat()
                    let matches = fstat(file, &opened) == 0 && Identity(opened) == identity
                    close(file)
                    guard matches else { continue }
                    beforeDelete?(URL(fileURLWithPath: current))
                    guard hostPathValid(root), intact(chain), let fresh = info(directory, name),
                          Identity(fresh) == identity, !leased(current),
                          !openNodes.contains(nodeKey(fresh)) else { continue }
                    if unlinkat(directory, name, 0) == 0 { result.removed += 1 }
                }
                // Symlinks and other special files are neither followed nor deleted.
            }
        }
        walk(fd, path: canonical, chain: initialChain, depth: 0)
        return result
    }

    private static func nodeKey(_ s: stat) -> String { "\(s.st_dev):\(s.st_ino)" }
    private static func openFileNodes() -> Set<String>? {
        var nodes = Set<String>()
        let maximum = getdtablesize()
        // An abnormal descriptor limit is not an excuse to scan partially and delete.
        guard maximum > 0, maximum <= 65536 else { return nil }
        for descriptor in 0..<maximum {
            var value = stat()
            if fstat(descriptor, &value) == 0 { nodes.insert(nodeKey(value)) }
        }
        return nodes
    }
}
