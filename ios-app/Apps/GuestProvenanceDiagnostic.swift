import Foundation
import CryptoKit
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Opt-in, read-only provenance export. Never use this report as authorization to repair/delete.
/// Call off the main thread. Supplying identities is optional; only whitelisted fields survive.
enum GuestProvenanceDiagnostic {
    private static let createdUTCFormatter = ISO8601DateFormatter()
    static let targets = ["com.burbn.instagram", "com.atebits.Tweetie2"]
    static let identityKeys = ["id", "version", "location", "installedBundleID", "hasExtensions"]
    static let maxEntries = 256
    static let maxFileBytes = 512 * 1024 * 1024
    static let maxTotalBytes = 2 * 1024 * 1024 * 1024

    /// Uses AppsStore's path layout without calling its directory-creating accessors.
    static func export(root: URL? = nil, documents: URL? = nil,
                       identities: [[String: Any]]? = nil, archiveURLs: [URL] = [],
                       trustedHome: URL? = nil, targets: [String]? = nil) throws -> URL {
        let fm = FileManager.default
        let base = root ?? fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AirCardApps")
        let destination = (documents ?? fm.urls(for: .documentDirectory, in: .userDomainMask)[0])
            .appendingPathComponent("Diagnostics", isDirectory: true)
        let home = trustedHome ?? (root == nil && documents == nil ? URL(fileURLWithPath: NSHomeDirectory()) : nil)
        var report = collect(root: base, documents: documents, identities: identities, trustedHome: home, targets: targets)
        let resolvedTargets = Set((report["targets"] as? [String]) ?? GuestProvenanceDiagnostic.targets)
        report["archiveProvenance"] = GuestArchiveProvenance.collect(applicationSupport: base.deletingLastPathComponent(),
            documents: destination.deletingLastPathComponent(), temporary: fm.temporaryDirectory, archiveURLs: archiveURLs, trustedHome: home, targets: resolvedTargets)
        // Only output is created. No guest path is ever written.
        let lexicalDoc = destination.deletingLastPathComponent()
        let docReader = Reader(root: lexicalDoc, trustedHome: home)
        let docFD = dup(docReader.fd)
        guard docFD >= 0 else { throw Failure.message("Documents unavailable") }
        defer { close(docFD) }
        if mkdirat(docFD, "Diagnostics", 0o700) != 0 && errno != EEXIST {
            throw Failure.message("Diagnostics create failed")
        }
        let outputFD = openat(docFD, "Diagnostics", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard outputFD >= 0 else { throw Failure.message("Diagnostics is unavailable or symlink") }
        defer { close(outputFD) }
        let name = "guest-provenance-\(UUID().uuidString).json"
        let url = destination.appendingPathComponent(name)
        let fileFD = openat(outputFD, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fileFD >= 0 else { throw Failure.message("output create failed") }
        defer { close(fileFD) }
        let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let n = write(fileFD, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw Failure.message("output write failed") }
                offset += n
            }
        }

        return url
    }

    static func resolveTargets(reader: Reader, explicitTargets: [String]?) -> [String] {
        var ordered: [String] = []
        var seen = Set<String>()
        func add(_ raw: String) {
            let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard validComponent(id), !id.isEmpty, ordered.count < maxEntries, seen.insert(id).inserted else { return }
            ordered.append(id)
        }
        for id in explicitTargets ?? [] { add(id) }
        if let appBundles = try? reader.children("Container/Applications") {
            for name in appBundles where name.hasSuffix(".app") { add(String(name.dropLast(4))) }
        }
        if let dataDirs = try? reader.children("Container/Data") {
            for name in dataDirs { add(name) }
        }
        if let origFiles = try? reader.children("Originals") {
            for name in origFiles where name.lowercased().hasSuffix(".ipa") { add(String(name.dropLast(4))) }
        }
        for id in targets { add(id) }
        return ordered
    }

