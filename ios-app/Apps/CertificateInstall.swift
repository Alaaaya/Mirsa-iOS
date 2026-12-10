import SwiftUI

/// Install through a saved personal certificate (P12 + profile): sign locally,
/// then open the HTTPS OTA installer without a device tunnel. No Apple ID, no free-slot
/// use. The profile inside the app still limits devices, bundle ID and expiry,
/// and iOS may refuse an expired, revoked or untrusted certificate. Nothing is
/// bypassed and no "unlimited" claim is made.
enum CertificateInstall {
    enum Failure: LocalizedError {
        case busy, missingIPA, noApp(String)
        /// Install failed after signing; the signed IPA lives at `signedURL`.
        case retained(String, signedURL: URL)
        var errorDescription: String? {
            switch self {
            case .busy: return personalText("Another install is running.", "في عملية ثانية شغّالة هلأ.")
            case .missingIPA: return personalText("The IPA file is missing.", "ملف الـIPA مو موجود.")
            case .noApp(let m): return m
            case .retained(let m, _): return m
            }
        }
    }

    /// Returns a .app folder inside a staging folder this call created.
    /// `stage` is the only thing the caller may delete afterwards.
    static func stageSignedApp(ipa: URL, in parent: URL) throws -> (stage: URL, app: URL) {
        let fm = FileManager.default
        try validateIPA(ipa)
        let stage = parent.appendingPathComponent("cert-install-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: true,
                               attributes: [.protectionKey: FileProtectionType.complete])
        do {
            // Rust extraction requires a NONEXISTENT destination: use a fresh child of the owned stage.
            let payload = stage.appendingPathComponent("payload", isDirectory: true)
            try IPAEditorService.run("extract", input: ipa, output: payload)
            return (stage, try IPAEditorService.app(in: payload))
        } catch {
            try? fm.removeItem(at: stage)
            throw error
        }
    }

    /// Validate the caller-owned archive without extracting or copying it.
    static func validateIPA(_ ipa: URL) throws {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard ipa.isFileURL, ipa.path.hasPrefix("/"), fm.fileExists(atPath: ipa.path, isDirectory: &isDir),
              !isDir.boolValue, ipa.pathExtension.lowercased() == "ipa" else { throw Failure.noApp("Signed IPA path is not valid.") }
    }

    static func shouldUseOTA(ownCertificateMode: Bool, wifi: Bool) -> Bool { true }

    /// Whether this device is in the identity's profile. nil = UDID unknown
    /// (no verdict yet). Enterprise profiles (ProvisionsAllDevices) include
    /// every device.
    static func deviceIncluded(_ identity: PersonalIdentityVault.SavedIdentity, udid: String?) -> Bool? {
        guard let udid else { return nil }
        if identity.profileType == "Enterprise" { return true }
        return identity.devices.contains { $0.caseInsensitiveCompare(udid) == .orderedSame }
    }

    /// Whether the identity can install right now without asking: not expired
    /// and, when the device UDID is known, included in the profile. An
    /// unknown UDID is no verdict, so the chooser stays.
    static func defaultUsable(_ identity: PersonalIdentityVault.SavedIdentity, udid: String?) -> Bool {
        if let expiry = identity.expiry, expiry <= Date() { return false }
        return deviceIncluded(identity, udid: udid) == true
    }

    enum Route: Equatable {
        case automatic(String), choose, unavailable
    }
    /// Selection is not an authorization verdict. The production signer still
    /// validates the profile, entitlements, certificate and device before use.
    static func route(usableIDs: [String], defaultID: String?, cancelled: Bool = false) -> Route {
        guard !cancelled else { return .unavailable }
        if let defaultID, usableIDs.contains(defaultID) { return .automatic(defaultID) }
        if usableIDs.count == 1 { return .automatic(usableIDs[0]) }
        return usableIDs.isEmpty ? .unavailable : .choose
    }
    static func resolve() async throws -> PersonalIdentityVault.SavedIdentity? {
        try await PersonalIdentityVault.offMain {
            let udid = try? OwnCertificateDevice.require()
            let usable = try PersonalIdentityVault.savedIdentities().filter {
                ($0.expiry.map { $0 > Date() } ?? true) && deviceIncluded($0, udid: udid) != false
            }
            switch route(usableIDs: usable.map(\.id), defaultID: try PersonalIdentityVault.explicitSelectedID()) {
            case .automatic(let id): return usable.first { $0.id == id }
            case .choose, .unavailable: return nil
            }
        }
    }

    // Snapshot the import/source toggle before the asynchronous signing attempt.
    static func signingOptions(appID: String?) -> PersonalProjectOptions {
        var options = PersonalProjectOptions()
        options.mergeEntitlements = appID.map { SigningEntitlementsPrefs.isOn($0) } ?? false
        options.translateToArabic = appID.map { ArabicTranslatePrefs.isOn($0) } ?? false
        return options
    }

