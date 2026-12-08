import Foundation
import Network
import Darwin

@MainActor enum PersonalProjectDraftWriter { static func flushAll() throws {} }

/// Executable fixture only. No transport stubs or alternative HTTP implementation.
@main
enum NativeLocalFiles43Fixture {
    static func emit(_ text: String) {
        print(text)
        fflush(stdout)
    }
    static func main() throws {
        guard CommandLine.arguments.count == 3 else { exit(64) }
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let event = URL(fileURLWithPath: CommandLine.arguments[2])
        let token = UUID().uuidString + UUID().uuidString
        let server = try LocalFileServer43Transport(root: root, token: token)
        server.ready = { port in emit("READY \(port) \(token)") }
        server.failed = { emit("FAIL listener"); exit(1) }
        server.imported = { url, done in
            do {
                let data = try Data(contentsOf: url)
                let path = url.path
                done()
                let record: [String: Any] = [
                    "base64": data.base64EncodedString(),
                    "temporaryFileRemoved": !FileManager.default.fileExists(atPath: path)
                ]
                try JSONSerialization.data(withJSONObject: record).write(to: event, options: .atomic)
            } catch {
                emit("FAIL import \(error)")
                exit(1)
            }
        }
        try server.start(host: "127.0.0.1", requiredInterfaceType: nil)
        DispatchQueue.global().async {
            while let command = readLine() {
                if command == "stop" {
                    server.stop()
                    // stop is serialized with listener operations; this delay is only a fixture barrier.
                    DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { emit("STOPPED") }
                } else if command == "exclusive" {
                    Task { @MainActor in
                        do {
                            try PortableBackup43Ownership.shared.configureStartupRecovery {}
                            try await PortableBackup43Ownership.shared.beginExclusiveAccess()
                            emit("EXCLUSIVE")
                        } catch { emit("FAIL exclusive ownership \(error)") }
                    }
                } else if command == "release" {
                    Task { @MainActor in
                        PortableBackup43Ownership.shared.endExclusiveAccess()
                        emit("RELEASED")
                    }
                } else if command == "quit" { exit(0) }
            }
            server.stop()
            exit(0)
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 90) {
            emit("FAIL fixture lifetime exceeded")
            exit(124)
        }
        dispatchMain()
    }
}
