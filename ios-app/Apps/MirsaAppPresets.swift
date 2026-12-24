import SwiftUI

/// Reusable, strictly secret-free signing & injection configuration preset.
/// Never stores certificates, provisioning profiles, passwords, tokens, icons, or custom entitlements.
struct MirsaSigningPreset: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var name: String
    var note: String
    var isBuiltIn: Bool
    var createdAt: Date
    var flags: SafeFlags

    struct SafeFlags: Codable, Equatable, Sendable {
        var fileSharing: Bool = true
        var removeURLSchemes: Bool = false
        var removeEmbeddedProfile: Bool = false
        var removeWatchApp: Bool = false
        var removeExtensions: Bool = false
        var removeAppClips: Bool = false
        var strictProfile: Bool = false
        var gameMode: PersonalGameMode = .keep
        var fixDarkIcon: Bool = true
        var fixWhiteIcon: Bool = false
        var newTweaksFirst: Bool = false
        var directInjection: Bool = true
        var translateArabic: Bool = false
        var appLock: Bool = false
        var longShot: Bool = false
        var keyboardBar: Bool = false
        var listMotion: Bool = false
        var adBlock: Bool = false
        var inspector: Bool = false
        var liveEdit: Bool = false
        var backgroundNotifications: Bool = false
        var backgroundAudio: Bool = false
        var backgroundLocation: Bool = false
        var linkedDeviceNotifications: Bool = false
        var executablePreflight: Bool = false
        var exportExtension: String = "ipa"

        init() {}

        init(from draft: PersonalProjectDraft) {
            fileSharing = draft.fileSharing
            removeURLSchemes = draft.removeURLSchemes
            removeEmbeddedProfile = draft.removeEmbeddedProfile
            removeWatchApp = draft.removeWatchApp
            removeExtensions = draft.removeExtensions ?? false
            removeAppClips = draft.removeAppClips ?? false
            strictProfile = draft.strictProfile ?? false
            gameMode = draft.gameMode ?? .keep
            fixDarkIcon = draft.fixDarkIcon ?? true
            fixWhiteIcon = draft.fixWhiteIcon ?? false
            newTweaksFirst = draft.newTweaksFirst ?? false
            directInjection = draft.directInjection ?? true
            translateArabic = draft.translateArabic ?? false
            appLock = draft.appLock ?? false
            longShot = draft.longShot ?? false
            keyboardBar = draft.keyboardBar ?? false
            listMotion = draft.listMotion ?? false
            adBlock = draft.adBlock ?? false
            inspector = draft.inspector ?? false
            liveEdit = draft.liveEdit ?? false
            backgroundNotifications = draft.backgroundNotifications ?? false
            backgroundAudio = draft.backgroundAudio ?? false
            backgroundLocation = draft.backgroundLocation ?? false
            linkedDeviceNotifications = draft.linkedDeviceNotifications ?? false
            executablePreflight = draft.executablePreflight ?? false
            exportExtension = (draft.exportExtension ?? "ipa").isEmpty ? "ipa" : (draft.exportExtension ?? "ipa")
        }

        /// Applies only safe configuration flags onto an existing draft, preserving
        /// project identity (`name`, `bundleID`, `version`), `iconPNG`, `customEntitlements`,
        /// `additionalProfileIDs`, `tweakIDs`, and file-manager overlays.
        func apply(to draft: inout PersonalProjectDraft) {
            draft.fileSharing = fileSharing
            draft.removeURLSchemes = removeURLSchemes
            draft.removeEmbeddedProfile = removeEmbeddedProfile
            draft.removeWatchApp = removeWatchApp
            draft.removeExtensions = removeExtensions
            draft.removeAppClips = removeAppClips
            draft.strictProfile = strictProfile
            draft.gameMode = gameMode
            draft.fixDarkIcon = fixDarkIcon
            draft.fixWhiteIcon = fixWhiteIcon
            draft.newTweaksFirst = newTweaksFirst
            draft.directInjection = directInjection
            draft.translateArabic = translateArabic
            draft.appLock = appLock
            draft.longShot = longShot
            draft.keyboardBar = keyboardBar
            draft.listMotion = listMotion
            draft.adBlock = adBlock
            draft.inspector = inspector
            draft.liveEdit = liveEdit
            draft.backgroundNotifications = backgroundNotifications
            draft.backgroundAudio = backgroundAudio
            draft.backgroundLocation = backgroundLocation
            draft.linkedDeviceNotifications = linkedDeviceNotifications
            draft.executablePreflight = executablePreflight
            draft.exportExtension = exportExtension
        }

        var enabledAddonCount: Int {
            [appLock, longShot, keyboardBar, listMotion, adBlock, inspector, liveEdit].filter { $0 }.count
        }
    }

    static var builtIns: [MirsaSigningPreset] {
        var clean = SafeFlags()
        clean.fileSharing = true
        clean.fixDarkIcon = true
        clean.directInjection = true

        var compat = SafeFlags()
        compat.strictProfile = true
        compat.executablePreflight = true
        compat.removeWatchApp = true
        compat.fixDarkIcon = true

        var utility = SafeFlags()
        utility.fileSharing = true
        utility.longShot = true
        utility.keyboardBar = true
        utility.listMotion = true
        utility.fixDarkIcon = true

        return [
            MirsaSigningPreset(
                id: UUID(uuidString: "11111111-1111-4111-8111-000000000001")!,
                name: tr5("Clean & Fast", "نظيف وسريع", de: "Sauber & Schnell", ckb: "پاک و خێرا", kmr: "Paqij û Bilez"),
                note: tr5("Minimal changes with direct injection and dark icon fix.",
                          "تعديلات خفيفة مع حقن مباشر وإصلاح الأيقونة الداكنة.",
                          de: "Minimale Änderungen mit direkter Injektion.",
                          ckb: "گۆڕانکاری کەم لەگەڵ چاککردنی ئایکۆنی تاریک.",
                          kmr: "Guhertinên kêm bi lêzêdekirina rasterast."),
                isBuiltIn: true,
                createdAt: Date(timeIntervalSince1970: 0),
                flags: clean
            ),
            MirsaSigningPreset(
                id: UUID(uuidString: "11111111-1111-4111-8111-000000000002")!,
                name: tr5("Compatibility Safe", "وضع التوافق الآمن", de: "Kompatibilitätssicher", ckb: "دۆخی گونجاندنی سەلامەت", kmr: "Lihevhatina Ewle"),
                note: tr5("Strict profile check, preflight validation, and removes Watch app.",
                          "فحص صارم للبروفايل وتحقق مسبق مع إزالة تطبيق الساعة.",
                          de: "Strenge Profilprüfung und Watch-App entfernen.",
                          ckb: "پشکنینی توندی پرۆفایل و لابردنی ئەپی کاتژمێر.",
                          kmr: "Kontrola tund a profîlê û rakirina sepana saetê."),
                isBuiltIn: true,
                createdAt: Date(timeIntervalSince1970: 0),
                flags: compat
            ),
            MirsaSigningPreset(
                id: UUID(uuidString: "11111111-1111-4111-8111-000000000003")!,
                name: tr5("Utility Pack", "حزمة الأدوات اليومية", de: "Werkzeug-Paket", ckb: "پاکێجی ئامرازەکان", kmr: "Pakêta Amûran"),
                note: tr5("Enables Long Shot, Keyboard Bar, and List Motion.",
                          "يفعّل اللقطة الطويلة وشريط الكيبورد وحركة القوائم.",
                          de: "Aktiviert Long Shot, Tastaturleiste und Listenbewegung.",
                          ckb: "وێنەی درێژ و تۆباری کیبۆرد و جووڵەی لیست چالاک دەکات.",
                          kmr: "Long Shot, barê klavyeyê û tevgera lîsteyê çalak dike."),
                isBuiltIn: true,
                createdAt: Date(timeIntervalSince1970: 0),
                flags: utility
            ),
        ]
    }
}