    @MainActor private static var running = false

    /// Signs `input` with `identity`, installs it, and reports one operation.
    /// On install failure the signed IPA is kept and its URL is in the error text.
    @MainActor
    static func run(input: URL, appID: String?, identity: PersonalIdentityVault.SavedIdentity,
                    store: AppsStore? = nil) async throws -> [String: Any] {
        guard !running, store?.busy == nil else { throw Failure.busy }
        running = true
        store?.busy = personalText("Signing with certificate", "عم نوقّع بالشهادة")
        defer { running = false; store?.busy = nil }
        guard FileManager.default.fileExists(atPath: input.path) else { throw Failure.missingIPA }
        // Keep the actual pre-edit Store identity and chosen slot; the signer may rename the installed bundle.
        let pending = store?.pending
        let sourceID = pending?.sourceBundleID ?? appID
        let verification = try await CertificateOTA.install(source: input, sourceIsArchive: true,
            material: identity.material, options: signingOptions(appID: appID),
            certificateSlotID: identity.id, autoUpdateSourceBundleID: sourceID, autoUpdatePendingImport: pending)
        return ["otaInstallerOpened": true, "installed": false,
                "warnings": verification.warnings.map { ["code": $0.code, "message": PersonalProfileVerification.localizedWarning($0)] },
                "device_authorization": verification.device_authorization ?? "not_checked",
                "autoUpdatePendingNotice": AutoUpdateRecipeCapture.store.pendingIntents().contains {
                    $0.recipe.sourceBundleID == sourceID && $0.recipe.certificateSlot == identity.id
                } ? CertificateAutoUpdateIntent.pendingNotice : ""]
    }

    /// Moves the signed IPA to a persistent, backup-excluded folder so a failed
    /// install leaves a reachable file the user can share.
    static func retain(_ url: URL, signedInfoPlist: Data? = nil) throws -> URL {
        let fm = FileManager.default
        let base = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("MirsaSignedExports", isDirectory: true)
        var dir = base.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true,
                               attributes: [.protectionKey: FileProtectionType.complete])
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        let target = dir.appendingPathComponent(url.lastPathComponent)
        let proof = PersonalInjectionProof.sidecar(url)
        // Verify the final retained bytes, not the same mutable path both
        // before and after moving it. A pre-move hash cannot authorize a later
        // inode and adds a full archive read without strengthening this check.
        let hasProof = fm.fileExists(atPath: proof.path)
        try Task.checkCancellation()
        try fm.moveItem(at: url, to: target)
        if hasProof {
            do {
                try fm.moveItem(at: proof, to: PersonalInjectionProof.sidecar(target))
                try PersonalInjectionProof.verifyRecord(target)
            } catch {
                // The retained archive stays reachable even if its evidence cannot be retained.
                throw Failure.retained(error.localizedDescription, signedURL: target)
            }
        }
        // Optional display metadata must never make a successful retention fail.
        if let signedInfoPlist {
            try? signedInfoPlist.write(to: dir.appendingPathComponent("Info.plist"), options: .atomic)
        }
        MirsaManagedTmp.end(url.deletingLastPathComponent())
        return target
    }

    static func retainedMessage(_ error: Error, _ signed: URL) -> String {
        error.localizedDescription + "\n" + MirsaTr.f("signedKept", signed.lastPathComponent)
    }
}

struct CertificateInstallSheet: View {
    let pending: PendingImport
    @ObservedObject var store: AppsStore
    let onDone: () -> Void
    let onSelect: ((PersonalIdentityVault.SavedIdentity) -> Void)?
    /// Fast-path leftovers (#48): when the direct install with the default
    /// certificate fails, the chooser opens with the error (and the kept
    /// signed IPA, when there is one) instead of swallowing it.
    /// Patch #83: no defaults here — the explicit init assigns both
    /// (a `let` with a default cannot also be assigned in init).
    let initialMessage: String?
    let initialRetainedURL: URL?
    @Environment(\.dismiss) private var dismiss
    @State private var identities: [PersonalIdentityVault.SavedIdentity] = []
    @State private var loaded = false
    @State private var working = false
    @State private var message: String?
    @State private var retainedURL: URL?
    @State private var sharing = false
    @State private var consumedInitial = false
    /// This device's stored UDID (nil = never captured). Loaded in reload()
    /// and refreshed after any capture in the setup section below.
    @State private var storedUDID: String?

    /// Explicit initializer (#49): the call site passes the fast-path
    /// leftovers (initialMessage / initialRetainedURL), and the memberwise
    /// initializer does not accept them.
    init(pending: PendingImport, store: AppsStore, onDone: @escaping () -> Void,
         initialMessage: String? = nil, initialRetainedURL: URL? = nil,
         onSelect: ((PersonalIdentityVault.SavedIdentity) -> Void)? = nil) {
        self.pending = pending
        self.store = store
        self.onDone = onDone
        self.onSelect = onSelect
        self.initialMessage = initialMessage
        self.initialRetainedURL = initialRetainedURL
    }

