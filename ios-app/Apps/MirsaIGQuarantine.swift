import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
@_silgen_name("renameat2")
private func igRenameExclusive(_ a: Int32, _ b: UnsafePointer<CChar>, _ c: Int32, _ d: UnsafePointer<CChar>, _ flags: UInt32) -> Int32
#endif

#if canImport(Darwin) || MIRSA_HOST_ANCHOR_CONTRACT
@_silgen_name("MirsaHostHomeDupFD")
private func igq55HostDupFD() -> Int32
@_silgen_name("MirsaHostHomePath")
private func igq55HostPath() -> UnsafePointer<CChar>?
#endif

// Deliberately not wired to UI. Trusted host code must supply the actual IG data
// root, a completed private diagnostic FD, then retain Preview for confirmation.
// No guest-provided paths, automatic recovery, guest contents inspection or deletion.
// Integration MUST stop the guest and serialize all host install/delete/data jobs
// throughout preview revalidation, perform and restore. FD anchoring does not
// freeze inode contents or stop another writer renaming an ancestor. This helper
// detects bounded metadata changes but is NOT a concurrent guest filesystem lock.
final class MirsaIGQuarantine {
    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ text: String) { description = text }
    }
    struct Identity: Codable, Equatable {
        let device: UInt64
        let inode: UInt64
        let size: Int64
        let seconds: Int64
        let nanos: Int64
        let mode: UInt32
        init(_ s: stat) {
            device = UInt64(s.st_dev); inode = UInt64(s.st_ino)
            size = Int64(s.st_size); mode = UInt32(s.st_mode)
            #if canImport(Darwin)
            seconds = Int64(s.st_mtimespec.tv_sec); nanos = Int64(s.st_mtimespec.tv_nsec)
            #else
            seconds = Int64(s.st_mtim.tv_sec); nanos = Int64(s.st_mtim.tv_nsec)
            #endif
        }
    }
    struct Entry: Codable, Equatable {
        let path: String
        let identity: Identity
    }
    struct CompletedDiagnostic {
        let rootDevice: UInt64
        let rootInode: UInt64
        let completionID: UUID
        let mappingUnavailable: Bool
        fileprivate let hostPath: String
        fileprivate let guestPath: String
        fileprivate let hostRoot: Identity
        fileprivate let validated: Bool
        // Mint ONLY after the native bridge observed successful Discover completion
        // and validated its private report. Not decodable and not guest-controlled.
        // Existing report-FD initializer below provides that validation today.
        fileprivate init(root: Identity, hostRoot: Identity, host: String, guest: String) {
            self.hostRoot = hostRoot
            rootDevice = root.device; rootInode = root.inode; completionID = UUID()
            mappingUnavailable = true; hostPath = host; guestPath = guest; validated = true
        }
    }
    struct Selection: Codable, Equatable {
        let relativePath: String
        let entries: [Entry]
        let bytes: Int64
    }
    final class Preview {
        let selections: [Selection]
        let blockedReasons: [String]
        let warning = "Actual Notes read URL unavailable. Exact numeric Notes folders only. Whole Library/Caches is blocked because authentication-sensitive cache contents cannot be excluded safely."
        fileprivate let owner: UUID
        fileprivate let root: Identity
        fileprivate var used = false
        fileprivate init(_ selections: [Selection], owner: UUID, root: Identity, blocked: [String]) {
            blockedReasons = blocked
            self.selections = selections; self.owner = owner; self.root = root
        }
    }
    // Opaque, non-decodable capability. A modified on-disk receipt can never mint
    // a restore ticket. Retain tickets in host UI for one-tap session restore.
    // Restart recovery intentionally requires a future authenticated journal API.
    final class RestoreTicket {
        let quarantineName: String
        let originalPaths: [String]
        fileprivate let owner: UUID
        fileprivate let receipt: Data
        fileprivate let folder: Identity
        fileprivate let selections: [Selection]
        fileprivate init(owner: UUID, name: String, receipt: Data, folder: Identity, selections: [Selection]) {
            self.owner = owner; quarantineName = name; self.receipt = receipt
            self.folder = folder; self.selections = selections
            originalPaths = selections.map { $0.relativePath }
        }
    }
    struct MoveResult {
        let ticket: RestoreTicket
        let moved: [String]
        let failures: [String]
    }
    private struct Receipt: Codable {
        let version: Int
        let host: Identity
        let guest: Identity
        let selections: [Selection]
    }
    #if MIRSA_IGQ_TESTING
    // Fault injection only, production builds have no callback at mutation points.
    var beforeMove: ((Int) -> Void)?
    #endif
    private let lock = NSLock()
    private let owner = UUID()
    private let hostPath: String
    private let guestRelative: String
    private let hostIdentity: Identity
    private let guestIdentity: Identity
    private let maxEntries = 10000
    private let maxBytes: Int64 = 1024 * 1024 * 1024
    private let quarantine = ".mirsa-ig-quarantine"

    // Completion is bound to the exact current data inode/dev, not a checkbox
    // or a class name. This accepts only the existing discovery-only diagnostic,
    // and NEVER interprets it as an attributed Notes read URL.
    static func completedDiagnostic(canonicalHostHome: String, actualInstagramData: String,
                                    completedDiagnosticFD: Int32, trustedHostReportName: String) throws -> CompletedDiagnostic {
        let checked = try MirsaIGQuarantine(canonicalHostHome: canonicalHostHome,
            actualInstagramData: actualInstagramData, completedDiagnosticFD: completedDiagnosticFD, trustedHostReportName: trustedHostReportName)
        return CompletedDiagnostic(root: checked.guestIdentity, hostRoot: checked.hostIdentity, host: canonicalHostHome, guest: actualInstagramData)
    }

    init(canonicalHostHome: String, actualInstagramData: String, proof: CompletedDiagnostic) throws {
        hostPath = canonicalHostHome
        guard proof.validated, proof.mappingUnavailable, proof.hostPath == canonicalHostHome,
              proof.guestPath == actualInstagramData,
              actualInstagramData.hasPrefix(canonicalHostHome + "/") else { throw Failure("Diagnostic root mismatch") }
        guestRelative = String(actualInstagramData.dropFirst(canonicalHostHome.count + 1))
        let h = try Self.openAbsolute(canonicalHostHome); defer { close(h) }
        hostIdentity = try Self.identity(h)
        let g = try Self.openDirectory(h, guestRelative); defer { close(g) }
        guestIdentity = try Self.identity(g)
        guard hostIdentity.device == proof.hostRoot.device, hostIdentity.inode == proof.hostRoot.inode,
              guestIdentity.device == proof.rootDevice, guestIdentity.inode == proof.rootInode,
              guestIdentity.device == hostIdentity.device else { throw Failure("Diagnostic root replaced or cross-volume") }
    }

    init(canonicalHostHome: String, actualInstagramData: String, completedDiagnosticFD: Int32, trustedHostReportName: String) throws {
        hostPath = canonicalHostHome
        guard actualInstagramData.hasPrefix(canonicalHostHome + "/") else { throw Failure("Guest is not below canonical host home") }
        guestRelative = String(actualInstagramData.dropFirst(canonicalHostHome.count + 1))
        let host = try Self.openAbsolute(canonicalHostHome); defer { close(host) }
        hostIdentity = try Self.identity(host)
        let guest = try Self.openDirectory(host, guestRelative); defer { close(guest) }
        guestIdentity = try Self.identity(guest)
        guard guestIdentity.device == hostIdentity.device else { throw Failure("Guest and host are not on the same volume") }
        guard trustedHostReportName.hasPrefix("notes-probe-"), trustedHostReportName.hasSuffix(".txt"),
              UUID(uuidString: String(trustedHostReportName.dropFirst(12).dropLast(4))) != nil else {
            throw Failure("Trusted host diagnostic report name required")
        }
        // Name must come from the HOST default lastHostReport, never guest UI.
        // Pin its actual host provenance as well as checking the supplied FD.
        let reports = try Self.openDirectory(host, "Documents/Diagnostics"); defer { close(reports) }
        let reportFD = openat(reports, trustedHostReportName, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard reportFD >= 0 else { throw Failure("Trusted report unavailable") }; defer { close(reportFD) }
        guard try Self.identity(reportFD) == Self.identity(completedDiagnosticFD) else { throw Failure("Diagnostic FD does not match trusted host report") }
        var s = stat()
        guard fstat(completedDiagnosticFD, &s) == 0, (s.st_mode & S_IFMT) == S_IFREG,
              s.st_nlink == 1, s.st_uid == getuid(), (s.st_mode & 0o777) == 0o600,
              s.st_size > 0, s.st_size <= 32768 else { throw Failure("A private bounded completed diagnostic is required") }
        var bytes = [UInt8](repeating: 0, count: Int(s.st_size))
        let n = bytes.withUnsafeMutableBytes { pread(completedDiagnosticFD, $0.baseAddress, $0.count, 0) }
        guard n == bytes.count, let report = String(bytes: bytes, encoding: .utf8) else { throw Failure("Diagnostic read failed") }
        var after = stat()
        guard fstat(completedDiagnosticFD, &after) == 0, Identity(after) == Identity(s) else { throw Failure("Diagnostic changed") }
        let lines = report.components(separatedBy: "\n")
        let prefix = "expected_data=<GUEST_DATA> exists=yes type=directory dev=\(guestIdentity.device) inode=\(guestIdentity.inode) "
        guard lines.first == "notes_probe_version=1 mode=discovery_only",
              lines.filter({ $0.hasPrefix("expected_data=") }).count == 1,
              lines.contains(where: { $0.hasPrefix(prefix) }),
              lines.contains("actual_read_URL=UNAVAILABLE reason=no_verified_URL_bearing_boundary"),
              lines.contains("hooks_installed=0 instance_values_read=0"),
              lines.suffix(2).first == "probe_complete=yes", lines.last == "" else {
            throw Failure("Diagnostic incomplete or belongs to another data root")
        }
    }

    func preview(exactRelativePaths: [String], includeWholeCaches: Bool = false) throws -> Preview {
        lock.lock(); defer { lock.unlock() }
        let blocked = includeWholeCaches ? ["Library/Caches blocked: authentication-sensitive subtrees cannot safely be excluded without inspecting contents. Exact numeric Notes remain selectable."] : []
        guard (!exactRelativePaths.isEmpty || includeWholeCaches), exactRelativePaths.count <= 8,
              Set(exactRelativePaths).count == exactRelativePaths.count else { throw Failure("Choose 1...8 distinct existing Notes paths") }
        let (h, g) = try roots(); defer { close(g); close(h) }
        var selections: [Selection] = []
        for path in exactRelativePaths.sorted() {
            try Self.validateNotes(path)
            selections.append(try snapshot(g, path))
        }
        guard selections.reduce(0, { $0 + $1.entries.count }) <= maxEntries,
              selections.reduce(Int64(0), { $0 + $1.bytes }) <= maxBytes else { throw Failure("Combined preview exceeds bounds") }
        return Preview(selections, owner: owner, root: guestIdentity, blocked: blocked)
    }

    func perform(_ preview: Preview) throws -> MoveResult { try confirm(preview) }

    func confirm(_ preview: Preview) throws -> MoveResult {
        lock.lock(); defer { lock.unlock() }
        guard preview.owner == owner, preview.root == guestIdentity, !preview.used, !preview.selections.isEmpty else { throw Failure("Invalid or already consumed confirmation") }
        let (h, g) = try roots(); defer { close(g); close(h) }
        for item in preview.selections { guard try snapshot(g, item.relativePath) == item else { throw Failure("Preview changed; preview again") } }
        // No mutation whatsoever has occurred before this explicit confirmation.
        preview.used = true
        let q = try Self.makeDirectory(h, quarantine); defer { close(q) }
        let name = UUID().uuidString
        guard mkdirat(q, name, 0o700) == 0 else { throw Failure("Cannot create unique quarantine") }
        let dest = try Self.openDirectory(q, name); defer { close(dest) }
        let receipt = try JSONEncoder().encode(Receipt(version: 1, host: hostIdentity, guest: guestIdentity, selections: preview.selections))
        guard receipt.count <= 8 * 1024 * 1024 else { throw Failure("Receipt size bound exceeded; no guest moves attempted") }
        try Self.writeExclusive(dest, "receipt.json", receipt)
        guard fsync(dest) == 0, fsync(q) == 0, fsync(h) == 0 else { throw Failure("Cannot durably save quarantine receipt; no guest moves attempted") }
        let ticket = RestoreTicket(owner: owner, name: name, receipt: receipt, folder: try Self.identity(dest), selections: preview.selections)
        var moved: [String] = []; var errors: [String] = []
        for (i, item) in preview.selections.enumerated() {
            #if MIRSA_IGQ_TESTING
            beforeMove?(i)
            #endif
            do {
                guard try snapshot(g, item.relativePath) == item else { throw Failure("Source changed") }
                let (parent, leaf) = try Self.parent(g, item.relativePath); defer { close(parent) }
                try Self.move(parent, leaf, dest, "item-\(i)")
                moved.append(item.relativePath)
                try verifyStored(dest, "item-\(i)", item)
                guard fsync(parent) == 0, fsync(dest) == 0 else { throw Failure("Directory sync failed after move") }
            } catch {
                errors.append("\(item.relativePath): \(error)")
                // Roll back only objects that still have their exact preview identity.
                for j in (0..<moved.count).reversed() {
                    let original = preview.selections[j]
                    do {
                        try verifyStored(dest, "item-\(j)", original)
                        let (p, l) = try Self.parent(g, original.relativePath); defer { close(p) }
                        try Self.move(dest, "item-\(j)", p, l)
                        guard fsync(p) == 0, fsync(dest) == 0 else { throw Failure("Rollback directory sync failed") }
                        moved.removeAll { $0 == original.relativePath }
                    } catch { errors.append("Rollback preserved quarantine item-\(j) for \(original.relativePath): \(error)") }
                }
                break
            }
        }
        return MoveResult(ticket: ticket, moved: moved, failures: errors)
    }

    // Never overwrites a recreated destination; both copies are retained.
    func restore(_ ticket: RestoreTicket) throws -> [String] {
        lock.lock(); defer { lock.unlock() }
        guard ticket.owner == owner else { throw Failure("Unknown restore capability") }
        let (h, g) = try roots(); defer { close(g); close(h) }
        let q = try Self.openDirectory(h, quarantine + "/" + ticket.quarantineName); defer { close(q) }
        let current = try Self.identity(q)
        guard current.device == ticket.folder.device, current.inode == ticket.folder.inode else { throw Failure("Quarantine replaced") }
        guard try Self.readReceipt(q) == ticket.receipt else { throw Failure("Receipt tampered; nothing restored") }
        var conflicts: [String] = []
        for (i, item) in ticket.selections.enumerated() {
            do {
                try verifyStored(q, "item-\(i)", item)
                let (p, l) = try Self.parent(g, item.relativePath); defer { close(p) }
                try Self.move(q, "item-\(i)", p, l)
                guard fsync(p) == 0, fsync(q) == 0 else { throw Failure("Restore sync failed") }
            } catch { conflicts.append("\(item.relativePath): \(error). Both locations retained where present; choose manually, no overwrite.") }
        }
        return conflicts
    }

    private func roots() throws -> (Int32, Int32) {
        let h = try Self.openAbsolute(hostPath)
        do {
            let hi = try Self.identity(h)
            guard hi.device == hostIdentity.device, hi.inode == hostIdentity.inode else { throw Failure("Host replaced") }
            let g = try Self.openDirectory(h, guestRelative)
            let gi = try Self.identity(g)
            guard gi.device == guestIdentity.device, gi.inode == guestIdentity.inode else { close(g); throw Failure("Guest replaced") }
            return (h, g)
        } catch { close(h); throw error }
    }
    private static func components(_ path: String) throws -> [String] {
        let parts = path.components(separatedBy: "/")
        guard path.utf8.count <= 2048, !parts.isEmpty,
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0") && $0.utf8.count <= 255 }) else { throw Failure("Unsafe relative path") }
        return parts
    }
    private static func validateNotes(_ path: String) throws {
        let p = try components(path)
        guard p.count == 4, p[0] == "Library", ["Application Support", "Caches"].contains(p[1]),
              !p[2].isEmpty, p[2].utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }), p[3] == "Notes" else { throw Failure("Only exact Library/{Application Support,Caches}/<numeric>/Notes is authorized") }
    }
    private static func identity(_ fd: Int32) throws -> Identity {
        var s = stat(); guard fstat(fd, &s) == 0 else { throw Failure("fstat failed") }; return Identity(s)
    }
    private static func openAbsolute(_ path: String) throws -> Int32 {
        #if canImport(Darwin) || MIRSA_HOST_ANCHOR_CONTRACT
        guard let captured = igq55HostPath(), path == String(cString: captured) else { throw Failure("Host capture mismatch") }
        let fd = igq55HostDupFD()
        guard fd >= 0 else { throw Failure("Host capture unavailable") }
        return fd
        #else
        guard path.hasPrefix("/"), path != "/" else { throw Failure("Canonical absolute home required") }
        let root = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard root >= 0 else { throw Failure("Cannot anchor filesystem") }; defer { close(root) }
        return try openDirectory(root, String(path.dropFirst()))
        #endif
    }
    private static func openDirectory(_ root: Int32, _ path: String) throws -> Int32 {
        let parts = try components(path)
        var fd = dup(root); guard fd >= 0 else { throw Failure("Cannot duplicate anchor") }
        for p in parts {
            let next = openat(fd, p, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            close(fd)
            guard next >= 0 else { throw Failure("Directory missing or unsafe: \(path)") }
            fd = next
        }
        return fd
    }
    private static func parent(_ root: Int32, _ path: String) throws -> (Int32, String) {
        let p = try components(path)
        let fd = p.count == 1 ? dup(root) : try openDirectory(root, p.dropLast().joined(separator: "/"))
        guard fd >= 0 else { throw Failure("Cannot pin parent") }; return (fd, p.last!)
    }
    private static func makeDirectory(_ root: Int32, _ name: String) throws -> Int32 {
        if mkdirat(root, name, 0o700) != 0 && errno != EEXIST { throw Failure("Cannot create private quarantine") }
        let fd = try openDirectory(root, name)
        var s = stat()
        guard fstat(fd, &s) == 0, s.st_uid == getuid(), (s.st_mode & 0o777) == 0o700 else { close(fd); throw Failure("Quarantine must be private") }
        return fd
    }
    private static func move(_ from: Int32, _ source: String, _ to: Int32, _ destination: String) throws {
        let rc = source.withCString { a in destination.withCString { b in
            #if canImport(Darwin)
            return renameatx_np(from, a, to, b, UInt32(RENAME_EXCL))
            #else
            return igRenameExclusive(from, a, to, b, 1)
            #endif
        } }
        guard rc == 0 else { throw Failure("Exclusive atomic rename failed errno=\(errno); destination never overwritten") }
    }
    private static func sensitive(_ name: String) -> Bool {
        let n = name.lowercased()
        return ["auth", "token", "cookie", "session", "login", "account", "credential", "secret", "keychain", "preferences", "documents", "password"].contains { n.contains($0) }
    }
    private func snapshot(_ guest: Int32, _ path: String) throws -> Selection {
        let fd = try Self.openDirectory(guest, path); defer { close(fd) }
        var entries: [Entry] = []; var bytes: Int64 = 0
        let device = try Self.identity(fd).device
        func walk(_ dir: Int32, _ relative: String, _ depth: Int) throws {
            guard depth <= 24 else { throw Failure("Depth bound exceeded") }
            let before = try Self.identity(dir)
            entries.append(Entry(path: relative, identity: before))
            guard entries.count <= maxEntries else { throw Failure("Entry bound exceeded") }
            guard let stream = fdopendir(dup(dir)) else { throw Failure("Cannot enumerate pinned directory") }
            defer { closedir(stream) }
            errno = 0
            while let ent = readdir(stream) {
                let name = withUnsafePointer(to: &ent.pointee.d_name) { pointer in
                    pointer.withMemoryRebound(to: CChar.self, capacity: 256) { String(cString: $0) }
                }
                if name == "." || name == ".." { continue }
                guard !Self.sensitive(name) else { throw Failure("Authentication-sensitive basename blocked: \(path)/\(relative)/\(name)") }
                _ = try Self.components(name)
                var s = stat()
                guard fstatat(dir, name, &s, AT_SYMLINK_NOFOLLOW) == 0, UInt64(s.st_dev) == device else { throw Failure("Entry changed or crosses volume") }
                let rel = relative.isEmpty ? name : relative + "/" + name
                guard path.utf8.count + rel.utf8.count + 1 <= 2048 else { throw Failure("Relative path bound exceeded") }
                if (s.st_mode & S_IFMT) == S_IFDIR {
                    let child = try Self.openDirectory(dir, name); defer { close(child) }
                    guard try Self.identity(child) == Identity(s) else { throw Failure("Directory changed") }
                    try walk(child, rel, depth + 1)
                } else {
                    guard (s.st_mode & S_IFMT) == S_IFREG, s.st_nlink == 1, s.st_size >= 0 else { throw Failure("Symlink, hardlink or special entry blocked: \(rel)") }
                    entries.append(Entry(path: rel, identity: Identity(s)))
                    bytes += Int64(s.st_size)
                    guard entries.count <= maxEntries, bytes <= maxBytes else { throw Failure("Preview bound exceeded") }
                }
                errno = 0
            }
            guard errno == 0, try Self.identity(dir) == before else { throw Failure("Enumeration failed or directory changed") }
        }
        try walk(fd, "", 0)
        return Selection(relativePath: path, entries: entries.sorted { $0.path < $1.path }, bytes: bytes)
    }
    private func verifyStored(_ fd: Int32, _ name: String, _ original: Selection) throws {
        let stored = try snapshot(fd, name)
        guard stored.entries == original.entries, stored.bytes == original.bytes else { throw Failure("Stored identity/content metadata changed; manual recovery required") }
    }
    private static func writeExclusive(_ dir: Int32, _ path: String, _ data: Data) throws {
        let fd = openat(dir, path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure("Receipt creation failed") }; defer { close(fd) }
        try data.withUnsafeBytes { b in
            var offset = 0
            while offset < b.count {
                let n = write(fd, b.baseAddress!.advanced(by: offset), b.count - offset)
                guard n > 0 else { throw Failure("Receipt write failed") }; offset += n
            }
        }
        guard fsync(fd) == 0 else { throw Failure("Receipt sync failed") }
    }
    private static func readReceipt(_ dir: Int32) throws -> Data {
        let fd = openat(dir, "receipt.json", O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw Failure("Receipt missing") }; defer { close(fd) }
        var s = stat()
        guard fstat(fd, &s) == 0, (s.st_mode & S_IFMT) == S_IFREG, s.st_nlink == 1,
              s.st_uid == getuid(), (s.st_mode & 0o777) == 0o600,
              s.st_size > 0, s.st_size <= 8 * 1024 * 1024 else { throw Failure("Unsafe receipt") }
        var b = [UInt8](repeating: 0, count: Int(s.st_size))
        let n = b.withUnsafeMutableBytes { pread(fd, $0.baseAddress, $0.count, 0) }
        guard n == b.count else { throw Failure("Receipt truncated") }
        return Data(b)
    }
}