/// Per-project rollback snapshot (last-known-good recipe) so a user can revert
/// quickly if a newly added tweak or option causes crashes or layout issues.
struct MirsaRollbackSnapshot: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let projectID: UUID
    let label: String
    let createdAt: Date
    let flags: MirsaSigningPreset.SafeFlags
    let tweakIDs: [UUID]
    let excludedRoots: [String]?
    let componentOrder: [String]?
    let injectionMethods: [String: String]?

    init(projectID: UUID, label: String, draft: PersonalProjectDraft, now: Date = Date()) {
        self.id = UUID()
        self.projectID = projectID
        let clean = label.trimmingCharacters(in: .whitespacesAndNewlines)
        self.label = clean.isEmpty
            ? tr5("Snapshot", "لقطة محفوظة", de: "Sicherung", ckb: "وێنەی پاشەکەوت", kmr: "Nîşan")
            : String(clean.prefix(80))
        self.createdAt = now
        self.flags = MirsaSigningPreset.SafeFlags(from: draft)
        self.tweakIDs = draft.tweakIDs
        self.excludedRoots = draft.excludedRoots
        self.componentOrder = draft.componentOrder
        self.injectionMethods = draft.injectionMethods
    }

    /// Restores configuration flags and tweak selection while keeping identity, icon, and custom entitlements intact.
    func restore(into draft: inout PersonalProjectDraft) {
        flags.apply(to: &draft)
        draft.tweakIDs = tweakIDs
        draft.excludedRoots = excludedRoots
        draft.componentOrder = componentOrder
        draft.injectionMethods = injectionMethods
    }
}

