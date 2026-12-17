import Foundation
import UserNotifications

/// Secret-free, Codable snapshot of the IPAEditOptions chosen at signing. Libraries are separate hashed assets.
struct AutoUpdateEditOptions: Codable, Equatable, Sendable {
    var displayName: String
    var version: String
    var bundleID: String
    var minimumOS: String      // "keep" | "remove" | "lower"
    var minimumVersion: String
    var hasIcon: Bool
}

/// Store identity (Apple catalogue id + storefront) captured when a Store download is made; keyed by app bundle id.
enum AutoUpdateIdentityLedger {
    struct Identity: Codable, Equatable, Sendable { var adamID: Int64; var storefront: String; var name: String }
    private static let key = "mirsa.autoUpdate.identities"
    static func all(_ d: UserDefaults = .standard) -> [String: Identity] {
        guard let data = d.data(forKey: key), let v = try? JSONDecoder().decode([String: Identity].self, from: data) else { return [:] }
        return v
    }
    static func record(app: MirsaStoreApp, country: String, _ d: UserDefaults = .standard) {
        var v = all(d)
        v[app.bundleID] = Identity(adamID: app.id, storefront: country.lowercased(), name: app.name)
        if let data = try? JSONEncoder().encode(v) { d.set(data, forKey: key) }
    }
    static func identity(bundleID: String, _ d: UserDefaults = .standard) -> Identity? { all(d)[bundleID] }
}

/// One pending editor lease. Re-publishing replaces the previous lease; stale cancellation cannot clear a newer one.
@MainActor
enum AutoUpdateSoundHandoff {
    struct Lease: Equatable, Sendable { fileprivate let id = UUID() }
    private struct Held {
        var pendingID: UUID
        var lease: Lease
        var workspace: SigningSoundWorkspace
        var expires: Date
    }
    private static var held: Held?
    private static var expiryTask: Task<Void, Never>?
    @discardableResult
    static func publish(pendingID: UUID, workspace: SigningSoundWorkspace?) -> Lease {
        let lease = Lease()
        expiryTask?.cancel()
        held = workspace.map { Held(pendingID: pendingID, lease: lease, workspace: $0, expires: Date().addingTimeInterval(900)) }
        if held != nil {
            expiryTask = Task {
                do { try await Task.sleep(nanoseconds: 900_000_000_000) } catch { return }
                discard(pendingID: pendingID, lease: lease)
            }
        }
        return lease
    }
    /// UI callbacks must pass the lease. Omitting it is allowed only for authoritative pending teardown.
    static func discard(pendingID: UUID, lease: Lease? = nil) {
        guard let value = held, value.pendingID == pendingID, lease == nil || lease == value.lease else { return }
        held = nil
        expiryTask?.cancel(); expiryTask = nil
    }
    /// Commit owns this synchronous checkout before the first await. A workspace is consumed once.
    static func take(pendingID: UUID) -> SigningSoundWorkspace? {
        guard let value = held else { return nil }
        guard value.expires > Date() else { discard(pendingID: value.pendingID); return nil }
        guard value.pendingID == pendingID else { return nil }
        discard(pendingID: pendingID)
        return value.workspace
    }
}

@MainActor
enum AutoUpdateRecipeCapture {
    /// Unavailable is distinct from a verified absence. No platform inventory is invented here.
    static var inventory: (_ signedBundleID: String) -> AutoUpdateBaseline = { _ in .unavailable }

