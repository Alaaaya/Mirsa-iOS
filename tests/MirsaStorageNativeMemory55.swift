// Native macOS gate, compiled by run-storage-native-memory55.py.
// No fake hash. Scan methods are extracted verbatim; ScanIO is compiled unchanged.
// No full UI/MainActor lifecycle or actual-iPhone memory validation is implied.
import Foundation
import CryptoKit
#if canImport(Darwin)
import Darwin
#endif

enum NativeFixture {
    // Match production's trusted home anchor, never canonicalize arbitrary roots.
    static let anchor: URL = {
        #if canImport(Darwin)
        var template = Array((NSHomeDirectory() + "/.mirsa-memory55-XXXXXX").utf8CString)
        guard let path = mkdtemp(&template) else { fatalError("exclusive fixture mkdtemp failed") }
        return URL(fileURLWithPath: String(cString: path), isDirectory: true)
        #else
        fatalError("Darwin required")
        #endif
    }()
    static func pathPreflight() {
        #if canImport(Darwin)
        func emit(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }
        func inspect(_ label: String, _ url: URL) {
            emit("PATH_PREFLIGHT " + label + " path=" + url.path)
            var fd = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            defer { if fd >= 0 { close(fd) } }
            var prefix = ""
            for part in url.path.split(separator: "/") {
                prefix += "/" + part
                var info = stat()
                errno = 0
                let ls = lstat(prefix, &info)
                let le = errno
                errno = 0
                let next = fd >= 0 ? openat(fd, String(part), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC) : -1
                let oe = errno
                emit("PATH_COMPONENT path=\(prefix) lstat=\(ls) lstat_errno=\(le) mode=\(info.st_mode) uid=\(info.st_uid) openat=\(next) errno=\(oe)")
                if next < 0 { break }
                close(fd); fd = next
            }
        }
        let outside = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        inspect("former-outside-temp", outside)
        let home = URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL
        inspect("actual-home", home)
        inspect("resolved-trusted-home", home.resolvingSymlinksInPath())
        inspect("exclusive-fixture", anchor)
        let pinned = open(home.resolvingSymlinksInPath().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        emit("TRUSTED_HOME_OPEN fd=\(pinned) errno=\(errno)")
        if pinned >= 0 { close(pinned) }
        #endif
    }
    static let root: URL = {
        var url = anchor
        #if canImport(Darwin)
        if CommandLine.arguments.dropFirst().first == "long-path-rows" {
            // Darwin PATH_MAX is not Linux PATH_MAX. Leave space for production
            // bucket suffix + long NAME_MAX-constrained leaf.
            while url.path.utf8.count + 180 + 240 + 100 < Int(PATH_MAX) {
                url.appendPathComponent(String(repeating: "p", count: 180))
            }
        }
        #endif
        return url
    }()
    static let limit: Int64 = 256 * 1024 * 1024
    static let sparseSize: Int64 = 4_310_000_000
    static let hashFileSize = 128 * 1024 * 1024
    static let rowCount = 100_000
    static var fm: FileManager { .default }
    static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw NSError(domain: "NativeMemory55", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    static func directory(_ relative: String) throws -> URL {
        let url = root.appendingPathComponent(relative)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    static func peakRSS() throws -> Int64 {
        #if canImport(Darwin)
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { throw POSIXError(.EIO) }
        return Int64(usage.ru_maxrss) // Darwin reports BYTES, not Linux KiB.
        #else
        throw NSError(domain: "NativeMemory55", code: 2, userInfo: [NSLocalizedDescriptionKey: "Darwin is required"])
        #endif
    }
    static func writeAll(_ fd: Int32, _ bytes: [UInt8]) throws {
        try bytes.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                #if canImport(Darwin)
                let n = Darwin.write(fd, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw POSIXError(.EIO) }
                offset += n
                #else
                throw NSError(domain: "NativeMemory55", code: 2)
                #endif
            }
        }
    }
    static func createSparse(_ file: URL) throws {
        #if canImport(Darwin)
        let fd = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        defer { close(fd) }
        try require(ftruncate(fd, off_t(sparseSize)) == 0, "sparse fixture creation failed")
        var info = stat()
        try require(fstat(fd, &info) == 0 && Int64(info.st_size) == sparseSize, "sparse fixture size mismatch")
        try require(Int64(info.st_blocks) * 512 < sparseSize / 2, "fixture is not sparse")
        #endif
    }
    static func createPayload(_ file: URL, block: [UInt8]) throws -> String {
        #if canImport(Darwin)
        let fd = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        defer { close(fd) }
        var hash = SHA256()
        var remaining = hashFileSize
        while remaining > 0 {
            try writeAll(fd, block)
            hash.update(data: Data(block)) // Real streaming oracle, bounded to one chunk.
            remaining -= block.count
        }
        var info = stat()
        try require(fstat(fd, &info) == 0 && info.st_size == hashFileSize, "hash fixture size mismatch")
        try require(Int64(info.st_blocks) * 512 >= Int64(hashFileSize), "hash candidate must be fully allocated, not sparse")
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
        #else
        throw NSError(domain: "NativeMemory55", code: 2)
        #endif
    }
    static func createRows(_ directory: URL, longNames: Bool = false) throws {
        #if canImport(Darwin)
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        defer { close(fd) }
        for index in 0..<rowCount {
            // Only setup objects get an explicit pool. Scanner iterations below
            // use production pool boundaries unchanged.
            try autoreleasepool {
                let stem = String(format: "%06d", index)
                let name = longNames ? stem + String(repeating: "n", count: 230 - stem.utf8.count) + ".ipa" : stem + ".ipa"
                let child = openat(fd, name, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
                guard child >= 0 else { throw POSIXError(.EIO) }
                close(child)
            }
        }
        #endif
    }
    static func createMetadata(_ url: URL, records: Int) throws {
        #if canImport(Darwin)
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        defer { close(fd) }
        try writeAll(fd, Array("[".utf8))
        for index in 0..<records {
            // Stream fixture JSON; don't retain a giant setup array/string.
            try autoreleasepool {
                let uuid = UUID().uuidString
                let row = (index == 0 ? "" : ",") + "{\"id\":\"" + uuid + "\",\"name\":\"N\",\"bundleID\":\"b\"}"
                try writeAll(fd, Array(row.utf8))
            }
        }
        try writeAll(fd, Array("]".utf8))
        #endif
    }
    static func createNearCapMetadata(_ url: URL) throws -> Int {
        #if canImport(Darwin)
        let target = MirsaStorageScanIO.indexByteLimit - 128
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        defer { close(fd) }
        var written = 0
        func append(_ value: String) throws {
            let bytes = Array(value.utf8)
            try writeAll(fd, bytes)
            written += bytes.count
        }
        try append("[")
        for index in 0..<(rowCount - 1) {
            try autoreleasepool {
                // Unknown fields exercise JSONDecoder's real parse/skip heap,
                // not merely the retained DTO array.
                let row = (index == 0 ? "" : ",") + "{\"id\":\"" + UUID().uuidString +
                    "\",\"name\":\"N\",\"bundleID\":\"b\",\"ignored\":{\"payload\":\"0123456789abcdef\"}}"
                try append(row)
            }
        }
        try append(",{\"id\":\"" + UUID().uuidString + "\",\"name\":\"N\",\"bundleID\":\"b\",\"ignored\":\"")
        let suffix = "\"}]"
        let padding = target - written - suffix.utf8.count
        try require(padding > 0, "near-cap fixture rows already exceed byte cap")
        let block = String(repeating: "x", count: 4096)
        var remaining = padding
        while remaining > 0 {
            let count = min(remaining, block.utf8.count)
            try append(String(block.prefix(count)))
            remaining -= count
        }
        try append(suffix)
        try require(written == target, "near-cap JSON byte count mismatch")
        return written
        #else
        throw NSError(domain: "NativeMemory55", code: 2)
        #endif
    }

}

@main enum StorageNativeMemory55 {
    static func main() async {
        var baseline: Int64 = 0
        var setupPeak: Int64 = 0
        var result: [String: Any] = [:]
        do {
            guard CommandLine.arguments.count == 2 else { throw NSError(domain: "NativeMemory55", code: 3) }
            let mode = CommandLine.arguments[1]
            baseline = try NativeFixture.peakRSS()
            NativeFixture.pathPreflight()
            let root = NativeFixture.root
            try NativeFixture.fm.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? NativeFixture.fm.removeItem(at: NativeFixture.anchor) } // ONLY this newly-created fixture tree.
            result = [
                "case": mode, "platform": ProcessInfo.processInfo.operatingSystemVersionString,
                "rss_unit": "bytes (Darwin getrusage ru_maxrss)", "baseline_peak_rss_bytes": baseline,
                "limit_bytes": NativeFixture.limit, "production_chunk_bytes": MirsaStorageScanIO.chunkSize,
                "production_entry_limit": MirsaStorageScanIO.entryLimit,
                "production_index_bytes": MirsaStorageScanIO.indexByteLimit,
                "production_budget": "100000 entries, 512 MiB reads, 8s monotonic default",
                "hash": "Apple CryptoKit SHA256, no replacement implementation",
            ]
            switch mode {
            case "sparse-temp":
                let folder = try NativeFixture.directory("managed-tmp/working")
                try NativeFixture.createSparse(folder.appendingPathComponent("4.31GB.tmp"))
                setupPeak = try NativeFixture.peakRSS()
                for _ in 0..<40 {
                    let found = try await MirsaStorageScanIO.background(budget: .init()) {
                        try NativeScanner.cacheRows()
                    }
                    try NativeFixture.require(found.count == 1 && found[0].size == NativeFixture.sparseSize, "stat-only cache total mismatch")
                    let all = try await MirsaStorageScanIO.background(budget: .init()) {
                        try NativeScanner.completeScan()
                    }
                    let cache = all[.cache] ?? []
                    try NativeFixture.require(cache.count == 1 && cache[0].size == NativeFixture.sparseSize, "full scan lost sparse cache")
                }
                // A one-byte read budget proves sparse inventory never reads payload.
                let found = try await MirsaStorageScanIO.background(budget: .init(bytes: 1)) { try NativeScanner.cacheRows() }
                try NativeFixture.require(found.first?.size == NativeFixture.sparseSize, "sparse scan unexpectedly read payload")
                result["iterations"] = 40
                result["logical_sparse_bytes"] = NativeFixture.sparseSize
                result["payload_read_budget_proof_bytes"] = 1
            case "real-hash":
                let folder = try NativeFixture.directory("ApplicationSupport/MirsaSignedExports/" + UUID().uuidString)
                var block = [UInt8](repeating: 0, count: MirsaStorageScanIO.chunkSize)
                #if canImport(Darwin)
                block.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
                #endif
                let a = folder.appendingPathComponent("A.ipa")
                let b = folder.appendingPathComponent("B.ipa")
                let c = folder.appendingPathComponent("C.ipa")
                let digestA = try NativeFixture.createPayload(a, block: block)
                let digestB = try NativeFixture.createPayload(b, block: block)
                block[0] ^= 0xff
                let digestC = try NativeFixture.createPayload(c, block: block)
                try NativeFixture.require(digestA == digestB && digestA != digestC, "real SHA256 oracle failed")
                setupPeak = try NativeFixture.peakRSS()
                var scanPeaks: [Int64] = []
                for _ in 0..<20 {
                    let rows = try await MirsaStorageScanIO.background(budget: .init()) { try NativeScanner.signedRows() }
                    let digests = Dictionary(uniqueKeysWithValues: rows.map { ($0.url.lastPathComponent, $0.contentDigest ?? "") })
                    try NativeFixture.require(rows.count == 3 && digests["A.ipa"] == digestA && digests["B.ipa"] == digestB && digests["C.ipa"] == digestC, "streamed production digests mismatch")
                    scanPeaks.append(try NativeFixture.peakRSS())
                    result["per_scan_peak_rss_bytes"] = scanPeaks
                    try NativeFixture.require(scanPeaks.last! <= NativeFixture.limit, "real scanSigned repeated-scan peak exceeds 256 MiB")

                }
                let warmupGrowth = scanPeaks.last! - scanPeaks[2]
                result["post_warmup_high_water_growth_bytes"] = warmupGrowth
                result["post_warmup_growth_limit_bytes"] = 32 * 1024 * 1024
                // High-water drift, not a proof that every allocation was released.
                // Allow 32 MiB allocator/cache slack after three warm-up scans.
                try NativeFixture.require(warmupGrowth <= 32 * 1024 * 1024, "20 scanSigned runs show excessive post-warmup high-water growth")
                // Explicit low read budget must reject, not silently return partial hashes.
                var rejected = false
                do {
                    _ = try await MirsaStorageScanIO.background(budget: .init(bytes: 300_000)) { try NativeScanner.signedRows() }
                } catch let error as NSError {
                    try NativeFixture.require(error.domain == "MirsaStorageScan", "unexpected low-budget error")
                    rejected = true
                }
                try NativeFixture.require(rejected, "hash byte budget did not reject")
                result["iterations"] = 20
                result["equal_size_files"] = 3
                result["file_bytes"] = NativeFixture.hashFileSize
                result["non_sparse_allocation_verified"] = true
                result["hash_read_cap_rejected"] = true
            case "retained-rows", "long-path-rows":
                let directory = try NativeFixture.directory("ApplicationSupport/AirCardApps/Originals")
                try NativeFixture.createRows(directory, longNames: mode == "long-path-rows")
                setupPeak = try NativeFixture.peakRSS()
                var boundedOutcomes: [String] = []
                for _ in 0..<3 {
                    // Keep all 100k physical fixture files, original long names,
                    // production row/byte/read caps and the absolute RSS gate.
                    do {
                        let rows = try await MirsaStorageScanIO.background(budget: .init(seconds: 120)) { try NativeScanner.originalRows() }
                        try NativeFixture.require(rows.count == NativeFixture.rowCount, "incomplete rows returned as complete")
                        withExtendedLifetime(rows) {}
                        boundedOutcomes.append("complete")
                    } catch let error as NSError {
                        try NativeFixture.require(error.domain == "MirsaStorageScan" && error.localizedDescription.contains("retained-row/byte budget"), "unexpected bounded scan error")
                        boundedOutcomes.append("bounded incomplete: " + error.localizedDescription)
                    }
                    let iterationPeak = try NativeFixture.peakRSS()
                    result["latest_iteration_peak_rss_bytes"] = iterationPeak
                    try NativeFixture.require(iterationPeak <= NativeFixture.limit, "retained rows/metadata exceed 256 MiB")
                }
                result["stress_budget_outcomes"] = boundedOutcomes
                result["physical_fixture_files"] = NativeFixture.rowCount
                result["false_complete_rejected"] = true
                // Independently exercise unchanged default deadline/limits. A slow
                // filesystem may yield the production incomplete-budget error.
                var defaultOutcome = "complete"
                do {
                    let rows = try await MirsaStorageScanIO.background(budget: .init()) { try NativeScanner.originalRows() }
                    try NativeFixture.require(rows.count == NativeFixture.rowCount, "default rows incomplete without error")
                } catch let error as NSError {
                    try NativeFixture.require(error.domain == "MirsaStorageScan" && error.localizedDescription.contains("budget"), "unexpected default scan failure")
                    defaultOutcome = "bounded incomplete: " + error.localizedDescription
                }
                result["iterations"] = 3
                result["production_retained_row_limit"] = 12_000
                result["production_retained_byte_limit"] = 16 * 1024 * 1024
                result["parent_path_utf8_bytes"] = directory.path.utf8.count
                result["leaf_utf8_bytes"] = mode == "long-path-rows" ? 234 : 10
                result["retained_bytes_are_not_analytically_bounded_by_entry_count"] = true
                result["stress_budget_time_seconds"] = 120
                result["default_budget_outcome"] = defaultOutcome
            case "near-cap-metadata":
                let folder = try NativeFixture.directory("metadata")
                let index = folder.appendingPathComponent("near-cap.json")
                let rawBytes = try NativeFixture.createNearCapMetadata(index)
                setupPeak = try NativeFixture.peakRSS()
                result["raw_index_bytes"] = rawBytes
                result["ignored_fields"] = "99999 nested unknown payload objects + one large unknown string"
                result["raw_index_cap_is_not_a_JSONDecoder_heap_bound"] = true
                for _ in 0..<3 {
                    let rows: [MirsaStorageAppMetadata] = try await MirsaStorageScanIO.background(budget: .init(seconds: 120)) {
                        try MirsaStorageScanIO.optionalIndex(index)
                    }
                    try NativeFixture.require(rows.count == NativeFixture.rowCount, "near-cap metadata row count mismatch")
                    withExtendedLifetime(rows) {}
                    let peak = try NativeFixture.peakRSS()
                    result["latest_iteration_peak_rss_bytes"] = peak
                    try NativeFixture.require(peak <= NativeFixture.limit, "near-cap native JSONDecoder peak exceeds 256 MiB")
                }
                result["iterations"] = 3
                result["retained_metadata_per_iteration"] = NativeFixture.rowCount
                result["stress_budget_time_seconds"] = 120
            case "metadata-cap":
                let folder = try NativeFixture.directory("metadata")
                let exact = folder.appendingPathComponent("exact.json")
                let overflow = folder.appendingPathComponent("overflow.json")
                try NativeFixture.createMetadata(exact, records: NativeFixture.rowCount)
                try NativeFixture.createMetadata(overflow, records: NativeFixture.rowCount + 1)
                setupPeak = try NativeFixture.peakRSS()
                for _ in 0..<3 {
                    let rows: [MirsaStorageAppMetadata] = try await MirsaStorageScanIO.background(budget: .init(seconds: 120)) {
                        try MirsaStorageScanIO.optionalIndex(exact)
                    }
                    try NativeFixture.require(rows.count == NativeFixture.rowCount, "100k metadata retention not reached")
                    withExtendedLifetime(rows) {}
                    let iterationPeak = try NativeFixture.peakRSS()
                    result["latest_iteration_peak_rss_bytes"] = iterationPeak
                    try NativeFixture.require(iterationPeak <= NativeFixture.limit, "retained rows/metadata exceed 256 MiB; count cap is not a retained-byte bound")
                }
                var overflowRejected = false
                do {
                    let _: [MirsaStorageAppMetadata] = try await MirsaStorageScanIO.background(budget: .init(seconds: 120)) {
                        try MirsaStorageScanIO.optionalIndex(overflow)
                    }
                } catch let error as NSError {
                    try NativeFixture.require(error.domain == "MirsaStorageScan" && error.localizedDescription.contains("budget"), "metadata failed for wrong reason")
                    overflowRejected = true
                }
                try NativeFixture.require(overflowRejected, "metadata record budget not enforced")
                let oversized = folder.appendingPathComponent("oversized.json")
                try NativeFixture.require(NativeFixture.fm.createFile(atPath: oversized.path, contents: nil), "oversized fixture creation failed")
                let handle = try FileHandle(forWritingTo: oversized)
                try handle.truncate(atOffset: UInt64(MirsaStorageScanIO.indexByteLimit + 1))
                try handle.close()
                var bytesRejected = false
                do {
                    let _: [MirsaStorageAppMetadata] = try await MirsaStorageScanIO.background(budget: .init()) {
                        try MirsaStorageScanIO.optionalIndex(oversized)
                    }
                } catch let error as NSError {
                    try NativeFixture.require(error.domain == "MirsaStorageScan" && error.localizedDescription.contains("16 MiB"), "metadata byte cap failed for wrong reason")
                    bytesRejected = true
                }
                try NativeFixture.require(bytesRejected, "metadata byte cap not enforced")
                result["iterations"] = 3
                result["retained_metadata_per_iteration"] = NativeFixture.rowCount
                result["stress_budget_time_seconds"] = 120
                result["record_100001_rejected"] = overflowRejected
                result["index_16MiB_plus_one_rejected"] = bytesRejected
            default: throw NSError(domain: "NativeMemory55", code: 3)
            }
            let peak = try NativeFixture.peakRSS()
            result["setup_peak_rss_bytes"] = setupPeak
            result["peak_rss_bytes"] = peak
            result["peak_minus_baseline_bytes"] = peak - baseline
            // Absolute process peak, INCLUDING fixture setup. Never baseline-subtract
            // to rescue a threshold failure. 256 MiB is a conservative regression gate,
            // not an iPhone memory entitlement or proof of UI/watchdog safety.
            try NativeFixture.require(peak <= NativeFixture.limit, "absolute process peak RSS exceeds 256 MiB")
            result["passed"] = true
        } catch {
            result["passed"] = false
            result["error"] = String(describing: error)
            result["baseline_peak_rss_bytes"] = baseline
            result["setup_peak_rss_bytes"] = setupPeak
            result["peak_rss_bytes"] = (try? NativeFixture.peakRSS()) ?? -1
        }
        if let bytes = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]),
           let line = String(data: bytes, encoding: .utf8) { print(line) }
        #if canImport(Darwin)
        if result["passed"] as? Bool != true { exit(1) }
        #endif
    }
}
