import Foundation

/// An external installer has no completion receipt. Keep its recipe inactive and roll back only this attempt on failure.
@MainActor
final class CertificateAutoUpdateIntent {
    private let bundleID: String
    private let intentID: UUID
    private let previous: AutoUpdateRecipeStore.PendingIntent?
    private let store: AutoUpdateRecipeStore

    private init(bundleID: String, intentID: UUID, previous: AutoUpdateRecipeStore.PendingIntent?,
                 store: AutoUpdateRecipeStore) {
        self.bundleID = bundleID
        self.intentID = intentID
        self.previous = previous
        self.store = store
    }

    static var pendingNotice: String {
        tr5("Installation was handed to iOS. Auto-update for this new signing recipe stays off until installation can be verified.",
            "التثبيت صار عند iOS. التحديث التلقائي لإعدادات التوقيع الجديدة بيضل مطفّي لحد ما نقدر نتأكد من التثبيت.",
            de: "Die Installation wurde an iOS übergeben. Auto-Update für diese neuen Signieroptionen bleibt bis zur verifizierten Installation aus.",
            ckb: "دامەزراندن درایە iOS. نوێکردنەوەی خۆکاری ئەم هەڵبژاردنە نوێیانە تا پشتڕاستکردنەوەی دامەزراندن ناچالاک دەمێنێتەوە.",
            kmr: "Sazkirin radestî iOS bû. Nûvekirina otomatîk ji bo van vebijarkên nû heta piştrastkirina sazkirinê neçalak dimîne.")
    }

    static var unavailableNotice: String {
        tr5("Installation can continue, but its auto-update recipe could not be saved. Any previous recipe is unchanged.",
            "التثبيت بيكمل، بس ما قدرنا نحفظ إعدادات التحديث التلقائي. أي إعدادات سابقة بتضل متل ما هي.",
            de: "Die Installation kann fortgesetzt werden, die Auto-Update-Optionen konnten aber nicht gespeichert werden. Frühere Optionen bleiben unverändert.",
            ckb: "دامەزراندن بەردەوام دەبێت، بەڵام هەڵبژاردنەکانی نوێکردنەوەی خۆکار پاشەکەوت نەکران. هەڵبژاردنە کۆنەکان ناگۆڕدرێن.",
            kmr: "Sazkirin dikare bidome, lê vebijarkên nûvekirina otomatîk nehatin tomarkirin. Vebijarkên berê naguherin.")
    }

    /// Match actual signing material locally. Never guess the selected slot and never persist key material.
    static func slot(material: PersonalIdentityVault.Material, requested: String?) -> String? {
        let identities = (try? PersonalIdentityVault.savedIdentities()) ?? []
        let matching = identities.filter { $0.material.p12 == material.p12 && $0.material.profile == material.profile }
        if let requested { return matching.first { $0.id == requested }?.id }
        return matching.count == 1 ? matching.first?.id : nil
    }

    /// The input source identity is NOT the post-edit or post-signing identity.
    static func sourceIdentity(input: URL) async -> String? {
        await Task.detached { try? EncryptedLocalInstall.identity(in: input).bundleID }.value
    }

    static func pendingOptions(_ pending: PendingImport?, signingOptions: PersonalProjectOptions) throws -> PersonalProjectOptions {
        guard let edit = pending?.editOptions else { return signingOptions }
        var snapshot = signingOptions
        snapshot.displayName = edit.displayName
        snapshot.bundleID = edit.bundleID
        snapshot.version = edit.version
        snapshot.iconPNG = edit.iconPNG
        snapshot.soundReplacements = edit.soundReplacements
        snapshot.libraries = try IPATweakLibrary.shared.urls(for: edit.tweakIDs)
        if edit.minimumOS == .lower { snapshot.minimumOS = edit.minimumVersion }
        return snapshot
    }

    /// Call only after signing, before any upload/open. This function never promotes a pending intent.
    static func stage(sourceBundleID: String?, slotID: String?, archive: URL, info: [String: Any],
                      options: PersonalProjectOptions, pending: PendingImport? = nil) -> CertificateAutoUpdateIntent? {
        guard let sourceBundleID, AutoUpdateIdentityLedger.identity(bundleID: sourceBundleID) != nil else { return nil }
        guard let slotID, let signedID = info["CFBundleIdentifier"] as? String,
              let version = info["CFBundleShortVersionString"] as? String else {
            AppsStore.shared.toast = unavailableNotice
            return nil
        }
        let store = AutoUpdateRecipeCapture.store
        let logicalID = pending?.editOptions?.bundleID ?? options.bundleID ?? sourceBundleID
        let lease = store.beginUse(bundleID: logicalID)
        defer { withExtendedLifetime(lease) {} }
        do {
            let snapshot = try pendingOptions(pending, signingOptions: options)
            var recipe = try AutoUpdateRecipeCapture.personalRecipe(sourceBundleID: sourceBundleID,
                installedBundleID: signedID, version: version, certificateSlot: slotID, options: snapshot, sounds: nil)
            // Keep the precise import-only flags too. Inactive intents must never silently lose a "remove minimum OS" choice.
            if let edit = pending?.editOptions,
               var object = try JSONSerialization.jsonObject(with: recipe.options) as? [String: Any] {
                let imported = AutoUpdateEditOptions(displayName: edit.displayName, version: edit.version,
                    bundleID: edit.bundleID, minimumOS: String(describing: edit.minimumOS),
                    minimumVersion: edit.minimumVersion, hasIcon: edit.iconPNG != nil)
                object["_importEditOptions"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(imported))
                recipe.options = try JSONSerialization.data(withJSONObject: object, options: .sortedKeys)
            }
            let previous = store.pendingIntents().first { $0.recipe.bundleID == recipe.bundleID }
            try AutoUpdateRecipeCapture.stageInstallerHandoff(recipe: recipe, signedArchive: archive, signedInfo: info,
                baseline: AutoUpdateRecipeCapture.inventory(signedID))
            guard let staged = store.pendingIntents().first(where: { $0.recipe.bundleID == recipe.bundleID }) else {
                throw AutoUpdateFailure.nativePathUnavailable("pending intent was not persisted")
            }
            return CertificateAutoUpdateIntent(bundleID: recipe.bundleID, intentID: staged.id, previous: previous, store: store)
        } catch {
            AppsStore.shared.toast = unavailableNotice
            return nil
        }
    }

    func handedOff() { AppsStore.shared.toast = Self.pendingNotice }

    func rollback() {
        // A delayed failed attempt must not clear or replace a newer attempt.
        guard store.pendingIntents().first(where: { $0.recipe.bundleID == bundleID })?.id == intentID else { return }
        if let previous {
            // If restore fails, retain this inactive intent rather than delete anyone's active recipe or assets.
            try? store.savePending(previous)
        } else {
            store.discardPending(bundleID: bundleID)
            store.collectUnreferenced(bundleID: bundleID)
        }
    }
}