    static let store = AutoUpdateRecipeStore(root: {
        var url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("AutoUpdateRecipes", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        return url
    }())

    /// Called by the central commit hook after a successful real install of a pending import that came from the Store.
    /// Returns false (and keeps any older recipe) when no Store identity is known or an asset cannot be copied.
    @discardableResult
    static func capture(originalBundleID: String, installedBundleID: String, options: IPAEditOptions?, version: String,
                        certificateSlot: String? = nil, sounds: SigningSoundWorkspace? = nil,
                        library: IPATweakLibrary = .shared, location: AppLocation = .real) -> Bool {
        guard certificateSlot == nil, let identity = AutoUpdateIdentityLedger.identity(bundleID: originalBundleID) else { return false }
        let logicalID = options?.bundleID ?? originalBundleID
        var lease: AutoUpdateRecipeStore.InFlightLease? = store.beginUse(bundleID: logicalID)
        defer { withExtendedLifetime(lease) {}; lease = nil; _ = store.collectUnreferenced(bundleID: logicalID) }
        do {
            var assets: [AutoUpdateRecipe.Asset] = []
            if let png = options?.iconPNG { assets.append(try store.store(bundleID: logicalID, role: "icon", name: "icon.png", data: png)) }
            for url in try library.urls(for: options?.tweakIDs ?? []) {
                assets.append(try store.storeTree(bundleID: logicalID, role: "addon", name: url.lastPathComponent, from: url))
            }
            let durableSounds = try SigningSoundStore.resources(options?.soundReplacements ?? [])
            for (target, url) in durableSounds.sorted(by: { $0.key < $1.key }) {
                assets.append(try store.storeTree(bundleID: logicalID, role: "sound", name: target, from: url))
            }
            if durableSounds.isEmpty { try appendSounds(sounds, bundleID: logicalID, assets: &assets) }
            let o = AutoUpdateEditOptions(displayName: options?.displayName ?? identity.name, version: options?.version ?? version,
                                          bundleID: logicalID, minimumOS: options.map { String(describing: $0.minimumOS) } ?? "keep",
                                          minimumVersion: options?.minimumVersion ?? "", hasIcon: options?.iconPNG != nil)
            try store.save(AutoUpdateRecipe(adamID: String(identity.adamID), storefront: identity.storefront, bundleID: logicalID,
                                            sourceBundleID: originalBundleID, location: location.rawValue,
                                            installedBundleID: installedBundleID, displayName: o.displayName, version: version,
                                            certificateSlot: nil, options: try JSONEncoder().encode(o), assets: assets))
            return true
        } catch { return false }
    }

    private static func appendSounds(_ sounds: SigningSoundWorkspace?, bundleID: String,
                                     assets: inout [AutoUpdateRecipe.Asset]) throws {
        for (name, file) in (sounds?.selectedReplacements() ?? [:]).sorted(by: { $0.key < $1.key }) {
            assets.append(try store.storeTree(bundleID: bundleID, role: "sound", name: name, from: file))
        }
    }

    /// Snapshot the complete signing struct, not a hand-maintained subset. No P12/password/private key is included.
    /// Caller must supply the ACTUAL selected certificate id and bundle id of the SIGNED result.
    static func personalRecipe(sourceBundleID: String, installedBundleID: String, version: String,
                               certificateSlot: String, options: PersonalProjectOptions,
                               sounds: SigningSoundWorkspace?) throws -> AutoUpdateRecipe {
        guard let identity = AutoUpdateIdentityLedger.identity(bundleID: sourceBundleID),
              !certificateSlot.isEmpty else { throw AutoUpdateFailure.identityMismatch }
        let logicalID = options.bundleID.flatMap { $0.isEmpty ? nil : $0 } ?? sourceBundleID
        var snapshot = options
        var assets: [AutoUpdateRecipe.Asset] = []
        var rewritten: [String: String] = [:]
        for (index, url) in options.libraries.enumerated() {
            let asset = try store.storeTree(bundleID: logicalID, role: "library" + String(index), name: url.lastPathComponent, from: url)
            assets.append(asset)
            rewritten[url.path] = asset.relativePath
        }
        snapshot.libraries = try options.libraries.map {
            guard let relative = rewritten[$0.path] else { throw AutoUpdateFailure.missingAsset($0.lastPathComponent) }
            return URL(fileURLWithPath: relative)
        }
        for i in snapshot.injections.indices {
            let library = snapshot.injections[i].library
            guard let relative = rewritten[library] else { throw AutoUpdateFailure.missingAsset(library) }
            snapshot.injections[i].library = relative
        }
        if let url = options.bundleBlobs {
            let asset = try store.storeTree(bundleID: logicalID, role: "overlay", name: "blobs", from: url)
            assets.append(asset); snapshot.bundleBlobs = URL(fileURLWithPath: asset.relativePath)
        }
        if let url = options.bundleOriginal {
            let asset = try store.storeTree(bundleID: logicalID, role: "original", name: "bundle", from: url)
            assets.append(asset); snapshot.bundleOriginal = URL(fileURLWithPath: asset.relativePath)
        }
        let durableSounds = try SigningSoundStore.resources(options.soundReplacements)
        for (target, url) in durableSounds.sorted(by: { $0.key < $1.key }) {
            assets.append(try store.storeTree(bundleID: logicalID, role: "sound", name: target, from: url))
        }
        if durableSounds.isEmpty { try appendSounds(sounds, bundleID: logicalID, assets: &assets) }
        return AutoUpdateRecipe(adamID: String(identity.adamID), storefront: identity.storefront, bundleID: logicalID,
                                sourceBundleID: sourceBundleID, installedBundleID: installedBundleID, displayName: options.displayName,
                                version: version, certificateSlot: certificateSlot, options: try JSONEncoder().encode(snapshot), assets: assets)
    }

    /// Persist before opening the iOS installer. This is INACTIVE until reliable native inventory proves the exact install.
    static func stageInstallerHandoff(recipe: AutoUpdateRecipe, signedArchive: URL, signedInfo: [String: Any], baseline: AutoUpdateBaseline = .unavailable) throws {
        guard let hash = AutoUpdateRecipeStore.treeDigest(signedArchive) else { throw AutoUpdateFailure.missingAsset("signed archive") }
        guard let bundleID = signedInfo["CFBundleIdentifier"] as? String, bundleID == recipe.installedBundleID,
              let version = signedInfo["CFBundleShortVersionString"] as? String, version == recipe.version,
              let build = signedInfo["CFBundleVersion"] as? String, !build.isEmpty else { throw AutoUpdateFailure.identityMismatch }
        try store.savePending(.init(recipe: recipe, requiredArchiveSHA256: hash, expectedVersion: version, expectedBuild: build, baseline: baseline))
    }

}

/// Production backend: the app's own Store download, on-device decrypt of the user's own purchase, editor pipeline and
/// in-place install. Nothing here decrypts or bypasses anything itself; if the existing decrypt path refuses, the update fails
/// and the installed app is left untouched.
@MainActor
final class AutoUpdateNativeBackend: AutoUpdateBackend {
    let vm: AppViewModel?

