import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

@main struct LocalFiles43Tests {
    static func main() throws {
        var passed = 0
        func check(_ condition: @autoclosure () throws -> Bool, _ label: String) throws {
            guard try condition() else { fatalError("FAIL " + label) }
            passed += 1
        }
        func rejects(_ label: String, _ action: () throws -> Void) throws {
            do { try action(); fatalError("FAIL accepted " + label) }
            catch { passed += 1 }
        }
        let fm = FileManager.default
        let sandbox = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = sandbox.appendingPathComponent("shared")
        let outside = sandbox.appendingPathComponent("outside")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: sandbox) }
        let source = sandbox.appendingPathComponent("body")
        try Data("hello".utf8).write(to: source)
        try Data("secret".utf8).write(to: outside.appendingPathComponent("secret"))
        let session = try LocalFileServer43Session(root: root, token: String(repeating: "a", count: 64))
        session.authority = "192.168.1.2:54931"
        let prefix = "/s/" + session.token
        func request(_ method: String, _ path: String, _ headers: [String: String] = [:], length: Int = 0) -> LocalFileServer43Request {
            LocalFileServer43Request(method: method, target: prefix + path, headers: ["host": session.authority].merging(headers) { _, new in new }, length: length)
        }
        func send(_ method: String, _ path: String, _ headers: [String: String] = [:], length: Int = 0) -> LocalFileServer43Response {
            session.respond(request(method, path, headers, length: length), body: source)
        }
        let store = session.storage
        for path in ["/../secret", "/%2e%2e/secret", "/%252e%252e/secret", "/a/../../secret", "/a%5cb", "/%00x", "/%0d%0ax", "/bad%", "/./x"] {
            try rejects("path " + path) { _ = try LocalFileServer43Storage.components(path) }
        }
        try check(try LocalFileServer43Storage.components("/folder/%D8%B9%D8%B1%D8%A8%D9%8A") == ["folder", "عربي"], "unicode paths")
        try check(send("MKCOL", "/folder").status == 201, "MKCOL")
        try check(send("MKCOL", "/folder").status == 409, "duplicate collection")
        try check(send("PUT", "/folder/file", length: 5).status == 201, "PUT")
        try check(send("PUT", "/folder/file", length: 5).status == 412, "PUT never clobbers")
        let get = send("GET", "/folder/file")
        try check(get.status == 200 && get.size == 5, "GET length")
        try check(try get.file?.readToEnd() == Data("hello".utf8), "GET actual bytes")
        try get.file?.close()
        let head = send("HEAD", "/folder/file")
        try check(head.status == 200 && head.size == 5, "HEAD metadata")
        try head.file?.close()
        try check(send("PROPFIND", "/", ["depth": "infinity"]).status == 403, "bounded DAV depth")
        try check(send("PROPFIND", "/", ["depth": "2"]).status == 403, "reject deep DAV")
        let prop = send("PROPFIND", "/folder/", ["depth": "1"])
        try check(prop.status == 207 && String(decoding: prop.data, as: UTF8.self).contains("<d:getcontentlength>5</d:getcontentlength>"), "DAV actual storage")
        try check(send("COPY", "/folder/file", ["destination": prefix + "/copy"]).status == 201, "COPY")
        try check(send("MOVE", "/copy", ["destination": "http://" + session.authority + prefix + "/renamed"]).status == 201, "MOVE")
        try check(send("GET", "/copy").status == 404, "MOVE removed old")
        try check(send("MOVE", "/renamed", ["destination": prefix + "/folder/file"]).status == 412, "MOVE never clobbers")
        try check(send("MOVE", "/folder", ["destination": prefix + "/folder2"]).status == 201, "rename directory")
        try check(send("COPY", "/folder2", ["destination": prefix + "/folder3"]).status == 405, "no unbounded directory COPY")
        try check(send("DELETE", "/folder2").status == 409, "no recursive DELETE")
        try check(send("DELETE", "/folder2/file").status == 204, "delete file")
        try check(send("DELETE", "/folder2").status == 204, "delete empty collection")
        try check(send("DELETE", "/").status == 403, "root cannot be deleted")
        for destination in ["http://evil.test" + prefix + "/x", "http://user@" + session.authority + prefix + "/x", "https://" + session.authority + prefix + "/x", "/s/wrong/x", prefix + "/%2e%2e/x"] {
            try check(send("COPY", "/renamed", ["destination": destination]).status >= 400, "destination boundary")
        }
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("escape").path, withDestinationPath: outside.path)
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("link").path, withDestinationPath: outside.appendingPathComponent("secret").path)
        for method in ["GET", "HEAD", "PUT", "DELETE", "PROPFIND", "MKCOL", "MOVE", "COPY"] {
            try check(send(method, "/escape/secret", ["depth": "1", "destination": prefix + "/new"], length: 5).status >= 400, "intermediate symlink " + method)
        }
        try check(send("GET", "/link").status == 403, "final symlink GET")
        try check(send("PUT", "/link", length: 5).status == 412, "final symlink write")
        try check(try String(contentsOf: outside.appendingPathComponent("secret"), encoding: .utf8) == "secret", "outside unchanged")
        try check(try store.list([]).allSatisfy { $0.name != "link" && $0.name != "escape" }, "symlinks hidden in listings")
        let hostile = "<img src=x onerror=alert(1)>&\"'"
        try store.put([hostile], source: source)
        let page = String(decoding: send("GET", "/").data, as: UTF8.self)
        try check(!page.contains(hostile) && page.contains("&lt;img"), "HTML escaping")
        let xml = String(decoding: send("PROPFIND", "/", ["depth": "1"]).data, as: UTF8.self)
        try check(!xml.contains(hostile) && xml.contains("&lt;img"), "XML escaping")
        let pageURL = sandbox.appendingPathComponent("page.html")
        try Data(page.utf8).write(to: pageURL)
        if let output = ProcessInfo.processInfo.environment["LOCALFILES43_PAGE"] { try Data(page.utf8).write(to: URL(fileURLWithPath: output)) }
        try check(send("GET", "/", ["origin": "https://evil.test"]).status == 403, "cross origin")
        try check(send("PUT", "/csrf", ["sec-fetch-site": "cross-site"], length: 5).status == 403, "fetch metadata CSRF")
        try check(send("GET", "/", ["host": "attacker.test:54931"]).status == 403, "DNS rebinding")
        try check(send("GET", "/", ["origin": "http://" + session.authority]).status == 200, "same origin")
        let wrong = LocalFileServer43Request(method: "GET", target: "/s/wrong/", headers: ["host": session.authority], length: 0)
        try check(session.respond(wrong, body: source).status == 401, "wrong token")
        let missing = LocalFileServer43Request(method: "GET", target: "/", headers: ["host": session.authority], length: 0)
        try check(session.respond(missing, body: source).status == 401, "missing token")
        try check(send("POST", "/upload", length: 5).importIPA, "preserved IPA handoff")
        try check(send("POST", "/upload").status == 405, "empty IPA rejected")
        try check(send("POST", "/other", length: 5).status == 405, "no ambiguous upload route")
        let valid = "PUT /s/token/file HTTP/1.1\r\nHost: 192.168.1.2:54931\r\nContent-Length: 5"
        try check(try LocalFileServer43Request.parse(Data(valid.utf8)).length == 5, "real header parse")
        for bad in [
            valid + "\r\nContent-Length: 6",
            valid + "\r\nTransfer-Encoding: chunked",
            valid + "\r\nContent-Type: multipart/form-data; boundary=x",
            "PUT / HTTP/1.1\r\nHost: x\r\nContent-Length: -1",
            "PUT / HTTP/1.1\r\nHost: x\r\nContent-Length: 1073741825",
            "PUT / HTTP/1.1\r\nHost: x\r\nContent-Length:",
            "PUT / HTTP/1.1\r\nHost: x\r\n Content-Length: 5",
            "GET http://evil.test/ HTTP/1.1\r\nHost: x",
            "GET / HTTP/1.1\r\nHost: x\r\nHost: y",
            "GET / HTTP/1.1",
            "GET / HTTP/1.1\r\nHost: x\r\nExpect: 100-continue",
            String(repeating: "x", count: 16_385)
        ] {
            try rejects("bad HTTP framing") { _ = try LocalFileServer43Request.parse(Data(bad.utf8)) }
        }
        session.invalidate()
        try check(send("GET", "/").status == 410, "session revoked")
        try check(send("PUT", "/revoked", length: 5).status == 410, "write revoked")
        print("PASS \(passed) production-function checks")
    }
}