/// Local, backup-excluded store for custom presets and per-project rollback recipes.
@MainActor
final class MirsaPresetsStore: ObservableObject {
    static let shared = MirsaPresetsStore()
    static let maxRollbackPerProject = 10

    @Published private(set) var customPresets: [MirsaSigningPreset] = []
    @Published private(set) var rollbacksByProject: [String: [MirsaRollbackSnapshot]] = [:]

    var allPresets: [MirsaSigningPreset] { MirsaSigningPreset.builtIns + customPresets }

    private let root: URL
    private let presetsURL: URL
    private let rollbacksURL: URL
    private var loaded = false

    private struct DiskPayload<T: Codable>: Codable {
        var version = 1
        var items: T
    }

    init(root: URL? = nil) {
        let base = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MirsaPresets", isDirectory: true)
        self.root = base
        self.presetsURL = base.appendingPathComponent("presets.json")
        self.rollbacksURL = base.appendingPathComponent("rollbacks.json")
    }

    func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        let presetsFile = presetsURL
        let rollbacksFile = rollbacksURL
        Task {
            let result = await Task.detached(priority: .utility) { () -> ([MirsaSigningPreset], [String: [MirsaRollbackSnapshot]]) in
                let decoder = JSONDecoder()
                let presets = (try? Data(contentsOf: presetsFile))
                    .flatMap { (try? decoder.decode(DiskPayload<[MirsaSigningPreset]>.self, from: $0))?.items } ?? []
                let rollbacks = (try? Data(contentsOf: rollbacksFile))
                    .flatMap { (try? decoder.decode(DiskPayload<[String: [MirsaRollbackSnapshot]]>.self, from: $0))?.items } ?? [:]
                return (presets, rollbacks)
            }.value
            customPresets = result.0
            rollbacksByProject = result.1
        }
    }

    func savePreset(name: String, note: String = "", from draft: PersonalProjectDraft) {
        loadIfNeeded()
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { return }
        let preset = MirsaSigningPreset(
            id: UUID(),
            name: String(cleanName.prefix(60)),
            note: String(note.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160)),
            isBuiltIn: false,
            createdAt: Date(),
            flags: MirsaSigningPreset.SafeFlags(from: draft)
        )
        customPresets.insert(preset, at: 0)
        persist(customPresets, to: presetsURL)
    }

    func deletePreset(id: UUID) {
        loadIfNeeded()
        customPresets.removeAll { $0.id == id && !$0.isBuiltIn }
        persist(customPresets, to: presetsURL)
    }

    func snapshots(for projectID: UUID) -> [MirsaRollbackSnapshot] {
        rollbacksByProject[projectID.uuidString] ?? []
    }

    func recordRollback(projectID: UUID, label: String, draft: PersonalProjectDraft) {
        loadIfNeeded()
        let snap = MirsaRollbackSnapshot(projectID: projectID, label: label, draft: draft)
        var list = rollbacksByProject[projectID.uuidString] ?? []
        list.insert(snap, at: 0)
        if list.count > Self.maxRollbackPerProject {
            list = Array(list.prefix(Self.maxRollbackPerProject))
        }
        rollbacksByProject[projectID.uuidString] = list
        persist(rollbacksByProject, to: rollbacksURL)
    }

    func deleteRollback(projectID: UUID, snapshotID: UUID) {
        loadIfNeeded()
        guard var list = rollbacksByProject[projectID.uuidString] else { return }
        list.removeAll { $0.id == snapshotID }
        rollbacksByProject[projectID.uuidString] = list.isEmpty ? nil : list
        persist(rollbacksByProject, to: rollbacksURL)
    }

    private func persist<T: Codable & Sendable>(_ items: T, to fileURL: URL) {
        let dir = root
        let payload = DiskPayload(items: items)
        Task.detached(priority: .utility) {
            let fm = FileManager.default
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true,
                                    attributes: [.protectionKey: FileProtectionType.complete])
            var folder = dir
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? folder.setResourceValues(values)
            if let data = try? JSONEncoder().encode(payload) {
                try? data.write(to: fileURL, options: [.atomic, .completeFileProtection])
            }
        }
    }
}