    init(vm: AppViewModel?) { self.vm = vm ?? AppViewModel.shared }

    func latestStoreVersion(adamID: String, storefront: String) async throws -> String {
        guard let id = Int64(adamID), let identity = AutoUpdateIdentityLedger.all().first(where: { $0.value.adamID == id }) else { throw AutoUpdateFailure.identityMismatch }
        let item = try await StoreCatalog.fetch(appID: id, bundleID: identity.key, country: storefront)
        return item.app.version
    }
    func installedVersion(bundleID: String) async -> String? { AppsStore.shared.apps.first { $0.id == bundleID }?.version }
    func availableCertificateSlots() async -> Set<String> { Set(((try? PersonalIdentityVault.savedIdentities()) ?? []).map(\.id)) }
    func isOnWiFi() async -> Bool { await WiFiPathMonitor.shared.resolve() == .wifi }

    func update(recipe: AutoUpdateRecipe, store: AutoUpdateRecipeStore, isCancelled: @Sendable () -> Bool) async throws -> String {
        let ownership = PortableBackup43Ownership.shared
        let mutation = try ownership.beginMutation()
        defer { ownership.endMutation(mutation) }

        let lease = store.beginUse(bundleID: recipe.bundleID)
        defer { withExtendedLifetime(lease) {} }
        let apps = AppsStore.shared, encrypted = EncryptedAppsStore.shared
        guard apps.busy == nil, apps.pending == nil, encrypted.busy == nil, let adam = Int64(recipe.adamID) else {
            throw AutoUpdateFailure.nativePathUnavailable("busy")
        }
        let opts = recipe.certificateSlot == nil ? try JSONDecoder().decode(AutoUpdateEditOptions.self, from: recipe.options) : nil
        let name = AutoUpdateIdentityLedger.identity(bundleID: recipe.sourceBundleID)?.name ?? recipe.displayName ?? recipe.bundleID
        let app = MirsaStoreApp(id: adam, bundleID: recipe.sourceBundleID, name: name, version: recipe.version, price: nil, artworkURL: "", requestedCountry: recipe.storefront)
        let client = MirsaStoreOnDeviceClient.shared
        let account = try await client.selectedAccountID()
        let downloaded = try await client.downloadOwnedApp(app, externalVersionID: nil, expectedAccountID: account)
        defer { MirsaManagedTmp.end(downloaded.deletingLastPathComponent()) }
        if isCancelled() { throw AutoUpdateFailure.cancelled }
        let entry = try await EncryptedAppsStore.adopt(file: downloaded, move: false)
        guard entry.bundleID == recipe.sourceBundleID else {
            try? FileManager.default.removeItem(at: EncryptedAppsStore.ipaURL(entry.id)); throw AutoUpdateFailure.identityMismatch
        }
        var addedEncrypted = false
        defer {
            if addedEncrypted { encrypted.delete(entry) }
            try? FileManager.default.removeItem(at: EncryptedAppsStore.ipaURL(entry.id))
            try? FileManager.default.removeItem(at: EncryptedAppsStore.decryptedURL(entry.id))
            try? FileManager.default.removeItem(at: EncryptedAppsStore.iconURL(entry.id))
        }
        let source: URL
        if entry.encryptedBinary == false { source = EncryptedAppsStore.ipaURL(entry.id) }
        else {
            guard entry.hasSinf else { throw AutoUpdateFailure.nativePathUnavailable("no purchase licence in package") }
            encrypted.add(entry)
            addedEncrypted = true
            await encrypted.decrypt(entry, vm: vm)
            guard encrypted.decryptedIDs.contains(entry.id), FileManager.default.fileExists(atPath: EncryptedAppsStore.decryptedURL(entry.id).path) else {
                throw AutoUpdateFailure.nativePathUnavailable(encrypted.error ?? "native decrypt unavailable")
            }
            source = EncryptedAppsStore.decryptedURL(entry.id)
        }
        if isCancelled() { throw AutoUpdateFailure.cancelled }
        guard UpdaterMetadata.isNewer(remote: entry.version, installed: await installedVersion(bundleID: recipe.bundleID)) else { throw AutoUpdateFailure.notNewer }
        // Replay the user's saved sound choices through the same workspace every install type uses.
        var importSource = source
        var soundWorkspace: SigningSoundWorkspace?
        let soundAssets = recipe.assets.filter { $0.role == "sound" }
        if !soundAssets.isEmpty {
            let workspace = try SigningSoundWorkspace.open(source)
            soundWorkspace = workspace
            for asset in soundAssets {
                guard let entry = try? workspace.entry(id: asset.name), entry.editable else { throw AutoUpdateFailure.missingAsset(asset.name) }
                try workspace.replace(entry, with: try store.assetURL(bundleID: recipe.bundleID, asset))
            }
            importSource = try workspace.signingInput()
        }
        defer { withExtendedLifetime(soundWorkspace) {} }
        if let slot = recipe.certificateSlot {
            guard let identity = try PersonalIdentityVault.savedIdentities().first(where: { $0.id == slot }) else {
                throw AutoUpdateFailure.certificateSlotUnavailable
            }
            var full = try JSONDecoder().decode(PersonalProjectOptions.self, from: recipe.options)
            if let object = try JSONSerialization.jsonObject(with: recipe.options) as? [String: Any],
               let raw = object["_importEditOptions"] {
                let imported = try JSONDecoder().decode(AutoUpdateEditOptions.self, from: JSONSerialization.data(withJSONObject: raw))
                guard imported.minimumOS != "remove" else {
                    throw AutoUpdateFailure.nativePathUnavailable("Saved minimum OS removal requires the native import editor.")
                }
            }
            for i in full.libraries.indices {
                let assetRole = "library" + String(i)
                guard let asset = recipe.assets.first(where: { $0.role == assetRole }) else { throw AutoUpdateFailure.missingAsset(assetRole) }
                full.libraries[i] = try store.assetURL(bundleID: recipe.bundleID, asset)
            }
            for i in full.injections.indices {
                guard let asset = recipe.assets.first(where: { $0.relativePath == full.injections[i].library }) else {
                    throw AutoUpdateFailure.missingAsset(full.injections[i].library)
                }
                full.injections[i].library = try store.assetURL(bundleID: recipe.bundleID, asset).path
            }
            if full.bundleBlobs != nil {
                guard let asset = recipe.assets.first(where: { $0.role == "overlay" }) else { throw AutoUpdateFailure.missingAsset("overlay") }
                full.bundleBlobs = try store.assetURL(bundleID: recipe.bundleID, asset)
            }
            if full.bundleOriginal != nil {
                guard let asset = recipe.assets.first(where: { $0.role == "original" }) else { throw AutoUpdateFailure.missingAsset("original") }
                full.bundleOriginal = try store.assetURL(bundleID: recipe.bundleID, asset)
            }
            // Sounds are already replayed through the canonical workspace above, using recipe-owned hashes.
            full.soundReplacements = []
            full.attemptID = UUID(); full.version = entry.version
            guard await apps.realAppNetworkReady(vm) else { throw AutoUpdateFailure.nativePathUnavailable(apps.error ?? "native connection required") }
            if isCancelled() { throw AutoUpdateFailure.cancelled }
            let pairing = PairingController.pairingFilePath()
            let options = full, input = importSource, material = identity.material
            let result = try await Task.detached {
                try PersonalCertificateSigner.sign(ipa: input, material: material, pairingPath: pairing, options: options, install: true)
            }.value
            defer { MirsaManagedTmp.end(result.url.deletingLastPathComponent()) }
            guard result.installed else { throw AutoUpdateFailure.nativePathUnavailable(result.installError ?? "native install was not confirmed") }
            return entry.version
        }
        guard let opts else { throw AutoUpdateFailure.identityMismatch }
        if isCancelled() { throw AutoUpdateFailure.cancelled }
        guard apps.busy == nil, apps.pending == nil else { throw AutoUpdateFailure.nativePathUnavailable("busy before import") }
        await apps.importIPA(from: importSource)
        guard let pending = apps.pending, pending.bundleID == recipe.sourceBundleID else {
            let reason = apps.error ?? "import failed"; apps.cancelPending(); throw AutoUpdateFailure.nativePathUnavailable(reason)
        }
        do {
            var libs: [URL] = []; var icon: Data?
            for asset in recipe.assets {
                let url = try store.assetURL(bundleID: recipe.bundleID, asset)
                if asset.role == "addon" { libs.append(url) } else if asset.role == "icon" { icon = try Data(contentsOf: url) }
            }
            let minOS: IPAMinimumOS = opts.minimumOS == "remove" ? .remove : (opts.minimumOS == "lower" ? .lower : .keep)
            let edit = IPAEditOptions(displayName: opts.displayName, version: entry.version, bundleID: opts.bundleID,
                                      minimumOS: minOS, minimumVersion: opts.minimumVersion, iconPNG: icon, tweakIDs: [])
            try await apps.editPending(edit, libraries: libs)
        } catch { apps.cancelPending(); throw error }
        apps.error = nil
        if isCancelled() { apps.cancelPending(); throw AutoUpdateFailure.cancelled }
        let success = await apps.commitPending(to: recipe.location == "container" ? .container : .real, vm: vm)
        guard success else { throw AutoUpdateFailure.nativePathUnavailable(apps.error ?? "native install not confirmed") }
        if let message = apps.error { apps.error = nil; throw AutoUpdateFailure.nativePathUnavailable(message) }
        return entry.version
    }

