import Foundation
import SwiftUI

/// Shareable, strictly secret-free, zero-IPA Mirsa Recipe (`.mirsa`, JSON schema v1).
/// Packages safe signing flags, built-in add-on toggles, live Arabicization flag,
/// and auto-reapply metadata — NEVER certificates, passwords, tokens, icons,
/// custom entitlements, or app binaries.
///
/// Paired with `MirsaRollbackSnapshot` ("App Time Machine"): applying a recipe
/// snapshots the project draft first so one tap rolls back cleanly.
struct MirsaRecipe: Identifiable, Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1
    static let maxImportBytes = 64 * 1024
    static let fileExtension = "mirsa"

    /// Rejected anywhere in imported JSON keys to guarantee secrets and binaries cannot sneak in.
    static let forbiddenKeys: Set<String> = [
        "password", "passphrase", "secret", "token", "apikey", "api_key",
        "p12", "pkcs12", "privatekey", "private_key", "mobileprovision",
        "certificate", "cert", "customentitlements", "additionalprofileids",
        "iconpng", "ipa", "payload", "binary", "data_blob"
    ]

    let schemaVersion: Int
    let id: UUID
    var name: String
    var summary: String
    /// Optional target bundle ID (empty means reusable across any app).
    var targetBundleID: String
    var minTestedVersion: String?
    var autoReapplyOnUpdate: Bool
    var flags: MirsaSigningPreset.SafeFlags
    var createdAt: Date
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        name: String,
        summary: String = "",
        targetBundleID: String = "",
        minTestedVersion: String? = nil,
        autoReapplyOnUpdate: Bool = true,
        flags: MirsaSigningPreset.SafeFlags,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.schemaVersion = Self.currentSchemaVersion
        self.id = id
        self.name = Self.sanitize(name, limit: 80)
        self.summary = Self.sanitize(summary, limit: 240)
        self.targetBundleID = Self.sanitize(targetBundleID, limit: 160)
        self.minTestedVersion = minTestedVersion.map { Self.sanitize($0, limit: 40) }.flatMap { $0.isEmpty ? nil : $0 }
        self.autoReapplyOnUpdate = autoReapplyOnUpdate
        self.flags = flags
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    static func capture(
        from draft: PersonalProjectDraft,
        name: String,
        summary: String = "",
        targetBundleID: String = "",
        minTestedVersion: String? = nil,
        autoReapplyOnUpdate: Bool = true
    ) -> MirsaRecipe {
        MirsaRecipe(
            name: name,
            summary: summary,
            targetBundleID: targetBundleID,
            minTestedVersion: minTestedVersion,
            autoReapplyOnUpdate: autoReapplyOnUpdate,
            flags: MirsaSigningPreset.SafeFlags(from: draft)
        )
    }

    /// Strict local decode with size cap, schema check, and forbidden-key rejection.
    static func decodeStrict(from data: Data) throws -> MirsaRecipe {
        guard !data.isEmpty, data.count <= maxImportBytes else {
            throw RecipeError.invalidSize
        }
        guard let rawObject = try? JSONSerialization.jsonObject(with: data, options: []),
              let dict = rawObject as? [String: Any] else {
            throw RecipeError.invalidFormat
        }
        if containsForbiddenKey(dict) {
            throw RecipeError.forbiddenField
        }
        if let version = dict["schemaVersion"] as? Int, version != currentSchemaVersion {
            throw RecipeError.unsupportedSchema(version)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard var recipe = try? decoder.decode(MirsaRecipe.self, from: data) else {
            throw RecipeError.invalidFormat
        }
        guard recipe.schemaVersion == currentSchemaVersion else {
            throw RecipeError.unsupportedSchema(recipe.schemaVersion)
        }
        recipe.name = sanitize(recipe.name, limit: 80)
        recipe.summary = sanitize(recipe.summary, limit: 240)
        recipe.targetBundleID = sanitize(recipe.targetBundleID, limit: 160)
        guard !recipe.name.isEmpty else {
            throw RecipeError.invalidFormat
        }
        return recipe
    }

    func encodePretty() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    /// Human-readable 5-language preview of what changes before applying.
    func diff(against draft: PersonalProjectDraft) -> [MirsaRecipeDiffEntry] {
        let current = MirsaSigningPreset.SafeFlags(from: draft)
        var changes: [MirsaRecipeDiffEntry] = []
        func check(_ key: String, _ label: String, _ oldVal: Bool, _ newVal: Bool) {
            if oldVal != newVal {
                changes.append(MirsaRecipeDiffEntry(id: key, label: label, enabled: newVal))
            }
        }
        check("translateArabic", tr5("Live Arabic UI", "التعريب الفوري", de: "Live-Arabisch", ckb: "عەرەبی خێرا", kmr: "Erebîya zindî"), current.translateArabic, flags.translateArabic)
        check("directInjection", tr5("Direct injection", "حقن مباشر", de: "Direkte Injektion", ckb: "لێدانی ڕاستەوخۆ", kmr: "Lêzêdekirina rasterast"), current.directInjection, flags.directInjection)
        check("executablePreflight", tr5("Executable preflight", "فحص الملف التنفيذي", de: "Vorabprüfung", ckb: "پشکنینی پێشوەخت", kmr: "Kontrola berê"), current.executablePreflight, flags.executablePreflight)
        check("strictProfile", tr5("Strict profile check", "تدقيق البروفايل", de: "Strenge Profilprüfung", ckb: "پشکنینی وردی پرۆفایل", kmr: "Kontrola profîlê"), current.strictProfile, flags.strictProfile)
        check("fixDarkIcon", tr5("Dark icon fix", "إصلاح الأيقونة الداكنة", de: "Dunkles Symbol", ckb: "چاککردنی ئایکۆنی تاریک", kmr: "Çakkirina îkona tarî"), current.fixDarkIcon, flags.fixDarkIcon)
        check("removeWatchApp", tr5("Remove Watch app", "حذف تطبيق الساعة", de: "Watch-App entfernen", ckb: "لابردنی ئەپی کاتژمێر", kmr: "Sepana Watch rake"), current.removeWatchApp, flags.removeWatchApp)
        check("removeExtensions", tr5("Remove extensions", "حذف الامتدادات", de: "Erweiterungen entfernen", ckb: "لابردنی پێوەکراوەکان", kmr: "Pêvekan rake"), current.removeExtensions, flags.removeExtensions)
        check("appLock", tr5("App Lock", "قفل التطبيق", de: "App-Sperre", ckb: "قوفڵی ئەپ", kmr: "Kilîda sepanê"), current.appLock, flags.appLock)
        check("adBlock", tr5("Ad Block", "مانع الإعلانات", de: "Werbeblocker", ckb: "بڵۆککردنی ڕیکلام", kmr: "Astengkirina reklaman"), current.adBlock, flags.adBlock)
        check("longShot", tr5("Long Screenshot", "لقطة شاشة طويلة", de: "Langer Screenshot", ckb: "وێنەی درێژ", kmr: "Dîmenê dirêj"), current.longShot, flags.longShot)
        check("keyboardBar", tr5("Keyboard Bar", "شريط الكيبورد", de: "Tastaturleiste", ckb: "شریتی کیبۆرد", kmr: "Şerîta klavyeyê"), current.keyboardBar, flags.keyboardBar)
        check("listMotion", tr5("List Motion", "حركة القوائم", de: "Listenbewegung", ckb: "جووڵەی لیست", kmr: "Livîna lîsteyan"), current.listMotion, flags.listMotion)
        check("fileSharing", tr5("File Sharing", "مشاركة الملفات", de: "Dateifreigabe", ckb: "هاوبەشکردنی فایل", kmr: "Parvekirina pelan"), current.fileSharing, flags.fileSharing)
        return changes
    }

    /// Time-Machine safe apply: captures a rollback snapshot before changing any flag.
    @MainActor
    func applySafely(
        to draft: inout PersonalProjectDraft,
        projectID: UUID,
        store: MirsaPresetsStore,
        reason: String? = nil
    ) {
        let label = reason ?? tr5(
            "Before recipe: \(name)",
            "قبل تطبيق الوصفة: \(name)",
            de: "Vor Rezept: \(name)",
            ckb: "پێش ڕێچکە: \(name)",
            kmr: "Berî reçete: \(name)"
        )
        store.recordRollback(projectID: projectID, label: label, draft: draft)
        flags.apply(to: &draft)
    }

    func matches(bundleID: String) -> Bool {
        let target = targetBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return true }
        return bundleID.caseInsensitiveCompare(target) == .orderedSame
    }

    private static func containsForbiddenKey(_ value: Any) -> Bool {
        if let dict = value as? [String: Any] {
            for (k, v) in dict {
                let normalized = k.lowercased().replacingOccurrences(of: "-", with: "")
                if forbiddenKeys.contains(normalized) { return true }
                if containsForbiddenKey(v) { return true }
            }
        } else if let arr = value as? [Any] {
            return arr.contains { containsForbiddenKey($0) }
        }
        return false
    }

    private static func sanitize(_ raw: String, limit: Int) -> String {
        let cleaned = raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        return String(String.UnicodeScalarView(cleaned)).trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit).description
    }

    enum RecipeError: LocalizedError, Equatable {
        case invalidSize
        case invalidFormat
        case forbiddenField
        case unsupportedSchema(Int)

        var errorDescription: String? {
            switch self {
            case .invalidSize:
                return tr5("Recipe file is empty or too large (max 64 KB).",
                           "ملف الوصفة فارغ أو أكبر من المسموح (الحد 64 KB).",
                           de: "Rezeptdatei ist leer oder zu groß (max. 64 KB).",
                           ckb: "فایلی ڕێچکە بەتاڵە یان زۆر گەورەیە (زۆرترین 64 KB).",
                           kmr: "Pelê reçeteyê vala ye an pir mezin e (herî zêde 64 KB).")
            case .invalidFormat:
                return tr5("Invalid recipe format.",
                           "صيغة الوصفة غير صالحة.",
                           de: "Ungültiges Rezeptformat.",
                           ckb: "شێوازی ڕێچکە هەڵەیە.",
                           kmr: "Şêwaza reçeteyê ne rast e.")
            case .forbiddenField:
                return tr5("Blocked: recipe contains restricted keys (secrets/entitlements/binaries).",
                           "مرفوض: الوصفة تحتوي حقولاً محظورة (أسرار أو صلاحيات مخصصة أو ملفات).",
                           de: "Blockiert: Rezept enthält verbotene Felder.",
                           ckb: "ڕێگەپێنەدراو: ڕێچکە خانەی قەدەغەکراوی تێدایە.",
                           kmr: "Astengkirî: reçete qadên qedexekirî dihewîne.")
            case .unsupportedSchema(let v):
                return tr5("Unsupported recipe version (\(v)).",
                           "إصدار الوصفة غير مدعوم (\(v)).",
                           de: "Nicht unterstützte Rezeptversion (\(v)).",
                           ckb: "وەشانی ڕێچکە پشتگیری ناکرێت (\(v)).",
                           kmr: "Guhertoya reçeteyê nayê piştgirîkirin (\(v)).")
            }
        }
    }
}

