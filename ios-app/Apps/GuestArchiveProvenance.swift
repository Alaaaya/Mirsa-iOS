import Foundation
import CryptoKit
import ZIPFoundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Archive identity is verified from bounded, CRC-checked root Info.plist bytes, never UUID filenames.
/// ZIPFoundation is pinned to 0.9.21 with targeted ZIP64/truncated-deflate regressions.
/// Caller limits cannot bound work before an entry is yielded or catch a Swift trap.
/// This is NOT an adversarial-archive-safe parser or a sandbox boundary.
/// No extraction to disk. The only followed alias is a kernel alias for an already-pinned descriptor.
enum GuestArchiveProvenance {
    static let roots = ["MirsaPersonalApps", "MirsaVersionArchive", "MirsaSignedExports", "EncryptedApps"]
    static let archiveLimit = 256
    static let entryLimit = 100_000
    static let infoLimit = 1024 * 1024
    static let archiveByteLimit: Int64 = 2 * 1024 * 1024 * 1024
    static let hashBudget = 4 * 1024 * 1024 * 1024

    static func collect(applicationSupport: URL, documents: URL, temporary: URL,
                        archiveURLs: [URL] = [], trustedHome: URL? = nil,
                        targets: Set<String> = Set(GuestProvenanceDiagnostic.targets)) -> [String: Any] {
        let anchors = [applicationSupport, documents, temporary]
        let readers = anchors.map { GuestProvenanceDiagnostic.Reader(root: $0, trustedHome: trustedHome) }
        var candidates: [(Int, String)] = []
        var discoveryErrors: [String] = []
        var discoveryTruncated: [String] = []
        var discovered = 0
        var indexStatus: [[String: Any]] = []
        for (directory, filename) in [("MirsaPersonalApps", "library.json"),
                                      ("MirsaVersionArchive", "index.json"),
                                      ("EncryptedApps", "index.json")] {
            let path = directory + "/" + filename
            do {
                let bytes = try readers[0].data(path, limit: 2 * 1024 * 1024)
                guard let rows = try JSONSerialization.jsonObject(with: bytes) as? [[String: Any]] else {
                    throw GuestProvenanceDiagnostic.Failure.message("unsupported index shape")
                }
                var selected = 0
                for row in rows.prefix(4096) {
                    guard let id = row["bundleID"] as? String, targets.contains(id),
                          let rawUUID = row["id"] as? String, let uuid = UUID(uuidString: rawUUID) else { continue }
                    candidates.append((0, directory + "/" + uuid.uuidString + ".ipa"))
                    selected += 1
                    if directory == "EncryptedApps" { candidates.append((0, directory + "/" + uuid.uuidString + "-decrypted.ipa")) }
                }
                indexStatus.append(["path": path, "targetHints": selected, "authoritative": false,
                                    "truncated": rows.count > 4096])
            } catch { indexStatus.append(["path": path, "error": String(describing: error)]) }
        }
        func discover(_ relative: String, depth: Int) {
            guard depth <= 4, discovered < 4096, candidates.count < archiveLimit else {
                discoveryTruncated.append(relative); return
            }
            do {
                for name in try readers[0].children(relative) {
                    guard discovered < 4096, candidates.count < archiveLimit else {
                        discoveryTruncated.append(relative); break
                    }
                    discovered += 1
                    let path = relative + "/" + name
                    if name.lowercased().hasSuffix(".ipa") { candidates.append((0, path)); continue }
                    if depth < 4, let fd = try? readers[0].openRelative(path, directory: true) {
                        close(fd); discover(path, depth: depth + 1)
                    }
                }
            } catch { discoveryErrors.append(relative + ": " + String(describing: error)) }
        }
        for root in roots { discover(root, depth: 0) }
        // Manifest entries only; never sweep tmp, Forge projects, or unrelated Documents.
        let manifest = [
            applicationSupport.appendingPathComponent("MirsaForge/F68AB25D-2ADE-4E6B-B6C1-80E5D12227E7/source.ipa"),
            temporary.appendingPathComponent("mirsa-open-in-00187244-7A5A-4B3B-B39E-FD48BC357F28/Import.ipa")
        ] + archiveURLs
        for url in manifest.prefix(archiveLimit) {
            let path = url.path
            var accepted = false
            for (index, anchor) in anchors.enumerated() {
                let prefix = anchor.path + "/"
                if path.hasPrefix(prefix), path.lowercased().hasSuffix(".ipa") {
                    let relative = String(path.dropFirst(prefix.count))
                    if relative.split(separator: "/", omittingEmptySubsequences: false)
                        .allSatisfy({ GuestProvenanceDiagnostic.validComponent(String($0)) }) {
                        candidates.insert((index, relative), at: 0); accepted = true
                    }
                    break
                }
            }
            if !accepted { discoveryErrors.append("manifest entry outside allowed anchors or invalid IPA path") }
        }
        if manifest.count > archiveLimit { discoveryTruncated.append("manifest archive limit") }
        var seen = Set<String>()
        candidates = candidates.filter { seen.insert("\($0.0):\($0.1)").inserted }
        if candidates.count > archiveLimit { discoveryTruncated.append("combined archive limit") }
        var matches: [[String: Any]] = []
        var failures: [[String: Any]] = []
        var ignored = 0
        var examined = 0
        var hashed = 0
        for (index, relative) in candidates.prefix(archiveLimit) {
            examined += 1
            do {
                let fd = try readers[index].openRelative(relative)
                defer { close(fd) }
                let result = try inspect(fd: fd, remainingHashBytes: hashBudget - hashed, targets: targets)
                hashed += result.hashedBytes
                if var match = result.match {
                    match["archivePath"] = anchors[index].appendingPathComponent(relative).path
                    matches.append(match)
                    if match["sha256Unavailable"] != nil { discoveryTruncated.append(relative + ": hash budget") }
                } else { ignored += 1 }
            } catch {
                // Failed/unverified archives are not asserted to belong to either target.
                failures.append(["candidate": anchors[index].appendingPathComponent(relative).path,
                                 "identityVerified": false, "error": String(describing: error)])
            }
        }
        return ["included": matches, "ignoredNonTargetArchives": ignored, "examinedArchives": examined,
                "unverifiedCandidates": failures, "errors": discoveryErrors,
                "truncated": discoveryTruncated + readers.flatMap { $0.truncated },
                "missing": readers.flatMap { $0.missing },
                "limits": ["archives": archiveLimit, "entriesPerArchive": entryLimit,
                           "infoBytes": infoLimit, "archiveBytes": archiveByteLimit,
                           "hashBudgetBytes": hashBudget, "discoveryEntries": 4096, "discoveryDepth": 4],
                "excluded": ["unrelated archive identities", "full indexes", "icons", "provisioning profiles",
                             "archive entry payloads except selected root Info.plist", "recursive temporary-directory scan"],
                "coverage": "bounded known archive roots and explicit manifest paths, not an exhaustive device inventory",
                "indexHints": indexStatus,
                "identityAuthority": "archive root Info.plist, never index hints",
                "parserSafety": ["dependencyTested": "ZIPFoundation 0.9.21",
                    "adversarialSafetyVerified": false,
                    "knownLimitation": "in-process parsing is not a sandbox; caller limits cannot bound parser work before an entry is yielded or contain Swift traps",
                    "fixtureCoverage": "Linux executable fixtures cover ordinary invalid ZIP, oversized Info.plist, overflowing ZIP64 descriptor and truncated deflate; not exhaustive hostile-archive safety"]]
    }

