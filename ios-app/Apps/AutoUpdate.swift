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

enum AutoUpdateBaseline: Codable, Equatable, Sendable {
    case notInstalled
    case installed(version: String, build: String)
    case unavailable
}

enum AutoUpdateFailure: Error, Equatable {
    case disabled, wifiRequired, unsupportedSchema(Int), identityMismatch, missingAsset(String), assetHashMismatch(String)
    case certificateSlotUnavailable, nativePathUnavailable(String), notNewer, cancelled
}

/// Private per-app recipe storage under Application Support, excluded from backup, never holds secrets.
final class AutoUpdateRecipeStore {
    let root: URL
    private static let lock = NSRecursiveLock()
    private static var inFlight: [String: Int] = [:]
    final class InFlightLease {
        private let key: String
        fileprivate init(_ key: String) {
            self.key = key
            AutoUpdateRecipeStore.lock.lock(); defer { AutoUpdateRecipeStore.lock.unlock() }
            AutoUpdateRecipeStore.inFlight[key, default: 0] += 1
        }
        deinit {
            AutoUpdateRecipeStore.lock.lock(); defer { AutoUpdateRecipeStore.lock.unlock() }
            AutoUpdateRecipeStore.inFlight[key] = max(0, (AutoUpdateRecipeStore.inFlight[key] ?? 1) - 1)
        }
    }
    func beginUse(bundleID: String) -> InFlightLease { InFlightLease(dir(bundleID).path) }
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
        Self.lock.lock(); defer { Self.lock.unlock() }
        let hash = Self.digest(data)
        let rel = role + "/" + hash + "-" + String(name.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || $0 == "." ? Character($0) : "_" })
        let asset = AutoUpdateRecipe.Asset(role: role, name: name, sha256: hash, relativePath: rel)
        let url = try assetURL(bundleID: bundleID, asset)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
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
        Self.lock.lock(); defer { Self.lock.unlock() }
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
        Self.lock.lock(); defer { Self.lock.unlock() }
        let d = dir(recipe.bundleID)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        try JSONEncoder().encode(recipe).write(to: d.appendingPathComponent("recipe.json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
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
        var baseline: AutoUpdateBaseline = .unavailable
    }
    /// A handoff is persisted separately and NEVER treated as a successful recipe.
    func savePending(_ intent: PendingIntent) throws {
        Self.lock.lock(); defer { Self.lock.unlock() }
        let d = dir(intent.recipe.bundleID)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        try JSONEncoder().encode(intent).write(to: d.appendingPathComponent("pending.json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    func pendingIntents() -> [PendingIntent] {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return dirs.compactMap {
            guard let data = try? Data(contentsOf: $0.appendingPathComponent("pending.json")) else { return nil }
            return try? JSONDecoder().decode(PendingIntent.self, from: data)
        }
    }
    func discardPending(bundleID: String) {
        Self.lock.lock(); defer { Self.lock.unlock() }
        try? FileManager.default.removeItem(at: dir(bundleID).appendingPathComponent("pending.json"))
    }
    func remove(bundleID: String) {
        Self.lock.lock(); defer { Self.lock.unlock() }
        guard Self.inFlight[dir(bundleID).path, default: 0] == 0 else { return }
        try? FileManager.default.removeItem(at: dir(bundleID))
    }

    static let gcGrace: TimeInterval = 600
    /// A strong lease spans capture/publish and asynchronous updates. Grace is an extra guard, never the lease.
    /// First complete a bounded, fail-closed inspection, then delete only old unreferenced content-addressed groups.
    @discardableResult
    func collectUnreferenced(bundleID: String, maxScan: Int = 1000, maxDeletes: Int = 200, now: Date = Date()) -> Int {
        Self.lock.lock(); defer { Self.lock.unlock() }
        let base = dir(bundleID), fm = FileManager.default
        guard Self.inFlight[base.path, default: 0] == 0 else { return 0 }
        let scanLimit = min(1000, max(0, maxScan)), deleteLimit = min(200, max(0, maxDeletes))
        guard scanLimit > 0, deleteLimit > 0 else { return 0 }
        func safe(_ url: URL) -> Bool {
            guard url.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path + "/"),
                  let a = try? fm.attributesOfItem(atPath: url.path), let t = a[.type] as? FileAttributeType else { return false }
            return t == .typeRegular || t == .typeDirectory
        }
        guard safe(base), (try? root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false else { return 0 }
        var live = Set<String>()
        for name in ["recipe.json", "pending.json"] {
            let file = base.appendingPathComponent(name)
            guard fm.fileExists(atPath: file.path) else { continue }
            guard safe(file), let size = (try? fm.attributesOfItem(atPath: file.path)[.size]) as? NSNumber,
                  size.int64Value <= 16 * 1024 * 1024, let data = try? Data(contentsOf: file) else { return 0 }
            let recipe: AutoUpdateRecipe
            if name == "pending.json" {
                guard let intent = try? JSONDecoder().decode(PendingIntent.self, from: data) else { return 0 }
                recipe = intent.recipe
            } else {
                guard let value = try? JSONDecoder().decode(AutoUpdateRecipe.self, from: data) else { return 0 }
                recipe = value
            }
            guard recipe.bundleID == bundleID, recipe.schema == AutoUpdateRecipe.currentSchema else { return 0 }
            for asset in recipe.assets {
                guard let _ = try? assetURL(bundleID: bundleID, asset) else { return 0 }
                let parts = asset.relativePath.split(separator: "/")
                guard parts.count >= 2 else { return 0 }
                live.insert(parts.prefix(2).joined(separator: "/"))
            }
        }
        guard let roles = fm.enumerator(at: base, includingPropertiesForKeys: nil,
                                        options: [.skipsSubdirectoryDescendants]) else { return 0 }
        var scanned = 0
        var candidates: [URL] = []
        while let role = roles.nextObject() as? URL {
            scanned += 1
            guard scanned <= scanLimit, safe(role) else { return 0 }
            let roleName = role.lastPathComponent
            if roleName == "recipe.json" || roleName == "pending.json" { continue }
            let probe = AutoUpdateRecipe.Asset(role: roleName, name: "probe", sha256: "", relativePath: roleName + "/probe")
            guard (try? assetURL(bundleID: bundleID, probe)) != nil,
                  let groups = fm.enumerator(at: role, includingPropertiesForKeys: nil, options: [.skipsSubdirectoryDescendants]) else { return 0 }
            while let group = groups.nextObject() as? URL {
                scanned += 1
                guard scanned <= scanLimit, safe(group) else { return 0 }
                if live.contains(roleName + "/" + group.lastPathComponent) { continue }
                guard let values = try? group.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey, .isDirectoryKey]),
                      let modified = values.contentModificationDate else { return 0 }
                var newest = max(modified, values.creationDate ?? modified)
                if values.isDirectory == true {
                    guard let descendants = fm.enumerator(at: group, includingPropertiesForKeys: [.contentModificationDateKey, .creationDateKey]) else { return 0 }
                    while let child = descendants.nextObject() as? URL {
                        scanned += 1
                        guard scanned <= scanLimit, safe(child),
                              let v = try? child.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey]),
                              let m = v.contentModificationDate else { return 0 }
                        newest = max(newest, max(m, v.creationDate ?? m))
                    }
                }
                if now.timeIntervalSince(newest) >= Self.gcGrace { candidates.append(group) }
            }
        }
        var removed = 0
        for candidate in candidates.prefix(deleteLimit) {
            if (try? fm.removeItem(at: candidate)) != nil { removed += 1 }
        }
        return removed
    }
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
