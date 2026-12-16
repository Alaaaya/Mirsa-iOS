import Foundation
#if canImport(SwiftUI) && !MIRSA_IG_REPAIR56_TESTS
import SwiftUI
#endif
#if canImport(Darwin)
import Darwin
#else
import Glibc
@_silgen_name("renameat2")
private func igRepair56RenameExclusive(_ a: Int32, _ b: UnsafePointer<CChar>, _ c: Int32, _ d: UnsafePointer<CChar>, _ flags: UInt32) -> Int32
#endif

/// Explicit, reversible, staged storage repair for Instagram (`com.burbn.instagram`).
/// Never deletes files, never runs automatically on launch, never executes multiple
/// stages at once, and never touches Keychain, Preferences, Cookies, or auth/session data.
enum MirsaIGStorageRepair56 {
    enum Stage: Int, CaseIterable, Codable, Identifiable {
        case dateModifiedFiles = 0
        case diskStorageSubdirs = 1
        case wholeDiskStorage = 2
        case directCaches = 3

        var id: Int { rawValue }

        var next: Stage? {
            Stage(rawValue: rawValue + 1)
        }
    }

    struct Step0Candidate: Identifiable, Equatable, Sendable {
        var id: String { relativePath }
        let account: String
        let relativePath: String
        let accountRelativePath: String
        let size: Int64
        let modifiedEpochSeconds: Int64
        let modifiedBerlinText: String
        let knownCacheCandidate: Bool
    }

    struct Step0Preview: Equatable, Sendable {
        let candidates: [Step0Candidate]
        let scannedEntries: Int
        let truncatedReason: String?
        let windowDescription: String
    }

    struct Step0Bounds: Sendable {
        let maxEntries: Int
        let maxDepth: Int
        let maxCandidates: Int
        let maxSeconds: Double

        static let `default` = Step0Bounds(maxEntries: 40_000, maxDepth: 16, maxCandidates: 400, maxSeconds: 4.0)
    }

    struct MovedEntry: Codable, Equatable {
        let originalRelativePath: String
        let quarantinedRelativePath: String
    }

    struct Receipt: Codable, Identifiable, Equatable {
        let id: UUID
        let stage: Stage
        let guestRootPath: String
        let createdAtEpochMs: Int64
        let entries: [MovedEntry]
    }

    enum RepairError: LocalizedError, Equatable {
        case unsafePath(String)
        case guestRunning
        case noEligiblePaths(Stage)
        case noSelectedFiles
        case outsideDateWindow(String)
        case renameFailed(String, Int32)
        case restoreConflict(String)
        case missingQuarantine(String)

        var errorDescription: String? {
            switch self {
            case .unsafePath(let path):
                return "Unsafe, protected, or symlink path refused: \(path)"
            case .guestRunning:
                return "Restart Mirsa before repairing Instagram storage so the running app is not modified mid-write."
            case .noEligiblePaths(let stage):
                return "No eligible paths found for Step \(stage.rawValue). Nothing changed."
            case .noSelectedFiles:
                return "Select one or more files first. Timestamp-matched opaque files are never auto-selected."
            case .outsideDateWindow(let path):
                return "File modification timestamp is outside 2026-12-15 (Europe/Berlin): \(path)"
            case .renameFailed(let path, let code):
                return "Atomic rename failed for \(path) (errno=\(code))."
            case .restoreConflict(let path):
                return "Destination already exists at \(path); quarantined copy preserved."
            case .missingQuarantine(let path):
                return "Quarantined copy missing at \(path)."
            }
        }
    }

    static let receiptsKey = "mirsa.igStorageRepair56.receipts"
    static let markerPrefix = ".mirsa-igrepair56-"
    static let priorQuarantineMarker = ".mirsa-quarantine-"
    static let berlinTimeZoneID = "Europe/Berlin"

    private static let forbiddenKeywords: [String] = [
        "auth", "keychain", "preferences", "pref", "cookies", "cookie",
        "session", "token", "credential", "login", "secret", "password",
        "passwd", "oauth", "jwt", "bearer", "account"
    ]

    private static let stage1TargetTokens: Set<String> = ["direct", "notes", "note", "tray"]
    private static let stage3DirectTokens: Set<String> = ["direct", "igdirect"]
    private static let step0KnownSafeTokens: Set<String> = ["igobjectdiskstorage", "notes", "note", "direct", "tray", "cache", "caches", "diskcache"]

    static func berlinTimeZone() -> TimeZone {
        TimeZone(identifier: berlinTimeZoneID) ?? TimeZone(secondsFromGMT: 3600)!
    }