    struct Inspection {
        var match: [String: Any]?
        var hashedBytes: Int
    }

    static func inspect(fd: Int32, remainingHashBytes: Int,
                        targets: Set<String> = Set(GuestProvenanceDiagnostic.targets)) throws -> Inspection {
        typealias Failure = GuestProvenanceDiagnostic.Failure
        var before = stat()
        guard fstat(fd, &before) == 0, (before.st_mode & S_IFMT) == S_IFREG,
              before.st_size >= 0, before.st_size <= archiveByteLimit else {
            throw Failure.message("not regular or archive size cap")
        }
#if canImport(Darwin)
        let alias = "/dev/fd/\(fd)"
#else
        let alias = "/proc/self/fd/\(fd)"
#endif
        // No pathname reopen of the source. Archive only reopens this kernel-owned alias.
        let archive = try Archive(url: URL(fileURLWithPath: alias), accessMode: .read)
        var infoEntries: [Entry] = []
        var count = 0
        for entry in archive {
            count += 1
            guard count <= entryLimit else { throw Failure.message("central-directory entry cap") }
            let parts = entry.path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            if parts.count == 3, parts[0] == "Payload", parts[1].hasSuffix(".app"),
               parts[2] == "Info.plist", parts.allSatisfy(GuestProvenanceDiagnostic.validComponent) {
                guard entry.type == .file else { throw Failure.message("root Info.plist is not regular") }
                infoEntries.append(entry)
                guard infoEntries.count <= 1 else { throw Failure.message("ambiguous duplicate/multiple root Info.plist") }
            }
        }
        guard let infoEntry = infoEntries.first else { throw Failure.message("root Info.plist absent") }
        guard infoEntry.uncompressedSize <= UInt64(infoLimit),
              infoEntry.compressedSize <= UInt64(infoLimit) else { throw Failure.message("Info.plist size cap") }
        var data = Data()
        let crc = try archive.extract(infoEntry, bufferSize: 16384, consumer: { chunk in
            guard data.count + chunk.count <= infoLimit else { throw Failure.message("Info.plist inflated size cap") }
            data.append(chunk)
        })
        guard crc == infoEntry.checksum, data.count == Int(infoEntry.uncompressedSize) else {
            throw Failure.message("Info.plist CRC or size mismatch")
        }
        guard let info = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let id = info["CFBundleIdentifier"] as? String else { throw Failure.message("invalid root Info identity") }
        guard targets.contains(id) else { return Inspection(match: nil, hashedBytes: 0) }
        let appPrefix = infoEntry.path.dropLast("Info.plist".count)
        let executable = info["CFBundleExecutable"] as? String ?? ""
        guard GuestProvenanceDiagnostic.validComponent(executable), executable.utf8.count <= 256 else {
            throw Failure.message("invalid target executable name")
        }
        let wanted = Set(([executable] + GuestProvenanceDiagnostic.runtimeCandidates).map { String(appPrefix) + $0 })
        var runtime: [[String: Any]] = []
        count = 0
        for entry in archive {
            count += 1
            guard count <= entryLimit else { throw Failure.message("central-directory entry cap") }
            if wanted.contains(entry.path) {
                guard runtime.count < 32 else { throw Failure.message("runtime entry duplicate cap") }
                runtime.append(["path": entry.path, "uncompressedBytes": entry.uncompressedSize,
                                "compressedBytes": entry.compressedSize, "crc32": String(format: "%08x", entry.checksum),
                                "type": entry.type == .file ? "regular" : entry.type == .symlink ? "symlink" : "directory"])
            }
        }
        var result: [String: Any] = ["identityVerified": true, "bundleID": id,
            "size": before.st_size, "dev": String(before.st_dev), "ino": String(before.st_ino),
            "nlink": String(before.st_nlink), "runtimeEntries": runtime,
            "runtimeEntryPayloadsRead": false, "rootInfoPath": infoEntry.path]
        for key in ["CFBundleVersion", "CFBundleShortVersionString", "CFBundleExecutable"] {
            if let value = info[key] as? String { result[key] = String(value.prefix(256)) }
        }
        var hashed = 0
        if before.st_size <= Int64(remainingHashBytes) {
            guard lseek(fd, 0, SEEK_SET) == 0 else { throw Failure.message("archive hash seek failed") }
            var hash = SHA256()
            var buffer = [UInt8](repeating: 0, count: 65536)
            while true {
                let n = read(fd, &buffer, buffer.count)
                if n == 0 { break }
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw Failure.message("archive hash read failed") }
                hashed += n
                guard hashed <= remainingHashBytes, Int64(hashed) <= archiveByteLimit else {
                    throw Failure.message("archive changed or hash cap")
                }
                hash.update(data: Data(buffer.prefix(n)))
            }
            guard Int64(hashed) == before.st_size else { throw Failure.message("archive size changed") }
            result["sha256"] = hash.finalize().map { String(format: "%02x", $0) }.joined()
        } else { result["sha256Unavailable"] = "global hash budget exhausted" }
        var after = stat()
        guard fstat(fd, &after) == 0, unchanged(before, after) else { throw Failure.message("archive changed during inspection") }
        return Inspection(match: result, hashedBytes: hashed)
    }

    static func unchanged(_ a: stat, _ b: stat) -> Bool {
#if canImport(Darwin)
        return a.st_size == b.st_size && a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec &&
            a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec && a.st_ctimespec.tv_sec == b.st_ctimespec.tv_sec &&
            a.st_ctimespec.tv_nsec == b.st_ctimespec.tv_nsec
#else
        return a.st_size == b.st_size && a.st_mtim.tv_sec == b.st_mtim.tv_sec &&
            a.st_mtim.tv_nsec == b.st_mtim.tv_nsec && a.st_ctim.tv_sec == b.st_ctim.tv_sec &&
            a.st_ctim.tv_nsec == b.st_ctim.tv_nsec
#endif
    }
}
