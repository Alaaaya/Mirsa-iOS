import Foundation
import EncryptedZip43C

/// File-manager encryption only. The signing/IPA writer remains on its original path.
enum EncryptedZip43 {
    enum Failure: LocalizedError {
        case passwordRequired, invalidPassword, invalidArchive, unsafeEntry, limitExceeded, outputExists, io
        var errorDescription: String? {
            switch self {
            case .passwordRequired: return "Enter the ZIP password."
            case .invalidPassword: return "The password is incorrect or the ZIP is damaged."
            case .invalidArchive: return "The ZIP is damaged or uses an unsupported format."
            case .unsafeEntry: return "The ZIP contains an unsafe or conflicting entry."
            case .limitExceeded: return "The ZIP exceeds the file manager size or entry limit."
            case .outputExists: return "The destination already exists."
            case .io: return "The ZIP operation could not read or write a file."
            }
        }
    }
    private struct Entry: Equatable {
        let name: String
        let size: Int64
        let directory: Bool
        let encrypted: Bool
    }
    private static let archiveLimit = 128 * 1024 * 1024
    private static let chunkSize = 64 * 1024

    /// No password is stored in defaults, overlay operations, errors, analytics or logs.
    /// Standard WinZip AES-256 output; archive names/metadata are not encrypted.
    static func write(tree: URL, rootName: String, to destination: URL,
                      password: String, level: MirsaCompressionLevel) throws {
        try validatePassword(password)
        try BundlePath.validName(rootName)
        let fm = FileManager.default
        let work = try workspace(for: destination)
        defer { try? fm.removeItem(at: work) }
        let output = work.appendingPathComponent("archive.zip")
        let rootValues = try tree.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard rootValues.isSymbolicLink != true else { throw Failure.unsafeEntry }
        // Enumerate and derive names from one physical root. Foundation may return
        // /private/var URLs for a caller's /var root on Apple platforms.
        // Check the original root above before resolving aliases, never hide a root symlink.
        let root = tree.resolvingSymlinksInPath().standardizedFileURL
        // Avoid enumerating our own staging output, including through parent aliases.
        if rootValues.isDirectory == true {
            let base = root.pathComponents
            let staging = work.resolvingSymlinksInPath().standardizedFileURL.pathComponents
            guard !staging.starts(with: base) else { throw Failure.unsafeEntry }
        }
        var entries: [(String, URL, Bool)] = []
        var names = Set<String>()
        var total: Int64 = 0
        func add(_ name: String, _ url: URL) throws {
            try validateName(name)
            guard names.insert(name.precomposedStringWithCanonicalMapping.lowercased()).inserted else { throw Failure.unsafeEntry }
            let v = try url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard v.isSymbolicLink != true, v.isDirectory == true || v.isRegularFile == true else { throw Failure.unsafeEntry }
            let dir = v.isDirectory == true
            let size = dir ? 0 : Int64(v.fileSize ?? 0)
            guard size >= 0, size <= Int64(FileToolsLimits.maxTreeBytes) - total,
                  entries.count < FileToolsLimits.maxTreeEntries else { throw Failure.limitExceeded }
            total += size
            entries.append((dir ? name + "/" : name, url, dir))
        }
        try add(rootName, root)
        if rootValues.isDirectory == true {
            var enumerationError: Error?
            guard let en = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                         errorHandler: { _, error in enumerationError = error; return false }) else { throw Failure.io }
            while let url = en.nextObject() as? URL {
                let relative = try relativeEntry(url, in: root)
                try add(rootName + "/" + relative, url)
            }
            if enumerationError != nil { throw Failure.io }
        }
        let compression: Int32
        switch level {
        case .fast: compression = 0
        case .standard: compression = 6
        case .maximum: compression = 9
        }
        // The C writer borrows this pointer. Its complete lifetime is inside withCString.
        try password.withCString { secret in
            let writer = output.path.withCString { ez43_writer_open($0, secret, compression) }
            guard let writer else { throw Failure.io }
            var closed = false
            defer { if !closed { _ = ez43_writer_close(writer) } }
            for (name, source, directory) in entries {
                let result = source.path.withCString { src in
                    name.withCString { ez43_writer_add(writer, src, $0, directory ? 1 : 0, Int64(FileToolsLimits.maxTreeBytes)) }
                }
                guard result == 0 else { throw Failure.io }
            }
            let result = ez43_writer_close(writer)
            closed = true
            guard result == 0 else { throw Failure.io }
        }
        try publish(output, to: destination)
    }

    /// Canonical bounded derivation, with symlink checks before alias resolution.
    /// Internal so the runtime harness can exercise both alias directions and outsiders.
    static func relativeEntry(_ url: URL, in root: URL) throws -> String {
        guard !BundlePath.isSymlink(root), !BundlePath.isSymlink(url) else { throw Failure.unsafeEntry }
        let base = root.resolvingSymlinksInPath().standardizedFileURL
        let candidate = url.resolvingSymlinksInPath().standardizedFileURL
        let components = base.pathComponents
        let parts = candidate.pathComponents
        guard parts.count > components.count, parts.starts(with: components) else { throw Failure.unsafeEntry }
        var original = url
        while true {
            guard !BundlePath.isSymlink(original) else { throw Failure.unsafeEntry }
            if original.resolvingSymlinksInPath().standardizedFileURL.path == base.path { break }
            let parent = original.deletingLastPathComponent()
            guard parent.path != original.path else { throw Failure.unsafeEntry }
            original = parent
        }
        let relative = parts.dropFirst(components.count).joined(separator: "/")
        // Still reject a symlink in any entry component, not just a leaf symlink.
        _ = try BundlePath.resolve(relative, in: base)
        return relative
    }

    /// New directory is published only after every entry authenticates and CRC/size checks pass.
    static func extract(archive: URL, to destination: URL, password: String) throws {
        try validatePassword(password)
        let fm = FileManager.default
        let work = try workspace(for: destination)
        defer { try? fm.removeItem(at: work) }
        // One immutable local snapshot for preflight and extraction, not two reads of a mutable source.
        let snapshot = work.appendingPathComponent("source.zip")
        try snapshotArchive(archive, to: snapshot)
        let plan = try withReader(snapshot, password: password) { try inspect($0) }
        let output = work.appendingPathComponent("contents", isDirectory: true)
        try fm.createDirectory(at: output, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try withReader(snapshot, password: password) { reader in
            var buffer = [UInt8](repeating: 0, count: chunkSize)
            var total: Int64 = 0
            for expected in plan {
                guard ez43_reader_next(reader) == 1, try metadata(reader) == expected else { throw Failure.invalidArchive }
                let clean = expected.directory ? String(expected.name.dropLast()) : expected.name
                let target = try BundlePath.resolve(clean, in: output, mustExist: false)
                let parent = expected.directory ? target : target.deletingLastPathComponent()
                try fm.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                _ = try BundlePath.resolve(clean, in: output, mustExist: false)
                guard ez43_reader_open_entry(reader) == 0 else { throw Failure.invalidPassword }
                var entryClosed = false
                defer { if !entryClosed { _ = ez43_reader_close_entry(reader) } }
                var handle: FileHandle?
                if !expected.directory {
                    guard !fm.fileExists(atPath: target.path),
                          fm.createFile(atPath: target.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw Failure.io }
                    handle = try FileHandle(forWritingTo: target)
                }
                defer { try? handle?.close() }
                var actual: Int64 = 0
                while true {
                    let count = buffer.withUnsafeMutableBytes { ez43_reader_read(reader, $0.baseAddress, Int32(chunkSize)) }
                    guard count >= 0 else { throw Failure.invalidPassword }
                    if count == 0 { break }
                    guard !expected.directory, Int64(count) <= expected.size - actual,
                          Int64(count) <= Int64(FileToolsLimits.maxTreeBytes) - total else { throw Failure.limitExceeded }
                    actual += Int64(count); total += Int64(count)
                    try handle?.write(contentsOf: Data(buffer.prefix(Int(count))))
                }
                let result = ez43_reader_close_entry(reader)
                entryClosed = true
                guard result == 0, actual == expected.size else { throw Failure.invalidPassword }
                try handle?.close()
                handle = nil
            }
            guard ez43_reader_next(reader) == 0 else { throw Failure.invalidArchive }
        }
        try publish(output, to: destination)
    }

    static func requiresPassword(archive: URL) throws -> Bool {
        let values = try archive.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw Failure.unsafeEntry }
        guard let size = values.fileSize, size <= archiveLimit else { throw Failure.limitExceeded }
        return try withReader(archive, password: nil) { reader in
            let entries = try inspect(reader)
            return entries.contains(where: { $0.encrypted })
        }
    }

    private static func metadata(_ reader: UnsafeMutableRawPointer) throws -> Entry {
        let length = Int(ez43_reader_name_length(reader))
        guard length > 0, length <= 4096, let pointer = ez43_reader_name(reader) else { throw Failure.unsafeEntry }
        let data = Data(bytes: pointer, count: length)
        guard !data.contains(0), let name = String(data: data, encoding: .utf8) else { throw Failure.unsafeEntry }
        let directory = name.hasSuffix("/")
        let clean = directory ? String(name.dropLast()) : name
        try validateName(clean)
        let attributes = ez43_reader_attributes(reader)
        let mode = (attributes >> 16) & 0xF000
        // Unix symlinks, devices, sockets and FIFOs are never extracted. DOS reparse points too.
        guard mode == 0 || mode == (directory ? 0x4000 : 0x8000),
              attributes & 0x400 == 0 else { throw Failure.unsafeEntry }
        let size = ez43_reader_size(reader)
        guard size >= 0, size <= Int64(FileToolsLimits.maxTreeBytes), !directory || size == 0 else { throw Failure.limitExceeded }
        return Entry(name: name, size: size, directory: directory, encrypted: ez43_reader_flags(reader) & 1 != 0)
    }

    private static func inspect(_ reader: UnsafeMutableRawPointer) throws -> [Entry] {
        var result: [Entry] = [], names = Set<String>(), files = Set<String>(), directories = Set<String>()
        var total: Int64 = 0
        while true {
            let next = ez43_reader_next(reader)
            if next == 0 { return result }
            guard next == 1 else { throw Failure.invalidArchive }
            guard result.count < FileToolsLimits.maxTreeEntries else { throw Failure.limitExceeded }
            let entry = try metadata(reader)
            let clean = entry.directory ? String(entry.name.dropLast()) : entry.name
            let key = clean.precomposedStringWithCanonicalMapping.lowercased()
            guard names.insert(key).inserted, entry.size <= Int64(FileToolsLimits.maxTreeBytes) - total else { throw Failure.unsafeEntry }
            total += entry.size
            let components = key.split(separator: "/").map(String.init)
            for index in 1..<components.count {
                let ancestor = components.prefix(index).joined(separator: "/")
                guard !files.contains(ancestor) else { throw Failure.unsafeEntry }
                directories.insert(ancestor)
            }
            if entry.directory {
                guard !files.contains(key) else { throw Failure.unsafeEntry }
                directories.insert(key)
            } else {
                guard !directories.contains(key) else { throw Failure.unsafeEntry }
                files.insert(key)
            }
            result.append(entry)
        }
    }

    private static func validateName(_ name: String) throws {
        let parts = try BundlePath.components(name)
        guard !parts.isEmpty, parts.count <= FileToolsLimits.maxDepth, name.utf8.count <= 4096 else { throw Failure.unsafeEntry }
        for component in parts {
            try BundlePath.validName(component)
            // Reject Windows drive/ADS syntax too, preserving interoperability on export.
            guard !component.contains(":"), !component.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else { throw Failure.unsafeEntry }
        }
    }
    private static func validatePassword(_ password: String) throws {
        guard !password.isEmpty else { throw Failure.passwordRequired }
        guard !password.utf8.contains(0), password.utf8.count <= 1024 else { throw Failure.invalidPassword }
    }
    private static func workspace(for destination: URL) throws -> URL {
        let fm = FileManager.default
        guard (try? fm.attributesOfItem(atPath: destination.path)) == nil else { throw Failure.outputExists }
        let work = destination.deletingLastPathComponent().appendingPathComponent(".encryptedzip43-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return work
    }
    private static func publish(_ staged: URL, to destination: URL) throws {
        guard (try? FileManager.default.attributesOfItem(atPath: destination.path)) == nil else { throw Failure.outputExists }
        try FileManager.default.moveItem(at: staged, to: destination)
    }
    private static func snapshotArchive(_ source: URL, to destination: URL) throws {
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw Failure.unsafeEntry }
        guard let size = values.fileSize, size <= archiveLimit else { throw Failure.limitExceeded }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        guard FileManager.default.createFile(atPath: destination.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw Failure.io }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        var total = 0
        while let chunk = try input.read(upToCount: chunkSize), !chunk.isEmpty {
            guard chunk.count <= archiveLimit - total else { throw Failure.limitExceeded }
            total += chunk.count
            try output.write(contentsOf: chunk)
        }
        guard total == size else { throw Failure.io }
    }
    private static func withReader<T>(_ archive: URL, password: String?, _ body: (UnsafeMutableRawPointer) throws -> T) throws -> T {
        func run(_ secret: UnsafePointer<CChar>?) throws -> T {
            let reader = archive.path.withCString { ez43_reader_open($0, secret) }
            guard let reader else { throw Failure.invalidArchive }
            defer { ez43_reader_delete(reader) }
            return try body(reader)
        }
        if let password { return try password.withCString { try run($0) } }
        return try run(nil)
    }
}

extension BundleZipExtractor {
    static func requiresPassword(archive: URL) throws -> Bool {
        try EncryptedZip43.requiresPassword(archive: archive)
    }
}
