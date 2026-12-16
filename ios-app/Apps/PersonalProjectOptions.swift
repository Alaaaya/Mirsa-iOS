import Foundation

/// Per-project signing options consumed by PersonalCertificateSigner.sign.
struct PersonalProjectOptions: Codable, Sendable {
    var soundReplacements: [SigningSoundReplacement] = []
    var attemptID = UUID()
    var draftRevision: String? = nil
    var selectedComponentIDs: [String] = []
    var displayName: String? = nil
    var bundleID: String? = nil
    var version: String? = nil
    var outputFilename: String = "Mirsa-Signed"
    var fileSharing = true
    var removeURLSchemes = false
    var removeEmbeddedProfile = false
    var removeWatchApp = false
    var minimumOS: String? = nil
    var libraries: [URL] = []
    /// When non-empty, per-component target plan (inject_plan) replaces plain library injection.
    var injections: [InjectionPlanEntry] = []
    /// Staged file-manager edits applied to the workspace copy right after extraction (before every other edit).
    var bundleOverlay: BundleOverlay? = nil
    var bundleBlobs: URL? = nil
    var bundleOriginal: URL? = nil
    var injectionOrder: [String] = []
    var existingLibraryEdits: [ExistingLibraryEdit] = []
    var additionalProfiles: [Data] = []
    var removeExtensions = false
    var removeAppClips = false
    var strictProfile = false
    var gameMode: PersonalGameMode = .keep
    var fixDarkIcon = true
    var fixWhiteIcon = false
    var newTweaksFirst = false
    /// Default is direct, matching IPAEditorService.run (useLoader: false). The project flow sets this explicitly.
    var useLoader = false
    var iconPNG: Data? = nil
    var customEntitlements: Data? = nil
    var exportExtension = "ipa"
    /// Explicit opt-in: strips UIDeviceFamily, MinimumOSVersion and UIRequiredDeviceCapabilities from the project COPY.
    var removeDeviceRestrictions = false
    /// Opt-in generic runtime Arabic dictionary and missing-only online grant on a separate signing copy.
    var appLock = false
    var longShot = false
    var keyboardBar = false
    var listMotion = false
    var adBlock = false
    var inspector = false
    var liveEdit = false
    var backgroundNotifications = false
    var backgroundMethods: [BackgroundNotificationMethod] = []
    /// Opt-in linked-device copy (patch #10): the signed copy runs as
    /// "<bundleID>.mirsa" with a "+" display name next to the official app.
    var linkedDeviceNotifications = false
    var translateToArabic = false
    /// Explicit user confirmation from Replace/Cancel collision prompt. Nil stays false and preserves Codable backward compatibility.
    var replaceCollisions: Bool? = nil

    var shouldReplaceCollisions: Bool { replaceCollisions ?? false }

    var explicitAddonBasenames: Set<String> {
        var names = Set<String>()
        for entry in injections where entry.replacement == nil {
            let base = URL(fileURLWithPath: entry.library).lastPathComponent.lowercased()
            if !base.isEmpty { names.insert(base) }
        }
        for url in libraries {
            let base = url.lastPathComponent.lowercased()
            if !base.isEmpty { names.insert(base) }
        }
        return names
    }

    func hasExplicitAddon(named fileName: String) -> Bool {
        explicitAddonBasenames.contains(fileName.lowercased())
    }

    func builtInCollisionCandidates() -> [String] {
        var names: [String] = []
        if appLock { names.append("MirsaAppLock.dylib") }
        if longShot { names.append("MirsaLongShot.dylib") }
        if keyboardBar { names.append("MirsaKeyboardBar.dylib") }
        if listMotion { names.append("MirsaListMotion.dylib") }
        if adBlock { names.append("MirsaAdBlock.dylib") }
        if inspector { names.append("MirsaInspector.dylib") }
        if liveEdit { names.append("MirsaLiveEdit.dylib") }
        return names
    }

    /// Copy the optional persisted choice into this attempt, never retain a live draft.
    mutating func applyTranslationChoice(from draft: PersonalProjectDraft, originalBundleID: String? = nil) {
        translateToArabic = draft.translateArabic ?? originalBundleID.map { ArabicTranslatePrefs.isOn($0) } ?? false
    }
}

enum PersonalGameMode: String, Codable, CaseIterable, Sendable { case keep, on, off }

func personalText(_ en: String, _ ar: String) -> String { MirsaTr.pick(en, ar) }