/// Standalone SwiftUI card for applying / saving signing presets.
struct MirsaPresetsCard: View {
    @Binding var draft: PersonalProjectDraft
    @ObservedObject private var store = MirsaPresetsStore.shared
    @State private var newName = ""
    @State private var appliedBanner: String?

    private var dir: LayoutDirection {
        (AppLanguageStore.snapshot == .arabic || AppLanguageStore.snapshot == .sorani) ? .rightToLeft : .leftToRight
    }

    var body: some View {
        VStack(alignment: .leading, spacing: MirsaSpacing.s) {
            HStack(spacing: MirsaSpacing.s) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.cyan)
                Text(tr5("Signing Presets", "قوالب الإعدادات الجاهزة",
                         de: "Signier-Vorlagen", ckb: "قاڵبی ڕێکخستن", kmr: "Şablonên Mîhengan"))
                    .font(MirsaFont.sectionTitle)
                    .foregroundStyle(MirsaPalette.textPrimary)
                Spacer()
            }

            ForEach(store.allPresets) { preset in
                HStack(spacing: MirsaSpacing.s) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(preset.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(MirsaPalette.textPrimary)
                        if !preset.note.isEmpty {
                            Text(preset.note)
                                .font(.caption)
                                .foregroundStyle(MirsaPalette.textSecondary)
                                .lineLimit(2)
                        }
                    }
                    Spacer()
                    Button(tr5("Apply", "تطبيق", de: "Anwenden", ckb: "جێبەجێکردن", kmr: "Bikarbîne")) {
                        preset.flags.apply(to: &draft)
                        appliedBanner = preset.name
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .accessibilityIdentifier("mirsa-preset-apply-" + preset.id.uuidString)

                    if !preset.isBuiltIn {
                        Button(role: .destructive) {
                            store.deletePreset(id: preset.id)
                        } label: {
                            Image(systemName: "trash").font(.caption)
                        }
                        .accessibilityLabel(tr5("Delete preset", "حذف القالب", de: "Vorlage löschen", ckb: "سڕینەوەی قاڵب", kmr: "Şablonê jê bibe"))
                    }
                }
            }

            HStack(spacing: 8) {
                TextField(tr5("Save current as preset…", "احفظ الحالي كقالب…",
                              de: "Aktuell als Vorlage…", ckb: "وەک قاڵب پاشەکەوت بکە…", kmr: "Wek şablon tomar bike…"),
                          text: $newName)
                    .textFieldStyle(.roundedBorder)
                Button(tr5("Save", "حفظ", de: "Speichern", ckb: "پاشەکەوت", kmr: "Tomar")) {
                    store.savePreset(name: newName, from: draft)
                    newName = ""
                }
                .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .controlSize(.small)
            }