    func notify(bundleID: String, result: AutoUpdateResult) async {
        let center = UNUserNotificationCenter.current()
        let s = await center.notificationSettings()
        guard s.authorizationStatus == .authorized || s.authorizationStatus == .provisional else { return }
        let name = AutoUpdateIdentityLedger.identity(bundleID: bundleID)?.name ?? bundleID
        let c = UNMutableNotificationContent()
        switch result {
        case .updated(let v):
            c.title = tr5("App updated", "تحدّث التطبيق", de: "App aktualisiert", ckb: "ئەپەکە نوێکرایەوە", kmr: "Ap nûve bû")
            c.body = name + " " + v
        case .failed:
            c.title = tr5("Update failed", "فشل التحديث", de: "Aktualisierung fehlgeschlagen", ckb: "نوێکردنەوە سەرکەوتوو نەبوو", kmr: "Nûvekirin neket")
            c.body = name + " · " + tr5("The installed version was kept.", "النسخة المثبتة بقيت.", de: "Die installierte Version bleibt erhalten.", ckb: "وەشانی دامەزراو ماوەتەوە.", kmr: "Guhertoya sazkirî ma.")
        default: return
        }
        try? await center.add(UNNotificationRequest(identifier: "mirsa.autoupdate." + bundleID, content: c, trigger: nil))
    }
}

/// Entry points for the central owner: launch, Renew All / daily shortcut, background refresh.
@MainActor
enum AutoUpdateRunner {
    static let coordinatorKey = "mirsa.autoUpdate.lastRun"
    private static var coordinator: AutoUpdateCoordinator?
    /// Run for every installed Store app that has a saved recipe. Mirsa itself is processed last by the coordinator.
    @discardableResult
    static func runAll(vm: AppViewModel?, minimumInterval: TimeInterval = 6 * 3600, includeSelf: Bool = true) async -> [String: AutoUpdateResult] {
        await reconcilePending()
        let settings = AutoUpdateSettings.load()
        guard settings.globalEnabled || settings.perApp.values.contains(true) else { return [:] }
        let last = UserDefaults.standard.double(forKey: coordinatorKey)
        guard Date().timeIntervalSince1970 - last >= minimumInterval else { return [:] }
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: coordinatorKey)
        let c = coordinator ?? AutoUpdateCoordinator(backend: AutoUpdateNativeBackend(vm: vm), store: AutoUpdateRecipeCapture.store, mirsaBundleID: Bundle.main.bundleIdentifier ?? "")
        coordinator = c
        let hostID = Bundle.main.bundleIdentifier ?? ""
        let ids = AutoUpdateRecipeCapture.store.allRecipes().filter {
            includeSelf || ($0.bundleID != hostID && $0.installedBundleID != hostID)
        }.map(\.bundleID)
        return await c.checkAll(bundleIDs: ids, settings: settings)
    }
    static func cancel() { Task { await coordinator?.cancelAll() } }

