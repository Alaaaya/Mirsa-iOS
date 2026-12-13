import Foundation
import CryptoKit

/// Setup carries an independently pinned release, never its own older executable.
/// Only disposable extraction is passed into the existing paired signing pipeline.
enum SetupEmbedded46 {
    static let resource = "MirsaEmbedded46.ipa"
    static let sha256 = "f7c9dca7610e02940b4f8dc2773528df97e54e1db966a45c57276babbfcf3efe"
    static let version = "2.9.8"
    static let build = "8.544.46"

    struct Staged {
        let directory: URL
        let app: URL
        func cleanup() { try? FileManager.default.removeItem(at: directory) }
    }

    static func prepare(bundle: URL) throws -> Staged {
        let fm = FileManager.default
        let ipa = bundle.appendingPathComponent(resource)
        guard (try ipa.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])).isRegularFile == true,
              (try ipa.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true else {
            throw SideloadError.message("Setup payload is missing. Nothing was installed or removed.")
        }
        let file = try FileHandle(forReadingFrom: ipa)
        defer { try? file.close() }
        var hash = SHA256()
        while let chunk = try file.read(upToCount: 1024 * 1024), !chunk.isEmpty { hash.update(data: chunk) }
        guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == sha256 else {
            throw SideloadError.message("Setup payload verification failed. Nothing was installed or removed.")
        }
        let work = fm.temporaryDirectory.appendingPathComponent("setup46-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            try IPAEditorService.run("extract", input: ipa, output: work)
            let app = try IPAEditorService.app(in: work)
            guard let info = NSDictionary(contentsOf: app.appendingPathComponent("Info.plist")),
                  info["CFBundleIdentifier"] as? String == "com.alaa.mirsa",
                  info["CFBundleShortVersionString"] as? String == version,
                  info["CFBundleVersion"] as? String == build,
                  info["MirsaSetupMode"] as? Bool != true,
                  !fm.fileExists(atPath: app.appendingPathComponent(resource).path) else {
                throw SideloadError.message("Setup payload metadata is not Mirsa 2.9.8 (8.544.46). Nothing was installed or removed.")
            }
            // Inventory also rejects symbolic bundle nodes and duplicate identities.
            for relative in try SelfInstallIdentity44.inventory(app).keys where !relative.isEmpty {
                let node = app.appendingPathComponent(relative).appendingPathComponent("Info.plist")
                guard let child = NSDictionary(contentsOf: node),
                      child["CFBundleVersion"] as? String == build,
                      child["CFBundleShortVersionString"] as? String == version else {
                    throw SideloadError.message("Setup payload extension version mismatch. Nothing was installed or removed.")
                }
            }
            return Staged(directory: work, app: app)
        } catch {
            try? fm.removeItem(at: work)
            throw error
        }
    }
}