struct MirsaRecipeDiffEntry: Identifiable, Equatable, Sendable {
    let id: String
    let label: String
    let enabled: Bool
}

@MainActor
final class MirsaRecipeStore: ObservableObject {
    static let shared = MirsaRecipeStore()

    @Published private(set) var recipes: [MirsaRecipe] = []
    private let fileURL: URL
    private var loaded = false

    init(directory: URL? = nil) {
        let base = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MirsaRecipes", isDirectory: true)
        self.fileURL = base.appendingPathComponent("recipes.json")
    }

    func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        let url = fileURL
        Task {
            let items = await Task.detached(priority: .utility) { () -> [MirsaRecipe] in
                guard let data = try? Data(contentsOf: url) else { return [] }
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                return (try? decoder.decode([MirsaRecipe].self, from: data)) ?? []
            }.value
            recipes = items
        }
    }

    func save(_ recipe: MirsaRecipe) {
        loadIfNeeded()
        var next = recipe
        next.updatedAt = Date()
        if let idx = recipes.firstIndex(where: { $0.id == next.id }) {
            recipes[idx] = next
        } else {
            recipes.insert(next, at: 0)
        }
        persist()
    }

    func delete(id: UUID) {
        loadIfNeeded()
        recipes.removeAll { $0.id == id }
        persist()
    }

    func importRecipe(from data: Data) throws -> MirsaRecipe {
        let decoded = try MirsaRecipe.decodeStrict(from: data)
        save(decoded)
        return decoded
    }

    func matchingRecipes(for bundleID: String) -> [MirsaRecipe] {
        recipes.filter { $0.autoReapplyOnUpdate && $0.matches(bundleID: bundleID) }
    }

    private func persist() {
        let url = fileURL
        let items = recipes
        let dir = url.deletingLastPathComponent()
        Task.detached(priority: .utility) {
            let fm = FileManager.default
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var mutableDir = dir
            try? mutableDir.setResourceValues(values)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            guard let data = try? encoder.encode(items) else { return }
            try? data.write(to: url, options: [.atomic, .completeFileProtection])
        }
    }
}

