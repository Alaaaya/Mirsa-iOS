#if MIRSA_BACKUP55_FIXTURE
import Foundation
import ZIPFoundation
@_silgen_name("MirsaHostRootsCapture")
private func capture(_ home: UnsafePointer<CChar>, _ initial: UnsafePointer<CChar>)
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
        base.path.withCString { capture($0, $0) }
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
        // Both legitimate persistent root families must work through the same captured anchor.
        let documents = base.appendingPathComponent("Documents/Backups")
        let guestLibrary = base.appendingPathComponent("Library/Application Support/AirCardApps/Container/Data/guest/Library")
        for legitimate in [documents, guestLibrary] {
            try fm.createDirectory(at: legitimate, withIntermediateDirectories: true)
            var spellings = [legitimate]
            #if canImport(Darwin)
            let canonical = legitimate.path.hasPrefix("/var/") ? "/private" + legitimate.path : legitimate.path
            if canonical.hasPrefix("/private/var/") {
                spellings = [URL(fileURLWithPath: canonical), URL(fileURLWithPath: String(canonical.dropFirst(8)))]
            }
            #endif
            for spelling in spellings {
                let fd = try GuestBackup55.trustedDirectory(spelling)
                var opened = stat(), expected = stat()
                try check(fstat(fd, &opened) == 0 && stat(legitimate.path, &expected) == 0 &&
                          opened.st_dev == expected.st_dev && opened.st_ino == expected.st_ino,
                          "legitimate root alias lost captured identity")
                close(fd)
            }
        }
        func rejectRoot(_ candidate: URL) throws {
            do {
                let fd = try GuestBackup55.trustedDirectory(candidate); close(fd)
                throw NSError(domain: "unsafe root accepted", code: 11)
            } catch is GuestBackup55.Failure {}
        }
        let sibling = URL(fileURLWithPath: base.path + "-lookalike")
        try fm.createDirectory(at: sibling, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: sibling) }
        try rejectRoot(sibling)
        for suffix in ["/../", "/%2e%2e/", "/%2E%2E/", "/%2e/"] {
            let encoded = base.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + suffix
            try rejectRoot(try { guard let u = URL(string: encoded) else { throw NSError(domain: "URL", code: 1) }; return u }())
        }
        let linkedRoot = base.appendingPathComponent("linked-legitimate")
        try fm.createSymbolicLink(at: linkedRoot, withDestinationURL: documents)
        try rejectRoot(linkedRoot)
        try rejectRoot(linkedRoot.appendingPathComponent("nested"))
        print("PASS legitimate Documents/Backups and guest Library roots through OS aliases; lookalike and encoded dot escapes rejected")
        let hardlinks = try root("hardlinks")
        try put(hardlinks, "first", "must not back up hardlinks")
        try fm.linkItem(at: hardlinks.appendingPathComponent("first"), to: hardlinks.appendingPathComponent("second"))
        do {
            _ = try GuestBackup55.create(root: hardlinks, destination: zip("hardlinks"))
            throw NSError(domain: "hardlink accepted", code: 12)
        } catch is GuestBackup55.Failure {}
        try check(!fm.fileExists(atPath: zip("hardlinks").path), "hardlink failure ZIP retained")
        print("PASS hardlinks rejected and failed archive removed")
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
        let bounds = try root("bounds")
        try Data().write(to: bounds.appendingPathComponent("empty"))
        let binary = Data((0..<65536).map { UInt8($0 % 256) })
        try binary.write(to: bounds.appendingPathComponent("binary"))
        let sparse = bounds.appendingPathComponent("sparse")
        let sparseFD = open(sparse.path, O_RDWR | O_CREAT | O_EXCL, 0o600)
        try check(sparseFD >= 0, "sparse create")
        try check(ftruncate(sparseFD, 64 * 1024 * 1024) == 0, "sparse truncate")
        close(sparseFD)
        let bounded = try GuestBackup55.create(root: bounds, destination: zip("bounds"))
        try bounded.requireComplete()
        let restored = try root("bounds-restored")
        try fm.unzipItem(at: bounded.archive, to: restored)
        try check(try Data(contentsOf: restored.appendingPathComponent("data/binary")) == binary, "binary mismatch")
        let emptySize = try fm.attributesOfItem(atPath: restored.appendingPathComponent("data/empty").path)[.size] as! NSNumber
        try check(emptySize.intValue == 0, "empty mismatch")
        let sparseRead = open(restored.appendingPathComponent("data/sparse").path, O_RDONLY)
        try check(sparseRead >= 0, "sparse restore open")
        var buf = [UInt8](repeating: 1, count: 65536)
        var total = 0
        while true {
            let n = read(sparseRead, &buf, buf.count)
            try check(n >= 0, "sparse read error")
            if n == 0 { break }
            try check(buf.prefix(n).allSatisfy { $0 == 0 }, "sparse nonzero")
            total += n
        }
        close(sparseRead)
        try check(total == 64 * 1024 * 1024, "sparse size")
        print("PASS empty binary 64MiB sparse restore CRC and streaming bytes")
        let ancestor = try root("ancestor")
        try fm.createSymbolicLink(atPath: ancestor.appendingPathComponent("linked").path, withDestinationPath: bounds.path)
        do {
            _ = try GuestBackup55.create(root: ancestor.appendingPathComponent("linked"), destination: zip("ancestor"))
            throw NSError(domain: "ancestor followed", code: 8)
        } catch is GuestBackup55.Failure {}
        let tamper = try root("tamper")
        try put(tamper, "victim", "payload")
        let target = zip("tamper")
        var replaced = false
        do {
            _ = try GuestBackup55.create(root: tamper, destination: target, hooks: .init(beforeRead: { _, _ in
                if !replaced {
                    replaced = true
                    try fm.removeItem(at: target)
                    try Data("replacement must survive".utf8).write(to: target)
                }
            }))
            throw NSError(domain: "tamper accepted", code: 9)
        } catch is GuestBackup55.Failure {}
        try check(try String(contentsOf: target, encoding: .utf8) == "replacement must survive", "cleanup deleted replacement inode")
        print("PASS destination tamper failure cleans only own inode")
        let rootRace = try root("root-race")
        try put(rootRace, "victim", "original root bytes")
        let moved = base.appendingPathComponent("root-moved")
        let rr = try GuestBackup55.create(root: rootRace, destination: zip("root-race"), hooks: .init(beforeOpen: { _, _ in
            try fm.moveItem(at: rootRace, to: moved)
            try fm.createSymbolicLink(atPath: rootRace.path, withDestinationPath: bounds.path)
        }))
        let rrOut = try root("rr-out")
        try fm.unzipItem(at: rr.archive, to: rrOut)
        try check(try String(contentsOf: rrOut.appendingPathComponent("data/victim"), encoding: .utf8) == "original root bytes", "root replacement escaped pinned fd")
        print("PASS root replacement retains pinned source only")
        let oldBase = base.appendingPathExtension("moved")
        try fm.moveItem(at: base, to: oldBase)
        defer { try? fm.removeItem(at: oldBase) }
        try fm.createSymbolicLink(atPath: base.path, withDestinationPath: oldBase.path)
        do {
            _ = try GuestBackup55.create(root: base.appendingPathComponent("bounds"), destination: base.appendingPathComponent("blocked.zip"))
            throw NSError(domain: "host replacement accepted", code: 10)
        } catch is GuestBackup55.Failure {}
        print("PASS captured host replacement fails closed")

    }
}

#endif