    /// Current public device inventory does not expose the signing slot or archive identity.
    /// Never infer completion from app visibility, an installer-open flag, or a matching version alone.
    static func reconcilePending(inventory: (any AutoUpdateInstalledInventory)? = nil) async {
        guard let inventory else { return }
        let store = AutoUpdateRecipeCapture.store
        for pending in store.pendingIntents() {
            do {
                guard pending.baseline != .unavailable, let proof = try await inventory.proof(bundleID: pending.recipe.installedBundleID),
                      proof.bundleID == pending.recipe.installedBundleID,
                      proof.version == pending.expectedVersion,
                      !pending.expectedBuild.isEmpty, proof.build == pending.expectedBuild,
                      proof.installCompletedAt > pending.createdAt,
                      proof.certificateSlot == pending.recipe.certificateSlot,
                      proof.archiveSHA256 == pending.requiredArchiveSHA256 else { continue }
                if case let .installed(version, build) = pending.baseline,
                   version == proof.version, build == proof.build { continue }
                try store.validate(pending.recipe, installedBundleID: proof.bundleID,
                                   availableSlots: Set([proof.certificateSlot].compactMap { $0 }))
                try store.save(pending.recipe)
                store.discardPending(bundleID: pending.recipe.bundleID)
                store.collectUnreferenced(bundleID: pending.recipe.bundleID)
            } catch { /* Keep the inactive intent and its assets for a later reliable reconciliation. */ }
        }
    }
}


/// Implement only with reliable, native installation evidence. The current platform adapter intentionally supplies none.
struct AutoUpdateInstalledProof: Sendable {
    var bundleID: String
    var version: String
    var certificateSlot: String?
    var archiveSHA256: String
    var build: String
    var installCompletedAt: Date
}
protocol AutoUpdateInstalledInventory: Sendable {
    func proof(bundleID: String) async throws -> AutoUpdateInstalledProof?
}