    /// Whether this device is in the identity's profile. nil = UDID unknown
    /// (no verdict yet). Enterprise profiles include every device.
    private func deviceIncluded(_ id: PersonalIdentityVault.SavedIdentity) -> Bool? {
        CertificateInstall.deviceIncluded(id, udid: storedUDID)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(personalText("Install with certificate", "تثبيت عبر الشهادة")).font(.title3.bold())
                    Text(personalText("Works only while your certificate and profile are valid and include this device.",
                                      "بيشتغل بس لما تكون الشهادة والبروفايل صالحين وبيشملوا هالجهاز."))
                        .font(.footnote).foregroundStyle(.secondary)
                    if loaded && identities.isEmpty && message == nil {
                        PersonalCertificateView(onSaved: reload)
                    }
                    ForEach(identities) { id in
                        Button { install(id) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(id.name).font(.headline)
                                if !id.verification.isVerified {
                                    Text(id.verification.warningText).font(.caption).foregroundStyle(.orange)
                                }
                                if let included = deviceIncluded(id) {
                                    Text(included
                                         ? personalText("✓ Your device is included in this profile.", "✓ جهازك مشمول بهالبروفايل.")
                                         : personalText("This device is not in this profile. Installation is blocked.", "هالجهاز مو مضاف بهالبروفايل — التثبيت موقوف."))
                                        .font(.caption).foregroundStyle(included ? .green : .red)
                                }
                                Text([id.teamID, id.expiry.map { $0.formatted(date: .abbreviated, time: .omitted) }]
                                    .compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                            .mirsaCard(radius: MirsaRadius.m)
                        }
                        .buttonStyle(.mirsaPress).disabled(working || deviceIncluded(id) == false)
                    }
                    if working { ProgressView() }
                    if let message { Text(message).font(.footnote).foregroundStyle(.orange) }
                    if let retainedURL {
                        Button(personalText("Share signed IPA", "مشاركة الـIPA الموقّع")) { sharing = true }
                            .buttonStyle(.mirsaPrimary)
                    }
                }
                .padding(20)
            }
            .background(AuroraBackground().ignoresSafeArea())
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(personalText("Close", "إغلاق")) { dismiss() }.disabled(working) } }
        }
        .presentationBackground { AuroraBackground().ignoresSafeArea(edges: .bottom) }
        .environment(\.layoutDirection, .leftToRight)
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(working)
        .sheet(isPresented: $sharing) { if let retainedURL { PersonalSignedShare(url: retainedURL) } }
        .task { reload() }
    }

    private func reload() {
        storedUDID = try? OwnCertificateDevice.require()
        Task {
            do {
                identities = try await PersonalIdentityVault.offMain { try PersonalIdentityVault.savedIdentities() }
                // #48: the first load keeps the fast-path error (and kept
                // IPA); later reloads clear the message as before.
                if !consumedInitial {
                    consumedInitial = true
                    message = initialMessage
                    retainedURL = initialRetainedURL
                } else {
                    message = nil
                }
            } catch { identities = []; message = error.localizedDescription }
            loaded = true
        }
    }

    private func install(_ identity: PersonalIdentityVault.SavedIdentity) {
        // Defence in depth: the button is already disabled for a device that
        // is not in the profile, but re-check here in case the UDID was
        // cleared or the list reloaded since the row rendered.
        if deviceIncluded(identity) == false {
            message = personalText("This device is not in this profile. Installation is blocked. Add the device UDID in your Apple developer account and import the new profile.", "هالجهاز مو مضاف بهالبروفايل — التثبيت موقوف. أضف UDID الجهاز ببوابة Apple واستورد البروفايل الجديد.")
            return
        }
        if let onSelect { onSelect(identity); return }
        working = true; message = nil
        Task {
            do {
                // The canonical purple editor already baked sounds into this transactional IPA copy.
                let result = try await CertificateInstall.run(input: pending.originalIPA, appID: pending.bundleID,
                                                     identity: identity, store: store)
                working = false
                let warnings = (result["warnings"] as? [[String: String]])?.compactMap { $0["message"] } ?? []
                let pendingNotice = (result["autoUpdatePendingNotice"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                let notices = warnings + [pendingNotice].compactMap { $0 }
                if !notices.isEmpty {
                    message = notices.joined(separator: "\n")
                    onDone()
                } else { dismiss(); onDone() }
            } catch {
                message = error.localizedDescription
                if case CertificateInstall.Failure.retained(_, let url) = error { retainedURL = url }
                working = false
            }
        }
    }
}
