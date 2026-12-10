import Foundation
import SwiftUI

/// An explicit map, not Codable-draft filtering: credentials and local file references have no path to export.
enum SigningRecipeProject {
    static func export(draft: PersonalProjectDraft, source: String, addonURLs: [String], originalBundleID: String) throws -> SigningRecipe {
        guard draft.tweakIDs.count == addonURLs.count,
              draft.soundReplacements?.isEmpty != false, draft.iconPNG == nil, draft.customEntitlements == nil,
              draft.signingEntitlementPresets?.requestedKeys.isEmpty != false,
              draft.additionalProfileIDs?.isEmpty != false, draft.bundleOverlay?.isEmpty != false,
              draft.existingLibraryEdits?.isEmpty != false, draft.originalPluginReplacements?.isEmpty != false,
              draft.injectionMethods?.isEmpty != false, draft.injectionProcessTargets?.isEmpty != false,
              draft.injectionSharedTargets?.isEmpty != false, draft.tweakTargets?.isEmpty != false,
              draft.excludedRoots?.isEmpty != false, draft.componentOrder?.isEmpty != false else {
            throw SigningRecipe.Failure.unsupportedOptions
        }
        let flags: [String: Bool] = [
            "fileSharing": draft.fileSharing,
            "removeURLSchemes": draft.removeURLSchemes,
            "removeEmbeddedProfile": draft.removeEmbeddedProfile,
            "removeWatchApp": draft.removeWatchApp,
            "removeExtensions": draft.removeExtensions ?? false,
            "removeAppClips": draft.removeAppClips ?? false,
            "translateArabic": draft.translateArabic ?? ArabicTranslatePrefs.isOn(originalBundleID),
            "appLock": draft.appLock ?? false,
            "longShot": draft.longShot ?? false,
            "keyboardBar": draft.keyboardBar ?? false,
            "listMotion": draft.listMotion ?? false,
            "adBlock": draft.adBlock ?? false,
            "inspector": draft.inspector ?? false,
            "liveEdit": draft.liveEdit ?? false,
            "backgroundNotifications": draft.backgroundNotifications ?? false,
            "backgroundAudio": draft.backgroundAudio ?? false,
            "backgroundLocation": draft.backgroundLocation ?? false,
            "linkedDeviceNotifications": draft.linkedDeviceNotifications ?? false,
            "strictProfile": draft.strictProfile ?? false,
            "fixDarkIcon": draft.fixDarkIcon ?? false,
            "fixWhiteIcon": draft.fixWhiteIcon ?? false,
            "newTweaksFirst": draft.newTweaksFirst ?? false,
            "directInjection": draft.directInjection ?? true,
            "executablePreflight": draft.executablePreflight ?? false,
            "signTestCopy": draft.signTestCopy ?? false
        ]
        return try SigningRecipe(sourceIPAURL: source, addonURLs: addonURLs,
            options: .init(name: draft.name, bundleID: draft.bundleID, version: draft.version,
                minimumOS: draft.minimumOS, outputFilename: draft.outputFilename,
                exportExtension: draft.exportExtension ?? "ipa", gameMode: draft.gameMode?.rawValue ?? "keep", flags: flags)).validated()
    }