            if let appliedBanner {
                Text(String(format: tr5("Applied \"%@\".", "تم تطبيق «%@».", de: "„%@“ angewendet.", ckb: "«%@» جێبەجێ کرا.", kmr: "«%@» hat bikaranîn."), appliedBanner))
                    .font(.caption2)
                    .foregroundStyle(.green)
            }
        }
        .padding(MirsaSpacing.m)
        .mirsaCard()
        .environment(\.layoutDirection, dir)
        .onAppear { store.loadIfNeeded() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mirsa-presets-card")
    }
}

/// Standalone SwiftUI card for saving and restoring per-project rollback recipes.
struct MirsaRollbackCard: View {
    let projectID: UUID
    @Binding var draft: PersonalProjectDraft
    @ObservedObject private var store = MirsaPresetsStore.shared
    @State private var label = ""

    private var dir: LayoutDirection {
        (AppLanguageStore.snapshot == .arabic || AppLanguageStore.snapshot == .sorani) ? .rightToLeft : .leftToRight
    }

    private static let shortDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()

    var body: some View {
        let items = store.snapshots(for: projectID)
        VStack(alignment: .leading, spacing: MirsaSpacing.s) {
            HStack(spacing: MirsaSpacing.s) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.orange)
                Text(tr5("Rollback Recipes", "وصفات الاسترجاع السريع",
                         de: "Wiederherstellungspunkte", ckb: "گەڕانەوەی خێرا", kmr: "Vegerandina Bilez"))
                    .font(MirsaFont.sectionTitle)
                    .foregroundStyle(MirsaPalette.textPrimary)
                Spacer()
                Text("\(items.count)/\(MirsaPresetsStore.maxRollbackPerProject)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(MirsaPalette.textSecondary)
            }

            HStack(spacing: 8) {
                TextField(tr5("Snapshot label (e.g. Working build)", "اسم اللقطة (مثال: نسخة شغّالة)",
                              de: "Name (z. B. Stabile Version)", ckb: "ناوی وێنە (وەک: وەشانی باش)", kmr: "Navê nîşanê (mînak: guhertoya baş)"),
                          text: $label)
                    .textFieldStyle(.roundedBorder)
                Button(tr5("Save", "حفظ", de: "Speichern", ckb: "پاشەکەوت", kmr: "Tomar")) {
                    store.recordRollback(projectID: projectID, label: label, draft: draft)
                    label = ""
                }
                .controlSize(.small)
            }

            if items.isEmpty {
                Text(tr5("No saved snapshots yet. Save a working setup before testing new tweaks.",
                         "لا توجد لقطات محفوظة بعد. احفظ إعداداً شغّالاً قبل تجربة أدوات جديدة.",
                         de: "Noch keine Sicherungen vorhanden.",
                         ckb: "هێشتا هیچ پاشەکەوتێک نییە.",
                         kmr: "Hîn tu tomar tune ne."))
                    .font(.caption)
                    .foregroundStyle(MirsaPalette.textSecondary)
            } else {
                ForEach(items) { snap in
                    HStack(spacing: MirsaSpacing.s) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(snap.label)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(MirsaPalette.textPrimary)
                            Text(String(format: tr5("%@ · %d tweak(s) · %d add-on(s)",
                                                    "%@ · %d أداة · %d إضافة مدمجة",
                                                    de: "%@ · %d Tweak(s) · %d Add-on(s)",
                                                    ckb: "%@ · %d ئامراز · %d زیادکراو",
                                                    kmr: "%@ · %d tweak · %d pêvek"),
                                        Self.shortDateFormatter.string(from: snap.createdAt),
                                        snap.tweakIDs.count,
                                        snap.flags.enabledAddonCount))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(MirsaPalette.textSecondary)
                        }
                        Spacer()
                        Button(tr5("Restore", "استرجاع", de: "Laden", ckb: "گەڕانەوە", kmr: "Vegere")) {
                            snap.restore(into: &draft)
                        }
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
        }
        .padding(MirsaSpacing.m)
        .mirsaCard()
        .environment(\.layoutDirection, dir)
        .onAppear { store.loadIfNeeded() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("mirsa-rollback-card")
    }
}
