#if os(Linux)
import Foundation
import Glibc
#else
import Foundation
import Darwin
#endif

/// Uncompressed, length-delimited files. No archive decoder, links or executable metadata.
/// Callers must suspend project writers for the duration of export/restore.
enum PortableBackup43 {
    enum Failure: Error { case invalid, limit, forbidden, integrity, rollback(URL) }
    enum Section: String, Codable, CaseIterable { case settings, workspaces, lists, staged, files }
    struct Entry: Codable { let section: Section; let path: String; let size: Int; let sha256: String }
    struct Manifest: Codable { let version: Int; let entries: [Entry] }
    typealias Digest = (Data) -> String
    static let magic = Data("MIRSA43\n".utf8)
    static let maxFile = 128 * 1024 * 1024
    static let maxTotal = 512 * 1024 * 1024
    static let maxManifest = 2 * 1024 * 1024
    static let maxEntries = 10_000
    static let fm = FileManager.default
    /// Normalize only the OS-owned alias, never user-controlled directory links.
    static func systemContainerURL(_ url: URL) -> URL {
        #if os(iOS) || os(macOS)
        let target = try? fm.destinationOfSymbolicLink(atPath: "/var")
        if url.path.hasPrefix("/var/"), target == "private/var" || target == "/private/var" {
            return URL(fileURLWithPath: "/private" + url.path)
        }
        #endif
        return url
    }

