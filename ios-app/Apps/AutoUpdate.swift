import Foundation
import CryptoKit

/// Versioned, secret-free description of how one Store app was signed, so an update can repeat it exactly.
struct AutoUpdateRecipe: Codable, Equatable, Sendable {
    static let currentSchema = 2
    struct Asset: Codable, Equatable, Sendable {
        var role: String          // "addon", "sound", "icon", "overlay"
        var name: String
        var sha256: String
        var relativePath: String  // inside the app's private recipe directory
    }
    var schema = AutoUpdateRecipe.currentSchema
    var adamID: String
    var storefront: String
    var bundleID: String
    var sourceBundleID: String = ""
    var location: String = "real"
    var installedBundleID: String
    var displayName: String?
    var version: String
    var certificateSlot: String?
    /// Opaque, already-validated signing option payload (JSON of the signing draft). Never contains credentials.
    var options: Data
    var assets: [Asset]
}

enum AutoUpdateFailure: Error, Equatable {
    case disabled, wifiRequired, unsupportedSchema(Int), identityMismatch, missingAsset(String), assetHashMismatch(String)
    case certificateSlotUnavailable, nativePathUnavailable(String), notNewer, cancelled
}

/// Private per-app recipe storage under Application Support, excluded from backup, never holds secrets.
final class AutoUpdateRecipeStore {
    let root: URL
    init(root: URL) { self.root = root; try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
    static func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    private func dir(_ bundleID: String) -> URL {
        root.appendingPathComponent(Self.digest(Data(bundleID.utf8)), isDirectory: true)
    }
    func assetURL(bundleID: String, _ asset: AutoUpdateRecipe.Asset) throws -> URL {
        let parts = asset.relativePath.split(separator: "/", omittingEmptySubsequences: false)
        guard !asset.relativePath.hasPrefix("/"), !asset.relativePath.contains("\\"),
              !asset.relativePath.contains("\0"), !parts.isEmpty,
              !parts.contains(where: { $0 == ".." || $0 == "." || $0.isEmpty }) else {
            throw AutoUpdateFailure.missingAsset(asset.name)
        }
        let allowedRoles = Set(["addon", "sound", "icon", "overlay", "original"])
        guard let role = parts.first, allowedRoles.contains(String(role)) ||
              (role.hasPrefix("library") && Int(role.dropFirst(7)) != nil) else {
            throw AutoUpdateFailure.missingAsset(asset.name)
        }
        var result = dir(bundleID)
        guard (try? root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true,
              (try? result.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else {
            throw AutoUpdateFailure.missingAsset(asset.name)
        }
        for part in parts {
            result.appendPathComponent(String(part))
            if FileManager.default.fileExists(atPath: result.path),
               (try result.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink == true {
                throw AutoUpdateFailure.missingAsset(asset.name)
            }
        }
        return result
    }
    /// Copies asset bytes into the private directory and records their hash; returns the recipe asset entry.
    func store(bundleID: String, role: String, name: String, data: Data) throws -> AutoUpdateRecipe.Asset {
        let hash = Self.digest(data)
        let rel = role + "/" + hash + "-" + String(name.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || $0 == "." ? Character($0) : "_" })
        let asset = AutoUpdateRecipe.Asset(role: role, name: name, sha256: hash, relativePath: rel)
        let url = try assetURL(bundleID: bundleID, asset)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        return asset
    }
    /// Content-addressed trees reject links and special files. Hash boundaries include paths and lengths.
    static func treeDigest(_ url: URL) -> String? {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              let type = attrs[.type] as? FileAttributeType,
              type == .typeRegular || type == .typeDirectory else { return nil }
        var hasher = SHA256()
        var total: Int64 = 0
        var count = 0
        func add(_ file: URL, relative: String) -> Bool {
            guard let attrs = try? fm.attributesOfItem(atPath: file.path),
                  let kind = attrs[.type] as? FileAttributeType,
                  kind == .typeRegular || kind == .typeDirectory else { return false }
            count += 1
            total += kind == .typeRegular ? (attrs[.size] as? NSNumber)?.int64Value ?? 0 : 0
            guard count <= 20000, total <= 512 * 1024 * 1024 else { return false }
            if type == .typeDirectory {
                hasher.update(data: Data("\(relative.utf8.count):\(relative):\(kind.rawValue):\(kind == .typeRegular ? (attrs[.size] as? NSNumber)?.int64Value ?? 0 : 0):".utf8))
            }
            if kind == .typeRegular {
                guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
                defer { try? handle.close() }
                do {
                    while let bytes = try handle.read(upToCount: 1024 * 1024), !bytes.isEmpty { hasher.update(data: bytes) }
                } catch { return false }
            }
            return true
        }
        if type == .typeDirectory {
            guard let list = fm.enumerator(atPath: url.path), let paths = list.allObjects as? [String] else { return nil }
            for path in paths.sorted() {
                guard add(url.appendingPathComponent(path), relative: path) else { return nil }
            }
        } else if !add(url, relative: "") { return nil }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
    /// Copies a file or directory (dylib, framework, sound, icon) into the private recipe directory.
    func storeTree(bundleID: String, role: String, name: String, from source: URL) throws -> AutoUpdateRecipe.Asset {
        guard let hash = Self.treeDigest(source) else { throw AutoUpdateFailure.missingAsset(name) }
        let clean = String(name.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || $0 == "." ? Character($0) : "_" })
        let asset = AutoUpdateRecipe.Asset(role: role, name: name, sha256: hash, relativePath: role + "/" + hash + "/" + clean)
        let url = try assetURL(bundleID: bundleID, asset)
        if FileManager.default.fileExists(atPath: url.path) {
            guard Self.treeDigest(url) == hash else { throw AutoUpdateFailure.assetHashMismatch(name) }
            return asset
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: source, to: url)
        guard Self.treeDigest(url) == hash else {
            try? FileManager.default.removeItem(at: url)
            throw AutoUpdateFailure.assetHashMismatch(name)
        }
        return asset
    }
    func save(_ recipe: AutoUpdateRecipe) throws {
        let d = dir(recipe.bundleID)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        try JSONEncoder().encode(recipe).write(to: d.appendingPathComponent("recipe.json"), options: .atomic)
    }
    func load(bundleID: String) throws -> AutoUpdateRecipe? {
        guard let data = try? Data(contentsOf: dir(bundleID).appendingPathComponent("recipe.json")) else { return nil }
        let recipe = try JSONDecoder().decode(AutoUpdateRecipe.self, from: data)
        return recipe
    }
    func allRecipes() -> [AutoUpdateRecipe] {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return dirs.compactMap {
            guard let data = try? Data(contentsOf: $0.appendingPathComponent("recipe.json")) else { return nil }
            return try? JSONDecoder().decode(AutoUpdateRecipe.self, from: data)
        }
    }
    struct PendingIntent: Codable, Sendable {
        var id = UUID()
        var createdAt = Date()
        var recipe: AutoUpdateRecipe
        var requiredArchiveSHA256: String
        var expectedVersion: String
        var expectedBuild: String = ""
    }
    /// A handoff is persisted separately and NEVER treated as a successful recipe.
    func savePending(_ intent: PendingIntent) throws {
        let d = dir(intent.recipe.bundleID)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        try JSONEncoder().encode(intent).write(to: d.appendingPathComponent("pending.json"), options: .atomic)
    }
    func pendingIntents() -> [PendingIntent] {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return dirs.compactMap {
            guard let data = try? Data(contentsOf: $0.appendingPathComponent("pending.json")) else { return nil }
            return try? JSONDecoder().decode(PendingIntent.self, from: data)
        }
    }
    func discardPending(bundleID: String) {
        try? FileManager.default.removeItem(at: dir(bundleID).appendingPathComponent("pending.json"))
    }
    func remove(bundleID: String) { try? FileManager.default.removeItem(at: dir(bundleID)) }
    /// All checks that must pass before anything is downloaded or installed.
    func validate(_ recipe: AutoUpdateRecipe, installedBundleID: String, availableSlots: Set<String>) throws {
        guard recipe.schema == AutoUpdateRecipe.currentSchema else { throw AutoUpdateFailure.unsupportedSchema(recipe.schema) }
        guard recipe.installedBundleID == installedBundleID, !recipe.adamID.isEmpty, !recipe.storefront.isEmpty, !recipe.sourceBundleID.isEmpty else { throw AutoUpdateFailure.identityMismatch }
        if let slot = recipe.certificateSlot, !availableSlots.contains(slot) { throw AutoUpdateFailure.certificateSlotUnavailable }
        for asset in recipe.assets {
            let url = try assetURL(bundleID: recipe.bundleID, asset)
            guard FileManager.default.fileExists(atPath: url.path) else { throw AutoUpdateFailure.missingAsset(asset.name) }
            guard let hash = Self.treeDigest(url), hash == asset.sha256 else { throw AutoUpdateFailure.assetHashMismatch(asset.name) }
        }
    }
}

struct AutoUpdateSettings: Equatable, Sendable {
    var globalEnabled = false
    var wifiOnly = true
    var perApp: [String: Bool] = [:]   // missing = follow global
    func enabled(_ bundleID: String) -> Bool { perApp[bundleID] ?? globalEnabled }
    static let defaultsKey = "mirsa.autoUpdate.settings"
    private struct Raw: Codable { var g: Bool; var w: Bool; var p: [String: Bool] }
    static func load(_ d: UserDefaults = .standard) -> AutoUpdateSettings {
        guard let data = d.data(forKey: defaultsKey), let r = try? JSONDecoder().decode(Raw.self, from: data) else { return AutoUpdateSettings() }
        return AutoUpdateSettings(globalEnabled: r.g, wifiOnly: r.w, perApp: r.p)
    }
    func save(_ d: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(Raw(g: globalEnabled, w: wifiOnly, p: perApp)) { d.set(data, forKey: Self.defaultsKey) }
    }
}

/// The existing native pipeline, supplied by the integration layer. Every step is the app's real implementation;
/// nothing here decrypts or bypasses anything. Any step may throw nativePathUnavailable with a precise reason.
protocol AutoUpdateBackend: Sendable {
    func latestStoreVersion(adamID: String, storefront: String) async throws -> String
    func installedVersion(bundleID: String) async -> String?
    func availableCertificateSlots() async -> Set<String>
    func isOnWiFi() async -> Bool
    /// Download (Store2042 path), native decrypt, apply recipe, re-sign, install in place. Throws on any failure; old app stays.
    func update(recipe: AutoUpdateRecipe, store: AutoUpdateRecipeStore, isCancelled: @Sendable () -> Bool) async throws -> String
    func notify(bundleID: String, result: AutoUpdateResult) async
}

enum AutoUpdateResult: Equatable, Sendable { case updated(String), upToDate, skipped(String), failed(String) }

/// Serializes per app, coalesces concurrent requests, runs Mirsa itself LAST.
actor AutoUpdateCoordinator {
    private let backend: AutoUpdateBackend
    private let store: AutoUpdateRecipeStore
    private var inFlight: [String: Task<AutoUpdateResult, Never>] = [:]
    private var generation = 0
    private var tail: Task<AutoUpdateResult, Never>?
    private let mirsaBundleID: String
    init(backend: AutoUpdateBackend, store: AutoUpdateRecipeStore, mirsaBundleID: String) {
        self.backend = backend; self.store = store; self.mirsaBundleID = mirsaBundleID
    }
    /// Cancels pending work; running installs finish their current atomic step and keep the old app on cancel.
    func cancelAll() { generation += 1; inFlight.values.forEach { $0.cancel() } }

    func check(bundleID: String, settings: AutoUpdateSettings) async -> AutoUpdateResult {
        if let running = inFlight[bundleID] { return await running.value }   // coalesce
        let gen = generation
        let predecessor = tail
        let task = Task {
            _ = await predecessor?.value
            guard !Task.isCancelled, gen == self.generation else { return AutoUpdateResult.failed("cancelled") }
            return await self.run(bundleID: bundleID, settings: settings, gen: gen)
        }
        tail = task
        inFlight[bundleID] = task
        let result = await task.value
        inFlight[bundleID] = nil
        return result
    }

    /// Daily Renew All / launch / background entry. Mirsa is always processed last.
    func checkAll(bundleIDs: [String], settings: AutoUpdateSettings) async -> [String: AutoUpdateResult] {
        let bundleIDs = Array(Set(bundleIDs)).sorted()
        let ordered = bundleIDs.filter { $0 != mirsaBundleID } + bundleIDs.filter { $0 == mirsaBundleID }
        var out: [String: AutoUpdateResult] = [:]
        for id in ordered {
            if Task.isCancelled { break }
            out[id] = await check(bundleID: id, settings: settings)
        }
        return out
    }

    private func run(bundleID: String, settings: AutoUpdateSettings, gen: Int) async -> AutoUpdateResult {
        let result = await attempt(bundleID: bundleID, settings: settings, gen: gen)
        switch result { case .updated, .failed: await backend.notify(bundleID: bundleID, result: result); default: break }
        return result
    }

    private func attempt(bundleID: String, settings: AutoUpdateSettings, gen: Int) async -> AutoUpdateResult {
        guard settings.enabled(bundleID) else { return .skipped("disabled") }
        if settings.wifiOnly, !(await backend.isOnWiFi()) { return .skipped("wifi") }
        do {
            guard let recipe = try store.load(bundleID: bundleID) else { return .skipped("no-recipe") }
            guard let installed = await backend.installedVersion(bundleID: recipe.bundleID) else { return .failed("identity") }
            try store.validate(recipe, installedBundleID: recipe.installedBundleID, availableSlots: await backend.availableCertificateSlots())
            let latest = try await backend.latestStoreVersion(adamID: recipe.adamID, storefront: recipe.storefront)
            guard UpdaterMetadata.isNewer(remote: latest, installed: installed) else { return .upToDate }
            guard gen == generation else { return .failed("cancelled") }
            let newVersion = try await backend.update(recipe: recipe, store: store, isCancelled: { Task.isCancelled })
            var updated = recipe; updated.version = newVersion
            try store.save(updated)
            return .updated(newVersion)
        } catch let failure as AutoUpdateFailure {
            return .failed(String(describing: failure))
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}
