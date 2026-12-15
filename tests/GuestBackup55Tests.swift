#if MIRSA_BACKUP55_FIXTURE
import Foundation
import ZIPFoundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

@main struct GuestBackup55Tests {
    static func main() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("backup55-" + UUID().uuidString)
        try fm.createDirectory(at: base, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: base) }
        func root(_ name: String) throws -> URL {
            let u = base.appendingPathComponent(name)
            try fm.createDirectory(at: u, withIntermediateDirectories: false)
            return u
        }
        func put(_ dir: URL, _ name: String, _ value: String) throws {
            try Data(value.utf8).write(to: dir.appendingPathComponent(name))
        }
        func zip(_ name: String) -> URL { base.appendingPathComponent(name + ".zip") }
        func check(_ b: Bool, _ text: String) throws {
            guard b else { throw GuestBackup55.Failure(message: text) }
        }
        let source = try root("source")
        try put(source, "good", "restored bytes")
        try fm.createSymbolicLink(atPath: source.appendingPathComponent("broken").path, withDestinationPath: "missing")
        let outside = base.appendingPathComponent("outside")
        try Data("private external bytes".utf8).write(to: outside)
        try fm.createSymbolicLink(atPath: source.appendingPathComponent("external").path, withDestinationPath: outside.path)
        try fm.createSymbolicLink(atPath: source.appendingPathComponent("internal").path, withDestinationPath: "good")
        let partial = try GuestBackup55.create(root: source, destination: zip("partial"))
        try check(!partial.isComplete && partial.omissions.count == 3, "links not reported")
        try check(partial.omissions.allSatisfy { $0.reason == "symbolic-link-not-followed" && !$0.relativePath.hasPrefix("/") }, "unsafe metadata")
        do { try partial.requireComplete(); throw NSError(domain: "partial erroneously accepted", code: 1) }
        catch is GuestBackup55.Failure {}
        let decoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(partial.omissions)) as! [[String: Any]]
        try check(decoded.allSatisfy { Set($0.keys) == Set(["relativePath", "reason"]) }, "metadata includes other fields")
        let restore = try root("restore")
        try fm.unzipItem(at: partial.archive, to: restore)
        try check(try String(contentsOf: restore.appendingPathComponent("data/good"), encoding: .utf8) == "restored bytes", "restore corruption")
        try check(!fm.fileExists(atPath: restore.appendingPathComponent("data/external").path), "external link restored")
        print("PASS broken, external, internal links omitted and explicit partial; predelete denial; ZIP CRC restore")
        let vanished = try root("vanish")
        try put(vanished, "gone", "gone")
        let v = try GuestBackup55.create(root: vanished, destination: zip("vanish"),
            hooks: .init(beforeOpen: { fd, name in _ = unlinkat(fd, name, 0) }))
        try check(v.omissions == [.init(relativePath: "gone", reason: "vanished-before-open")], "vanish not distinct")
        print("PASS enumerate/open disappearance")
        let raced = try root("race")
        try put(raced, "victim", "original")
        let r = try GuestBackup55.create(root: raced, destination: zip("race"), hooks: .init(beforeOpen: { fd, name in
            _ = unlinkat(fd, name, 0)
            guard symlinkat(outside.path, fd, name) == 0 else { throw NSError(domain: "fixture", code: 2) }
        }))
        try check(!r.isComplete && r.omissions.count == 1, "raced symlink followed")
        print("PASS file replaced with external link before open")
        let pinned = try root("pinned")
        try put(pinned, "victim", "pinned original")
        do {
            _ = try GuestBackup55.create(root: pinned, destination: zip("pinned"), hooks: .init(beforeRead: { _, _ in
                try fm.moveItem(at: pinned.appendingPathComponent("victim"), to: pinned.appendingPathComponent("saved"))
                try fm.createSymbolicLink(atPath: pinned.appendingPathComponent("victim").path, withDestinationPath: outside.path)
            }))
            throw NSError(domain: "changed file accepted", code: 5)
        } catch is GuestBackup55.Failure {}
        try check(!fm.fileExists(atPath: zip("pinned").path), "changed-source ZIP retained")
        print("PASS pathname replacement after pin fails closed, never follows replacement")
        let io = try root("io")
        try put(io, "bad", "unreadable")
        do {
            _ = try GuestBackup55.create(root: io, destination: zip("io"), hooks: .init(beforeRead: { fd, _ in
                _ = close(fd) // actual EBADF from production pread, not synthetic omission
            }))
            throw NSError(domain: "IO erroneously accepted", code: 3)
        } catch is GuestBackup55.Failure {}
        try check(!fm.fileExists(atPath: zip("io").path), "failed ZIP retained")
        print("PASS real EBADF read aborts, never omission")
        let special = try root("special")
        _ = mkfifo(special.appendingPathComponent("fifo").path, 0o600)
        do {
            _ = try GuestBackup55.create(root: special, destination: zip("special"))
            throw NSError(domain: "FIFO accepted", code: 4)
        } catch is GuestBackup55.Failure {}
        print("PASS special file rejected without blocking")
        let complete = try root("complete")
        try put(complete, "bytes", String(repeating: "valid", count: 20000))
        let c = try GuestBackup55.create(root: complete, destination: zip("complete"))
        try c.requireComplete()
        let out = try root("complete-restore")
        try fm.unzipItem(at: c.archive, to: out)
        try check(try Data(contentsOf: complete.appendingPathComponent("bytes")) == Data(contentsOf: out.appendingPathComponent("data/bytes")), "complete restore integrity")
        print("PASS complete ZIP restore byte integrity")
    }
}

#endif
