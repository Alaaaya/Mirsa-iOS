import Foundation

// Fixture-only platform adapters. Audio conversion and persistence are the unchanged production files.
enum SideloadError: Error { case message(String) }
enum AppLanguage { case english, arabic, german, kurmanji, sorani }
enum AppLanguageStore { static var snapshot: AppLanguage { .english } }
enum MirsaManagedTmp {
    static func begin(_ name: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(name + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
    static func end(_ root: URL) { try? FileManager.default.removeItem(at: root) }
}
enum IPAEditorService {
    static func app(in root: URL) throws -> URL {
        let payload = root.appendingPathComponent("Payload")
        let found = try FileManager.default.contentsOfDirectory(at: payload, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "app" }
        guard found.count == 1 else { throw SideloadError.message("Fixture needs exactly one app") }
        return found[0]
    }
    static func info(in app: URL) throws -> [String: Any] {
        guard let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: app.appendingPathComponent("Info.plist")), format: nil) as? [String: Any] else {
            throw SideloadError.message("Invalid fixture plist")
        }
        return info
    }
    static func run(_ operation: String, input: URL, output: URL) throws {
        let task = Process()
        if operation == "extract" {
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            task.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            task.arguments = ["-x", "-k", input.path, output.path]
        } else if operation == "pack" {
            task.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
            task.currentDirectoryURL = input
            task.arguments = ["-q", "-r", output.path, "Payload"]
        } else { throw SideloadError.message("Unsupported fixture operation") }
        try task.run()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw SideloadError.message("Fixture archive operation failed") }
    }
}