    static func safePath(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return !path.isEmpty && path.utf8.count <= 1024 && parts.count <= 32 &&
            !path.contains("\\") && !path.contains(":") &&
            !path.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) &&
            path.utf8.elementsEqual(path.precomposedStringWithCanonicalMapping.utf8) &&
            parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." && !$0.hasPrefix(".") && $0.utf8.count <= 240 }
    }
    /// Defense in depth, not a content classifier. Only user-selected nonsecret workspaces belong here.
    static func permitted(_ path: String) -> Bool {
        guard safePath(path) else { return false }
        let lower = path.lowercased()
        let denied = ["p12", "pfx", "pem", "key", "jks", "keystore", "mobileprovision", "provisionprofile", "cer", "der", "crt"]
        return !denied.contains((lower as NSString).pathExtension) &&
            !lower.split(separator: "/").contains { part in
                ["credential", "password", "secret", "keychain", "pairing", "certificate", "privatekey", "private-key", "auth-token"].contains { part.contains($0) }
            }
    }
    static func identity(_ section: Section, _ path: String) -> String {
        // Reject ambiguous case mappings even on case-sensitive test filesystems.
        section.rawValue + "/" + path.lowercased()
    }
    static func checkedRoot(_ root: URL) throws {
        guard root.isFileURL, root.path.hasPrefix("/"), !root.pathComponents.contains(".."),
              !root.pathComponents.contains(".") else { throw Failure.forbidden }
        var current = URL(fileURLWithPath: "/", isDirectory: true)
        // Foundation standardization can turn /private/var back into the /var symlink.
        // Use only the explicit OS-prefix mapping, retaining every user component.
        for component in systemContainerURL(root).pathComponents.dropFirst() {
            current.appendPathComponent(component)
            let attrs = try fm.attributesOfItem(atPath: current.path)
            guard attrs[.type] as? FileAttributeType == .typeDirectory else { throw Failure.forbidden }
        }
    }
    /// Resolve every ancestor with openat/no-follow, not just the final component.
    static func regularDescriptor(_ file: URL) throws -> Int32 {
        guard file.isFileURL, file.path.hasPrefix("/"), !file.pathComponents.contains("..") else { throw Failure.forbidden }
        var parent = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard parent >= 0 else { throw Failure.forbidden }
        defer { close(parent) }
        let parts = systemContainerURL(file).pathComponents.dropFirst()
        for part in parts.dropLast() {
            let next = openat(parent, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { throw Failure.forbidden }
            close(parent); parent = next
        }
        guard let name = parts.last else { throw Failure.forbidden }
        let fd = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.forbidden }
        return fd
    }
    static func regularData(_ file: URL, limit: Int = maxFile) throws -> Data {
        let fd = try regularDescriptor(file)
        guard fd >= 0 else { throw Failure.forbidden }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1,
              info.st_size >= 0, info.st_size <= limit else { throw Failure.limit }
        let input = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        var data = Data()
        while true {
            let next = try input.read(upToCount: min(65536, limit - data.count + 1)) ?? Data()
            if next.isEmpty { break }
            guard next.count <= limit - data.count else { throw Failure.limit }
            data.append(next)
        }
        guard data.count == info.st_size else { throw Failure.integrity }
        return data
    }
    static func exact(_ input: FileHandle, _ count: Int) throws -> Data {
        guard count >= 0, count <= maxFile else { throw Failure.limit }
        var result = Data()
        while result.count < count {
            let chunk = try input.read(upToCount: min(65536, count - result.count)) ?? Data()
            guard !chunk.isEmpty else { throw Failure.invalid }
            result.append(chunk)
        }
        return result
    }
    static func encodeManifest(_ manifest: Manifest) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(manifest)
    }
    static func validate(_ manifest: Manifest) throws {
        guard manifest.version == 1, manifest.entries.count <= maxEntries else { throw Failure.invalid }
        var used = Set<String>(), total = 0
        for entry in manifest.entries {
            guard permitted(entry.path), entry.size >= 0, entry.size <= maxFile,
                  entry.sha256.count == 64, entry.sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  used.insert(identity(entry.section, entry.path)).inserted else { throw Failure.invalid }
            total += entry.size
            guard total <= maxTotal else { throw Failure.limit }
        }
        // A file may not be an ancestor of another file.
        for key in used {
            var parts = key.split(separator: "/").map(String.init)
            while parts.count > 2 {
                parts.removeLast()
                guard !used.contains(parts.joined(separator: "/")) else { throw Failure.invalid }
            }
        }
    }
    /// Bound names by components after OS-prefix mapping, never by blind byte slicing.
    /// Do not resolve arbitrary links here: callers still inspect their original filesystem nodes.
    static func relativePath(_ file: URL, in root: URL) throws -> String {
        let base = systemContainerURL(root).pathComponents
        let components = systemContainerURL(file).pathComponents
        guard !base.contains(".."), !components.contains(".."),
              !base.contains("."), !components.contains("."),
              components.count > base.count, components.starts(with: base) else { throw Failure.forbidden }
        let relative = components.dropFirst(base.count).joined(separator: "/")
        guard safePath(relative) else { throw Failure.forbidden }
        return relative
    }
    static func walk(_ suppliedRoot: URL) throws -> [(String, URL)] {
        try checkedRoot(suppliedRoot)
        let root = systemContainerURL(suppliedRoot)
        var enumerationError: Error?
        guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: nil, options: [], errorHandler: { _, error in enumerationError = error; return false }) else { throw Failure.invalid }
        var result: [(String, URL)] = [], count = 0
        for case let file as URL in walker {
            count += 1
            guard count <= maxEntries * 2 else { throw Failure.limit }
            let relative = try relativePath(file, in: root)
            let attrs = try fm.attributesOfItem(atPath: file.path)
            let type = attrs[.type] as? FileAttributeType
            guard type == .typeDirectory || type == .typeRegular else { throw Failure.forbidden }
            guard safePath(relative) else { throw Failure.forbidden }
            if !permitted(relative) { if type == .typeDirectory { walker.skipDescendants() }; continue }
            if type == .typeRegular { result.append((relative, file)) }
        }
        if let enumerationError { throw enumerationError }
        return result.sorted { $0.0 < $1.0 }
    }
    static func export(roots: [Section: URL], to destination: URL, digest: Digest) throws {
        let staging = systemContainerURL(fm.temporaryDirectory).appendingPathComponent("portable43-" + UUID().uuidString)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }
        var entries: [Entry] = [], payloads: [URL] = [], total = 0
        for section in Section.allCases {
            guard let root = roots[section] else { continue }
            for (path, source) in try walk(root) {
                let data = try regularData(source)
                total += data.count
                guard total <= maxTotal, entries.count < maxEntries else { throw Failure.limit }
                let snapshot = staging.appendingPathComponent(String(entries.count))
                try data.write(to: snapshot, options: .atomic)
                entries.append(Entry(section: section, path: path, size: data.count, sha256: digest(data)))
                payloads.append(snapshot)
            }
        }
        let manifest = Manifest(version: 1, entries: entries)
        try validate(manifest)
        let header = try encodeManifest(manifest)
        guard header.count <= maxManifest else { throw Failure.limit }
        // Never truncate a pre-existing output, including symlinks.
        let fd = open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        guard fd >= 0 else { throw Failure.forbidden }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try output.write(contentsOf: magic)
            let length = UInt32(header.count)
            try output.write(contentsOf: Data([UInt8((length >> 24) & 255), UInt8((length >> 16) & 255), UInt8((length >> 8) & 255), UInt8(length & 255)]))
            try output.write(contentsOf: header)
            for payload in payloads { try output.write(contentsOf: regularData(payload)) }
            try output.synchronize(); try output.close()
        } catch { try? output.close(); try? fm.removeItem(at: destination); throw error }
    }
    /// Validates the complete input before touching live data. Root replacement preserves unrelated files.
    /// The transaction directory survives a failed rollback for explicit recovery; never silently discard it.
    struct Journal: Codable { let version: Int; let roots: [String: String] }
    static func transactionBase(_ supplied: URL?) throws -> URL {
        let base = systemContainerURL(supplied ?? fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MirsaPortableTransactions43", isDirectory: true))
        try checkedRoot(base.deletingLastPathComponent())
        if !fm.fileExists(atPath: base.path) { try fm.createDirectory(at: base, withIntermediateDirectories: false) }
        try checkedRoot(base)
        return base
    }
    static func syncFile(_ file: URL) throws {
        let fd = try regularDescriptor(file); defer { close(fd) }
        guard fsync(fd) == 0 else { throw Failure.integrity }
    }
    /// Must run under the host writer lease BEFORE native stores open, with the full configured root map.
    /// No live paths are trusted from disk unless they exactly match that host allowlist.
    static func recoverTransactions(roots: [Section: URL], transactionRoot: URL? = nil,
                                    afterRecoveryStep: ((String) -> Void)? = nil) throws {
        let base = try transactionBase(transactionRoot)
        for directory in try fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil) {
            guard directory.lastPathComponent.hasPrefix("txn-"), UUID(uuidString: String(directory.lastPathComponent.dropFirst(4))) != nil else { throw Failure.invalid }
            try checkedRoot(directory)
            let record = directory.appendingPathComponent("journal.json")
            // Staging never mutates live roots before the journal is persisted.
            guard fm.fileExists(atPath: record.path) else { try fm.removeItem(at: directory); continue }
            let journal = try JSONDecoder().decode(Journal.self, from: regularData(record, limit: 16384))
            guard journal.version == 1, !journal.roots.isEmpty, journal.roots.count <= Section.allCases.count else { throw Failure.invalid }
            var verified: [Section: URL] = [:]
            for (name, path) in journal.roots {
                guard let section = Section(rawValue: name), let target = roots[section], target.path == path else { throw Failure.forbidden }
                try checkedRoot(target.deletingLastPathComponent())
                verified[section] = target
            }
            let committed = directory.appendingPathComponent("committed")
            let complete = try fm.fileExists(atPath: committed.path) && (try regularData(committed, limit: 64)) == Data("COMMITTED43\n".utf8)
            if !complete {
                for section in Section.allCases.reversed() where verified[section] != nil {
                    let old = directory.appendingPathComponent("old-" + section.rawValue), target = verified[section]!
                    if fm.fileExists(atPath: old.path) {
                        try checkedRoot(old)
                        if fm.fileExists(atPath: target.path) {
                            try checkedRoot(target); try fm.removeItem(at: target)
                            afterRecoveryStep?("remove-target")
                        }
                        try fm.moveItem(at: old, to: target)
                        afterRecoveryStep?("restore-old")
                    }
                }
            }
            try fm.removeItem(at: directory)
        }
    }
    /// Verify the entire immutable provider snapshot before presenting native restore consent.
    /// Only the two curated index payloads are returned; no live root is accessed.
    static func inspect(from source: URL, digest: Digest) throws -> (manifest: Manifest, indexes: [Section: Data]) {
        let fd = try regularDescriptor(source)
        let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? input.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_nlink == 1, info.st_size >= 12,
              info.st_size <= maxTotal + maxManifest + 12 else { throw Failure.invalid }
        guard try exact(input, 8) == magic else { throw Failure.invalid }
        let length = try exact(input, 4).reduce(0) { ($0 << 8) | Int($1) }
        guard length > 0, length <= maxManifest else { throw Failure.invalid }
        let manifest = try JSONDecoder().decode(Manifest.self, from: exact(input, length))
        try validate(manifest)
        guard manifest.entries.reduce(12 + length, { $0 + $1.size }) == info.st_size else { throw Failure.invalid }
        var indexes: [Section: Data] = [:]
        for entry in manifest.entries {
            let data = try exact(input, entry.size)
            guard digest(data) == entry.sha256 else { throw Failure.integrity }
            if (entry.section == .lists && entry.path == "library.json") ||
                (entry.section == .staged && entry.path == "index.json") {
                guard data.count <= 4 * 1024 * 1024 else { throw Failure.limit }
                indexes[entry.section] = data
            }
        }
        guard (try input.read(upToCount: 1) ?? Data()).isEmpty else { throw Failure.invalid }
        return (manifest, indexes)
    }
    static func restore(from source: URL, roots: [Section: URL], digest: Digest,
                        validateStaged: ((Section, URL) throws -> Void)? = nil,
                        validateStagedEntries: ((Section, URL, Set<String>) throws -> Void)? = nil,
                        transactionRoot: URL? = nil,
                        beforeSwap: ((Int) throws -> Void)? = nil, afterCommit: (() -> Void)? = nil) throws {
        let inputFD = try regularDescriptor(source)
        guard inputFD >= 0 else { throw Failure.forbidden }
        let input = FileHandle(fileDescriptor: inputFD, closeOnDealloc: true)
        defer { try? input.close() }
        var info = stat()
        guard fstat(inputFD, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size >= 12, info.st_size <= maxTotal + maxManifest + 12 else { throw Failure.limit }
        guard try exact(input, 8) == magic else { throw Failure.invalid }
        let length = try exact(input, 4).reduce(0) { ($0 << 8) | Int($1) }
        guard length > 0, length <= maxManifest else { throw Failure.limit }
        let manifest = try JSONDecoder().decode(Manifest.self, from: exact(input, length))
        try validate(manifest)
        guard manifest.entries.reduce(12 + length, { $0 + $1.size }) == info.st_size else { throw Failure.invalid }
        let sections = Set(manifest.entries.map(\.section)).filter { roots[$0] != nil }.sorted { $0.rawValue < $1.rawValue }
        // Distinct roots only; parent-child root replacement would violate transaction isolation.
        let paths = sections.compactMap { roots[$0]?.standardizedFileURL.path }
        for a in paths { for b in paths where a != b { guard !a.hasPrefix(b + "/") else { throw Failure.forbidden } } }
        guard Set(paths).count == paths.count else { throw Failure.forbidden }
        for section in sections { try checkedRoot(roots[section]!) }
        let base = try transactionBase(transactionRoot)
        guard try fm.contentsOfDirectory(atPath: base.path).isEmpty else { throw Failure.rollback(base) }
        let transaction = base.appendingPathComponent("txn-" + UUID().uuidString)
        try fm.createDirectory(at: transaction, withIntermediateDirectories: false)
        var keep = false
        defer { if !keep { try? fm.removeItem(at: transaction) } }
        for section in sections {
            let target = roots[section]!
            // Fail on any existing link, including excluded files. No links enter the replacement tree.
            _ = try walkStrict(target)
            try fm.copyItem(at: target, to: transaction.appendingPathComponent("new-" + section.rawValue))
        }
        for entry in manifest.entries {
            let data = try exact(input, entry.size)
            guard digest(data) == entry.sha256 else { throw Failure.integrity }
            guard roots[entry.section] != nil else { continue }
            let staged = transaction.appendingPathComponent("new-" + entry.section.rawValue)
            let destination = staged.appendingPathComponent(entry.path)
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: destination, options: .atomic)
        }
        guard (try input.read(upToCount: 1) ?? Data()).isEmpty else { throw Failure.invalid }
        for section in sections {
            let staged = transaction.appendingPathComponent("new-" + section.rawValue)
            try validateStaged?(section, staged)
            try validateStagedEntries?(section, staged, Set(manifest.entries.filter { $0.section == section }.map(\.path)))
            _ = try walkStrict(staged)
        }
        if sections.isEmpty { return }
        let journal = Journal(version: 1, roots: Dictionary(uniqueKeysWithValues: sections.map { ($0.rawValue, roots[$0]!.path) }))
        let record = transaction.appendingPathComponent("journal.json")
        try JSONEncoder().encode(journal).write(to: record, options: .atomic)
        try syncFile(record)
        var movedOld: [Section] = [], movedNew = Set<Section>()
        do {
            for (index, section) in sections.enumerated() {
                try beforeSwap?(index)
                let target = roots[section]!
                try checkedRoot(target)
                try fm.moveItem(at: target, to: transaction.appendingPathComponent("old-" + section.rawValue))
                movedOld.append(section)
                try fm.moveItem(at: transaction.appendingPathComponent("new-" + section.rawValue), to: target)
                movedNew.insert(section)
            }
            let committed = transaction.appendingPathComponent("committed")
            try Data("COMMITTED43\n".utf8).write(to: committed, options: .atomic)
            try? syncFile(committed)
            afterCommit?()
        } catch {
            let original = error
            do {
                for section in movedOld.reversed() {
                    if movedNew.contains(section) { try fm.removeItem(at: roots[section]!) }
                    try fm.moveItem(at: transaction.appendingPathComponent("old-" + section.rawValue), to: roots[section]!)
                }
            } catch { keep = true; throw Failure.rollback(transaction) }
            throw original
        }
    }
    static func walkStrict(_ root: URL) throws -> Int {
        try checkedRoot(root)
        var enumerationError: Error?
        guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: nil, options: [], errorHandler: { _, error in enumerationError = error; return false }) else { throw Failure.invalid }
        var count = 0
        for case let file as URL in walker {
            count += 1
            guard count <= maxEntries * 2 else { throw Failure.limit }
            let attrs = try fm.attributesOfItem(atPath: file.path)
            guard let type = attrs[.type] as? FileAttributeType, type == .typeDirectory || type == .typeRegular else { throw Failure.forbidden }
            if type == .typeRegular, (attrs[.referenceCount] as? NSNumber)?.intValue != 1 { throw Failure.forbidden }
        }
        if let enumerationError { throw enumerationError }
        return count
    }
}