    /// Exact `[startEpoch, endEpoch)` for `2026-12-15` in `Europe/Berlin`.
    static func berlinTargetWindowEpoch() -> (start: Int64, endExclusive: Int64, description: String) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = berlinTimeZone()
        let startComps = DateComponents(timeZone: berlinTimeZone(), year: 2026, month: 12, day: 15, hour: 0, minute: 0, second: 0)
        let startDate = cal.date(from: startComps)!
        let endDate = cal.date(byAdding: .day, value: 1, to: startDate)!
        return (
            Int64(startDate.timeIntervalSince1970),
            Int64(endDate.timeIntervalSince1970),
            "2026-12-15 00:00:00 – < 2026-12-16 00:00:00 Europe/Berlin"
        )
    }

    static func formatBerlinTimestamp(_ epochSeconds: Int64) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = berlinTimeZone()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss zzz"
        return "\(formatter.string(from: Date(timeIntervalSince1970: TimeInterval(epochSeconds)))) (Europe/Berlin)"
    }

    static func isNumericAccount(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 32 && name.utf8.allSatisfy { $0 >= 48 && $0 <= 57 }
    }

    static func containsForbiddenKeyword(_ name: String) -> Bool {
        let lower = name.lowercased()
        if lower.contains(markerPrefix) || lower.contains(priorQuarantineMarker) { return true }
        return forbiddenKeywords.contains { lower.contains($0) }
    }

    /// Split on separators and camelCase transitions so "directory"/"redirect" do NOT match "direct".
    static func wordTokens(_ name: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var prevWasLower = false
        for scalar in name.unicodeScalars {
            let isLetterOrDigit = CharacterSet.alphanumerics.contains(scalar)
            if !isLetterOrDigit {
                if !current.isEmpty {
                    tokens.append(current.lowercased())
                    current = ""
                }
                prevWasLower = false
                continue
            }
            let isUpper = CharacterSet.uppercaseLetters.contains(scalar)
            if isUpper && prevWasLower && !current.isEmpty {
                tokens.append(current.lowercased())
                current = ""
            }
            current.unicodeScalars.append(scalar)
            prevWasLower = CharacterSet.lowercaseLetters.contains(scalar)
        }
        if !current.isEmpty {
            tokens.append(current.lowercased())
        }
        return tokens
    }

    static func isStage1Target(_ basename: String) -> Bool {
        guard !basename.hasPrefix("."), !containsForbiddenKeyword(basename) else { return false }
        return wordTokens(basename).contains { stage1TargetTokens.contains($0) }
    }

    static func isStage3CacheTarget(_ basename: String) -> Bool {
        guard !basename.hasPrefix("."), !containsForbiddenKeyword(basename) else { return false }
        return wordTokens(basename).contains { stage3DirectTokens.contains($0) }
    }

    static func isKnownStep0CachePath(_ accountRelativeParts: [String]) -> Bool {
        accountRelativeParts.contains { part in
            wordTokens(part).contains { step0KnownSafeTokens.contains($0) }
        }
    }

    // MARK: Step 0 read-only bounded metadata preview

    static func previewStep0Candidates(
        guestRoot: URL,
        bounds: Step0Bounds = .default,
        window: (start: Int64, endExclusive: Int64, description: String) = berlinTargetWindowEpoch(),
        monotonicClock: () -> Double = { ProcessInfo.processInfo.systemUptime },
        isCancelled: () -> Bool = { Task.isCancelled }
    ) throws -> Step0Preview {
        let rootFD = try openGuestRoot(guestRoot)
        defer { close(rootFD) }
        let appSupportRel = "Library/Application Support"
        guard let appSupportFD = try openOptionalDir(rootFD, appSupportRel) else {
            return Step0Preview(candidates: [], scannedEntries: 0, truncatedReason: nil, windowDescription: window.description)
        }
        defer { close(appSupportFD) }

        let startClock = monotonicClock()
        var scannedEntries = 0
        var truncatedReason: String?
        var candidates: [Step0Candidate] = []
        let accounts = try childDirectories(in: appSupportFD).filter(isNumericAccount)

        outer: for account in accounts {
            guard let accountFD = try openOptionalDir(appSupportFD, account) else { continue }
            var stack: [(fd: Int32, relParts: [String], depth: Int)] = [(accountFD, [], 0)]
            while let current = stack.popLast() {
                defer { close(current.fd) }
                if isCancelled() {
                    closeRemainingFDs(&stack)
                    throw CancellationError()
                }
                if monotonicClock() - startClock >= bounds.maxSeconds {
                    truncatedReason = "Time cap (\(Int(bounds.maxSeconds))s) reached while listing metadata."
                    closeRemainingFDs(&stack)
                    break outer
                }
                let copyFD = dup(current.fd)
                guard copyFD >= 0, let stream = fdopendir(copyFD) else {
                    if copyFD >= 0 { close(copyFD) }
                    continue
                }
                defer { closedir(stream) }
                while let name = nextDirectoryEntryName(stream) {
                    if isCancelled() {
                        closeRemainingFDs(&stack)
                        throw CancellationError()
                    }
                    if name == "." || name == ".." { continue }
                    scannedEntries += 1
                    if scannedEntries > bounds.maxEntries {
                        truncatedReason = "Entry cap (\(bounds.maxEntries)) reached while listing metadata."
                        closeRemainingFDs(&stack)
                        break outer
                    }
                    if name.hasPrefix(".") || containsForbiddenKeyword(name) { continue }
                    var st = stat()
                    guard fstatat(current.fd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
                    let fileType = st.st_mode & mode_t(S_IFMT)
                    let nextParts = current.relParts + [name]
                    if fileType == mode_t(S_IFDIR) {
                        guard current.depth + 1 < bounds.maxDepth else {
                            if truncatedReason == nil {
                                truncatedReason = "Depth cap (\(bounds.maxDepth)) reached in some folders."
                            }
                            continue
                        }
                        let subFD = openat(current.fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                        if subFD >= 0 {
                            stack.append((subFD, nextParts, current.depth + 1))
                        }
                    } else if fileType == mode_t(S_IFREG), st.st_nlink == 1 {
                        let mtime = modifiedSeconds(from: st)
                        guard mtime >= window.start && mtime < window.endExclusive else { continue }
                        let accountRel = nextParts.joined(separator: "/")
                        let rel = "\(appSupportRel)/\(account)/\(accountRel)"
                        candidates.append(Step0Candidate(
                            account: account,
                            relativePath: rel,
                            accountRelativePath: accountRel,
                            size: Int64(max(0, st.st_size)),
                            modifiedEpochSeconds: mtime,
                            modifiedBerlinText: formatBerlinTimestamp(mtime),
                            knownCacheCandidate: isKnownStep0CachePath(nextParts)
                        ))
                        if candidates.count >= bounds.maxCandidates {
                            truncatedReason = "Candidate limit (\(bounds.maxCandidates)) reached; list truncated."
                            closeRemainingFDs(&stack)
                            break outer
                        }
                    }
                }
            }
        }

        let sorted = candidates.sorted {
            if $0.modifiedEpochSeconds != $1.modifiedEpochSeconds {
                return $0.modifiedEpochSeconds > $1.modifiedEpochSeconds
            }
            return $0.relativePath < $1.relativePath
        }
        return Step0Preview(
            candidates: sorted,
            scannedEntries: scannedEntries,
            truncatedReason: truncatedReason,
            windowDescription: window.description
        )
    }

    static func applyStep0(
        selectedRelativePaths: [String],
        guestRoot: URL,
        defaults: UserDefaults = .standard,
        window: (start: Int64, endExclusive: Int64, description: String) = berlinTargetWindowEpoch(),
        stampProvider: () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    ) throws -> Receipt {
        let uniquePaths = Array(Set(selectedRelativePaths)).sorted()
        guard !uniquePaths.isEmpty else {
            throw RepairError.noSelectedFiles
        }
        let rootFD = try openGuestRoot(guestRoot)
        defer { close(rootFD) }
        let stamp = stampProvider()
        var moved: [MovedEntry] = []

        do {
            for rel in uniquePaths {
                let parts = rel.split(separator: "/").map(String.init)
                guard parts.count >= 4,
                      parts[0] == "Library",
                      parts[1] == "Application Support",
                      isNumericAccount(parts[2]),
                      parts.dropFirst(3).allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.hasPrefix(".") && !containsForbiddenKeyword($0) }) else {
                    throw RepairError.unsafePath(rel)
                }
                let (parentFD, leaf) = try openParentDirectory(rootFD: rootFD, relativePath: rel)
                defer { close(parentFD) }
                var st = stat()
                guard fstatat(parentFD, leaf, &st, AT_SYMLINK_NOFOLLOW) == 0,
                      (st.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
                      st.st_nlink == 1 else {
                    throw RepairError.unsafePath(rel)
                }
                let mtime = modifiedSeconds(from: st)
                guard mtime >= window.start && mtime < window.endExclusive else {
                    throw RepairError.outsideDateWindow(rel)
                }
                let quarantinedLeaf = "\(leaf)\(markerPrefix)s0-\(stamp)"
                let quarantinedRel = (parts.dropLast() + [quarantinedLeaf]).joined(separator: "/")
                try exclusiveRename(from: parentFD, oldName: leaf, to: parentFD, newName: quarantinedLeaf, label: rel)
                _ = fsync(parentFD)
                moved.append(MovedEntry(originalRelativePath: rel, quarantinedRelativePath: quarantinedRel))
            }
        } catch {
            rollbackMovedEntries(moved, rootFD: rootFD)
            throw error
        }

        return try persistReceipt(stage: .dateModifiedFiles, guestRoot: guestRoot, stamp: stamp, moved: moved, defaults: defaults)
    }

    // MARK: Stages 1-3 directory repair

    static func previewCandidates(stage: Stage, guestRoot: URL) throws -> [String] {
        guard stage != .dateModifiedFiles else {
            return try previewStep0Candidates(guestRoot: guestRoot).candidates.map(\.relativePath)
        }
        let rootFD = try openGuestRoot(guestRoot)
        defer { close(rootFD) }
        var results: [String] = []
        switch stage {
        case .dateModifiedFiles:
            break
        case .diskStorageSubdirs:
            let appSupportRel = "Library/Application Support"
            guard let appSupportFD = try openOptionalDir(rootFD, appSupportRel) else { return [] }
            defer { close(appSupportFD) }
            for account in try childDirectories(in: appSupportFD) where isNumericAccount(account) {
                let diskRel = "\(appSupportRel)/\(account)/IGObjectDiskStorage"
                guard let diskFD = try openOptionalDir(rootFD, diskRel) else { continue }
                defer { close(diskFD) }
                for sub in try childDirectories(in: diskFD) where isStage1Target(sub) {
                    results.append("\(diskRel)/\(sub)")
                }
            }
        case .wholeDiskStorage:
            let appSupportRel = "Library/Application Support"
            guard let appSupportFD = try openOptionalDir(rootFD, appSupportRel) else { return [] }
            defer { close(appSupportFD) }
            for account in try childDirectories(in: appSupportFD) where isNumericAccount(account) {
                let accountRel = "\(appSupportRel)/\(account)"
                guard let accountFD = try openOptionalDir(rootFD, accountRel) else { continue }
                defer { close(accountFD) }
                if try isRealDirectory(in: accountFD, name: "IGObjectDiskStorage") {
                    results.append("\(accountRel)/IGObjectDiskStorage")
                }
            }
        case .directCaches:
            let cachesRel = "Library/Caches"
            guard let cachesFD = try openOptionalDir(rootFD, cachesRel) else { return [] }
            defer { close(cachesFD) }
            for entry in try childDirectories(in: cachesFD) {
                if isNumericAccount(entry) {
                    guard let accountFD = try openOptionalDir(cachesFD, entry) else { continue }
                    defer { close(accountFD) }
                    for sub in try childDirectories(in: accountFD)
                    where isStage1Target(sub) || isStage3CacheTarget(sub) {
                        results.append("\(cachesRel)/\(entry)/\(sub)")
                    }
                } else if isStage3CacheTarget(entry) {
                    results.append("\(cachesRel)/\(entry)")
                }
            }
        }
        return results.sorted()
    }

    static func applyStage(_ stage: Stage,
                           guestRoot: URL,
                           defaults: UserDefaults = .standard,
                           stampProvider: () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }) throws -> Receipt {
        precondition(stage != .dateModifiedFiles, "Stage 0 requires explicit per-file selection via applyStep0.")
        let candidates = try previewCandidates(stage: stage, guestRoot: guestRoot)
        guard !candidates.isEmpty else {
            throw RepairError.noEligiblePaths(stage)
        }
        let rootFD = try openGuestRoot(guestRoot)
        defer { close(rootFD) }
        let stamp = stampProvider()
        var moved: [MovedEntry] = []
        do {
            for rel in candidates {
                let (parentFD, leaf) = try openParentDirectory(rootFD: rootFD, relativePath: rel)
                defer { close(parentFD) }
                guard try isRealDirectory(in: parentFD, name: leaf) else {
                    throw RepairError.unsafePath(rel)
                }
                let quarantinedLeaf = "\(leaf)\(markerPrefix)s\(stage.rawValue)-\(stamp)"
                let relParts = rel.split(separator: "/").dropLast().map(String.init)
                let quarantinedRel = (relParts + [quarantinedLeaf]).joined(separator: "/")
                try exclusiveRename(from: parentFD, oldName: leaf, to: parentFD, newName: quarantinedLeaf, label: rel)
                _ = fsync(parentFD)
                moved.append(MovedEntry(originalRelativePath: rel, quarantinedRelativePath: quarantinedRel))
            }
        } catch {
            rollbackMovedEntries(moved, rootFD: rootFD)
            throw error
        }

        return try persistReceipt(stage: stage, guestRoot: guestRoot, stamp: stamp, moved: moved, defaults: defaults)
    }

    static func restoreReceipt(_ receiptID: UUID,
                               guestRoot: URL,
                               defaults: UserDefaults = .standard) throws -> [String] {
        var all = loadReceipts(defaults: defaults)
        guard let idx = all.firstIndex(where: { $0.id == receiptID }) else { return [] }
        let receipt = all[idx]
        guard receipt.guestRootPath == guestRoot.standardizedFileURL.path else {
            throw RepairError.unsafePath(guestRoot.path)
        }
        let rootFD = try openGuestRoot(guestRoot)
        defer { close(rootFD) }
        var remaining: [MovedEntry] = []
        var conflicts: [String] = []
        for entry in receipt.entries {
            let (qParent, qLeaf) = try openParentDirectory(rootFD: rootFD, relativePath: entry.quarantinedRelativePath)
            defer { close(qParent) }
            let (oParent, oLeaf) = try openParentDirectory(rootFD: rootFD, relativePath: entry.originalRelativePath)
            defer { close(oParent) }
            guard try entryExistsNoFollow(in: qParent, name: qLeaf) else {
                conflicts.append(RepairError.missingQuarantine(entry.quarantinedRelativePath).localizedDescription)
                remaining.append(entry)
                continue
            }
            if try entryExistsNoFollow(in: oParent, name: oLeaf) {
                conflicts.append(RepairError.restoreConflict(entry.originalRelativePath).localizedDescription)
                remaining.append(entry)
                continue
            }
            do {
                try exclusiveRename(from: qParent, oldName: qLeaf, to: oParent, newName: oLeaf, label: entry.originalRelativePath)
                _ = fsync(oParent)
                _ = fsync(qParent)
            } catch {
                conflicts.append(error.localizedDescription)
                remaining.append(entry)
            }
        }
        if remaining.isEmpty {
            all.remove(at: idx)
        } else {
            all[idx] = Receipt(id: receipt.id, stage: receipt.stage, guestRootPath: receipt.guestRootPath,
                               createdAtEpochMs: receipt.createdAtEpochMs, entries: remaining)
        }
        try saveReceipts(all, defaults: defaults)
        return conflicts
    }

    static func loadReceipts(defaults: UserDefaults = .standard) -> [Receipt] {
        guard let data = defaults.data(forKey: receiptsKey),
              let decoded = try? JSONDecoder().decode([Receipt].self, from: data) else {
            return []
        }
        return decoded
    }

    private static func persistReceipt(stage: Stage, guestRoot: URL, stamp: Int64,
                                       moved: [MovedEntry], defaults: UserDefaults) throws -> Receipt {
        let receipt = Receipt(
            id: UUID(),
            stage: stage,
            guestRootPath: guestRoot.standardizedFileURL.path,
            createdAtEpochMs: stamp,
            entries: moved
        )
        var all = loadReceipts(defaults: defaults)
        all.append(receipt)
        try saveReceipts(all, defaults: defaults)
        return receipt
    }

    private static func saveReceipts(_ receipts: [Receipt], defaults: UserDefaults) throws {
        let data = try JSONEncoder().encode(receipts)
        defaults.set(data, forKey: receiptsKey)
        guard defaults.synchronize() else { throw CocoaError(.fileWriteUnknown) }
    }

    private static func rollbackMovedEntries(_ moved: [MovedEntry], rootFD: Int32) {
        for entry in moved.reversed() {
            if let (parentFD, oldLeaf) = try? openParentDirectory(rootFD: rootFD, relativePath: entry.quarantinedRelativePath),
               let (origParentFD, origLeaf) = try? openParentDirectory(rootFD: rootFD, relativePath: entry.originalRelativePath) {
                defer {
                    close(parentFD)
                    close(origParentFD)
                }
                _ = try? exclusiveRename(from: parentFD, oldName: oldLeaf, to: origParentFD, newName: origLeaf, label: entry.originalRelativePath)
                _ = fsync(origParentFD)
            }
        }
    }

    // MARK: Symlink-safe POSIX helpers

    private static func modifiedSeconds(from st: stat) -> Int64 {
        #if canImport(Darwin)
        return Int64(st.st_mtimespec.tv_sec)
        #else
        return Int64(st.st_mtim.tv_sec)
        #endif
    }

    private static func closeRemainingFDs(_ stack: inout [(fd: Int32, relParts: [String], depth: Int)]) {
        for item in stack { close(item.fd) }
        stack.removeAll()
    }

    private static func nextDirectoryEntryName(_ stream: UnsafeMutablePointer<DIR>) -> String? {
        errno = 0
        guard let ent = readdir(stream) else { return nil }
        return withUnsafePointer(to: &ent.pointee.d_name) {
            $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: ent.pointee.d_name)) {
                String(cString: $0)
            }
        }
    }

    private static func openGuestRoot(_ root: URL) throws -> Int32 {
        let home = URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL
        let target = root.standardizedFileURL
        let inside = target.path == home.path || target.path.hasPrefix(home.path + "/")
        let anchor = inside ? home.resolvingSymlinksInPath().path : "/"
        let relative = inside ? String(target.path.dropFirst(home.path.count)) : target.path
        var fd = open(anchor, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw RepairError.unsafePath(root.path) }
        for part in relative.split(separator: "/").map(String.init) {
            guard !part.isEmpty, part != ".", part != ".." else {
                close(fd); throw RepairError.unsafePath(root.path)
            }
            let next = openat(fd, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            close(fd)
            guard next >= 0 else { throw RepairError.unsafePath(root.path) }
            fd = next
        }
        return fd
    }

    private static func openOptionalDir(_ rootFD: Int32, _ relativePath: String) throws -> Int32? {
        var fd = dup(rootFD)
        guard fd >= 0 else { throw RepairError.unsafePath(relativePath) }
        for part in relativePath.split(separator: "/").map(String.init) {
            guard !part.isEmpty, part != ".", part != ".." else {
                close(fd); throw RepairError.unsafePath(relativePath)
            }
            let next = openat(fd, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if next < 0 {
                let code = errno
                close(fd)
                if code == ENOENT { return nil }
                throw RepairError.unsafePath(relativePath)
            }
            close(fd)
            fd = next
        }
        return fd
    }

    private static func openParentDirectory(rootFD: Int32, relativePath: String) throws -> (Int32, String) {
        let parts = relativePath.split(separator: "/").map(String.init)
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw RepairError.unsafePath(relativePath)
        }
        var fd = dup(rootFD)
        guard fd >= 0 else { throw RepairError.unsafePath(relativePath) }
        for part in parts.dropLast() {
            let next = openat(fd, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            close(fd)
            guard next >= 0 else { throw RepairError.unsafePath(relativePath) }
            fd = next
        }
        return (fd, parts.last!)
    }

    private static func childDirectories(in dirFD: Int32) throws -> [String] {
        let copyFD = dup(dirFD)
        guard copyFD >= 0, let stream = fdopendir(copyFD) else {
            if copyFD >= 0 { close(copyFD) }
            throw RepairError.unsafePath("<dir>")
        }
        defer { closedir(stream) }
        var names: [String] = []
        while true {
            errno = 0
            guard let name = nextDirectoryEntryName(stream) else {
                if errno != 0 { throw RepairError.unsafePath("<dir>") }
                break
            }
            if name == "." || name == ".." { continue }
            var st = stat()
            if fstatat(dirFD, name, &st, AT_SYMLINK_NOFOLLOW) == 0,
               (st.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) {
                names.append(name)
            }
        }
        return names.sorted()
    }

    private static func isRealDirectory(in parentFD: Int32, name: String) throws -> Bool {
        var st = stat()
        if fstatat(parentFD, name, &st, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT { return false }
            throw RepairError.unsafePath(name)
        }
        return (st.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR)
    }

    private static func entryExistsNoFollow(in parentFD: Int32, name: String) throws -> Bool {
        var st = stat()
        if fstatat(parentFD, name, &st, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT { return false }
            throw RepairError.unsafePath(name)
        }
        return true
    }

    private static func exclusiveRename(from fromFD: Int32, oldName: String,
                                        to toFD: Int32, newName: String, label: String) throws {
        let rc = oldName.withCString { oldPtr in
            newName.withCString { newPtr in
                #if canImport(Darwin)
                return renameatx_np(fromFD, oldPtr, toFD, newPtr, UInt32(RENAME_EXCL))
                #else
                return igRepair56RenameExclusive(fromFD, oldPtr, toFD, newPtr, 1)
                #endif
            }
        }
        guard rc == 0 else { throw RepairError.renameFailed(label, errno) }
    }
}

#if canImport(SwiftUI) && !MIRSA_IG_REPAIR56_TESTS
@MainActor
private final class MirsaIGStorageRepairModel56: ObservableObject {
    @Published var stage: MirsaIGStorageRepair56.Stage = .dateModifiedFiles
    @Published var step0Candidates: [MirsaIGStorageRepair56.Step0Candidate] = []
    @Published var selectedStep0Paths: Set<String> = []
    @Published var step0TruncatedReason: String?
    @Published var step0WindowDescription = MirsaIGStorageRepair56.berlinTargetWindowEpoch().description
    @Published var step0Loading = false
    @Published var candidates: [String] = []
    @Published var receipts: [MirsaIGStorageRepair56.Receipt] = []
    @Published var message: String?
    @Published var didApplyStage = false
    @Published var working = false

    let app: ManagedApp
    private let store: AppsStore
    private var step0Task: Task<Void, Never>?

    init(app: ManagedApp, store: AppsStore) {
        self.app = app
        self.store = store
        refresh()
    }

    deinit {
        step0Task?.cancel()
    }

    func refresh() {
        let root = AppsStore.dataDir(app.id)
        let allReceipts = MirsaIGStorageRepair56.loadReceipts()
            .filter { $0.guestRootPath == root.standardizedFileURL.path }
        receipts = allReceipts.sorted { $0.createdAtEpochMs > $1.createdAtEpochMs }
        if !didApplyStage {
            if let highest = allReceipts.map(\.stage.rawValue).max(),
               let next = MirsaIGStorageRepair56.Stage(rawValue: min(3, highest + 1)) {
                stage = next
            } else {
                stage = .dateModifiedFiles
            }
        }
        loadCandidates()
    }

    func loadCandidates() {
        step0Task?.cancel()
        step0Task = nil
        let root = AppsStore.dataDir(app.id)
        if stage == .dateModifiedFiles {
            candidates = []
            step0Candidates = []
            selectedStep0Paths = []
            step0TruncatedReason = nil
            step0Loading = true
            let activeStage = stage
            step0Task = Task.detached(priority: .userInitiated) {
                do {
                    let preview = try MirsaIGStorageRepair56.previewStep0Candidates(guestRoot: root)
                    await MainActor.run {
                        guard self.stage == activeStage else { return }
                        self.step0Candidates = preview.candidates
                        self.step0TruncatedReason = preview.truncatedReason
                        self.step0WindowDescription = preview.windowDescription
                        self.step0Loading = false
                    }
                } catch is CancellationError {
                    await MainActor.run { self.step0Loading = false }
                } catch {
                    await MainActor.run {
                        guard self.stage == activeStage else { return }
                        self.step0Loading = false
                        self.message = error.localizedDescription
                    }
                }
            }
            return
        }
        step0Loading = false
        do {
            candidates = try MirsaIGStorageRepair56.previewCandidates(stage: stage, guestRoot: root)
        } catch {
            candidates = []
            message = error.localizedDescription
        }
    }

    func toggleStep0Selection(_ path: String) {
        if selectedStep0Paths.contains(path) {
            selectedStep0Paths.remove(path)
        } else {
            selectedStep0Paths.insert(path)
        }
    }

    func advanceStage() {
        guard let next = stage.next else { return }
        stage = next
        didApplyStage = false
        message = nil
        loadCandidates()
    }

    func applyCurrentStage() {
        guard !working else { return }
        guard !AppsStore.containerIsLoadedOrLaunching(app.id) else {
            message = MirsaIGStorageRepair56.RepairError.guestRunning.localizedDescription
            return
        }
        guard let lease = store.beginIGQuarantineLease55() else {
            message = tr("Finish the current app operation before continuing.", "خلّص عملية التطبيق الحالية قبل المتابعة.")
            return
        }
        working = true
        defer {
            store.endIGQuarantineLease55(lease)
            working = false
        }
        do {
            let ownership = PortableBackup43Ownership.shared
            let mutLease = try ownership.beginMutation()
            defer { ownership.endMutation(mutLease) }
            guard !AppsStore.containerIsLoadedOrLaunching(app.id) else {
                throw MirsaIGStorageRepair56.RepairError.guestRunning
            }
            let root = AppsStore.dataDir(app.id)
            let receipt: MirsaIGStorageRepair56.Receipt
            if stage == .dateModifiedFiles {
                receipt = try MirsaIGStorageRepair56.applyStep0(selectedRelativePaths: Array(selectedStep0Paths), guestRoot: root)
                selectedStep0Paths = []
            } else {
                receipt = try MirsaIGStorageRepair56.applyStage(stage, guestRoot: root)
            }
            didApplyStage = true
            message = tr(
                "Step \(stage.rawValue) moved \(receipt.entries.count) item(s) by rename. Originals are preserved for undo. Relaunch Instagram to test before running the next step.",
                "الخطوة \(stage.rawValue) نقلت \(receipt.entries.count) عنصر بإعادة التسمية مع الاحتفاظ بالأصل للاسترجاع. أعد فتح إنستغرام للاختبار قبل الخطوة التالية."
            )
            refresh()
        } catch {
            message = error.localizedDescription
            loadCandidates()
        }
    }

    func restore(_ receipt: MirsaIGStorageRepair56.Receipt) {
        guard !working else { return }
        guard !AppsStore.containerIsLoadedOrLaunching(app.id) else {
            message = MirsaIGStorageRepair56.RepairError.guestRunning.localizedDescription
            return
        }
        guard let lease = store.beginIGQuarantineLease55() else {
            message = tr("Finish the current app operation before continuing.", "خلّص عملية التطبيق الحالية قبل المتابعة.")
            return
        }
        working = true
        defer {
            store.endIGQuarantineLease55(lease)
            working = false
        }
        do {
            let ownership = PortableBackup43Ownership.shared
            let mutLease = try ownership.beginMutation()
            defer { ownership.endMutation(mutLease) }
            guard !AppsStore.containerIsLoadedOrLaunching(app.id) else {
                throw MirsaIGStorageRepair56.RepairError.guestRunning
            }
            let conflicts = try MirsaIGStorageRepair56.restoreReceipt(receipt.id, guestRoot: AppsStore.dataDir(app.id))
            message = conflicts.isEmpty
                ? tr("Restored Step \(receipt.stage.rawValue) items without overwriting existing files.", "تم استرجاع عناصر الخطوة \(receipt.stage.rawValue) بدون استبدال أي ملفات موجودة.")
                : conflicts.joined(separator: "\n")
            didApplyStage = false
            refresh()
        } catch {
            message = error.localizedDescription
        }
    }
}

struct MirsaIGStorageRepairSheet56: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model: MirsaIGStorageRepairModel56
    private let store: AppsStore

    init(app: ManagedApp, store: AppsStore) {
        self.store = store
        _model = StateObject(wrappedValue: MirsaIGStorageRepairModel56(app: app, store: store))
    }

    private func stageTitle(_ stage: MirsaIGStorageRepair56.Stage) -> String {
        switch stage {
        case .dateModifiedFiles:
            return tr("Step 0 of 3 · Files modified 2026-12-15 (Europe/Berlin)", "الخطوة ٠ من ٣ · ملفات معدّلة 2026-12-15 (Europe/Berlin)")
        case .diskStorageSubdirs:
            return tr("Step 1 of 3 · Notes & Direct disk subfolders", "الخطوة ١ من ٣ · مجلدات Notes و Direct الفرعية")
        case .wholeDiskStorage:
            return tr("Step 2 of 3 · IGObjectDiskStorage folder", "الخطوة ٢ من ٣ · مجلد IGObjectDiskStorage الكامل")
        case .directCaches:
            return tr("Step 3 of 3 · Direct cache folders", "الخطوة ٣ من ٣ · مجلدات كاش Direct")
        }
    }

    private var applyDisabled: Bool {
        if model.working { return true }
        if model.stage == .dateModifiedFiles {
            return model.step0Loading || model.selectedStep0Paths.isEmpty
        }
        return model.candidates.isEmpty
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label(tr("Repair Instagram storage", "إصلاح تخزين إنستغرام"), systemImage: "wrench.and.screwdriver")
                    Text(tr("Runs one reversible rename step at a time. Login, Keychain, Preferences, Cookies, and prior Notes backups are untouched. Relaunch Instagram between steps.",
                            "ينفذ خطوة إعادة تسمية واحدة قابلة للاسترجاع في كل مرة. تسجيل الدخول و Keychain والتفضيلات و Cookies والنسخ السابقة لا تُمس. أعد تشغيل إنستغرام بين الخطوات."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section(stageTitle(model.stage)) {
                    if model.stage == .dateModifiedFiles {
                        Text(tr("Window: \(model.step0WindowDescription). File timestamps alone do not prove corruption or cause; opaque files remain unchecked unless you select them.",
                                "النطاق: \(model.step0WindowDescription). تاريخ التعديل وحده لا يثبت سبب الخلل؛ تبقى الملفات غير محددة حتى تختارها بنفسك."))
                            .font(.caption).foregroundStyle(.secondary)
                        if let trunc = model.step0TruncatedReason {
                            Text(trunc).font(.caption).foregroundStyle(.orange)
                        }
                        if model.step0Loading {
                            ProgressView(tr("Listing file metadata…", "جارٍ قراءة بيانات الملفات…"))
                        } else if model.step0Candidates.isEmpty {
                            Text(tr("No non-protected files modified on 2026-12-15 (Europe/Berlin) were found. You can continue to Step 1.",
                                    "لم يتم العثور على ملفات غير محمية معدّلة في 2026-12-15 (Europe/Berlin). يمكنك المتابعة للخطوة ١."))
                                .font(.footnote).foregroundStyle(.secondary)
                        } else {
                            ForEach(model.step0Candidates) { item in
                                Button {
                                    model.toggleStep0Selection(item.relativePath)
                                } label: {
                                    HStack(alignment: .top, spacing: 10) {
                                        Image(systemName: model.selectedStep0Paths.contains(item.relativePath) ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(model.selectedStep0Paths.contains(item.relativePath) ? Color.accentColor : .secondary)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.accountRelativePath)
                                                .font(.caption.monospaced())
                                                .foregroundStyle(.primary)
                                            Text("\(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file)) · \(item.modifiedBerlinText)")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                            if item.knownCacheCandidate {
                                                Text(tr("Known Notes/cache path", "مسار Notes/كاش معروف"))
                                                    .font(.caption2).foregroundStyle(.secondary)
                                            }
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    } else if model.candidates.isEmpty {
                        Text(tr("No eligible paths found for Step \(model.stage.rawValue). Nothing changed.",
                                "لم يتم العثور على مسارات مؤهلة للخطوة \(model.stage.rawValue). لم يتغير شيء."))
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        ForEach(model.candidates, id: \.self) { path in
                            Text(path).font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }
                    Button(tr("Repair Instagram storage", "إصلاح تخزين إنستغرام")) {
                        model.applyCurrentStage()
                    }
                    .disabled(applyDisabled)
                    if let next = model.stage.next {
                        Button(tr("Continue to Step \(next.rawValue)", "الانتقال للخطوة \(next.rawValue)")) {
                            model.advanceStage()
                        }
                        .disabled(model.working)
                    }
                    if model.didApplyStage {
                        Button(tr("Relaunch Instagram", "إعادة تشغيل إنستغرام")) {
                            let app = model.app
                            dismiss()
                            store.launch(app)
                        }
                        .disabled(model.working || store.busy != nil)
                    }
                }
                if let message = model.message {
                    Section {
                        Text(message).font(.footnote).textSelection(.enabled)
                    }
                }
                if !model.receipts.isEmpty {
                    Section(tr("Undo / Restore", "تراجع / استرجاع")) {
                        ForEach(model.receipts) { receipt in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(stageTitle(receipt.stage)).font(.subheadline.weight(.medium))
                                ForEach(receipt.entries, id: \.quarantinedRelativePath) { entry in
                                    Text(entry.originalRelativePath).font(.caption.monospaced()).foregroundStyle(.secondary)
                                }
                                Button(tr("Restore Step \(receipt.stage.rawValue)", "استرجاع الخطوة \(receipt.stage.rawValue)")) {
                                    model.restore(receipt)
                                }
                                .disabled(model.working)
                            }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background { AuroraBackground(paused: true) }
            .navigationTitle(tr("Repair Instagram storage", "إصلاح تخزين إنستغرام"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr("Done", "تم")) { dismiss() }.disabled(model.working)
                }
            }
        }
        .mirsaSheetBackground()
        .interactiveDismissDisabled(model.working)
    }
}
#endif
