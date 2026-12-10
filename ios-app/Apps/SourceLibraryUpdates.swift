import SwiftUI
import CryptoKit

/// Foreground-only source checks. Unknown provenance and removed sources never acquire update candidates.
@MainActor
final class SourceLibraryUpdates: ObservableObject {
    static let shared = SourceLibraryUpdates()
    @Published private(set) var candidates: [String: [SourceLibraryCandidate]] = [:]
    @Published private(set) var updating = Set<String>()
    @Published var error: String?
    private var refreshGeneration: [String: Int] = [:]

    func candidate(_ origin: SourceAppProvenance?, version: String) -> SourceLibraryCandidate? {
        guard let origin else { return nil }
        return SourceLibraryCandidate.select(origin: origin, currentVersion: version, entries: candidates[origin.key] ?? [])
    }

    func refresh(_ origins: [SourceAppProvenance]) async {
        guard !MirsaUITestHarness.active else { return }
        let sources = SourcesStore.shared
        let retainedURLs = Set(sources.sources.map(\.url))
        candidates = candidates.filter { _, entries in
            entries.first.map { retainedURLs.contains($0.provenance.sourceURL) } ?? false
        }
        for url in Set(origins.map(\.sourceURL)).sorted() {
            let generation = (refreshGeneration[url] ?? 0) + 1
            refreshGeneration[url] = generation
            candidates = candidates.filter { _, entries in entries.first?.provenance.sourceURL != url }
            guard retainedURLs.contains(url), await sources.refresh(url) else { continue }
            guard refreshGeneration[url] == generation,
                  sources.sources.contains(where: { $0.url == url }) else { continue }
            var next: [String: [SourceLibraryCandidate]] = [:]
            for app in sources.apps[url] ?? [] {
                guard let provenance = SourceAppProvenance(sourceURL: url, bundleID: app.bundleID,
                                                          importedVersion: app.version, downloadURL: app.downloadURL) else { continue }
                next[provenance.key, default: []].append(SourceLibraryCandidate(provenance: provenance, version: app.version, downloadURL: app.downloadURL))
            }
            for (key, value) in next { candidates[key] = value }
        }
    }

    private func current(_ origin: SourceAppProvenance, version: String) async throws -> SourceLibraryCandidate {
        let sources = SourcesStore.shared
        candidates[origin.key] = nil
        guard sources.sources.contains(where: { $0.url == origin.sourceURL }),
              await sources.refresh(origin.sourceURL) else { throw SourceLibraryUpdateError.unavailable }
        let entries = (sources.apps[origin.sourceURL] ?? []).compactMap { app -> SourceLibraryCandidate? in
            guard let p = SourceAppProvenance(sourceURL: origin.sourceURL, bundleID: app.bundleID,
                                             importedVersion: app.version, downloadURL: app.downloadURL) else { return nil }
            return SourceLibraryCandidate(provenance: p, version: app.version, downloadURL: app.downloadURL)
        }
        guard let candidate = SourceLibraryCandidate.select(origin: origin, currentVersion: version, entries: entries) else {
            throw SourceLibraryUpdateError.unavailable
        }
        return candidate
    }

    func update(_ app: ManagedApp, vm: AppViewModel?) async {
        guard let origin = app.sourceProvenance, updating.isEmpty else { return }
        updating.insert(app.id)
        defer { updating.remove(app.id) }
        do {
            let latest = try await current(origin, version: app.version)
            try await AppsStore.shared.updateFromSource(app, candidate: latest, vm: vm)
            candidates[origin.key] = nil
        } catch { self.error = error.localizedDescription }
    }

