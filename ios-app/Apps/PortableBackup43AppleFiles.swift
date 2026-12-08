import Foundation
import CryptoKit

/// All caller roots are local private sandbox snapshots, not signing vaults or provider directories.
enum PortableBackup43AppleFiles {
    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    static func fileHash(_ url: URL) throws -> String {
        let fd = try PortableBackup43.regularDescriptor(url)
        let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? input.close() }
        var hash = SHA256(), total = 0
        while true {
            let data = try input.read(upToCount: 65536) ?? Data()
            if data.isEmpty { break }
            total += data.count
            guard total <= PortableBackup43.maxTotal + PortableBackup43.maxManifest + 12 else { throw PortableBackup43.Failure.limit }
            hash.update(data: data)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
    /// The system /var alias is the only accepted ancestor alias. User-controlled links remain rejected.
    static func systemURL(_ url: URL) -> URL {
        #if os(iOS)
        if url.path.hasPrefix("/var/"), URL(fileURLWithPath: "/var").resolvingSymlinksInPath().path == "/private/var" {
            return URL(fileURLWithPath: "/private" + url.path)
        }
        #endif
        return url
    }
    static func group() -> URL? {
        guard let name = Bundle.main.object(forInfoDictionaryKey: "MirsaSharedGroupIdentifier") as? String,
              name.hasPrefix("group."), !name.contains("$("),
              let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: name) else { return nil }
        return group.resolvingSymlinksInPath()
    }
    /// NSFileCoordinator holds the provider URL until the bounded private snapshot completes.
    static func snapshot(_ url: URL) throws -> URL {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        let directory = systemURL(fm.temporaryDirectory).appendingPathComponent("portable43-provider-" + UUID().uuidString)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false,
                               attributes: [.protectionKey: FileProtectionType.complete])
        let output = directory.appendingPathComponent("input.mirsabackup")
        var coordinatorError: NSError?, failure: Error?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinatorError) { readable in
            do { _ = try PortableBackup43Inbox.copy(systemURL(readable), to: output,
                                                   maxBytes: PortableBackup43.maxTotal + PortableBackup43.maxManifest + 12) }
            catch { failure = error }
        }
        if let error = failure ?? coordinatorError { try? fm.removeItem(at: directory); throw error }
        return output
    }
}