    static func draft(for recipe: SigningRecipe, app: PersonalLibraryApp, addonIDs: [UUID]) throws -> PersonalProjectDraft {
        _ = try recipe.validated()
        guard addonIDs.count == recipe.addonURLs.count, Set(addonIDs).count == addonIDs.count else { throw SigningRecipe.Failure.invalid }
        let options = recipe.options
        var draft = PersonalProjectDraft(name: options.name.isEmpty ? app.name : options.name,
            bundleID: options.bundleID.isEmpty ? app.bundleID : options.bundleID,
            version: options.version.isEmpty ? app.version : options.version, outputFilename: options.outputFilename)
        draft.minimumOS = options.minimumOS
        draft.exportExtension = options.exportExtension
        draft.gameMode = PersonalGameMode(rawValue: options.gameMode)
        draft.fileSharing = options.flags["fileSharing"] ?? true
        draft.removeURLSchemes = options.flags["removeURLSchemes"] ?? false
        draft.removeEmbeddedProfile = options.flags["removeEmbeddedProfile"] ?? false
        draft.removeWatchApp = options.flags["removeWatchApp"] ?? false
        draft.removeExtensions = options.flags["removeExtensions"] ?? false
        draft.removeAppClips = options.flags["removeAppClips"] ?? false
        draft.translateArabic = options.flags["translateArabic"] ?? false
        draft.appLock = options.flags["appLock"] ?? false
        draft.longShot = options.flags["longShot"] ?? false
        draft.keyboardBar = options.flags["keyboardBar"] ?? false
        draft.listMotion = options.flags["listMotion"] ?? false
        draft.adBlock = options.flags["adBlock"] ?? false
        draft.inspector = options.flags["inspector"] ?? false
        draft.liveEdit = options.flags["liveEdit"] ?? false
        draft.backgroundNotifications = options.flags["backgroundNotifications"] ?? false
        draft.backgroundAudio = options.flags["backgroundAudio"] ?? false
        draft.backgroundLocation = options.flags["backgroundLocation"] ?? false
        draft.linkedDeviceNotifications = options.flags["linkedDeviceNotifications"] ?? false
        draft.strictProfile = options.flags["strictProfile"] ?? false
        draft.fixDarkIcon = options.flags["fixDarkIcon"] ?? false
        draft.fixWhiteIcon = options.flags["fixWhiteIcon"] ?? false
        draft.newTweaksFirst = options.flags["newTweaksFirst"] ?? false
        draft.directInjection = options.flags["directInjection"] ?? true
        draft.executablePreflight = options.flags["executablePreflight"] ?? false
        draft.signTestCopy = options.flags["signTestCopy"] ?? false
        draft.tweakIDs = addonIDs
        draft.recipeSourceIPAURL = recipe.sourceIPAURL
        draft.recipeAddonURLs = Dictionary(uniqueKeysWithValues: zip(addonIDs.map(\.uuidString), recipe.addonURLs))
        return draft
    }
}

/// Importing a recipe only creates an editable project. It never signs, executes or installs downloaded code.
@MainActor final class SigningRecipeRestorer: ObservableObject {
    @Published private(set) var running = false
    @Published private(set) var progress = ""

    func restore(_ input: SigningRecipe) async throws -> PersonalLibraryApp {
        guard !running, !PersonalSigningOperation.shared.running else { throw SigningRecipe.Failure.invalid }
        let recipe = try input.validated()
        let ownership = PortableBackup43Ownership.shared
        let mutation = try ownership.beginMutation()
        defer { ownership.endMutation(mutation) }
        running = true
        defer { running = false }
        let workspace = try MirsaManagedTmp.begin("signing-recipe")
        defer { MirsaManagedTmp.end(workspace) }
        progress = personalText("Downloading source IPA", "عم نحمّل ملف التطبيق الأصلي")
        let source = try SigningRecipe.publicURL(recipe.sourceIPAURL, extensions: ["ipa"])
        let ipa = try await DiscoveryDownloader().download(source, progress: { _ in })
        defer { MirsaManagedTmp.end(ipa.deletingLastPathComponent()) }
        var ids: [UUID] = []
        for (index, raw) in recipe.addonURLs.enumerated() {
            try Task.checkCancellation()
            progress = personalText("Importing add-on", "عم نستورد الإضافة") + " \(index + 1)/\(recipe.addonURLs.count)"
            let url = try SigningRecipe.publicURL(raw, extensions: ["dylib", "deb", "zip"])
            let named = workspace.appendingPathComponent(UUID().uuidString + "." + url.pathExtension.lowercased())
            try await SigningRecipeDownload.addon(url, destination: named)
            let tweak = try await IPATweakLibrary.shared.addFile(named)
            guard !ids.contains(tweak.id) else { throw SigningRecipe.Failure.invalid }
            ids.append(tweak.id)
        }
        try Task.checkCancellation()
        progress = personalText("Restoring signing settings", "عم نرجّع إعدادات التوقيع")
        let library = PersonalAppsLibrary.shared
        var imported: PersonalLibraryApp?
        try await library.add(ipa, signed: false) { imported = $0 }
        guard let app = imported else { throw SigningRecipe.Failure.invalid }
        do {
            let draft = try SigningRecipeProject.draft(for: recipe, app: app, addonIDs: ids)
            let data = try JSONEncoder().encode(draft)
            try data.write(to: library.draftURL(app), options: [.atomic, .completeFileProtection])
        } catch {
            // Only this action's newly created project is rolled back, never an existing user's app.
            try? library.delete(app)
            throw error
        }
        progress = personalText("Ready to review. Nothing was signed or installed.", "جاهز للمراجعة. ما توقّع ولا تثبّت شي.")
        return app
    }
}