/// Standalone 5-language card for Mirsa Live Recipes (ready to mount in 3.1).
struct MirsaLiveRecipesCard: View {
    @ObservedObject var recipeStore: MirsaRecipeStore = .shared
    var bundleID: String = ""
    var onApply: ((MirsaRecipe) -> Void)? = nil

    private var shown: [MirsaRecipe] {
        bundleID.isEmpty ? recipeStore.recipes : recipeStore.recipes.filter { $0.matches(bundleID: bundleID) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: MirsaSpacing.s) {
            HStack {
                Label(
                    tr5("Live Recipes", "الوصفات الحيّة", de: "Live-Rezepte", ckb: "ڕێچکە زیندووەکان", kmr: "Reçeteyên zindî"),
                    systemImage: "sparkles.rectangle.stack"
                )
                .font(MirsaFont.sectionTitle)
                .foregroundStyle(MirsaPalette.textPrimary)
                Spacer()
                Text("\(shown.count)")
                    .font(MirsaFont.badge)
                    .foregroundStyle(MirsaPalette.onAccent)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(MirsaPalette.accentGradient, in: Capsule())
            }
            Text(tr5(
                "Secret-free .mirsa recipes re-apply after updates and save a Time Machine rollback snapshot before every change.",
                "وصفات .mirsa بلا أسرار تُعاد تلقائياً بعد كل تحديث وتحفظ لقطة رجوع فورية قبل أي تغيير.",
                de: "Geheimnisfreie .mirsa-Rezepte werden nach Updates erneut angewendet.",
                ckb: "ڕێچکە بێ نهێنییەکانی .mirsa دوای هەر نوێکردنەوەیەک دووبارە جێبەجێ دەکرێن.",
                kmr: "Reçeteyên .mirsa yên bê-veşartî piştî nûkirinê dîsa tên sepandin."
            ))
            .font(MirsaFont.caption)
            .foregroundStyle(MirsaPalette.textSecondary)
            .fixedSize(horizontal: false, vertical: true)

            if shown.isEmpty {
                Text(tr5("No saved recipes yet.", "لا توجد وصفات محفوظة بعد.", de: "Noch keine Rezepte.", ckb: "هێشتا هیچ ڕێچکەیەک نییە.", kmr: "Hîn reçete tune ne."))
                    .font(MirsaFont.secondary)
                    .foregroundStyle(MirsaPalette.textTertiary)
                    .padding(.vertical, 4)
            } else {
                ForEach(shown.prefix(5)) { recipe in
                    HStack(spacing: MirsaSpacing.s) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(recipe.name)
                                .font(MirsaFont.cardTitle)
                                .foregroundStyle(MirsaPalette.textPrimary)
                                .lineLimit(1)
                            if recipe.autoReapplyOnUpdate {
                                Text(tr5("Auto-reapply on update", "إعادة تطبيق تلقائي مع التحديث", de: "Auto bei Update", ckb: "دووبارە جێبەجێکردنی خۆکار", kmr: "Di nûkirinê de xweber"))
                                    .font(MirsaFont.caption)
                                    .foregroundStyle(MirsaPalette.success)
                            }
                        }
                        Spacer(minLength: 8)
                        if let onApply {
                            Button(tr5("Apply", "تطبيق", de: "Anwenden", ckb: "جێبەجێکردن", kmr: "Bisepîne")) {
                                onApply(recipe)
                            }
                            .buttonStyle(.mirsaSecondary)
                            .controlSize(.small)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .padding(MirsaSpacing.card)
        .mirsaCard()
        .onAppear { recipeStore.loadIfNeeded() }
    }
}