    func update(_ item: SignedAppsCatalog.Item) async {
        guard let receipt = SourceSignedReceipt.load(item.url), updating.isEmpty else { return }
        updating.insert(item.id)
        defer { updating.remove(item.id) }
        let apps = AppsStore.shared
        do {
            let latest = try await current(receipt.source, version: receipt.signedVersion)
            guard apps.busy == nil, apps.pending == nil else { throw SourceLibraryUpdateError.busy }
            let mutation = try PortableBackup43Ownership.shared.beginMutation()
            defer { PortableBackup43Ownership.shared.endMutation(mutation) }
            apps.busy = "جارٍ تحديث التطبيق"
            defer { apps.busy = nil }
            let identity = try PersonalIdentityVault.savedIdentities().first { $0.id == receipt.certificateSlotID }
            guard let identity, try SourceSignedReceipt.fingerprint(identity.material) == receipt.certificateFingerprint else {
                throw SourceLibraryUpdateError.missingCertificate
            }
            let downloader = PersonalIPADownloader()
            let downloaded = try await downloader.download(latest.downloadURL.absoluteString)
            defer { MirsaManagedTmp.end(downloaded.deletingLastPathComponent()) }
            let work = try MirsaManagedTmp.begin("source-update")
            defer { MirsaManagedTmp.end(work) }
            let prepared = try await Task.detached {
                try SourceLibraryArchive.prepare(downloaded, candidate: latest, identity: receipt.signedBundleID, work: work)
            }.value
            var options = try receipt.restoredOptions(archive: item.url)
            options.attemptID = UUID()
            options.draftRevision = nil
            options.bundleID = receipt.signedBundleID
            options.version = nil
            // Native inventory must prove the original team, nested identities and keychain groups.
            guard await apps.realAppNetworkReady(nil) else {
                throw SideloadError.message(apps.error ?? "التوصيل بالجهاز مطلوب للتحديث الآمن.")
            }
            let pairing = PairingController.pairingFilePath()
            let signingOptions = options
            let result = try await PersonalEncryptionWarning.signWithConsent { consent in
                try PersonalCertificateSigner.sign(ipa: prepared.ipa, material: identity.material, pairingPath: pairing,
                    options: signingOptions, install: true, installIntent: .updateInstall, allowEncryptedSigning: consent)
            }
            defer { MirsaManagedTmp.end(result.url.deletingLastPathComponent()) }
            guard result.installed else { throw SideloadError.message(result.installError ?? "ما تأكّد تثبيت التحديث.") }
            let kept = try await Task.detached {
                try CertificateInstall.retain(result.url, signedInfoPlist: result.signedInfoPlist)
            }.value
            guard let bytes = result.signedInfoPlist,
                  let info = try PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any] else {
                throw SourceLibraryUpdateError.identityMismatch
            }
            try SourceSignedReceipt.capture(source: receipt.source, slotID: receipt.certificateSlotID,
                material: identity.material, options: signingOptions, info: info, archive: kept, projectID: receipt.projectID)
            if let projectID = receipt.projectID {
                let relative = kept.deletingLastPathComponent().lastPathComponent + "/" + kept.lastPathComponent
                UserDefaults.standard.set(relative, forKey: "mirsa.project.signed." + projectID.uuidString)
            }
            // Keep the historical signed IPA, but only the newest output owns an update recipe.
            try? FileManager.default.removeItem(at: item.url.deletingLastPathComponent().appendingPathComponent("source-update.json"))
            candidates[receipt.source.key] = nil
        } catch { self.error = error.localizedDescription }
    }
}

/// Read-only extraction and identity validation, followed by an edited copy in a disposable workspace.
enum SourceLibraryArchive {
    struct Prepared { let ipa: URL; let app: URL; let info: [String: Any] }
    static func prepare(_ file: URL, candidate: SourceLibraryCandidate, identity: String, work: URL) throws -> Prepared {
        let root = work.appendingPathComponent("x")
        try IPAEditorService.run("extract", input: file, output: root)
        let app = try IPAEditorService.app(in: root)
        let info = try IPAEditorService.info(in: app)
        guard candidate.validatesDownloaded(bundleID: info["CFBundleIdentifier"] as? String,
                                            version: info["CFBundleShortVersionString"] as? String),
              let version = info["CFBundleShortVersionString"] as? String,
              IPAEditorService.validBundleID(identity) else { throw SourceLibraryUpdateError.identityMismatch }
        let name = info["CFBundleDisplayName"] as? String ?? info["CFBundleName"] as? String ?? identity
        let pending = PendingImport(id: UUID(), originalIPA: file, extractedApp: app, workDir: work,
            bundleID: candidate.provenance.bundleID, name: name, version: version, icon: nil,
            wantsNotifications: false, hasExtensions: false, sizeBytes: 0)
        let options = IPAEditOptions(displayName: name, version: version, bundleID: identity)
        let edited = try IPAEditorService.prepare(pending, options: options, libraries: [])
        return Prepared(ipa: edited.ipa, app: edited.app, info: edited.info)
    }
}

/// Retained exports own a complete non-secret options snapshot and copied assets, not a pointer to a mutable project draft.
struct SourceSignedReceipt: Codable {
    struct Asset: Codable { let path: String; let digest: String }
    let source: SourceAppProvenance
    let projectID: UUID?
    let signedBundleID: String
    let signedVersion: String
    let certificateSlotID: String
    let certificateFingerprint: String
    var options: PersonalProjectOptions
    var assets: [Asset]

    static func fingerprint(_ material: PersonalIdentityVault.Material) throws -> String {
        let (_, certificate) = try PersonalIdentityVault.identity(material)
        return SHA256.hash(data: certificate).map { String(format: "%02x", $0) }.joined()
    }

