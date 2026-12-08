import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

@MainActor enum PersonalProjectDraftWriter { static func flushAll() throws {} }
@main enum NetworkOwnership43Tests {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("network43-" + UUID().uuidString)
        let root = base.appendingPathComponent("shared")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        var checks = 0
        func check(_ value: Bool) { precondition(value); checks += 1 }
        func rejects(_ action: () throws -> Void) {
            do { try action(); fatalError("accepted protected operation") } catch { checks += 1 }
        }
        let body = base.appendingPathComponent("body")
        try Data("original".utf8).write(to: body)
        let session = try LocalFileServer43Session(root: root, token: "test")
        session.authority = "localhost"
        func send(_ method: String, _ path: String, destination: String? = nil) -> LocalFileServer43Response {
            var headers = ["host": "localhost"]
            if let destination { headers["destination"] = "/s/test/" + destination }
            return session.respond(.init(method: method, target: "/s/test/" + path,
                                          headers: headers, length: method == "PUT" ? 8 : 0), body: body)
        }
        check(send("PUT", "source").status == 201)
        let gate = PortableBackup43Ownership.shared
        try gate.configureStartupRecovery {}
        // A listener/session already exists. Idle sharing must not block restore.
        try await gate.beginExclusiveAccess()
        for (method, path, destination) in [("PUT", "new", nil), ("COPY", "source", "copy"),
                                            ("MOVE", "source", "moved"), ("DELETE", "source", nil),
                                            ("MKCOL", "folder", nil)] as [(String, String, String?)] {
            check(send(method, path, destination: destination).status == 423)
        }
        check(try fm.contentsOfDirectory(atPath: root.path) == ["source"])
        check(try Data(contentsOf: root.appendingPathComponent("source")) == Data("original".utf8))
        gate.endExclusiveAccess()
        check(send("PUT", "new").status == 201)
        check(send("COPY", "source", destination: "copy").status == 201)
        check(send("MOVE", "copy", destination: "moved").status == 201)
        check(send("DELETE", "moved").status == 204)
        check(send("MKCOL", "folder").status == 201)
        // Normal transport response remains an open descriptor snapshot, not a re-open by path.
        let download = send("GET", "source")
        check(download.status == 200)
        try fm.moveItem(at: root.appendingPathComponent("source"), to: base.appendingPathComponent("old"))
        try Data("replacement".utf8).write(to: root.appendingPathComponent("source"))
        check(try download.file?.readToEnd() == Data("original".utf8))
        try download.file?.close()

        // Actual production PUT holds a lease through blocked source reading and publication.
        let fifo = base.appendingPathComponent("fifo")
        precondition(mkfifo(fifo.path, 0o600) == 0)
        let finished = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            defer { finished.signal() }
            do { try session.storage.put(["streamed"], source: fifo) }
            catch { fatalError("stream failed \(error)") }
        }
        var writer: Int32 = -1
        for _ in 0..<10_000 {
            writer = open(fifo.path, O_WRONLY | O_NONBLOCK)
            if writer >= 0 { break }
            usleep(100)
        }
        precondition(writer >= 0)
        do { try await gate.beginExclusiveAccess(); fatalError("active network writer not fenced") }
        catch { checks += 1 }
        _ = Data("stream".utf8).withUnsafeBytes { write(writer, $0.baseAddress!, $0.count) }
        close(writer)
        check(finished.wait(timeout: .now() + 5) == .success)
        check(try Data(contentsOf: root.appendingPathComponent("streamed")) == Data("stream".utf8))
        try await gate.beginExclusiveAccess(); gate.endExclusiveAccess(); checks += 1

        let native = base.appendingPathComponent("native")
        try fm.createDirectory(at: native, withIntermediateDirectories: true)
        let alias = base.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: native)
        for selected in [native, base, native.appendingPathComponent("child"), alias, alias.appendingPathComponent("child")] {
            rejects { try LocalFileServer43RootPolicy.validate(selected, protectedRoots: [native]) }
        }
        rejects { try LocalFileServer43RootPolicy.validate(native, protectedRoots: [alias]) }
        try LocalFileServer43RootPolicy.validate(base.appendingPathComponent("native-sibling"), protectedRoots: [native]); checks += 1
        for protected in LocalFileServer43RootPolicy.protectedRoots {
            rejects { _ = try LocalFileServer43Storage(root: protected) }
            rejects { _ = try LocalFileServer43Storage(root: protected.deletingLastPathComponent()) }
            rejects { _ = try LocalFileServer43Storage(root: protected.appendingPathComponent("child")) }
        }
        // Relocate an already-open root into a real protected location. Descriptor
        // validation rejects both read and write without trusting its original URL.
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let projects = docs.appendingPathComponent("Projects")
        let existed = fm.fileExists(atPath: projects.path)
        try fm.createDirectory(at: projects, withIntermediateDirectories: true)
        let moved = projects.appendingPathComponent("network43-test-" + UUID().uuidString)
        defer { try? fm.removeItem(at: moved); if !existed { try? fm.removeItem(at: projects) } }
        try fm.moveItem(at: root, to: moved)
        check(send("PUT", "forbidden").status == 403)
        check(send("GET", "source").status == 403)
        check(send("COPY", "source", destination: "forbidden").status == 403)
        check(send("MOVE", "source", destination: "forbidden").status == 403)
        check(send("DELETE", "source").status == 403)
        check(send("MKCOL", "forbidden").status == 403)
        check(!fm.fileExists(atPath: moved.appendingPathComponent("forbidden").path))
        print("PASS \(checks) production network/native ownership, root aliases, descriptor relocation and transport snapshot checks")
    }
}