    static func collect(root: URL, documents: URL? = nil, identities: [[String: Any]]? = nil,
                        trustedHome: URL? = nil, targets explicitTargets: [String]? = nil) -> [String: Any] {
        let reader = Reader(root: root, trustedHome: trustedHome)
        let activeTargets = resolveTargets(reader: reader, explicitTargets: explicitTargets)
        var sections: [String: Any] = [:]
        let paths = ["", "Container", "Container/Applications", "Container/Data", "Originals"] +
            activeTargets.flatMap { ["Container/Applications/\($0).app", "Container/Data/\($0)", "Originals/\($0).ipa"] }
        sections["paths"] = paths.map { reader.pathRecord($0) }
        var rows = identities
        var dbStatus = "caller snapshot"
        if rows == nil {
            do {
                let data = try reader.data("apps.json", limit: 2 * 1024 * 1024)
                rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]]
                dbStatus = rows == nil ? "unsupported database shape" : "decoded apps.json"
            } catch { dbStatus = String(describing: error) }
        }
        let selected = (rows ?? []).filter { activeTargets.contains($0["id"] as? String ?? "") }
        sections["identities"] = ["source": dbStatus, "duplicatesPreserved": true,
            "included": selected.prefix(maxEntries).map { row in
                row.filter { identityKeys.contains($0.key) && ($0.value is String || $0.value is Bool) }
            }, "truncated": selected.count > maxEntries] as [String: Any]
        sections["runtime"] = activeTargets.map { id -> [String: Any] in
            let app = "Container/Applications/\(id).app"
            var result: [String: Any] = ["id": id, "files": []]
            do {
                let bytes = try reader.data(app + "/Info.plist", limit: 1024 * 1024)
                let info = try PropertyListSerialization.propertyList(from: bytes, options: [], format: nil) as? [String: Any] ?? [:]
                let keys = ["CFBundleIdentifier", "CFBundleVersion", "CFBundleShortVersionString", "CFBundleExecutable"]
                result["info"] = info.filter { keys.contains($0.key) && $0.value is String }
                var files: [[String: Any]] = []
                if let executable = info["CFBundleExecutable"] as? String,
                   validComponent(executable) {
                    files.append(reader.file(app + "/" + executable, macho: true))
                } else { result["executableError"] = "missing or unsafe executable" }
                for relative in runtimeCandidates {
                    files.append(reader.file(app + "/" + relative, macho: true))
                }
                result["files"] = files
                result["truncated"] = false

            } catch { result["error"] = String(describing: error) }
            return result
        }
        sections["originals"] = activeTargets.map { reader.file("Originals/\($0).ipa", macho: false) }
        let docs = documents ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let backupReader = Reader(root: docs, trustedHome: trustedHome)
        sections["backups"] = activeTargets.map { backupReader.directoryMetadata("Backups/" + $0) }
        sections["notesQuarantine"] = activeTargets.map { id -> [String: Any] in
            var entries: [[String: Any]] = []
            for base in ["Library/Application Support", "Library/Caches"] {
                let parent = "Container/Data/" + id + "/" + base
                entries.append(reader.pathRecord(parent))
                entries.append(reader.pathRecord(parent + "/AirCardApps"))
                do {
                    let accounts = try reader.children(parent).filter { !$0.isEmpty && $0.count <= 32 && $0.utf8.allSatisfy { $0 >= 48 && $0 <= 57 } }
                    if accounts.count > 32 { reader.truncated.append(parent + ": numeric account limit") }
                    for account in accounts.prefix(32) {
                        let notes = parent + "/" + account + "/Notes"
                        entries.append(reader.pathRecord(notes))
                        entries.append(reader.directoryMetadata(notes, quarantineOnly: true))
                    }
                } catch { entries.append(["path": parent, "error": String(describing: error)]) }
            }
            return ["id": id, "included": entries, "payloadHashExcluded": true]
        }
        let bundle = Bundle.main
        return ["schema": 1, "createdUTC": Self.createdUTCFormatter.string(from: Date()),
                "hostVersion": bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
                "hostBuild": bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown",
                "targets": activeTargets,
                "included": sections,
                "excluded": ["preferences", "cookies", "keychain", "auth contents", "full apps database",
                             "data contents and recursive hashes", "backup/quarantine payloads",
                             "IPA extraction", "symlink content", "loaded process memory"],
                "limits": ["entriesPerTraversal": maxEntries, "numericAccountsPerBase": 32,
                           "fileBytes": maxFileBytes, "totalReadBytes": maxTotalBytes,
                           "databaseBytes": 2 * 1024 * 1024, "infoPlistBytes": 1024 * 1024,
                           "runtimeHashedFilesPerGuest": 16],
                "missing": reader.missing + backupReader.missing, "errors": reader.errors + backupReader.errors,
                "truncated": reader.truncated + backupReader.truncated]
    }

    /// Pin and read the report, then share a new private snapshot, never its mutable source URL.
    static func exportNotesProbe(name: String, trustedHome: URL = URL(fileURLWithPath: NSHomeDirectory())) throws -> URL {
        guard name.hasPrefix("notes-probe-"), name.hasSuffix(".txt"),
              UUID(uuidString: String(name.dropFirst(12).dropLast(4))) != nil,
              validComponent(name) else { throw Failure.message("invalid Notes report name") }
        let reader = Reader(root: trustedHome, trustedHome: trustedHome)
        let source = try reader.openRelative("Documents/Diagnostics/" + name)
        defer { close(source) }
        func privateReport(_ info: stat) -> Bool {
            (info.st_mode & S_IFMT) == S_IFREG && info.st_uid == geteuid() &&
                info.st_nlink == 1 && (info.st_mode & 0o777) == 0o600 &&
                info.st_size >= 0 && info.st_size <= 32768
        }
        func modificationTime(_ info: stat) -> Int64 {
            #if canImport(Darwin)
            return Int64(info.st_mtimespec.tv_sec)
            #else
            return Int64(info.st_mtim.tv_sec)
            #endif
        }
        var before = stat()
        guard fstat(source, &before) == 0, privateReport(before) else {
            throw Failure.message("unsafe Notes report")
        }
        var bytes = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = read(source, &buffer, min(buffer.count, 32769 - bytes.count))
            if n < 0 && errno == EINTR { continue }
            guard n >= 0 else { throw Failure.message("Notes report read failed") }
            if n == 0 { break }
            guard n <= 32768 - bytes.count else { throw Failure.message("Notes report exceeds cap") }
            bytes.append(contentsOf: buffer.prefix(n))
        }
        var after = stat()
        guard fstat(source, &after) == 0, privateReport(after),
              after.st_size == before.st_size, bytes.count == Int(after.st_size),
              modificationTime(after) == modificationTime(before),
              bytes.starts(with: Data("notes_probe_version=1 mode=discovery_only\n".utf8)) else {
            throw Failure.message("Notes report changed or is not a probe report")
        }
        let temporary = try reader.openRelative("tmp", directory: true)
        defer { close(temporary) }
        let folder = "notes-export-" + UUID().uuidString
        guard mkdirat(temporary, folder, 0o700) == 0 else { throw Failure.message("Notes snapshot directory failed") }
        let outputDirectory = openat(temporary, folder, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard outputDirectory >= 0 else { throw Failure.message("Notes snapshot directory unavailable") }
        defer { close(outputDirectory) }
        var directoryInfo = stat()
        guard fstat(outputDirectory, &directoryInfo) == 0,
              (directoryInfo.st_mode & S_IFMT) == S_IFDIR, directoryInfo.st_uid == geteuid(),
              (directoryInfo.st_mode & 0o777) == 0o700 else { throw Failure.message("unsafe Notes snapshot directory") }
        let output = openat(outputDirectory, "notes-probe.txt", O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard output >= 0 else { throw Failure.message("Notes snapshot creation failed") }
        defer { close(output) }
        var outputInfo = stat()
        guard fstat(output, &outputInfo) == 0, privateReport(outputInfo), outputInfo.st_size == 0 else {
            throw Failure.message("unsafe Notes snapshot")
        }
        try bytes.withUnsafeBytes { data in
            var offset = 0
            while offset < data.count {
                let n = write(output, data.baseAddress!.advanced(by: offset), data.count - offset)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw Failure.message("Notes snapshot write failed") }
                offset += n
            }
        }
        return trustedHome.appendingPathComponent("tmp").appendingPathComponent(folder).appendingPathComponent("notes-probe.txt")
    }

    static func validComponent(_ value: String) -> Bool {
        !value.isEmpty && value != "." && value != ".." && !value.contains("/") && !value.contains("\0")
    }

    final class Reader {
        let root: URL
        let fd: Int32
        var total = 0
        var missing: [String] = []
        var errors: [String] = []
        var truncated: [String] = []

        init(root: URL, trustedHome: URL? = nil) {
            self.root = root
            // Only the trusted sandbox-home anchor may resolve OS aliases (/var on iOS).
            // Every component below home is opened without following symlinks.
            // Injected fixture paths without a trusted home use a full lexical nofollow walk.
            let start: URL
            let parts: [String]
            if let home = trustedHome {
                let homeParts = home.pathComponents
                let rootParts = root.pathComponents
                guard rootParts.starts(with: homeParts) else {
                    fd = -1; errors.append("root outside trusted home"); return
                }
                start = home.resolvingSymlinksInPath()
                parts = Array(rootParts.dropFirst(homeParts.count))
            } else {
                start = URL(fileURLWithPath: "/")
                parts = Array(root.pathComponents.dropFirst())
            }
            guard parts.allSatisfy(GuestProvenanceDiagnostic.validComponent) else {
                fd = -1; errors.append("unsafe root components"); return
            }
            var current = open(start.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if current >= 0 {
                for part in parts {
                    let next = openat(current, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                    close(current)
                    current = next
                    if current < 0 { break }
                }
            }
            fd = current
            if fd < 0 { errors.append("root unavailable errno=\(errno)") }
        }
        deinit { if fd >= 0 { close(fd) } }

        func openRelative(_ path: String, directory: Bool = false) throws -> Int32 {
            let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard fd >= 0, !parts.isEmpty, parts.allSatisfy(GuestProvenanceDiagnostic.validComponent) else {
                throw Failure.message("unsafe/unavailable path: \(path)")
            }
            var current = dup(fd)
            guard current >= 0 else { throw Failure.message("dup failed") }
            for (index, part) in parts.enumerated() {
                let flags = O_RDONLY | O_NOFOLLOW | O_CLOEXEC |
                    ((index < parts.count - 1 || directory) ? O_DIRECTORY : O_NONBLOCK)
                let next = openat(current, part, flags)
                close(current)
                guard next >= 0 else {
                    let code = errno
                    if code == ENOENT { missing.append(path) }
                    throw Failure.message("\(path): errno=\(code)")
                }
                current = next
            }
            return current
        }

        func data(_ path: String, limit: Int) throws -> Data {
            let handle = try openRelative(path)
            defer { close(handle) }
            var st = stat()
            guard fstat(handle, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG,
                  st.st_size >= 0, st.st_size <= limit, total + Int(st.st_size) <= maxTotalBytes else {
                truncated.append(path)
                throw Failure.message("not regular or exceeds limit: \(path)")
            }
            var result = Data()
            var buffer = [UInt8](repeating: 0, count: 65536)
            while true {
                let n = read(handle, &buffer, min(buffer.count, limit - result.count + 1))
                if n == 0 { break }
                guard n > 0 else { throw Failure.message("read errno=\(errno)") }
                total += n
                guard result.count + n <= limit, total <= maxTotalBytes else {
                    truncated.append(path); throw Failure.message("read limit")
                }
                result.append(contentsOf: buffer.prefix(n))
            }
            return result
        }

        func pathRecord(_ relative: String) -> [String: Any] {
            let url = relative.isEmpty ? root : root.appendingPathComponent(relative)
            var ancestors: [[String: Any]] = []
            var lexical = "/"
            // lstat each lexical ancestor. Stop at first link, avoiding following its descendants.
            for part in url.path.split(separator: "/") {
                lexical = (lexical as NSString).appendingPathComponent(String(part))
                var st = stat()
                guard lstat(lexical, &st) == 0 else {
                    ancestors.append(["path": lexical, "exists": false, "errno": errno]); break
                }
                let kind = st.st_mode & S_IFMT
                var item: [String: Any] = ["path": lexical, "exists": true,
                    "type": kind == S_IFLNK ? "symlink" : kind == S_IFDIR ? "directory" : kind == S_IFREG ? "regular" : "other",
                    "dev": String(st.st_dev), "ino": String(st.st_ino), "nlink": String(st.st_nlink)]
                if kind == S_IFLNK {
                    var buffer = [CChar](repeating: 0, count: 4097)
                    let n = readlink(lexical, &buffer, 4096)
                    if n >= 0 { item["linkTarget"] = String(decoding: buffer.prefix(n).map { UInt8(bitPattern: $0) }, as: UTF8.self) }
                    else { item["linkError"] = errno }
                    item["descendantsExcluded"] = true
                    ancestors.append(item); break
                }
                ancestors.append(item)
            }
            return ["lexical": url.path, "canonical": url.resolvingSymlinksInPath().path,
                    "canonicalMetadataOnly": true, "ancestors": ancestors,
                    "ownedAncestors": ownedAncestors(relative)]
        }

        func ownedAncestors(_ relative: String) -> [[String: Any]] {
            guard fd >= 0 else { return [["error": "root unavailable"]] }
            var result: [[String: Any]] = []
            var st = stat()
            if fstat(fd, &st) == 0 {
                result.append(["path": ".", "type": "directory", "dev": String(st.st_dev), "ino": String(st.st_ino), "nlink": String(st.st_nlink)])
            }
            var current = dup(fd)
            guard current >= 0 else { return result }
            defer { close(current) }
            var path = ""
            for part in relative.split(separator: "/").map(String.init) {
                guard GuestProvenanceDiagnostic.validComponent(part) else { break }
                path += (path.isEmpty ? "" : "/") + part
                guard fstatat(current, part, &st, AT_SYMLINK_NOFOLLOW) == 0 else {
                    result.append(["path": path, "exists": false, "errno": errno]); break
                }
                let kind = st.st_mode & S_IFMT
                var record: [String: Any] = ["path": path, "exists": true, "dev": String(st.st_dev), "ino": String(st.st_ino), "nlink": String(st.st_nlink),
                    "type": kind == S_IFLNK ? "symlink" : kind == S_IFDIR ? "directory" : kind == S_IFREG ? "regular" : "other"]
                if kind == S_IFLNK {
                    var buf = [CChar](repeating: 0, count: 4096)
                    let n = readlinkat(current, part, &buf, buf.count)
                    if n >= 0 { record["linkTarget"] = String(decoding: buf.prefix(n).map { UInt8(bitPattern: $0) }, as: UTF8.self) }
                    else { record["errno"] = errno }
                }
                result.append(record)
                guard kind == S_IFDIR else { break }
                let next = openat(current, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard next >= 0 else { break }
                close(current); current = next
            }
            return result
        }

        func file(_ path: String, macho: Bool) -> [String: Any] {
            var result: [String: Any] = ["path": path]
            do {
                let handle = try openRelative(path)
                defer { close(handle) }
                var before = stat()
                guard fstat(handle, &before) == 0, (before.st_mode & S_IFMT) == S_IFREG else {
                    throw Failure.message("not regular")
                }
                result["size"] = before.st_size
                result["nlink"] = String(before.st_nlink)
                result["dev"] = String(before.st_dev)
                result["ino"] = String(before.st_ino)
                guard before.st_size <= maxFileBytes else {
                    truncated.append(path); throw Failure.message("file limit")
                }
                var hash = SHA256()
                
                var count = 0
                var buffer = [UInt8](repeating: 0, count: 65536)
                while true {
                    let n = read(handle, &buffer, buffer.count)
                    if n == 0 { break }
                    guard n > 0 else { throw Failure.message("read errno=\(errno)") }
                    count += n; total += n
                    guard count <= maxFileBytes, total <= maxTotalBytes else {
                        truncated.append(path); throw Failure.message("hash budget exhausted")
                    }
                    let chunk = Data(buffer.prefix(n))
                    hash.update(data: chunk)

                }
                var after = stat()
                guard fstat(handle, &after) == 0, before.st_size == after.st_size,
                      mtime(before) == mtime(after), ctime(before) == ctime(after), count == Int(after.st_size) else {
                    throw Failure.message("file changed during read")
                }
                result["sha256"] = hash.finalize().map { String(format: "%02x", $0) }.joined()
                if macho { result["machO"] = GuestProvenanceDiagnostic.machO(Data()) }
            } catch { result["error"] = String(describing: error); errors.append("\(path): \(error)") }
            return result
        }

        func children(_ path: String) throws -> [String] {
            let handle = try openRelative(path, directory: true)
            guard let dir = fdopendir(handle) else { close(handle); throw Failure.message("fdopendir") }
            defer { closedir(dir) }
            var names: [String] = []
            while let ent = readdir(dir) {
                let name = withUnsafePointer(to: &ent.pointee.d_name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: 256) { String(cString: $0) }
                }
                if name == "." || name == ".." { continue }
                if names.count >= maxEntries { truncated.append(path); break }
                if GuestProvenanceDiagnostic.validComponent(name) { names.append(name) }
            }
            return names.sorted()
        }

        func ctime(_ st: stat) -> String {
#if canImport(Darwin)
            return "\(st.st_ctimespec.tv_sec).\(st.st_ctimespec.tv_nsec)"
#else
            return "\(st.st_ctim.tv_sec).\(st.st_ctim.tv_nsec)"
#endif
        }

        func mtime(_ st: stat) -> String {
#if canImport(Darwin)
            return "\(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec)"
#else
            return "\(st.st_mtim.tv_sec).\(st.st_mtim.tv_nsec)"
#endif
        }

        func directoryMetadata(_ path: String, quarantineOnly: Bool = false) -> [String: Any] {
            do {
                let entries = try children(path).filter { !quarantineOnly || $0.contains(".mirsa-quarantine-") }.map { name -> [String: Any] in
                    let relative = path + "/" + name
                    var item: [String: Any] = ["filename": name]
                    if let handle = try? openRelative(relative) {
                        defer { close(handle) }
                        var st = stat()
                        if fstat(handle, &st) == 0 {
                            item["size"] = st.st_size
                            item["dev"] = String(st.st_dev)
                            item["ino"] = String(st.st_ino)
                            item["nlink"] = String(st.st_nlink)
                            item["modifiedEpoch"] = mtime(st)
                            item["type"] = (st.st_mode & S_IFMT) == S_IFDIR ? "directory" : "non-directory"
                        }
                    } else { item["error"] = "unavailable or symlink" }
                    // No hashes here: arbitrary backup files may be authentication/preferences.
                    return item
                }
                return ["path": path, "included": entries, "payloadHashExcluded": true]
            } catch { return ["path": path, "error": String(describing: error)] }
        }
    }

    enum Failure: Error { case message(String) }

    /// Hash mapping is authoritative. Do not invent load metadata with an incomplete parser.
    static func machO(_ data: Data) -> [String: Any] {
        ["uuid": "unavailable, compare crash report image UUID",
         "loadCommands": "unavailable, no trusted bounded parser in this export",
         "rpaths": "unavailable, no trusted bounded parser in this export"]
    }

    static let runtimeCandidates = [
        "Frameworks/RyukGram.dylib", "Frameworks/zxPluginsInject.dylib",
        "Frameworks/CydiaSubstrate.dylib", "Frameworks/CydiaSubstrate.framework/CydiaSubstrate",
        "RyukGram.dylib", "zxPluginsInject.dylib", "CydiaSubstrate.dylib"
    ]
}
