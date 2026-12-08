import Foundation

@main
enum Cancellation43Tests {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("source")
        try Data("hello".utf8).write(to: source)
        func rejects(_ status: Int, _ action: () throws -> Void) throws {
            do { try action(); fatalError("accepted rejected operation") }
            catch let error as LocalFileServer43Failure {
                precondition(error.status == status, "unexpected status \(error.status)")
            }
            let contents = try fm.contentsOfDirectory(atPath: root.path)
            precondition(!contents.contains { $0.hasPrefix(".mirsa-transfer-") })
            precondition(!fm.fileExists(atPath: root.appendingPathComponent("out").path))
        }
        let budget = try LocalFileServer43Storage(root: root, copyBudget: 4)
        try rejects(507) { try budget.put(["out"], source: source) }
        try rejects(507) { try budget.transfer(["source"], to: ["out"], move: false) }
        let expired = try LocalFileServer43Storage(root: root, copySeconds: 0)
        try rejects(408) { try expired.put(["out"], source: source) }
        try rejects(408) { try expired.transfer(["source"], to: ["out"], move: false) }
        let lifetime = LocalFileServer43Lifetime()
        let revoked = try LocalFileServer43Storage(root: root, lifetime: lifetime)
        lifetime.invalidate()
        try rejects(410) { try revoked.put(["out"], source: source) }
        try rejects(410) { try revoked.transfer(["source"], to: ["out"], move: false) }
        // Existing destinations are never replaced by publication, including after copying.
        let normal = try LocalFileServer43Storage(root: root)
        let existing = root.appendingPathComponent("existing")
        try Data("keep".utf8).write(to: existing)
        try rejects(412) { try normal.transfer(["source"], to: ["existing"], move: false) }
        let preserved = try Data(contentsOf: existing)
        precondition(preserved == Data("keep".utf8))
        // Real regular-file COPY, interrupted from a different thread while staging exists.
        let big = root.appendingPathComponent("big")
        precondition(fm.createFile(atPath: big.path, contents: nil))
        let bigHandle = try FileHandle(forWritingTo: big)
        try bigHandle.truncate(atOffset: 1_073_741_824)
        try bigHandle.close()
        let runningLifetime = LocalFileServer43Lifetime()
        let running = try LocalFileServer43Storage(root: root, lifetime: runningLifetime)
        let finished = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            defer { finished.signal() }
            do {
                try running.transfer(["big"], to: ["cancelled"], move: false)
                fatalError("COPY was published despite cancellation test")
            } catch let error as LocalFileServer43Failure {
                precondition(error.status == 410)
            } catch { fatalError("unexpected COPY error \(error)") }
        }
        let limit = ProcessInfo.processInfo.systemUptime + 5
        while !(try fm.contentsOfDirectory(atPath: root.path)).contains(where: { $0.hasPrefix(".mirsa-transfer-") }) {
            precondition(ProcessInfo.processInfo.systemUptime < limit, "COPY never started")
            Thread.sleep(forTimeInterval: 0.001)
        }
        runningLifetime.invalidate()
        precondition(!runningLifetime.active)
        precondition(finished.wait(timeout: .now() + 3) == .success, "COPY cancellation hung")
        let remaining = try fm.contentsOfDirectory(atPath: root.path)
        precondition(!remaining.contains { $0.hasPrefix(".mirsa-transfer-") })
        precondition(!remaining.contains("cancelled"))
        print("PASS 9 bounded-copy, deadline, revocation and no-overwrite checks")
    }
}
