#if MIRSA_STORAGE_SCAN_REGRESSION
import Foundation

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
        let root = fm.temporaryDirectory.appendingPathComponent("mirsa-storage-regression-" + UUID().uuidString)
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
        #if os(Linux)
        let status = try String(contentsOfFile: "/proc/self/status", encoding: .utf8)
        print(status.split(separator: "\n").filter { $0.hasPrefix("VmHWM:") }.joined())
        #endif
    }
}
#endif