/// Editable values persisted per library app. Library files are referenced by id,
/// never by absolute path.
struct PersonalProjectDraft: Codable, Equatable {
    /// Canonical sounds chosen in project settings, reused for every certificate and update.
    var soundReplacements: [SigningSoundReplacement]? = nil
    var name = ""
    var bundleID = ""
    var version = ""
    var outputFilename = ""
    var fileSharing = true
    var removeURLSchemes = false
    var removeEmbeddedProfile = false
    var removeWatchApp = false
    var minimumOS = ""
    var tweakIDs: [UUID] = []
    var removeExtensions: Bool? = nil
    var removeAppClips: Bool? = nil
    var translateArabic: Bool? = nil
    /// Optional keys use synthesized decodeIfPresent. Old projects remain off.
    var appLock: Bool? = nil
    var longShot: Bool? = nil
    var keyboardBar: Bool? = nil
    var listMotion: Bool? = nil
    var adBlock: Bool? = nil
    var inspector: Bool? = nil
    var liveEdit: Bool? = nil
    var backgroundNotifications: Bool? = nil
    var backgroundAudio: Bool? = nil
    var backgroundLocation: Bool? = nil
    /// Linked-device copy (patch #10). Optional key: old projects remain off.
    var linkedDeviceNotifications: Bool? = nil
    var strictProfile: Bool? = nil
    var additionalProfileIDs: [String]? = nil
    var gameMode: PersonalGameMode? = nil
    var fixWhiteIcon: Bool? = nil
    /// New projects opt in after native catalog proof; missing legacy key stays nil (off).
    var fixDarkIcon: Bool? = true
    var newTweaksFirst: Bool? = nil
    var workspaceNote: String? = nil
    var exportExtension: String? = nil
    var iconPNG: Data? = nil
    var customEntitlements: Data? = nil
    var customEntitlementsName: String? = nil
    var signingEntitlementPresets: SigningTools43EntitlementPresets? = nil
    var executablePreflight: Bool? = nil
    /// Default is direct: new projects inject directly into the main executable, bypassing LoadControl.
    /// Stored values are never rewritten — a stored false still means LoadControl for that project.
    var directInjection: Bool? = true
    /// component id (uuid:path) -> InjectionMethod raw value. Absent = dynamically inherit global directInjection; explicit values are preserved.
    var injectionMethods: [String: String]? = nil
    /// component id -> selected process target ids for separate_extension (decoded optional, backward compatible).
    var injectionProcessTargets: [String: [String]]? = nil
    /// component id -> backend shared candidate id for shared_library.
    var injectionSharedTargets: [String: String]? = nil
    /// tweak id -> target id. nil/absent = main executable. Specific framework/extension targets stay disabled until the backend enumerates real Mach-O targets.
    var tweakTargets: [String: String]? = nil
    /// Excluded package components, keyed "<tweakUUID>:<rootRelativePath>". A .deb exposes each dylib/framework root as its own component.
    var excludedRoots: [String]? = nil
    /// Ordered stable component ids (uuid:path). Drives per-component load order.
    var componentOrder: [String]? = nil
    /// Staged bundle file edits (rename/delete/import/plist) made in the file manager.
    var bundleOverlay: BundleOverlay? = nil
    var appliedTweakIDs: [UUID]? = nil
    var existingLibraryEdits: [ExistingLibraryEdit]? = nil
    var originalPluginReplacements: [String: OriginalPluginReplacement]? = nil
}

/// Original IPA dependency provenance, not an assertion that a dependency was injected.
struct ExistingProjectLibrary: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let owner: String
    let loadPath: String
    let kind: String
    let bundledPath: String?
    let provenance: String
    let slices: [String]
    /// Inspection evidence, not a claim of vendor provenance. Older inventories decode without it.
    var tweakIdentity: String? = nil
    var injectionEvidence: String? = nil
    var associatedBundles: [String]? = nil
}
/// Reset means clearing this plan. Original IPA bytes are never modified.
struct ExistingLibraryExpectedTarget: Codable, Equatable, Sendable {
    var bundledPath: String
    var tweakIdentity: String
}
struct ExistingLibraryEdit: Codable, Equatable, Sendable {
    var owner: String
    var removed: [String] = []
    var order: [String] = []
    /// Optional so plans saved before disable support still decode.
    var disabled: [String]? = nil
    /// Bound to the inspected target, so a later replacement cannot inherit its removal consent.
    var expectedTargets: [String: ExistingLibraryExpectedTarget]? = nil
}

/// Shared copy for the certificate-only option and its recoverable device warning.
enum PersonalProfileOmissionText {
    static func title(_ language: AppLanguage) -> String {
        switch language {
        case .english: return "Remove mobileprovision after signing"
        case .arabic: return "إزالة mobileprovision بعد التوقيع"
        case .german: return "mobileprovision nach dem Signieren entfernen"
        case .kurmanji: return "Piştî îmzekirinê mobileprovision rake"
        case .sorani: return "سڕینەوەی mobileprovision دوای واژۆکردن"
        }
    }
    static func subtitle(_ language: AppLanguage) -> String {
        switch language {
        case .english: return "Hides the profile from the app. The profile must already be installed on the device; Mirsa tries to install it when connected."
        case .arabic: return "بيخفي البروفايل من التطبيق. لازم يكون مثبّت عالجهاز؛ مرسى بيحاول يثبّته إذا الجهاز متصل."
        case .german: return "Entfernt das Profil aus der App. Es muss bereits auf dem Gerät installiert sein; bei bestehender Verbindung versucht Mirsa es zu installieren."
        case .kurmanji: return "Profîlê ji appê vedişêre. Divê profîl berê li ser cîhazê hatibe sazkirin; dema girêdanê Mirsa hewl dide wê saz bike."
        case .sorani: return "پرۆفایل لە ئەپەکە دەشارێتەوە. دەبێت پێشتر لەسەر ئامێرەکە دامەزرابێت؛ مرسى لە کاتی پەیوەندی هەوڵی دامەزراندنی دەدات."
        }
    }
    static func deviceWarning(_ language: AppLanguage) -> String {
        switch language {
        case .english: return "Mirsa could not install the profile on the device. Install it separately before installing this profile-free app."
        case .arabic: return "مرسى ما قدر يثبّت البروفايل عالجهاز. ثبّته بشكل منفصل قبل تثبيت هالتطبيق الخالي من البروفايل."
        case .german: return "Mirsa konnte das Profil nicht auf dem Gerät installieren. Installiere es separat, bevor du diese App ohne eingebettetes Profil installierst."
        case .kurmanji: return "Mirsa nekarî profîlê li ser cîhazê saz bike. Berî sazkirina vê appa bê profîl, profîlê cuda saz bike."
        case .sorani: return "مرسى نەیتوانی پرۆفایلەکە لەسەر ئامێرەکە دابمەزرێنێت. پێش دامەزراندنی ئەم ئەپە بێ پرۆفایلە، پرۆفایلەکە بە جیا دابمەزرێنە."
        }
    }
}
