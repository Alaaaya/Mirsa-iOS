#if MIRSA_STORAGE_SCAN_REGRESSION
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

final class ScanProbe: @unchecked Sendable {
    let started = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var _chunks = 0
    func chunk() {
        lock.lock(); _chunks += 1; let first = _chunks == 1; lock.unlock()
        if first { started.signal(); release.wait() }
    }
    var chunks: Int { lock.lock(); defer { lock.unlock() }; return _chunks }
}

@main
struct StorageScanRegression {
    static func main() async throws {
        let fm = FileManager.default
        let rawTemp = fm.temporaryDirectory.path
        let realTemp = rawTemp.withCString { cPath -> String in
            guard let rp = realpath(cPath, nil) else { return rawTemp }
            defer { free(rp) }
            return String(cString: rp)
        }
        let root = URL(fileURLWithPath: realTemp, isDirectory: true).appendingPathComponent("mirsa-storage-regression-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let file = root.appendingPathComponent("large.ipa")
        precondition(fm.createFile(atPath: file.path, contents: nil))
        let writer = try FileHandle(forWritingTo: file)
        try writer.truncate(atOffset: 2 * 1024 * 1024 * 1024)
        try writer.close()

        var bytes: Int64 = 0
        var largest = 0
        try MirsaStorageScanIO.readChunks(file) {
            bytes += Int64($0.count); largest = max(largest, $0.count)
        }
        precondition(bytes == 2 * 1024 * 1024 * 1024)
        precondition(largest == MirsaStorageScanIO.chunkSize)
        print("PASS 2 GiB streaming read, maximum chunk 262144 bytes")

        // Deterministic reproduction of .54's detached-worker ownership defect.
        // This is a concurrency defect demonstration, not a crash reproduction.
        let oldProbe = ScanProbe()
        let oldParent = Task.detached {
            await Task.detached {
                oldProbe.chunk()
                return Task.isCancelled
            }.value
        }
        precondition(oldProbe.started.wait(timeout: .now() + 10) == .success)
        oldParent.cancel()
        let replacement = Task.detached { oldProbe.chunk() }
        await replacement.value
        precondition(oldProbe.chunks == 2) // Replacement ran while first child was blocked.
        oldProbe.release.signal()
        let oldChildCanceled = await oldParent.value
        precondition(!oldChildCanceled)
        print("PASS .54 pattern reproduction: canceled parent leaves detached child uncanceled; replacement overlaps")

        let probe = ScanProbe()
        let task = Task.detached {
            try await MirsaStorageScanIO.background {
                try MirsaStorageScanIO.readChunks(file) { _ in probe.chunk() }
            }
        }
        precondition(probe.started.wait(timeout: .now() + 10) == .success)
        task.cancel()
        probe.release.signal()
        do { try await task.value; preconditionFailure("Cancellation lost") }
        catch is CancellationError {}
        precondition(probe.chunks == 1)
        print("PASS parent cancellation reaches hash loop before second chunk")

        let link = root.appendingPathComponent("loop")
        try fm.createSymbolicLink(at: link, withDestinationURL: root)
        var files: [URL] = []
        try MirsaStorageScanIO.walk(root) { url, _ in files.append(url) }
        precondition(files == [file])
        do { try MirsaStorageScanIO.readChunks(link) { _ in }; preconditionFailure("Followed symlink") }
        catch {}
        print("PASS symlink loop excluded and symlink read rejected")

        let directory = root.appendingPathComponent("deep")
        var deep = directory
        for _ in 0...MirsaStorageScanIO.depthLimit {
            try fm.createDirectory(at: deep, withIntermediateDirectories: true)
            deep.appendPathComponent("d")
        }
        // One further directory exceeds the allowed depth from 'directory'.
        try fm.createDirectory(at: deep, withIntermediateDirectories: true)
        do { try MirsaStorageScanIO.walk(directory) { _, _ in }; preconditionFailure("Depth cap ignored") }
        catch {}
        do { _ = try MirsaStorageScanIO.add(Int64.max, 1); preconditionFailure("Overflow ignored") }
        catch {}
        let missing = root.appendingPathComponent("missing")
        let missingChildren = try MirsaStorageScanIO.children(missing, directories: false)
        precondition(missingChildren.isEmpty)
        let invalid = file.appendingPathComponent("invalid")
        do { _ = try MirsaStorageScanIO.children(invalid, directories: false); preconditionFailure("I/O error swallowed") }
        catch {}
        print("PASS depth cap, overflow, optional missing root, actual I/O error")
        let metadataRoot = root.appendingPathComponent("metadata")
        try fm.createDirectory(at: metadataRoot, withIntermediateDirectories: true)
        let appIndex = metadataRoot.appendingPathComponent("library.json")
        let tweakIndex = metadataRoot.appendingPathComponent("index.json")
        let uuid = "00000000-0000-4000-8000-000000000001"
        let appRecord = #"{"id":"\#(uuid)","name":"Example","bundleID":"example.app","filename":"../../outside"}"#
        let tweakRecord = #"{"id":"\#(uuid)","name":"Example tweak","roots":["../../outside","/etc/passwd"]}"#
        try Data("[\(appRecord)]".utf8).write(to: appIndex)
        try Data("[\(tweakRecord)]".utf8).write(to: tweakIndex)
        let appBytes = try Data(contentsOf: appIndex)
        let tweakBytes = try Data(contentsOf: tweakIndex)
        let apps: [MirsaStorageAppMetadata] = try MirsaStorageScanIO.optionalIndex(appIndex)
        let tweaks: [MirsaStorageTweakMetadata] = try MirsaStorageScanIO.optionalIndex(tweakIndex)
        precondition(apps.count == 1 && apps[0].name == "Example")
        precondition(tweaks.count == 1 && tweaks[0].rootCount == 2)
        let unchangedApps = try Data(contentsOf: appIndex)
        let unchangedTweaks = try Data(contentsOf: tweakIndex)
        precondition(unchangedApps == appBytes && unchangedTweaks == tweakBytes)
        print("PASS optional DTO metadata decodes display fields, discards paths, no index writes")

        func rejectIndex(_ url: URL) throws {
            do {
                let _: [MirsaStorageAppMetadata] = try MirsaStorageScanIO.optionalIndex(url)
                preconditionFailure("Invalid index accepted")
            } catch is CancellationError {
                throw CancellationError()
            } catch {}
        }
        let missingIndex: [MirsaStorageAppMetadata] = try MirsaStorageScanIO.optionalIndex(metadataRoot.appendingPathComponent("absent.json"))
        precondition(missingIndex.isEmpty)
        try Data("[\(appRecord),\(appRecord)]".utf8).write(to: appIndex)
        try rejectIndex(appIndex)
        try Data("broken".utf8).write(to: appIndex)
        try rejectIndex(appIndex)
        let oversize = try FileHandle(forWritingTo: appIndex)
        try oversize.truncate(atOffset: UInt64(MirsaStorageScanIO.indexByteLimit + 1))
        try oversize.close()
        try rejectIndex(appIndex)
        let linkedIndex = metadataRoot.appendingPathComponent("linked.json")
        try fm.createSymbolicLink(at: linkedIndex, withDestinationURL: tweakIndex)
        try rejectIndex(linkedIndex)
        let linkedRoot = root.appendingPathComponent("metadata-link")
        try fm.createSymbolicLink(at: linkedRoot, withDestinationURL: metadataRoot)
        try rejectIndex(linkedRoot.appendingPathComponent("index.json"))
        try rejectIndex(metadataRoot) // Directory is not a regular index.
        try rejectIndex(file.appendingPathComponent("unreadable.json")) // ENOTDIR, not ENOENT.
        let fifo = metadataRoot.appendingPathComponent("fifo")
        precondition(mkfifo(fifo.path, 0o600) == 0)
        try rejectIndex(fifo) // Must reject without blocking on FIFO input.
        print("PASS duplicate UUID, malformed/oversized index, symlink file/bucket, nonregular and non-ENOENT errors")

        let cancelGate = DispatchSemaphore(value: 0)
        let cancelIndex = Task.detached {
            cancelGate.wait()
            let _: [MirsaStorageAppMetadata] = try MirsaStorageScanIO.optionalIndex(tweakIndex)
        }
        cancelIndex.cancel()
        cancelGate.signal()
        do { try await cancelIndex.value; preconditionFailure("Index cancellation swallowed") }
        catch is CancellationError {}
        print("PASS canceled metadata read remains CancellationError")

        // A broad tree spends one budget across separate category-like walks.
        let broad = root.appendingPathComponent("broad")
        try fm.createDirectory(at: broad, withIntermediateDirectories: true)
        for group in 0..<8 {
            let folder = broad.appendingPathComponent("d" + String(group))
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            for index in 0..<80 {
                precondition(fm.createFile(atPath: folder.appendingPathComponent(String(index)).path, contents: Data([1])))
            }
        }
        let shared = MirsaStorageScanIO.Budget(entries: 200)
        do {
            try await MirsaStorageScanIO.background(budget: shared) {
                try MirsaStorageScanIO.walk(broad.appendingPathComponent("d0")) { _, _ in }
            }
            try await MirsaStorageScanIO.background(budget: shared) {
                try MirsaStorageScanIO.walk(broad.appendingPathComponent("d1")) { _, _ in }
            }
            try await MirsaStorageScanIO.background(budget: shared) {
                try MirsaStorageScanIO.walk(broad.appendingPathComponent("d2")) { _, _ in }
            }
            preconditionFailure("Per-category reset escaped global entry cap")
        } catch let error as NSError { precondition(error.domain == "MirsaStorageScan") }

        let hugeTmp = root.appendingPathComponent("huge-tmp")
        try fm.createDirectory(at: hugeTmp, withIntermediateDirectories: true)
        let huge = hugeTmp.appendingPathComponent("4.31GB")
        precondition(fm.createFile(atPath: huge.path, contents: nil))
        let hugeWriter = try FileHandle(forWritingTo: huge)
        try hugeWriter.truncate(atOffset: 4_310_000_000)
        try hugeWriter.close()
        try fm.createSymbolicLink(at: hugeTmp.appendingPathComponent("cycle"), withDestinationURL: hugeTmp)
        let logical: Int64 = try await MirsaStorageScanIO.background(budget: .init(bytes: 1)) {
            var logical: Int64 = 0
            try MirsaStorageScanIO.walk(hugeTmp) { _, bytes in logical = try MirsaStorageScanIO.add(logical, bytes) }
            return logical
        }
        precondition(logical == 4_310_000_000) // Inventory uses stat, not payload reads.
        do {
            try await MirsaStorageScanIO.background(budget: .init(bytes: 300_000)) {
                try MirsaStorageScanIO.readChunks(huge) { _ in }
            }
            preconditionFailure("Hash read cap ignored")
        } catch let error as NSError { precondition(error.domain == "MirsaStorageScan") }
        do {
            try await MirsaStorageScanIO.background(budget: .init(seconds: 0)) {
                try MirsaStorageScanIO.walk(broad) { _, _ in }
            }
            preconditionFailure("Monotonic deadline ignored")
        } catch let error as NSError { precondition(error.domain == "MirsaStorageScan") }
        let ancestorLink = root.appendingPathComponent("ancestor")
        try fm.createSymbolicLink(at: ancestorLink, withDestinationURL: broad)
        do {
            _ = try MirsaStorageScanIO.children(ancestorLink.appendingPathComponent("d0"), directories: false)
            preconditionFailure("Symlink ancestor traversed")
        } catch {}
        print("PASS global cross-category entry cap, broad tree, 4.31 GB stat-only inventory, symlink cycle/ancestor, byte cap and monotonic timeout")

        // One retained ledger spans category arrays, selection/sort overhead,
        // metadata and matched traversal paths; dropping an array never resets it.
        let retained = MirsaStorageScanIO.Budget(seconds: 120)
        for _ in 0..<1000 { try retained.retain(path: "/category-one/" + String(repeating: "a", count: 234)) }
        for _ in 0..<1000 { try retained.retain(path: "/category-two/" + String(repeating: "b", count: 234)) }
        var retainedStopped = false
        do {
            for _ in 0..<12000 { try retained.retain(path: "/category-three/" + String(repeating: "c", count: 234)) }
        } catch let error as NSError {
            precondition(error.localizedDescription.contains("retained-row/byte budget"))
            retainedStopped = true
        }
        precondition(retainedStopped)
        do {
            try retained.check()
            preconditionFailure("Retention failure was swallowed by optional metadata")
        } catch let error as NSError { precondition(error.localizedDescription.contains("budget exhausted")) }
        let combined = MirsaStorageScanIO.Budget(seconds: 120)
        try combined.retainRecord(bytes: 64 * 1024 * 1024 - 4096)
        try combined.retain(path: "/first")
        do {
            try combined.retain(path: "/second")
            preconditionFailure("Metadata and category retention ledgers separated")
        } catch let error as NSError { precondition(error.localizedDescription.contains("aggregate retained-byte budget")) }

        // Deterministic fake-clock + WholeBudget fair reservation across categories
        final class FakeClock: @unchecked Sendable {
            private let lock = NSLock()
            var nowNs: UInt64 = 1_000_000_000
            func read() -> UInt64 { lock.lock(); defer { lock.unlock() }; return nowNs }
            func advance(seconds: Double) {
                lock.lock(); nowNs &+= UInt64(seconds * 1_000_000_000.0); lock.unlock()
            }
        }
        let clock = FakeClock()
        let reserve = MirsaStorageScanIO.CategoryReserve(entries: 5, bytes: 1_000, seconds: 2.0, retainedRows: 2, retainedBytes: 256)
        let cap = MirsaStorageScanIO.CategoryReserve(entries: 20, bytes: 4_000, seconds: 5.0, retainedRows: 6, retainedBytes: 1_024)
        let whole = MirsaStorageScanIO.WholeBudget(entries: 25, bytes: 5_000, seconds: 7.0, retainedRows: 8, retainedBytes: 1_280, aggregateRetainedBytes: 4096, clock: { clock.read() })
        let cat0 = try whole.makeCategoryBudget(remainingAfter: 1, reserve: reserve, cap: cap)
        clock.advance(seconds: 4.5)
        try cat0.check(entries: 1, bytes: 3_500); try cat0.retain(path: "/p0/a")
        clock.advance(seconds: 0.6)
        do {
            try await MirsaStorageScanIO.background(budget: cat0) { try MirsaStorageScanIO.checkpoint() }
            preconditionFailure("Expected cat0 time cap at 5.0s")
        } catch let error as NSError {
            precondition(error.localizedDescription.contains("time budget"))
        }
        // cat1 still receives at least its reserved 5 entries / 1000 bytes / 2.0s / 2 retained rows!
        let cat1 = try whole.makeCategoryBudget(remainingAfter: 0, reserve: reserve, cap: cap)
        try await MirsaStorageScanIO.background(budget: cat1) {
            for i in 0..<5 { try cat1.check(entries: 1); if i < 2 { try cat1.retain(path: "/c1/\(i)") } }
            try cat1.check(bytes: 1_000)
            clock.advance(seconds: 1.5)
            try MirsaStorageScanIO.checkpoint()
        }
        // Exhausting aggregate whole deadline stops before granting future categories
        clock.advance(seconds: 1.0)
        do {
            _ = try whole.makeCategoryBudget(remainingAfter: 0, reserve: reserve, cap: cap)
            preconditionFailure("Expected exhausted whole-scan time budget")
        } catch let error as NSError {
            precondition(error.localizedDescription.contains("time budget"))
        }
        // Missing root vs non-ENOENT error (regular file in path -> ENOTDIR)
        let missingRoot = root.appendingPathComponent("does-not-exist")
        let missingDirChildren = try MirsaStorageScanIO.children(missingRoot, directories: true)
        precondition(missingDirChildren.isEmpty)
        let fileAsRoot = root.appendingPathComponent("not-a-dir")
        try Data("x".utf8).write(to: fileAsRoot)
        do {
            _ = try MirsaStorageScanIO.children(fileAsRoot, directories: true)
            preconditionFailure("Regular file root must throw, not look missing")
        } catch let error as NSError {
            precondition(error.domain == NSPOSIXErrorDomain && error.code == Int(ENOTDIR))
        }
        print("PASS cumulative retention, fake-clock WholeBudget reservation, and missing-vs-ENOTDIR distinction")
        #if os(Linux)
        let status = try String(contentsOfFile: "/proc/self/status", encoding: .utf8)
        print(status.split(separator: "\n").filter { $0.hasPrefix("VmHWM:") }.joined())
        #endif
    }
}
#endif