    static func load(_ archive: URL) -> SourceSignedReceipt? {
        guard SignedAppsCatalog.available(archive) else { return nil }
        let url = archive.deletingLastPathComponent().appendingPathComponent("source-update.json")
        guard (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
              let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 8 * 1024 * 1024,
              let bytes = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: bytes)
    }

    @MainActor static func capture(source: SourceAppProvenance, slotID: String,
                        material: PersonalIdentityVault.Material, options: PersonalProjectOptions,
                        info: [String: Any], archive: URL, projectID: UUID? = nil) throws {
        guard SignedAppsCatalog.available(archive),
              let bundleID = info["CFBundleIdentifier"] as? String, IPAEditorService.validBundleID(bundleID),
              let version = info["CFBundleShortVersionString"] as? String, !version.isEmpty else {
            throw SourceLibraryUpdateError.identityMismatch
        }
        let folder = archive.deletingLastPathComponent()
        let assetsRoot = folder.appendingPathComponent("SourceUpdateAssets", isDirectory: true)
        var snapshot = options
        var assets: [Asset] = []
        var rewritten: [String: String] = [:]
        func retain(_ url: URL) throws -> URL {
            if let relative = rewritten[url.path] { return URL(fileURLWithPath: "/" + relative) }
            try FileManager.default.createDirectory(at: assetsRoot, withIntermediateDirectories: true)
            let relative = "SourceUpdateAssets/" + UUID().uuidString + "." + url.lastPathComponent
            let target = folder.appendingPathComponent(relative)
            guard let before = AutoUpdateRecipeStore.treeDigest(url) else { throw SourceLibraryUpdateError.unavailable }
            try FileManager.default.copyItem(at: url, to: target)
            guard AutoUpdateRecipeStore.treeDigest(target) == before else { throw SourceLibraryUpdateError.unavailable }
            assets.append(Asset(path: relative, digest: before))
            rewritten[url.path] = relative
            return URL(fileURLWithPath: "/" + relative)
        }
        snapshot.libraries = try options.libraries.map { try retain($0) }
        for i in snapshot.injections.indices {
            snapshot.injections[i].library = try retain(URL(fileURLWithPath: options.injections[i].library)).path
        }
        if let url = options.bundleBlobs { snapshot.bundleBlobs = try retain(url) }
        if let url = options.bundleOriginal { snapshot.bundleOriginal = try retain(url) }
        // Sound replacements already refer to the canonical durable sound store.
        let receipt = Self(source: source, projectID: projectID, signedBundleID: bundleID, signedVersion: version,
            certificateSlotID: slotID, certificateFingerprint: try fingerprint(material), options: snapshot, assets: assets)
        try JSONEncoder().encode(receipt).write(to: folder.appendingPathComponent("source-update.json"),
                                              options: [.atomic, .completeFileProtection])
    }

    func restoredOptions(archive: URL) throws -> PersonalProjectOptions {
        let folder = archive.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
        var resolved: [String: URL] = [:]
        for asset in assets {
            let url = folder.appendingPathComponent(asset.path).standardizedFileURL
            guard asset.path.hasPrefix("SourceUpdateAssets/"), !asset.path.split(separator: "/").contains(".."),
                  url.resolvingSymlinksInPath().path.hasPrefix(folder.path + "/SourceUpdateAssets/"),
                  AutoUpdateRecipeStore.treeDigest(url) == asset.digest else { throw SourceLibraryUpdateError.unavailable }
            resolved["/" + asset.path] = url
        }
        func restore(_ url: URL) throws -> URL {
            guard let file = resolved[url.path] else { throw SourceLibraryUpdateError.unavailable }
            return file
        }
        var snapshot = options
        snapshot.libraries = try options.libraries.map { try restore($0) }
        for i in snapshot.injections.indices {
            snapshot.injections[i].library = try restore(URL(fileURLWithPath: options.injections[i].library)).path
        }
        if let url = options.bundleBlobs { snapshot.bundleBlobs = try restore(url) }
        if let url = options.bundleOriginal { snapshot.bundleOriginal = try restore(url) }
        return snapshot
    }
}

struct SourceLibraryUpdateButton: View {
    let version: String
    var active = false
    var disabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if active { ProgressView().controlSize(.mini) }
                else { Image(systemName: "arrow.down.circle.fill") }
                Text("تحديث").fontWeight(.semibold)
                Text(version).lineLimit(1).minimumScaleFactor(0.8)
            }
            .font(.caption)
            .padding(.horizontal, 9).padding(.vertical, 6)
            .foregroundStyle(MirsaPalette.accentGradient)
            .appsGlassCapsule()
        }
        .buttonStyle(.borderless)
        .disabled(disabled || active)
        .accessibilityLabel("تحديث إلى " + version)
        .accessibilityIdentifier("source-library-update")
    }
}
