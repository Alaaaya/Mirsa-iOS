import Foundation
import CryptoKit

/// Canonical project choice. No absolute paths or temporary editor URLs are persisted.
struct SigningSoundReplacement: Codable, Equatable, Sendable {
    let targetPath: String
    let sha256: String
    let fileExtension: String
}

/// Immutable content-addressed resources shared by drafts and their update recipe snapshots.
enum SigningSoundStore {
    private static let lock = NSLock()
    private static let maximumStoreBytes = 512 * 1024 * 1024

    static func directory(in supportDirectory: URL? = nil) throws -> URL {
        let fm = FileManager.default
        let support = try supportDirectory ?? fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        var root = support.appendingPathComponent("MirsaSigningSounds", isDirectory: true)
        // Other callers/processes can initialize the shared store concurrently.
        // Accept only an already-created root, then validate its type below.
        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: false,
                                   attributes: [.protectionKey: FileProtectionType.complete, .posixPermissions: 0o700])
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileWriteFileExistsError {
            // Do not swallow permissions or I/O errors, or accept a file/symlink.
        }
        let values = try root.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard values.isSymbolicLink != true, values.isDirectory == true else { throw SigningSoundWorkspace.fail(.unsafe) }
        var excluded = URLResourceValues(); excluded.isExcludedFromBackup = true
        try root.setResourceValues(excluded)
        return root
    }

    private static func filename(_ choice: SigningSoundReplacement) throws -> String {
        guard choice.sha256.count == 64,
              choice.sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              ["wav", "caf", "aiff", "aac", "m4a", "mp4", "mp3"].contains(choice.fileExtension) else { throw SigningSoundWorkspace.fail(.unsafe) }
        return choice.sha256 + "." + choice.fileExtension
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// The full SHA is checked every time a resource crosses into the editor or signer.
    static func resource(_ choice: SigningSoundReplacement, root: URL? = nil) throws -> URL {
        do {
            let base = try root ?? directory()
            let url = try SigningSoundWorkspace.safeFile(filename(choice), inside: base)
            let values = try url.resourceValues(forKeys: [.fileSizeKey])
            guard let size = values.fileSize, size > 0, size <= SigningSoundWorkspace.maximumBytes else {
                throw SigningSoundWorkspace.fail(.limits)
            }
            guard digest(try Data(contentsOf: url)) == choice.sha256 else { throw SigningSoundWorkspace.fail(.missingReplacement) }
            return url
        } catch {
            throw SigningSoundWorkspace.fail(.missingReplacement)
        }
    }

    /// Content addressing avoids duplicate resources when the same editor is reopened/saved.
    /// Old immutable resources remain available to signed update snapshots, not deleted on reset.
    static func save(_ file: URL, targetPath: String, root: URL? = nil) throws -> SigningSoundReplacement {
        let meta = try SigningSoundWorkspace.metadata(file)
        guard meta.writable, let suffix = meta.outputExtension else { throw SigningSoundWorkspace.fail(.unsupported) }
        let bytes = try Data(contentsOf: file)
        let choice = SigningSoundReplacement(targetPath: targetPath, sha256: digest(bytes), fileExtension: suffix)
        lock.lock(); defer { lock.unlock() }
        let base = try root ?? directory()
        let target = base.appendingPathComponent(try filename(choice))
        if FileManager.default.fileExists(atPath: target.path) {
            _ = try resource(choice, root: base)
            return choice
        }
        let files = try FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: [.fileSizeKey])
        let total = try files.reduce(0) { sum, file in
            sum + (try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        }
        guard total + bytes.count <= maximumStoreBytes else { throw SigningSoundWorkspace.fail(.limits) }
        try bytes.write(to: target, options: [.atomic, .completeFileProtection])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        _ = try resource(choice, root: base)
        return choice
    }

    static func validate(_ recipe: [SigningSoundReplacement], root: URL? = nil) throws {
        guard recipe.count <= 250, Set(recipe.map(\.targetPath)).count == recipe.count else {
            throw SigningSoundWorkspace.fail(.limits)
        }
        var total = 0
        for choice in recipe {
            try Task.checkCancellation()
            let file = try resource(choice, root: root)
            total += try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? SigningSoundWorkspace.maximumBytes
            guard total <= SigningSoundWorkspace.maximumReplacementBytes else { throw SigningSoundWorkspace.fail(.limits) }
        }
    }

    /// Bridge for AutoUpdateRecipe.Asset(role: "sound", name: targetPath).
    /// Capture only after the native install succeeds; no second editor or selection state.
    static func resources(_ recipe: [SigningSoundReplacement]) throws -> [String: URL] {
        try validate(recipe)
        return try Dictionary(uniqueKeysWithValues: recipe.map { ($0.targetPath, try resource($0)) })
    }

    /// Small bundle-local proof travels with an edited IPA through every signing route.
    /// It contains only relative resource names and hashes, never device paths or secrets.
    static let appliedManifestName = "MirsaSoundResources.json"
    static func appliedResources(in app: URL) throws -> [String: String] {
        let manifest = app.appendingPathComponent(appliedManifestName)
        guard FileManager.default.fileExists(atPath: manifest.path) else { return [:] }
        let checked = try SigningSoundWorkspace.safeFile(appliedManifestName, inside: app)
        guard (try checked.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? Int.max <= 128 * 1024 else {
            throw SigningSoundWorkspace.fail(.limits)
        }
        let hashes = try RuntimeOriginalIPA.diagnosticParse(stage: "read-applied-sound-manifest", file: app.lastPathComponent + "/" + appliedManifestName) {
            try JSONDecoder().decode([String: String].self, from: Data(contentsOf: checked))
        }
        guard hashes.count <= 250 else { throw SigningSoundWorkspace.fail(.limits) }
        var total = 0
        for (path, hash) in hashes {
            try Task.checkCancellation()
            guard path != appliedManifestName, hash.count == 64,
                  hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  SigningSoundWorkspace.extensions.contains((path as NSString).pathExtension.lowercased()) else {
                throw SigningSoundWorkspace.fail(.unsafe)
            }
            let file = try SigningSoundWorkspace.safeFile(path, inside: app)
            let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max
            guard size > 0, size <= SigningSoundWorkspace.maximumBytes,
                  total <= SigningSoundWorkspace.maximumReplacementBytes - size else { throw SigningSoundWorkspace.fail(.limits) }
            total += size
            guard digest(try Data(contentsOf: file)) == hash else { throw SigningSoundWorkspace.fail(.missingReplacement) }
        }
        return hashes
    }

    static func recordApplied(paths: [String], in app: URL, previous: [String: String] = [:]) throws {
        guard !paths.isEmpty else { return }
        var hashes = previous
        for path in paths {
            let file = try SigningSoundWorkspace.safeFile(path, inside: app)
            hashes[path] = digest(try Data(contentsOf: file))
        }
        guard hashes.count <= 250 else { throw SigningSoundWorkspace.fail(.limits) }
        let data = try JSONEncoder().encode(hashes)
        guard data.count <= 128 * 1024 else { throw SigningSoundWorkspace.fail(.limits) }
        let manifest = app.appendingPathComponent(appliedManifestName)
        // Reject pre-existing links before atomic replacement.
        if FileManager.default.fileExists(atPath: manifest.path) {
            _ = try SigningSoundWorkspace.safeFile(appliedManifestName, inside: app)
        }
        try data.write(to: manifest, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: manifest.path)
        _ = try appliedResources(in: app)
    }

    /// Used inside the existing signer's extracted COPY, for any selected/default certificate.
    /// Resolve and validate every choice before modifying even this disposable signing copy.
    static func apply(_ recipe: [SigningSoundReplacement], to app: URL) throws {
        guard !recipe.isEmpty else { return }
        try validate(recipe)
        let previous = try appliedResources(in: app)
        let originals = try recipe.map { try SigningSoundWorkspace.safeFile($0.targetPath, inside: app) }
        let info = try IPAEditorService.info(in: app)
        guard !recipe.contains(where: { $0.targetPath == info["CFBundleExecutable"] as? String }) else {
            throw SigningSoundWorkspace.fail(.unsafe)
        }
        let stage = try MirsaManagedTmp.begin("sign-sounds-recipe")
        defer { MirsaManagedTmp.end(stage) }
        for (choice, original) in zip(recipe, originals) {
            try Task.checkCancellation()
            let converted = try SigningSoundWorkspace.converted(resource(choice), matching: original, inside: stage)
            let policy = try SigningSoundWorkspace.replacementMetadata(matching: original)
            let data = try Data(contentsOf: converted)
            try data.write(to: original, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: original.path)
            guard try Data(contentsOf: original) == data else { throw SigningSoundWorkspace.fail(.invalid) }
            try SigningSoundWorkspace.validatePlayback(original, matching: policy)
            try FileManager.default.removeItem(at: converted)
        }
        try recordApplied(paths: recipe.map(\.targetPath), in: app, previous: previous)
    }
}
