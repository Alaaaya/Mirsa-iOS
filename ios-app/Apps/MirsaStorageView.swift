import SwiftUI
import CryptoKit
#if canImport(MachO)
import MachO
#endif

/// Patch #59 — Storage page (Settings).
/// Seven buckets over Mirsa's own files, sizes computed off the main thread,
/// nothing deleted while a signing is using it. Cards stay solid on purpose:
/// this page never uses glass, whatever the theme is.

enum MirsaStorageBadge {
    case safe, important, dangerous

    var color: Color {
        switch self {
        case .safe: return .green
        case .important: return .orange
        case .dangerous: return .red
        }
    }

    var label: String {
        switch self {
        case .safe: return tr("Safe", "آمن", ckb: "سەلامەت", kmr: "Ewle")
        case .important: return tr("Important", "مهم", ckb: "گرنگ", kmr: "Girîng")
        case .dangerous: return tr("Dangerous", "خطر", ckb: "مەترسیدار", kmr: "Xeternak")
        }
    }
}

enum MirsaStorageCategory: String, CaseIterable, Identifiable {
    case projects, signed, originals, tweaks, cache, translations, certificates

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .projects: return "folder"
        case .signed: return "doc.badge.checkmark"
        case .originals: return "doc"
        case .tweaks: return "puzzlepiece"
        case .cache: return "trash"
        case .translations: return "translate"
        case .certificates: return "signature"
        }
    }

    var color: Color {
        switch self {
        case .projects: return MirsaPalette.accent
        case .signed: return MirsaPalette.accent2
        case .originals: return Color(red: 0.17, green: 0.71, blue: 0.45)
        case .tweaks: return Color(red: 0.96, green: 0.62, blue: 0.04)
        case .cache: return .gray
        case .translations: return Color(red: 0.20, green: 0.78, blue: 0.35)
        case .certificates: return .red
        }
    }

    var badge: MirsaStorageBadge {
        switch self {
        case .cache: return .safe
        case .signed, .originals, .tweaks, .translations: return .important
        case .projects, .certificates: return .dangerous
        }
    }

    /// Cleanup is explicit and restricted to non-active files in storage categories.
    var preselected: Bool { false }
    var allowsDeletion: Bool { true }

    /// Expected-small-first traversal order so huge Projects trees cannot starve other categories.
    static let scanOrder: [MirsaStorageCategory] = [
        .certificates, .originals, .tweaks, .signed, .cache, .translations, .projects
    ]

    var displayRank: Int { Self.allCases.firstIndex(of: self) ?? 0 }

    var name: String {
        switch self {
        case .projects: return tr("Projects", "المشاريع")
        case .signed: return tr("Signed files", "الملفات الموقّعة", ckb: "فایلە واژووکراوەکان", kmr: "Pelên îmzekirî")
        case .originals: return tr("Imported originals", "الملفات الأصلية المستوردة", ckb: "فایلە ئەسڵییە هاوردەکراوەکان", kmr: "Pelên orîjînal ên hatine têxistin")
        case .tweaks: return tr("Tweaks & libraries", "التويكات والمكتبات", ckb: "تویک و کتێبخانەکان", kmr: "Tweak û pirtûkxane")
        case .cache: return tr("Cache & temporary files", "الكاش والملفات المؤقتة", ckb: "کاش و فایلە کاتییەکان", kmr: "Cache û pelên demkî")
        case .translations: return tr("Downloaded translations", "الترجمة المحمّلة", ckb: "وەرگێڕانە دابەزێنراوەکان", kmr: "Wergerên daxistî")
        case .certificates: return tr("Certificates", "الشهادات")
        }
    }

    var description: String {
        switch self {
        case .projects: return tr("Your projects and installed apps.", "مشاريعك والتطبيقات المثبّتة.", ckb: "پڕۆژەکان و ئەپە دامەزراوەکان.", kmr: "Projeyên te û sepanên sazkirî.")
        case .signed: return tr("Signed IPAs kept for sharing and reinstall.", "ملفات IPA الموقّعة المحفوظة للمشاركة وإعادة التثبيت.", ckb: "فایلە IPA واژووکراوەکان بۆ هاوبەشکردن و دامەزراندنەوە.", kmr: "Pelên IPA yên îmzekirî ji bo parvekirin û sazkirina ji nû ve.")
        case .originals: return tr("Original IPAs before signing.", "ملفات IPA الأصلية قبل التوقيع.", ckb: "فایلە IPA ئەسڵییەکان پێش واژووکردن.", kmr: "Pelên IPA yên orîjînal berî îmzekirinê.")
        case .tweaks: return tr("Imported tweaks and libraries for injection.", "التويكات والمكتبات المستوردة للحقن.", ckb: "تویک و کتێبخانە هاوردەکراوەکان بۆ دەرهێنان.", kmr: "Tweak û pirtûkxaneyên hatine têxistin ji bo injeksîyonê.")
        case .cache: return tr("Temporary working files. Safe to delete.", "ملفات شغل مؤقتة. حذفها آمن.", ckb: "فایلە کاتییەکانی کار. سڕینەوەیان سەلامەتە.", kmr: "Pelên xebatê yên demkî. Jêbirina wan ewle ye.")
        case .translations: return tr("Arabic dictionaries inside signed apps.", "قواميس عربية جوا التطبيقات الموقّعة.", ckb: "فەرهەنگە عەرەبییەکان لەناو ئەپە واژووکراوەکان.", kmr: "Ferhengên erebî di nava sepanên îmzekirî de.")
        case .certificates: return tr("Your certificates and profiles. Deleting them stops signing.", "شهاداتك وبروفايلاتك. حذفها بيوقف التوقيع.", ckb: "بڕوانامە و پڕۆفایلەکانت. سڕینەوەیان واژووکردن دەوەستێنێت.", kmr: "Sertîfîka û profîlên te. Jêbirina wan îmzekirinê disekine.")
        }
    }
}

enum MirsaStorageCategoryState: Equatable, Sendable {
    case pending
    case scanning
    case complete
    case partial(reason: String)
    case cancelled

    var isIncomplete: Bool {
        switch self {
        case .complete: return false
        case .pending, .scanning, .partial, .cancelled: return true
        }
    }

    var reasonText: String? {
        if case .partial(let reason) = self { return reason }
        return nil
    }
}

struct MirsaStorageItem: Identifiable, Hashable {
    let url: URL
    let name: String
    let detail: String?
    let size: Int64
    let category: MirsaStorageCategory
    /// Library app this item belongs to (project folder / legacy IPA). Nil for
    /// containers and icons, which are deleted as plain files.
    let libraryAppID: UUID?
    /// Tweak id for tweak items (folder name == uuid).
    let tweakID: UUID?

    var contentDigest: String? = nil
    var scannedModification: Date? = nil
    var isPartial: Bool = false

    var id: URL { url }
}

/// Opaque solid card, independent of the liquid theme: the storage page never
/// draws glass (patch #59: cards stay solid, glass is only for the tab bar).
private struct MirsaStorageSolidCard: ViewModifier {
    var tint: Color? = nil

    func body(content: Content) -> some View {
        content
            .background {
                ZStack {
                    RoundedRectangle(cornerRadius: 16).fill(
                        LinearGradient(colors: [MirsaPalette.cardTop, MirsaPalette.card],
                                       startPoint: .top, endPoint: .bottom))
                    if let tint {
                        RoundedRectangle(cornerRadius: 16).fill(
                            LinearGradient(colors: [tint.opacity(0.30), tint.opacity(0.12)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing))
                    }
                }
                .shadow(color: .black.opacity(0.30), radius: 14, y: 8)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 16).strokeBorder(
                    LinearGradient(colors: [Color.white.opacity(0.28), Color.white.opacity(0.06)],
                                   startPoint: .top, endPoint: .bottom), lineWidth: 0.8)
            }
    }
}

private extension View {
    func mirsaStorageCard(tint: Color? = nil) -> some View {
        modifier(MirsaStorageSolidCard(tint: tint))
    }
}

@MainActor
final class MirsaStorageEngine: ObservableObject {
    static let shared = MirsaStorageEngine()

    @Published private(set) var sizes: [MirsaStorageCategory: Int64] = [:]
    @Published private(set) var items: [MirsaStorageCategory: [MirsaStorageItem]] = [:]
    @Published private(set) var categoryStates: [MirsaStorageCategory: MirsaStorageCategoryState] = [:]
    @Published private(set) var total: Int64 = 0
    @Published private(set) var scanning = false
    @Published private(set) var deleting = false
    @Published private(set) var scanAttempted = false
    @Published private(set) var scannedAt: Date?
    @Published var selection = Set<URL>()
    @Published var lastResult: String?

    private var scanTask: Task<Void, Never>?
    private var scanGeneration: UInt64 = 0

    var allCategoriesComplete: Bool {
        scanAttempted && !scanning && scannedAt != nil &&
            MirsaStorageCategory.allCases.allSatisfy { categoryStates[$0] == .complete }
    }

    var totalText: String {
        if scanning {
            return total > 0 ? "≥ " + Self.format(total) : "…"
        }
        if !scanAttempted {
            return "…"
        }
        if allCategoriesComplete {
            return Self.format(total)
        }
        let hasAnyMeasured = MirsaStorageCategory.allCases.contains { sizes[$0] != nil }
        let anyCancelled = MirsaStorageCategory.allCases.contains { categoryStates[$0] == .cancelled }
        if anyCancelled && !hasAnyMeasured {
            return "?"
        }
        return "≥ " + Self.format(total)
    }

    func categorySizeText(for category: MirsaStorageCategory) -> String {
        switch categoryStates[category] ?? .pending {
        case .complete:
            return Self.format(sizes[category] ?? 0)
        case .partial:
            return "≥ " + Self.format(sizes[category] ?? 0)
        case .scanning:
            if let measured = sizes[category] {
                return measured > 0 ? "≥ " + Self.format(measured) : Self.format(0)
            }
            return "…"
        case .pending:
            if let measured = sizes[category] {
                return Self.format(measured)
            }
            return "…"
        case .cancelled:
            if let measured = sizes[category] {
                return "≥ " + Self.format(measured)
            }
            return "?"
        }
    }

    var selectedSize: Int64 {
        allItems.filter { selection.contains($0.url) }.reduce(0) { $0 + $1.size }
    }

    var allItems: [MirsaStorageItem] { items.values.flatMap { $0 } }

    static func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    // MARK: Roots (all verified against the codebase)

    // Patch #75: the scan runs on a background thread, so the roots must be
    // reachable from nonisolated code. They are plain URLs (the sandbox path
    // never changes while the app runs), so they are computed once.
    private nonisolated static let appSupport: URL =
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    private nonisolated static let documents: URL =
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    private nonisolated static let caches: URL =
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]

    private nonisolated static let signedExportsRoot: URL = appSupport.appendingPathComponent("MirsaSignedExports", isDirectory: true)
    private nonisolated static let airCardRoot: URL = appSupport.appendingPathComponent("AirCardApps", isDirectory: true)
    private nonisolated static let tweakLibraryRoot: URL = appSupport.appendingPathComponent("MirsaTweakLibrary", isDirectory: true)
    private nonisolated static let personalAppsRoot: URL = appSupport.appendingPathComponent("MirsaPersonalApps", isDirectory: true)
    private nonisolated static let projectsRoot: URL = documents.appendingPathComponent("Projects", isDirectory: true)

    /// Files counted under Translations, never under Signed/Projects.
    private nonisolated static let translationFileNames: Set<String> = ["MirsaTranslations.json"]

    /// Index files that must never be listed or deleted.
    private nonisolated static let protectedNames: Set<String> = ["library.json", "apps.json", "index.json"]

    // MARK: Scan (background, progressive per category)

    struct ScanPolicy: Sendable {
        let clock: MirsaStorageScanIO.Clock
        let wholeEntries: Int
        let wholeBytes: Int64
        let wholeSeconds: Double
        let wholeRetainedRows: Int
        let wholeRetainedBytes: Int
        let wholeAggregateRetainedBytes: Int
        let metadataEntries: Int
        let metadataBytes: Int64
        let metadataSeconds: Double
        let metadataAggregateRetainedBytes: Int
        let categoryReserve: MirsaStorageScanIO.CategoryReserve
        let categoryCap: MirsaStorageScanIO.CategoryReserve
        let projectsCap: MirsaStorageScanIO.CategoryReserve

        static let production = ScanPolicy(
            clock: { DispatchTime.now().uptimeNanoseconds },
            wholeEntries: 200_000,
            wholeBytes: 512 * 1024 * 1024,
            wholeSeconds: 12.0,
            wholeRetainedRows: 24_000,
            wholeRetainedBytes: 24 * 1024 * 1024,
            wholeAggregateRetainedBytes: 64 * 1024 * 1024,
            metadataEntries: 250_000,
            metadataBytes: 32 * 1024 * 1024,
            metadataSeconds: 1.5,
            metadataAggregateRetainedBytes: 64 * 1024 * 1024,
            categoryReserve: MirsaStorageScanIO.CategoryReserve(
                entries: 15_000,
                bytes: 16 * 1024 * 1024,
                seconds: 1.0,
                retainedRows: 1_500,
                retainedBytes: 2 * 1024 * 1024
            ),
            categoryCap: MirsaStorageScanIO.CategoryReserve(
                entries: 100_000,
                bytes: 512 * 1024 * 1024,
                seconds: 4.0,
                retainedRows: 12_000,
                retainedBytes: 16 * 1024 * 1024
            ),
            projectsCap: MirsaStorageScanIO.CategoryReserve(
                entries: 100_000,
                bytes: 512 * 1024 * 1024,
                seconds: 8.0,
                retainedRows: 12_000,
                retainedBytes: 16 * 1024 * 1024
            )
        )
    }

    func scan(preservingResult: Bool = false) {
        scan(preservingResult: preservingResult, policy: .production)
    }

    func scan(preservingResult: Bool = false, policy: ScanPolicy) {
        guard !deleting, !scanning else { return }
        scanGeneration &+= 1
        let generation = scanGeneration
        scanning = true
        scanAttempted = true
        scannedAt = nil
        // Preserve existing rows, sizes, total, and selection while refreshing so
        // previously measured categories never disappear or cause total jumps mid-scan.
        let priorSizes = sizes
        for category in MirsaStorageCategory.allCases where priorSizes[category] == nil {
            categoryStates[category] = .pending
        }
        let preservedHeader = preservingResult ? lastResult : nil
        if !preservingResult { lastResult = nil }
        // Only localized labels are captured on MainActor. Loading either
        // library singleton here would perform synchronous I/O and normalization.
        let labels = ScanLabels(
            icon: tr("Icon", "الأيقونة", ckb: "ئایکۆن", kmr: "Îkon"),
            settings: tr("Settings", "الإعدادات", ckb: "ڕێکخستنەکان", kmr: "Mîheng"),
            installedApp: tr("Installed app", "التطبيق المثبّت", ckb: "ئەپی دامەزراو", kmr: "Sepana sazkirî"),
            appData: tr("App data", "بيانات التطبيق", ckb: "داتای ئەپ", kmr: "Daneyên sepanê"),
            appIcons: tr("App icons", "أيقونات التطبيقات", ckb: "ئایکۆنە ئەپەکان", kmr: "Îkonên sepanan"),
            files: tr("files", "ملفات", ckb: "فایلەکان", kmr: "Pel"))
        scanTask = Task {
            defer {
                if generation == self.scanGeneration {
                    scanning = false
                    scanTask = nil
                }
            }
            var statusNotes: [String] = []
            if let preservedHeader, !preservedHeader.isEmpty { statusNotes.append(preservedHeader) }

            let metadataBudget = MirsaStorageScanIO.Budget(
                entries: policy.metadataEntries,
                bytes: policy.metadataBytes,
                seconds: policy.metadataSeconds,
                retainedRows: 12_000,
                retainedBytes: 16 * 1024 * 1024,
                aggregateRetainedBytes: policy.metadataAggregateRetainedBytes,
                clock: policy.clock
            )
            let metadata: ScanMetadata
            do {
                metadata = try await MirsaStorageScanIO.background(budget: metadataBudget) {
                    try Self.loadScanMetadata()
                }
                guard generation == self.scanGeneration, !Task.isCancelled else {
                    markRemainingCancelled(generation: generation)
                    return
                }
                if !metadata.warnings.isEmpty {
                    statusNotes.append(contentsOf: metadata.warnings)
                    lastResult = statusNotes.joined(separator: "\n")
                }
            } catch is CancellationError {
                markRemainingCancelled(generation: generation)
                return
            } catch {
                guard generation == self.scanGeneration, !Task.isCancelled else {
                    markRemainingCancelled(generation: generation)
                    return
                }
                statusNotes.append("Storage display metadata: \(error.localizedDescription)")
                lastResult = statusNotes.joined(separator: "\n")
                metadata = ScanMetadata(apps: [], tweaks: [], warnings: statusNotes)
            }

            let wholeBudget = MirsaStorageScanIO.WholeBudget(
                entries: policy.wholeEntries,
                bytes: policy.wholeBytes,
                seconds: policy.wholeSeconds,
                retainedRows: policy.wholeRetainedRows,
                retainedBytes: policy.wholeRetainedBytes,
                aggregateRetainedBytes: policy.wholeAggregateRetainedBytes,
                clock: policy.clock
            )
            let order = MirsaStorageCategory.scanOrder
            for (index, category) in order.enumerated() {
                guard generation == self.scanGeneration, !Task.isCancelled else {
                    markRemainingCancelled(generation: generation)
                    return
                }
                let remainingAfter = order.count - 1 - index
                let cap = category == .projects ? policy.projectsCap : policy.categoryCap
                let categoryBudget: MirsaStorageScanIO.Budget
                do {
                    categoryBudget = try wholeBudget.makeCategoryBudget(
                        remainingAfter: remainingAfter,
                        reserve: policy.categoryReserve,
                        cap: cap
                    )
                } catch is CancellationError {
                    markRemainingCancelled(generation: generation)
                    return
                } catch {
                    let reason = error.localizedDescription
                    for remainingCategory in order[index...] {
                        if sizes[remainingCategory] == nil { sizes[remainingCategory] = 0 }
                        if items[remainingCategory] == nil { items[remainingCategory] = [] }
                        categoryStates[remainingCategory] = .partial(reason: reason)
                    }
                    total = sizes.values.reduce(0) { ($0.addingReportingOverflow($1).partialValue) }
                    statusNotes.append(reason)
                    break
                }

                categoryStates[category] = .scanning
                let baselineBytes = priorSizes[category]
                let accumulator = CategoryAccumulator(clock: policy.clock) { [weak self] partialBytes in
                    Task { @MainActor [weak self] in
                        guard let self, generation == self.scanGeneration,
                              !Task.isCancelled, self.categoryStates[category] == .scanning else { return }
                        self.sizes[category] = max(baselineBytes ?? 0, partialBytes)
                        self.total = self.sizes.values.reduce(0) { $0.addingReportingOverflow($1).partialValue }
                    }
                }

                do {
                    let found = try await MirsaStorageScanIO.background(budget: categoryBudget) {
                        try Self.scanCategory(category, libraryApps: metadata.apps, tweakItems: metadata.tweaks, labels: labels, accumulator: accumulator)
                    }
                    guard generation == self.scanGeneration, !Task.isCancelled else {
                        let partial = accumulator.snapshot(category: category, isPartial: true)
                        if partial.bytes > 0 || !partial.items.isEmpty {
                            sizes[category] = partial.bytes
                            items[category] = partial.items
                        }
                        markRemainingCancelled(generation: generation)
                        return
                    }
                    let measured = accumulator.totalBytes
                    sizes[category] = measured
                    items[category] = found
                    categoryStates[category] = .complete
                    total = sizes.values.reduce(0) { $0.addingReportingOverflow($1).partialValue }
                    if category.preselected {
                        for item in found where !item.isPartial && !isInUse(item) { selection.insert(item.url) }
                    }
                } catch is CancellationError {
                    guard generation == self.scanGeneration else { return }
                    let partial = accumulator.snapshot(category: category, isPartial: true)
                    if partial.bytes > 0 || !partial.items.isEmpty {
                        sizes[category] = partial.bytes
                        items[category] = partial.items
                    } else if let baselineBytes {
                        sizes[category] = baselineBytes
                    }
                    categoryStates[category] = .cancelled
                    total = sizes.values.reduce(0) { $0.addingReportingOverflow($1).partialValue }
                    markRemainingCancelled(generation: generation)
                    return
                } catch {
                    guard generation == self.scanGeneration else { return }
                    let partial = accumulator.snapshot(category: category, isPartial: true)
                    sizes[category] = partial.bytes
                    items[category] = partial.items
                    let reason = error.localizedDescription
                    categoryStates[category] = .partial(reason: reason)
                    total = sizes.values.reduce(0) { $0.addingReportingOverflow($1).partialValue }
                    statusNotes.append("\(category.name): \(reason)")
                }
            }

            guard generation == self.scanGeneration else { return }
            selection.formIntersection(Set(allItems.filter { $0.category.allowsDeletion && !isInUse($0) }.map(\.url)))
            let allComplete = MirsaStorageCategory.allCases.allSatisfy { categoryStates[$0] == .complete }
            if allComplete {
                scannedAt = Date()
                lastResult = statusNotes.isEmpty ? nil : statusNotes.joined(separator: "\n")
            } else {
                scannedAt = nil
                let header = tr("Storage inventory incomplete", "حساب التخزين غير مكتمل", ckb: "ژماردنی بیرگە تەواو نییە", kmr: "Hejmartina bîrê ne temam e")
                lastResult = ([header] + statusNotes).joined(separator: "\n")
            }
        }
    }

    private func markRemainingCancelled(generation: UInt64) {
        guard generation == scanGeneration else { return }
        scannedAt = nil
        for category in MirsaStorageCategory.allCases {
            switch categoryStates[category] ?? .pending {
            case .pending, .scanning:
                categoryStates[category] = .cancelled
            case .complete, .partial, .cancelled:
                break
            }
        }
    }

    func cancelScan() {
        scanTask?.cancel()
        // The in-flight guard stays set until structured children have exited.
    }

    /// Localized suffixes, resolved on the MainActor before the background walk.
    private struct ScanLabels: Sendable {
        let icon, settings, installedApp, appData, appIcons, files: String
    }

    private struct ScanMetadata: Sendable {
        let apps: [MirsaStorageAppMetadata]
        let tweaks: [MirsaStorageTweakMetadata]
        let warnings: [String]
    }

    /// Display metadata only: never initializes a library, creates a directory,
    /// normalizes saved tweaks, or validates paths from an index.
    private nonisolated static func loadScanMetadata() throws -> ScanMetadata {
        var warnings: [String] = []
        func labels<T: Decodable & Identifiable>(_ url: URL, as: T.Type) throws -> [T] {
            do {
                return try MirsaStorageScanIO.optionalIndex(url)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try MirsaStorageScanIO.checkpoint()
                warnings.append("Storage display metadata (\(url.lastPathComponent)): \(error.localizedDescription)")
                return []
            }
        }
        let apps = try labels(personalAppsRoot.appendingPathComponent("library.json"), as: MirsaStorageAppMetadata.self)
        let tweaks = try labels(tweakLibraryRoot.appendingPathComponent("index.json"), as: MirsaStorageTweakMetadata.self)
        return ScanMetadata(apps: apps, tweaks: tweaks, warnings: warnings)
    }

    /// Incremental byte and item accumulator for a single category scan.
    final class CategoryAccumulator: @unchecked Sendable {
        private let lock = NSLock()
        private let clock: MirsaStorageScanIO.Clock
        private let fallbackRetention: MirsaStorageScanIO.Budget
        private let onProgress: (@Sendable (Int64) -> Void)?
        private var completed: [MirsaStorageItem] = []
        private var completedBytes: Int64 = 0
        private var activeURL: URL?
        private var activeName: String?
        private var activeDetail: String?
        private var activeLibraryAppID: UUID?
        private var activeTweakID: UUID?
        private var activeBytes: Int64 = 0
        private var lastProgressNs: UInt64 = 0

        init(clock: @escaping MirsaStorageScanIO.Clock = { DispatchTime.now().uptimeNanoseconds },
             onProgress: (@Sendable (Int64) -> Void)? = nil) {
            self.clock = clock
            self.fallbackRetention = MirsaStorageScanIO.budget ?? MirsaStorageScanIO.Budget(clock: clock)
            self.onProgress = onProgress
        }

        var totalBytes: Int64 {
            lock.lock()
            defer { lock.unlock() }
            return completedBytes.addingReportingOverflow(activeBytes).partialValue
        }

        func beginItem(url: URL, name: String, detail: String?, libraryAppID: UUID? = nil, tweakID: UUID? = nil) {
            lock.lock()
            activeURL = url
            activeName = name
            activeDetail = detail
            activeLibraryAppID = libraryAppID
            activeTweakID = tweakID
            activeBytes = 0
            lock.unlock()
        }

        func addActiveBytes(_ delta: Int64) throws {
            var notify: Int64?
            lock.lock()
            activeBytes = try MirsaStorageScanIO.add(activeBytes, delta)
            let now = clock()
            let total = try MirsaStorageScanIO.add(completedBytes, activeBytes)
            if now >= lastProgressNs &+ 100_000_000 {
                lastProgressNs = now
                notify = total
            }
            lock.unlock()
            if let notify { onProgress?(notify) }
        }

        func finishActiveItem(category: MirsaStorageCategory) throws {
            lock.lock()
            guard let url = activeURL, let name = activeName else {
                lock.unlock()
                return
            }
            let item = MirsaStorageItem(
                url: url, name: name, detail: activeDetail, size: activeBytes,
                category: category, libraryAppID: activeLibraryAppID, tweakID: activeTweakID
            )
            completedBytes = try MirsaStorageScanIO.add(completedBytes, activeBytes)
            activeURL = nil; activeName = nil; activeDetail = nil
            activeLibraryAppID = nil; activeTweakID = nil; activeBytes = 0
            let notify = completedBytes
            lock.unlock()
            onProgress?(notify)
            do {
                try (MirsaStorageScanIO.budget ?? fallbackRetention).retain(path: item.url.path)
            } catch {
                throw error
            }
            lock.lock()
            completed.append(item)
            lock.unlock()
        }

        func addCompletedItem(_ item: MirsaStorageItem, retainPath: Bool = true) throws {
            lock.lock()
            completedBytes = try MirsaStorageScanIO.add(completedBytes, item.size)
            let notify = completedBytes
            lock.unlock()
            onProgress?(notify)
            if retainPath {
                try (MirsaStorageScanIO.budget ?? fallbackRetention).retain(path: item.url.path)
            }
            lock.lock()
            completed.append(item)
            lock.unlock()
        }

        func setDigest(at index: Int, digest: String) {
            lock.lock()
            if completed.indices.contains(index) {
                completed[index].contentDigest = digest
            }
            lock.unlock()
        }

        func completedItemsSnapshot() -> [MirsaStorageItem] {
            lock.lock()
            defer { lock.unlock() }
            return completed
        }

        func finishSorted(bySizeTiePath: Bool = false) -> [MirsaStorageItem] {
            lock.lock()
            let list = completed
            lock.unlock()
            return list.sorted {
                if $0.size != $1.size { return $0.size > $1.size }
                return bySizeTiePath ? $0.url.path < $1.url.path : $0.name < $1.name
            }
        }

        func snapshot(category: MirsaStorageCategory, isPartial: Bool) -> (bytes: Int64, items: [MirsaStorageItem]) {
            lock.lock()
            var list = completed
            if isPartial, let url = activeURL, let name = activeName, activeBytes >= 0 {
                let item = MirsaStorageItem(
                    url: url, name: name, detail: activeDetail, size: activeBytes,
                    category: category, libraryAppID: activeLibraryAppID, tweakID: activeTweakID,
                    isPartial: true
                )
                list.append(item)
            }
            let total = completedBytes.addingReportingOverflow(activeBytes).partialValue
            lock.unlock()
            return (total, list.sorted { $0.size > $1.size })
        }
    }

    private nonisolated static func scanCategory(_ category: MirsaStorageCategory, libraryApps: [MirsaStorageAppMetadata], tweakItems: [MirsaStorageTweakMetadata], labels: ScanLabels, accumulator: CategoryAccumulator? = nil) throws -> [MirsaStorageItem] {
        try MirsaStorageScanIO.checkpoint()
        let acc = accumulator ?? CategoryAccumulator()
        switch category {
        case .projects: return try scanProjects(libraryApps: libraryApps, labels: labels, accumulator: acc)
        case .signed: return try scanSigned(computeDigests: false, accumulator: acc)
        case .originals: return try scanOriginals(libraryApps: libraryApps, accumulator: acc)
        case .tweaks: return try scanTweaks(tweakItems: tweakItems, labels: labels, accumulator: acc)
        case .cache: return try scanCache(accumulator: acc)
        case .translations: return try scanTranslations(accumulator: acc)
        case .certificates: return try scanCertificates(accumulator: acc)
        }
    }

    // MARK: Per-category enumeration (background thread)

    private nonisolated static func scanProjects(libraryApps: [MirsaStorageAppMetadata], labels: ScanLabels, accumulator: CategoryAccumulator? = nil) throws -> [MirsaStorageItem] {
        let acc = accumulator ?? CategoryAccumulator()
        let library = libraryApps
        // New per-project folders: Documents/Projects/<uuid>/
        try MirsaStorageScanIO.visitEntries(projectsRoot) { folder, isDir, _ in
            guard isDir else { return }
            let app = library.first { $0.id.uuidString == folder.lastPathComponent }
            try MirsaStorageScanIO.checkpoint()
            acc.beginItem(url: folder, name: app?.name ?? folder.lastPathComponent, detail: app?.bundleID, libraryAppID: app?.id)
            _ = try treeSize(folder, excludingNames: translationFileNames, accumulator: acc)
            try acc.finishActiveItem(category: .projects)
        }
        // Legacy flat files: Application Support/MirsaPersonalApps/<uuid>.ipa (+ icon/project json)
        try MirsaStorageScanIO.visitEntries(personalAppsRoot) { file, isDir, bytes in
            guard !isDir, !protectedNames.contains(file.lastPathComponent) else { return }
            let stem = file.deletingPathExtension().lastPathComponent
            let uuid = UUID(uuidString: stem) ?? UUID(uuidString: stem.replacingOccurrences(of: "icon-", with: "").replacingOccurrences(of: "project-", with: ""))
            let app = uuid.flatMap { id in library.first { $0.id == id } }
            let name: String
            if file.pathExtension.lowercased() == "ipa" { name = app?.name ?? file.lastPathComponent }
            else if file.lastPathComponent.hasPrefix("icon-") { name = (app?.name ?? stem) + " • " + labels.icon
            } else if file.lastPathComponent.hasPrefix("project-") { name = (app?.name ?? stem) + " • " + labels.settings
            } else { name = file.lastPathComponent }
            var item = MirsaStorageItem(url: file, name: name, detail: app?.bundleID,
                                      size: bytes, category: .projects,
                                      libraryAppID: file.pathExtension.lowercased() == "ipa" ? app?.id : nil,
                                      tweakID: nil)
            item.scannedModification = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            try MirsaStorageScanIO.checkpoint()
            try acc.addCompletedItem(item)
        }
        // Installed app containers: AirCardApps/Container/Applications/<id>.app + Container/Data/<id>
        let container = airCardRoot.appendingPathComponent("Container", isDirectory: true)
        try MirsaStorageScanIO.visitEntries(container.appendingPathComponent("Applications", isDirectory: true)) { bundle, isDir, _ in
            guard isDir else { return }
            let id = UUID(uuidString: bundle.deletingPathExtension().lastPathComponent)
            let app = id.flatMap { uuid in library.first { $0.id == uuid } }
            try MirsaStorageScanIO.checkpoint()
            acc.beginItem(url: bundle, name: (app?.name ?? bundle.lastPathComponent) + " • " + labels.installedApp, detail: app?.bundleID)
            _ = try treeSize(bundle, excludingNames: translationFileNames, accumulator: acc)
            try acc.finishActiveItem(category: .projects)
        }
        try MirsaStorageScanIO.visitEntries(container.appendingPathComponent("Data", isDirectory: true)) { data, isDir, _ in
            guard isDir else { return }
            let id = UUID(uuidString: data.lastPathComponent)
            let app = id.flatMap { uuid in library.first { $0.id == uuid } }
            try MirsaStorageScanIO.checkpoint()
            acc.beginItem(url: data, name: (app?.name ?? data.lastPathComponent) + " • " + labels.appData, detail: app?.bundleID)
            _ = try treeSize(data, excludingNames: translationFileNames, accumulator: acc)
            try acc.finishActiveItem(category: .projects)
        }
        // Library icons, one item (regenerable).
        let icons = airCardRoot.appendingPathComponent("Icons", isDirectory: true)
        let iconsInfo = try MirsaStorageScanIO.inspectSymlinkFreePath(icons)
        if iconsInfo.exists && iconsInfo.isDirectory {
            try MirsaStorageScanIO.checkpoint()
            acc.beginItem(url: icons, name: labels.appIcons, detail: nil)
            _ = try treeSize(icons, accumulator: acc)
            try acc.finishActiveItem(category: .projects)
        }
        return acc.finishSorted()
    }

    private nonisolated static func scanSigned(computeDigests: Bool = true, accumulator: CategoryAccumulator? = nil) throws -> [MirsaStorageItem] {
        // A row is one actual IPA, not its containing directory. Canonical path
        // identity prevents aliases from inflating selection/count/size.
        let acc = accumulator ?? CategoryAccumulator()
        var seen = Set<String>()
        try MirsaStorageScanIO.visitEntries(signedExportsRoot) { folder, isDir, _ in
            guard isDir, UUID(uuidString: folder.lastPathComponent) != nil else { return }
            try MirsaStorageScanIO.visitEntries(folder) { file, fileIsDir, _ in
                guard !fileIsDir, file.pathExtension.lowercased() == "ipa" else { return }
                try MirsaStorageScanIO.checkpoint()
                let canonical = try validatedSignedIPA(file)
                guard seen.insert(canonical.path).inserted else { return }
                var item = MirsaStorageItem(url: canonical,
                    name: canonical.deletingPathExtension().lastPathComponent,
                    detail: canonical.deletingLastPathComponent().lastPathComponent,
                    size: try fileSize(canonical), category: .signed, libraryAppID: nil, tweakID: nil)
                item.scannedModification = try? canonical.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                try acc.addCompletedItem(item)
            }
        }
        if computeDigests {
            let found = acc.completedItemsSnapshot()
            // Hash only equal-size candidates. Matching names alone never means
            // matching content. Streaming keeps multi-GB IPAs out of memory.
            let counts = Dictionary(grouping: found.indices, by: { found[$0].size })
            for indices in counts.values where indices.count > 1 {
                for index in indices {
                    try MirsaStorageScanIO.checkpoint()
                    let digest = try signedDigest(found[index].url)
                    acc.setDigest(at: index, digest: digest)
                }
            }
        }
        return acc.finishSorted(bySizeTiePath: true)
    }

    private nonisolated static func signedDigest(_ url: URL) throws -> String {
        var hash = SHA256()
        try MirsaStorageScanIO.readChunks(url) { hash.update(data: $0) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private nonisolated static func validatedSignedIPA(_ url: URL, root: URL = signedExportsRoot) throws -> URL {
        let root = root.standardizedFileURL.resolvingSymlinksInPath()
        let folder = url.deletingLastPathComponent()
        let canonical = url.standardizedFileURL.resolvingSymlinksInPath()
        guard url.isFileURL, url.pathExtension.lowercased() == "ipa",
              UUID(uuidString: folder.lastPathComponent) != nil,
              try root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false,
              try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false,
              try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey]).isSymbolicLink == false,
              try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
              canonical.deletingLastPathComponent().deletingLastPathComponent().path == root.path else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: url.path])
        }
        return canonical
    }

    private nonisolated static func scanOriginals(libraryApps: [MirsaStorageAppMetadata], accumulator: CategoryAccumulator? = nil) throws -> [MirsaStorageItem] {
        let acc = accumulator ?? CategoryAccumulator()
        let library = libraryApps
        let dir = airCardRoot.appendingPathComponent("Originals", isDirectory: true)
        try MirsaStorageScanIO.visitEntries(dir) { file, isDir, bytes in
            guard !isDir else { return }
            let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent)
            let app = id.flatMap { uuid in library.first { $0.id == uuid } }
            var item = MirsaStorageItem(url: file, name: app?.name ?? file.lastPathComponent,
                                        detail: app?.bundleID, size: bytes,
                                        category: .originals, libraryAppID: nil, tweakID: nil)
            item.scannedModification = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            try acc.addCompletedItem(item)
        }
        return acc.finishSorted()
    }

    private nonisolated static func scanTweaks(tweakItems: [MirsaStorageTweakMetadata], labels: ScanLabels, accumulator: CategoryAccumulator? = nil) throws -> [MirsaStorageItem] {
        let acc = accumulator ?? CategoryAccumulator()
        let known = tweakItems
        try MirsaStorageScanIO.visitEntries(tweakLibraryRoot) { folder, isDir, _ in
            guard isDir else { return }
            let id = UUID(uuidString: folder.lastPathComponent)
            let tweak = id.flatMap { uuid in known.first { $0.id == uuid } }
            try MirsaStorageScanIO.checkpoint()
            acc.beginItem(url: folder, name: tweak?.name ?? folder.lastPathComponent,
                          detail: tweak.map { "\($0.rootCount) " + labels.files }, tweakID: id)
            _ = try treeSize(folder, accumulator: acc)
            try acc.finishActiveItem(category: .tweaks)
        }
        return acc.finishSorted()
    }

    private nonisolated static func scanCache(accumulator: CategoryAccumulator? = nil) throws -> [MirsaStorageItem] {
        let acc = accumulator ?? CategoryAccumulator()
        try MirsaStorageScanIO.visitEntries(MirsaManagedTmp.root) { dir, isDir, _ in
            guard isDir else { return }
            try MirsaStorageScanIO.checkpoint()
            acc.beginItem(url: dir, name: dir.lastPathComponent, detail: nil)
            _ = try treeSize(dir, accumulator: acc)
            try acc.finishActiveItem(category: .cache)
        }
        try MirsaStorageScanIO.visitEntries(caches) { entry, isDir, bytes in
            guard entry.lastPathComponent.localizedCaseInsensitiveContains("mirsa") else { return }
            try MirsaStorageScanIO.checkpoint()
            if isDir {
                acc.beginItem(url: entry, name: entry.lastPathComponent, detail: nil)
                _ = try treeSize(entry, accumulator: acc)
                try acc.finishActiveItem(category: .cache)
            } else {
                var item = MirsaStorageItem(url: entry, name: entry.lastPathComponent, detail: nil,
                                            size: bytes, category: .cache,
                                            libraryAppID: nil, tweakID: nil)
                item.scannedModification = try? entry.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                try acc.addCompletedItem(item)
            }
        }
        return acc.finishSorted()
    }

    private nonisolated static func scanTranslations(accumulator: CategoryAccumulator? = nil) throws -> [MirsaStorageItem] {
        let acc = accumulator ?? CategoryAccumulator()
        let roots = [signedExportsRoot, airCardRoot.appendingPathComponent("Container", isDirectory: true)]
        for root in roots {
            try MirsaStorageScanIO.walk(root) { file, bytes in
                if translationFileNames.contains(file.lastPathComponent) {
                    try MirsaStorageScanIO.checkpoint()
                    var item = MirsaStorageItem(url: file, name: file.lastPathComponent,
                                                detail: file.deletingLastPathComponent().lastPathComponent,
                                                size: bytes, category: .translations,
                                                libraryAppID: nil, tweakID: nil)
                    item.scannedModification = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                    try acc.addCompletedItem(item)
                }
            }
        }
        return acc.finishSorted()
    }

    private nonisolated static func scanCertificates(accumulator: CategoryAccumulator? = nil) throws -> [MirsaStorageItem] {
        let acc = accumulator ?? CategoryAccumulator()
        let exts: Set<String> = ["p12", "mobileprovision", "cer", "crt"]
        for root in [documents, appSupport] {
            try MirsaStorageScanIO.visitEntries(root) { file, isDir, bytes in
                guard !isDir, exts.contains(file.pathExtension.lowercased()) else { return }
                try MirsaStorageScanIO.checkpoint()
                var item = MirsaStorageItem(url: file, name: file.lastPathComponent, detail: nil,
                                            size: bytes, category: .certificates,
                                            libraryAppID: nil, tweakID: nil)
                item.scannedModification = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                try acc.addCompletedItem(item)
            }
        }
        return acc.finishSorted()
    }

    // MARK: Filesystem helpers (background thread, symlink-safe)

    private nonisolated static func fileSize(_ url: URL) throws -> Int64 {
        try MirsaStorageScanIO.checkpoint()
        return Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
    }

    private nonisolated static func treeSize(_ url: URL, excludingNames: Set<String> = [], accumulator: CategoryAccumulator? = nil) throws -> Int64 {
        var total: Int64 = 0
        try MirsaStorageScanIO.walk(url) { file, bytes in
            if !excludingNames.contains(file.lastPathComponent) {
                total = try MirsaStorageScanIO.add(total, bytes)
                try accumulator?.addActiveBytes(bytes)
            }
        }
        return total
    }

    // MARK: In-use guard (rule 6)

    private nonisolated static func containerIDIfAny(for url: URL, under airCardRoot: URL = airCardRoot) -> String? {
        let canonical = url.standardizedFileURL.resolvingSymlinksInPath()
        let parent = canonical.deletingLastPathComponent()
        let appsParent = airCardRoot.appendingPathComponent("Container/Applications", isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
        let dataParent = airCardRoot.appendingPathComponent("Container/Data", isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
        if parent.path == appsParent.path, canonical.pathExtension.lowercased() == "app" {
            return canonical.deletingPathExtension().lastPathComponent
        }
        if parent.path == dataParent.path {
            return canonical.lastPathComponent
        }
        return nil
    }

    private nonisolated static func isContainerActive(_ id: String, under airCardRoot: URL = airCardRoot) -> Bool {
        guard !id.isEmpty else { return false }
        let appPath = airCardRoot
            .appendingPathComponent("Container/Applications/\(id).app", isDirectory: true)
            .standardizedFileURL.resolvingSymlinksInPath().path
        if let requested = UserDefaults.standard.string(forKey: "aircard.guest.bundlePath"),
           URL(fileURLWithPath: requested).standardizedFileURL.resolvingSymlinksInPath().path == appPath {
            return true
        }
        #if canImport(MachO)
        for index in 0..<_dyld_image_count() {
            guard let name = _dyld_get_image_name(index) else { continue }
            let path = URL(fileURLWithPath: String(cString: name)).standardizedFileURL.resolvingSymlinksInPath().path
            if path.hasPrefix(appPath + "/") { return true }
        }
        #endif
        return false
    }

    /// True when signing or a loaded guest container is actively using this item.
    func isInUse(_ item: MirsaStorageItem) -> Bool {
        if MirsaManagedTmp.isActive(item.url.path) { return true }
        if item.category == .projects, let containerID = Self.containerIDIfAny(for: item.url),
           Self.isContainerActive(containerID) {
            return true
        }
        let queue = SigningQueue.shared
        guard queue.running else { return false }
        if item.category == .certificates { return true }
        for qi in queue.items where qi.state == .waiting || qi.state == .signing {
            if qi.ipa == item.url || qi.ipa.path.hasPrefix(item.url.path + "/") ||
               item.url.path.hasPrefix(qi.ipa.path + "/") { return true }
            // Patch #77 (build fix): PersonalProjectOptions has no tweakIDs —
            // the selected components are stable "uuid:path" ids, so a tweak
            // is in use when any of them belongs to this tweak's UUID.
            if item.category == .tweaks, let id = item.tweakID,
               qi.options.selectedComponentIDs.contains(where: { $0 == id.uuidString || $0.hasPrefix(id.uuidString + ":") }) { return true }
        }
        return false
    }

    var signingRunning: Bool { SigningQueue.shared.running }

    func selectableItems(in category: MirsaStorageCategory) -> [MirsaStorageItem] {
        guard category.allowsDeletion else { return [] }
        return (items[category] ?? []).filter { $0.category.allowsDeletion && !isInUse($0) }
    }

    func selectAll(in category: MirsaStorageCategory) {
        guard category.allowsDeletion, !scanning, !deleting else { return }
        for item in selectableItems(in: category) {
            selection.insert(item.url)
        }
    }

    func deselectAll(in category: MirsaStorageCategory) {
        for item in items[category] ?? [] {
            selection.remove(item.url)
        }
    }

    static func confirmationSummary(for items: [MirsaStorageItem]) -> String {
        let totalBytes = items.reduce(Int64(0)) { $0.addingReportingOverflow($1.size).partialValue }
        let hasPartial = items.contains(where: \.isPartial)
        let totalText = (hasPartial ? "≥ " : "") + format(totalBytes)
        let previewLimit = 12
        var lines = items.prefix(previewLimit).map { item in
            let sizeText = (item.isPartial ? "≥ " : "") + format(item.size)
            return "• \(item.name) (\(sizeText))"
        }
        if items.count > previewLimit {
            let remaining = items.count - previewLimit
            lines.append(tr("+ \(remaining) more items", "+ \(remaining) عناصر إضافية"))
        }
        let header = tr(
            "Delete \(items.count) selected items (Total: \(totalText))?",
            "حذف \(items.count) عناصر محددة (الإجمالي: \(totalText))؟"
        )
        let warning: String
        let cats = Set(items.map(\.category))
        if cats == [.signed] {
            warning = tr(
                "Selected signed IPA files will be permanently deleted.",
                "سيتم حذف ملفات الـ IPA الموقّعة المحددة نهائياً."
            )
        } else {
            warning = tr(
                "Selected files and folders will be permanently deleted. Active items in use remain locked.",
                "سيتم حذف الملفات والمجلدات المحددة نهائياً. العناصر قيد التشغيل أو الاستخدام تبقى مقفلة."
            )
        }
        return ([header, warning] + lines).joined(separator: "\n")
    }

    // MARK: Delete

    enum DeletableTarget {
        case signedIPA(URL)
        case projectFolder(URL, UUID)
        case legacyProjectFile(URL, UUID?)
        case installedApp(URL, String)
        case appData(URL, String)
        case appIcons(URL)
        case originalFile(URL)
        case tweakFolder(URL, UUID?)
        case cacheEntry(URL, isDirectory: Bool)
        case translationFile(URL)
        case certificateFile(URL)

        var url: URL {
            switch self {
            case .signedIPA(let u), .projectFolder(let u, _), .legacyProjectFile(let u, _),
                 .installedApp(let u, _), .appData(let u, _), .appIcons(let u),
                 .originalFile(let u), .tweakFolder(let u, _), .cacheEntry(let u, _),
                 .translationFile(let u), .certificateFile(let u):
                return u
            }
        }

        var isRegularFile: Bool {
            switch self {
            case .signedIPA, .legacyProjectFile, .originalFile, .translationFile, .certificateFile:
                return true
            case .cacheEntry(_, let isDirectory):
                return !isDirectory
            case .projectFolder, .installedApp, .appData, .appIcons, .tweakFolder:
                return false
            }
        }
    }

    nonisolated static func validatedDeletableTarget(
        item: MirsaStorageItem,
        signedExportsRoot: URL = signedExportsRoot,
        projectsRoot: URL = projectsRoot,
        personalAppsRoot: URL = personalAppsRoot,
        airCardRoot: URL = airCardRoot,
        tweakLibraryRoot: URL = tweakLibraryRoot,
        managedTmpRoot: URL = MirsaManagedTmp.root,
        cachesRoot: URL = caches,
        documentsRoot: URL = documents,
        appSupportRoot: URL = appSupport
    ) throws -> DeletableTarget {
        switch item.category {
        case .signed:
            return .signedIPA(try validatedSignedIPA(item.url, root: signedExportsRoot))
        case .projects:
            let info = try MirsaStorageScanIO.inspectSymlinkFreePath(item.url)
            guard info.exists else {
                throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: item.url.path])
            }
            let canonical = item.url.standardizedFileURL.resolvingSymlinksInPath()
            let parent = canonical.deletingLastPathComponent()

            let projectsCanonical = projectsRoot.standardizedFileURL.resolvingSymlinksInPath()
            if parent.path == projectsCanonical.path, info.isDirectory,
               let id = UUID(uuidString: canonical.lastPathComponent) {
                return .projectFolder(canonical, id)
            }

            let personalCanonical = personalAppsRoot.standardizedFileURL.resolvingSymlinksInPath()
            if parent.path == personalCanonical.path, info.isRegularFile,
               !protectedNames.contains(canonical.lastPathComponent) {
                let stem = canonical.deletingPathExtension().lastPathComponent
                let uuid = UUID(uuidString: stem) ?? UUID(uuidString: stem
                    .replacingOccurrences(of: "icon-", with: "")
                    .replacingOccurrences(of: "project-", with: ""))
                let projectID = canonical.pathExtension.lowercased() == "ipa" ? uuid : nil
                return .legacyProjectFile(canonical, projectID)
            }

            let container = airCardRoot.appendingPathComponent("Container", isDirectory: true)
            let appsCanonical = container.appendingPathComponent("Applications", isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
            if parent.path == appsCanonical.path, info.isDirectory,
               canonical.pathExtension.lowercased() == "app" {
                let id = canonical.deletingPathExtension().lastPathComponent
                if !id.isEmpty { return .installedApp(canonical, id) }
            }

            let dataCanonical = container.appendingPathComponent("Data", isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
            if parent.path == dataCanonical.path, info.isDirectory,
               !canonical.lastPathComponent.isEmpty {
                return .appData(canonical, canonical.lastPathComponent)
            }

            let iconsCanonical = airCardRoot.appendingPathComponent("Icons", isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
            if canonical.path == iconsCanonical.path, info.isDirectory {
                return .appIcons(canonical)
            }

            throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: item.url.path])
        case .originals:
            let info = try MirsaStorageScanIO.inspectSymlinkFreePath(item.url)
            guard info.exists, info.isRegularFile else {
                throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: item.url.path])
            }
            let canonical = item.url.standardizedFileURL.resolvingSymlinksInPath()
            let originalsCanonical = airCardRoot.appendingPathComponent("Originals", isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
            guard canonical.deletingLastPathComponent().path == originalsCanonical.path else {
                throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: item.url.path])
            }
            return .originalFile(canonical)
        case .tweaks:
            let info = try MirsaStorageScanIO.inspectSymlinkFreePath(item.url)
            guard info.exists, info.isDirectory else {
                throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: item.url.path])
            }
            let canonical = item.url.standardizedFileURL.resolvingSymlinksInPath()
            let tweaksCanonical = tweakLibraryRoot.standardizedFileURL.resolvingSymlinksInPath()
            guard canonical.deletingLastPathComponent().path == tweaksCanonical.path else {
                throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: item.url.path])
            }
            return .tweakFolder(canonical, UUID(uuidString: canonical.lastPathComponent))
        case .cache:
            let info = try MirsaStorageScanIO.inspectSymlinkFreePath(item.url)
            guard info.exists, info.isDirectory || info.isRegularFile else {
                throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: item.url.path])
            }
            let canonical = item.url.standardizedFileURL.resolvingSymlinksInPath()
            let parent = canonical.deletingLastPathComponent()
            let managedCanonical = managedTmpRoot.standardizedFileURL.resolvingSymlinksInPath()
            let cachesCanonical = cachesRoot.standardizedFileURL.resolvingSymlinksInPath()
            if parent.path == managedCanonical.path, info.isDirectory {
                return .cacheEntry(canonical, isDirectory: true)
            }
            if parent.path == cachesCanonical.path,
               canonical.lastPathComponent.localizedCaseInsensitiveContains("mirsa") {
                return .cacheEntry(canonical, isDirectory: info.isDirectory)
            }
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: item.url.path])
        case .translations:
            let info = try MirsaStorageScanIO.inspectSymlinkFreePath(item.url)
            guard info.exists, info.isRegularFile else {
                throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: item.url.path])
            }
            let canonical = item.url.standardizedFileURL.resolvingSymlinksInPath()
            let signedCanonical = signedExportsRoot.standardizedFileURL.resolvingSymlinksInPath().path
            let containerCanonical = airCardRoot.appendingPathComponent("Container", isDirectory: true).standardizedFileURL.resolvingSymlinksInPath().path
            guard translationFileNames.contains(canonical.lastPathComponent),
                  canonical.path.hasPrefix(signedCanonical + "/") || canonical.path.hasPrefix(containerCanonical + "/") else {
                throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: item.url.path])
            }
            return .translationFile(canonical)
        case .certificates:
            let info = try MirsaStorageScanIO.inspectSymlinkFreePath(item.url)
            guard info.exists, info.isRegularFile else {
                throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: item.url.path])
            }
            let canonical = item.url.standardizedFileURL.resolvingSymlinksInPath()
            let docsCanonical = documentsRoot.standardizedFileURL.resolvingSymlinksInPath()
            let supportCanonical = appSupportRoot.standardizedFileURL.resolvingSymlinksInPath()
            let certExts: Set<String> = ["p12", "mobileprovision", "cer", "crt"]
            guard certExts.contains(canonical.pathExtension.lowercased()),
                  canonical.deletingLastPathComponent().path == docsCanonical.path ||
                  canonical.deletingLastPathComponent().path == supportCanonical.path else {
                throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: item.url.path])
            }
            return .certificateFile(canonical)
        }
    }

    /// Resolve ownership from the validated filesystem target, never a row's
    /// optional libraryAppID (legacy icons and drafts intentionally have none).
    nonisolated static func projectDeletionOwners(
        _ target: DeletableTarget, defaults: UserDefaults = .standard
    ) throws -> Set<UUID> {
        switch target {
        case .projectFolder(_, let id): return [id]
        case .legacyProjectFile(let file, _):
            let name = file.lastPathComponent
            let raw: String
            if name.hasPrefix("icon-"), name.hasSuffix(".png") {
                raw = String(name.dropFirst(5).dropLast(4))
            } else if name.hasPrefix("project-"), name.hasSuffix(".json") {
                raw = String(name.dropFirst(8).dropLast(5))
            } else if name.hasSuffix(".ipa.mirsa-original.sha256") {
                raw = String(name.dropLast(".ipa.mirsa-original.sha256".count))
            } else if name.hasSuffix(".ipa") {
                raw = String(name.dropLast(4))
            } else {
                // Unknown flat files cannot be proven unrelated to a project.
                throw PersonalProjectMutationFence.AccessError.unavailable
            }
            guard let id = UUID(uuidString: raw) else {
                throw PersonalProjectMutationFence.AccessError.unavailable
            }
            return [id]
        case .signedIPA(let file):
            let relative = file.deletingLastPathComponent().lastPathComponent + "/" + file.lastPathComponent
            let prefix = "mirsa.project.signed."
            var owners = Set<UUID>()
            for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(prefix) {
                guard defaults.string(forKey: key) == relative else { continue }
                guard let id = UUID(uuidString: String(key.dropFirst(prefix.count))) else {
                    throw PersonalProjectMutationFence.AccessError.unavailable
                }
                owners.insert(id)
            }
            return owners
        case .installedApp, .appData, .appIcons, .originalFile, .tweakFolder,
             .cacheEntry, .translationFile, .certificateFile:
            // Separate installed-app stores and regenerable caches, not the
            // native project workspace or its per-project UserDefaults pointers.
            return []
        }
    }

    nonisolated static func beginProjectDeletion(
        _ target: DeletableTarget, defaults: UserDefaults = .standard,
        fence: PersonalProjectMutationFence = .shared
    ) throws -> [UUID: PersonalProjectMutationFence.Lease] {
        var leases: [UUID: PersonalProjectMutationFence.Lease] = [:]
        do {
            for id in try projectDeletionOwners(target, defaults: defaults).sorted(by: { $0.uuidString < $1.uuidString }) {
                leases[id] = try fence.begin(fence.ticket(for: id), exclusive: true)
            }
            return leases
        } catch {
            for lease in leases.values { fence.end(lease) }
            throw error
        }
    }

    private nonisolated static func pruneDeletedJSONRecords(at file: URL, matches: ([String: Any]) -> Bool) throws {
        let info = try MirsaStorageScanIO.inspectSymlinkFreePath(file)
        guard info.exists else { return }
        guard info.isRegularFile,
              let rows = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [[String: Any]] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let kept = rows.filter { !matches($0) }
        guard kept.count != rows.count else { return }
        try JSONSerialization.data(withJSONObject: kept).write(to: file, options: [.atomic])
    }

    private nonisolated static func pruneDeletedProjectsAndContainers(
        projectUUIDs: Set<UUID>,
        containerAppIDs: Set<String>,
        tweakUUIDs: Set<UUID>,
        projectLeases: [UUID: PersonalProjectMutationFence.Lease] = [:],
        fence: PersonalProjectMutationFence = .shared,
        projectsRoot: URL = projectsRoot,
        personalAppsRoot: URL = personalAppsRoot,
        airCardRoot: URL = airCardRoot,
        tweakLibraryRoot: URL = tweakLibraryRoot
    ) throws -> Set<UUID> {
        // Validate every requested project before any companion/index mutation.
        for id in projectUUIDs {
            guard let lease = projectLeases[id] else { throw PersonalProjectMutationFence.AccessError.unavailable }
            try fence.validateExclusive(lease, for: id)
        }
        let fm = FileManager.default
        let goneProjectIDs = Set(projectUUIDs.filter { id in
            let folder = projectsRoot.appendingPathComponent(id.uuidString, isDirectory: true)
            let legacyIPA = personalAppsRoot.appendingPathComponent("\(id.uuidString).ipa")
            return !fm.fileExists(atPath: folder.path) && !fm.fileExists(atPath: legacyIPA.path)
        })
        if !goneProjectIDs.isEmpty {
            let goneStrings = Set(goneProjectIDs.map(\.uuidString))
            for id in goneProjectIDs {
                for companion in [
                    "\(id.uuidString).ipa.mirsa-original.sha256",
                    "icon-\(id.uuidString).png",
                    "project-\(id.uuidString).json"
                ] {
                    let file = personalAppsRoot.appendingPathComponent(companion)
                    let info = try MirsaStorageScanIO.inspectSymlinkFreePath(file)
                    if info.exists {
                        guard info.isRegularFile else { throw CocoaError(.fileWriteNoPermission) }
                        try fm.removeItem(at: file)
                    }
                }
            }
            try pruneDeletedJSONRecords(at: personalAppsRoot.appendingPathComponent("library.json")) { row in
                guard let raw = row["id"] as? String else { return false }
                return goneStrings.contains(raw.uppercased()) || goneStrings.contains(raw)
            }
        }
        if !containerAppIDs.isEmpty {
            try pruneDeletedJSONRecords(at: airCardRoot.appendingPathComponent("apps.json")) { row in
                guard let id = row["id"] as? String,
                      (row["location"] as? String) == "container" else { return false }
                return containerAppIDs.contains(id)
            }
        }
        if !tweakUUIDs.isEmpty {
            let goneTweaks = Set(tweakUUIDs.map(\.uuidString))
            try pruneDeletedJSONRecords(at: tweakLibraryRoot.appendingPathComponent("index.json")) { row in
                guard let raw = row["id"] as? String else { return false }
                return goneTweaks.contains(raw.uppercased()) || goneTweaks.contains(raw)
            }
        }
        return goneProjectIDs
    }

    /// Removes only explicitly confirmed items after validating roots and in-use guards.
    func deleteSelected(_ confirmed: [MirsaStorageItem]) async {
        guard !deleting, !scanning else { return }
        deleting = true
        var deleted = 0
        var freed: Int64 = 0
        var hadPartialSize = false
        let availableBefore = try? Self.signedExportsRoot.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
        var errors: [String] = []
        var seen = Set<URL>()
        var deletedProjectIDs = Set<UUID>()
        var deletedContainerAppIDs = Set<String>()
        var deletedTweakIDs = Set<UUID>()
        for item in confirmed where seen.insert(item.url).inserted {
            do {
                guard !isInUse(item) else {
                    throw NSError(domain: "MirsaStorage", code: 55, userInfo: [NSLocalizedDescriptionKey:
                        tr("Item is in use by an active operation.", "العنصر قيد الاستخدام بعملية جارية.")])
                }
                let ownership = PortableBackup43Ownership.shared
                let lease = try ownership.beginMutation()
                defer { ownership.endMutation(lease) }
                let target = try Self.validatedDeletableTarget(item: item)
                let fence = PersonalProjectMutationFence.shared
                let projectLeases: [UUID: PersonalProjectMutationFence.Lease]
                if case .tweakFolder(_, let id) = target {
                    guard let id else { throw PersonalProjectMutationFence.AccessError.unavailable }
                    // Shared sources use the same authoritative draft graph as
                    // library deletion, not scan metadata or signing-only checks.
                    let index = Self.tweakLibraryRoot.appendingPathComponent("index.json")
                    let info = try MirsaStorageScanIO.inspectSymlinkFreePath(index)
                    guard info.exists, info.isRegularFile else { throw CocoaError(.fileReadCorruptFile) }
                    let records = try JSONDecoder().decode([IPATweak].self, from: Data(contentsOf: index))
                    guard Set(records.map(\.id)).count == records.count else { throw CocoaError(.fileReadCorruptFile) }
                    projectLeases = try PersonalAppsLibrary.shared.beginReferencedTweakDeletion([id])
                } else {
                    projectLeases = try Self.beginProjectDeletion(target)
                }
                defer { for lease in projectLeases.values { fence.end(lease) } }
                let bytesRemoved: Int64
                if target.isRegularFile {
                    // Re-read immediately before unlink, don't claim stale scan sizes.
                    let current = try target.url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                    let bytes = Int64(current.fileSize ?? 0)
                    guard bytes == item.size,
                          (item.scannedModification == nil || current.contentModificationDate == item.scannedModification) else {
                        throw NSError(domain: "MirsaStorage", code: 56, userInfo: [NSLocalizedDescriptionKey:
                            tr("File changed since confirmation. Refresh and select it again.", "الملف تغيّر بعد المعاينة. حدّث القائمة وحدده من جديد.")])
                    }
                    bytesRemoved = bytes
                } else {
                    bytesRemoved = item.size
                    if item.isPartial { hadPartialSize = true }
                }
                if case .tweakFolder = target {
                    for projectLease in projectLeases.values { try fence.invalidateQueued(projectLease) }
                }
                try FileManager.default.removeItem(at: target.url)
                guard !FileManager.default.fileExists(atPath: target.url.path) else {
                    throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: target.url.path])
                }
                switch target {
                case .signedIPA(let file):
                    clearSignedPointer(forIPA: file)
                case .projectFolder(_, let uuid):
                    UserDefaults.standard.removeObject(forKey: "mirsa.project.signed." + uuid.uuidString)
                    deletedProjectIDs.insert(uuid)
                case .legacyProjectFile(_, let uuid):
                    if let uuid {
                        UserDefaults.standard.removeObject(forKey: "mirsa.project.signed." + uuid.uuidString)
                        deletedProjectIDs.insert(uuid)
                    }
                case .installedApp(_, let id):
                    deletedContainerAppIDs.insert(id)
                case .tweakFolder(_, let uuid):
                    do {
                        _ = try Self.pruneDeletedProjectsAndContainers(
                            projectUUIDs: [], containerAppIDs: [], tweakUUIDs: Set(uuid.map { [$0] } ?? []))
                        if let uuid { deletedTweakIDs.insert(uuid) }
                    } catch {
                        fence.invalidateSnapshot()
                        throw error
                    }
                case .appData, .appIcons, .originalFile, .cacheEntry, .translationFile, .certificateFile:
                    break
                }
                if !projectLeases.isEmpty {
                    do {
                        // Keep the exclusive leases through companion and index
                        // pruning, not merely through removal of the visible row.
                        let projectIDs: Set<UUID>
                        switch target {
                        case .projectFolder(_, let id): projectIDs = [id]
                        case .legacyProjectFile(_, let id): projectIDs = Set(id.map { [$0] } ?? [])
                        default: projectIDs = []
                        }
                        let gone = try Self.pruneDeletedProjectsAndContainers(
                            projectUUIDs: projectIDs, containerAppIDs: [], tweakUUIDs: [],
                            projectLeases: projectLeases)
                        for (id, projectLease) in projectLeases {
                            if gone.contains(id) { try fence.didDelete(projectLease) }
                            else { try fence.invalidateQueued(projectLease) }
                        }
                    } catch {
                        // A successful unlink followed by failed pruning must
                        // not reopen a stale index to queued/background writers.
                        fence.invalidateSnapshot()
                        throw error
                    }
                }
                freed = freed.addingReportingOverflow(bytesRemoved).partialValue
                deleted += 1
                selection.remove(item.url)
                if var list = items[item.category] {
                    list.removeAll { $0.url == item.url }
                    items[item.category] = list
                    sizes[item.category] = list.reduce(0) { $0.addingReportingOverflow($1.size).partialValue }
                    total = sizes.values.reduce(0) { $0.addingReportingOverflow($1).partialValue }
                }
            } catch {
                let e = error as NSError
                errors.append("\(item.name) [\(item.url.deletingLastPathComponent().lastPathComponent)]: \(e.localizedDescription) (\(e.domain) \(e.code))")
            }
        }
        if !deletedProjectIDs.isEmpty || !deletedContainerAppIDs.isEmpty || !deletedTweakIDs.isEmpty {
            if let lease = try? PortableBackup43Ownership.shared.beginMutation() {
                defer { PortableBackup43Ownership.shared.endMutation(lease) }
                do {
                    _ = try Self.pruneDeletedProjectsAndContainers(
                        projectUUIDs: [], containerAppIDs: deletedContainerAppIDs,
                        tweakUUIDs: deletedTweakIDs)
                } catch {
                    errors.append(error.localizedDescription)
                }
            }
            if !deletedProjectIDs.isEmpty {
                NotificationCenter.default.post(name: Notification.Name("MirsaStorageDeletedProjects"), object: nil)
            }
            if !deletedContainerAppIDs.isEmpty {
                NotificationCenter.default.post(name: Notification.Name("MirsaStorageDeletedContainers"), object: nil)
            }
            if !deletedTweakIDs.isEmpty {
                NotificationCenter.default.post(name: Notification.Name("MirsaStorageDeletedTweaks"), object: nil)
            }
        }
        deleting = false
        // Await the refreshed inventory before publishing the result. Failures
        // remain selected and visible rather than masquerading as a success.
        scan(preservingResult: true)
        await scanTask?.value
        let sizeText = (hadPartialSize ? "≥ " : "") + Self.format(freed)
        var result = tr("Deleted \(deleted) items. Removed bytes: \(sizeText).", "انحذف \(deleted) عنصر. الحجم المحذوف: \(sizeText).")
        if let before = availableBefore,
           let after = try? Self.signedExportsRoot.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity {
            let measured = Self.format(Int64(max(0, after - before)))
            result += "\n" + tr("Measured device free-space increase: \(measured).", "زيادة المساحة الحرة المقاسة بالجهاز: \(measured).")
        } else {
            result += "\n" + tr("Device free-space change could not be measured.", "تعذّر قياس تغيير المساحة الحرة بالجهاز.")
        }
        if !errors.isEmpty { result += "\n" + errors.joined(separator: "\n") }
        lastResult = result
    }

    /// Clear only a pointer to the successfully removed IPA, never another
    /// selected/unselected file in the same folder. No project files are edited.
    private func clearSignedPointer(forIPA file: URL) {
        let relative = file.deletingLastPathComponent().lastPathComponent + "/" + file.lastPathComponent
        for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasPrefix("mirsa.project.signed.") {
            if UserDefaults.standard.string(forKey: key) == relative {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
    }

}

// MARK: - Views

private struct MirsaStorageCleanBar: View {
    @ObservedObject var engine: MirsaStorageEngine
    @Binding var showConfirmDelete: Bool
    @Binding var confirmedItems: [MirsaStorageItem]

    var body: some View {
        let selectedItems = engine.allItems.filter { engine.selection.contains($0.url) }
        let selectedHasPartial = selectedItems.contains(where: \.isPartial)
        let sizeText = (selectedHasPartial ? "≥ " : "") + MirsaStorageEngine.format(engine.selectedSize)
        Button {
            confirmedItems = selectedItems
            showConfirmDelete = true
        } label: {
            Text(tr("Clean selected", "تنظيف المحدد", ckb: "پاککردنەوەی هەڵبژێردراوەکان", kmr: "Hilbijartî paqij bike") + " • " + sizeText)
                .font(.headline)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(engine.selection.isEmpty ? Color.gray : MirsaPalette.accent, in: RoundedRectangle(cornerRadius: 14))
        }
        .disabled(engine.selection.isEmpty || engine.scanning || engine.deleting)
        .padding(.horizontal)
        .padding(.bottom, 8)
        .background(Color(uiColor: .systemBackground))
    }
}

private struct MirsaStorageDeleteConfirmModifier: ViewModifier {
    @ObservedObject var engine: MirsaStorageEngine
    @Binding var showConfirmDelete: Bool
    @Binding var confirmedItems: [MirsaStorageItem]

    func body(content: Content) -> some View {
        content.alert(
            tr("Delete selected items?", "تمسح العناصر المحددة؟", ckb: "ئایتمە هەڵبژێردراوەکان بسڕیتەوە؟", kmr: "Hêmanên hilbijartî jê bibî?"),
            isPresented: $showConfirmDelete
        ) {
            Button(tr("Delete", "حذف", ckb: "سڕینەوە", kmr: "Jê bibe"), role: .destructive) {
                let confirmed = confirmedItems
                Task { await engine.deleteSelected(confirmed) }
            }
            Button(tr("Cancel", "إلغاء", ckb: "هەڵپەساردن", kmr: "Betal bike"), role: .cancel) {}
        } message: {
            Text(MirsaStorageEngine.confirmationSummary(for: confirmedItems))
        }
    }
}

/// Pushed from a settings NavigationStack — no NavigationStack of its own
/// (nesting a second stack would duplicate the bar and back button).
struct MirsaStorageView: View {
    @ObservedObject private var engine = MirsaStorageEngine.shared
    @State private var showConfirmDelete = false
    @State private var confirmedItems: [MirsaStorageItem] = []

    private var sortedCategories: [MirsaStorageCategory] {
        MirsaStorageCategory.allCases
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                totalCard
                ForEach(sortedCategories) { category in
                    categoryRow(category)
                }
                if engine.scanning {
                    HStack {
                        ProgressView()
                        Text(tr("Calculating sizes…", "عم يحسب الأحجام…", ckb: "خەریکی ژماردنە…", kmr: "Dijmêre…"))
                            .font(.footnote).foregroundStyle(MirsaPalette.textSecondary)
                    }
                }
                if let result = engine.lastResult {
                    Text(result).font(.footnote).foregroundStyle(MirsaPalette.textSecondary)
                        .multilineTextAlignment(.center)
                }
            }
            .padding()
        }
        .navigationTitle(tr("Storage", "التخزين", ckb: "هەڵگرتن", kmr: "Embar"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    engine.scan()
                } label: {
                    Label(tr("Refresh", "تحديث", ckb: "نوێکردنەوە", kmr: "Nû bike"), systemImage: "arrow.clockwise")
                }
                .disabled(engine.scanning || engine.deleting)
            }
        }
        .safeAreaInset(edge: .bottom) {
            MirsaStorageCleanBar(engine: engine, showConfirmDelete: $showConfirmDelete, confirmedItems: $confirmedItems)
        }
        .onAppear {
            if !engine.scanAttempted { engine.scan() }
        }
        .modifier(MirsaStorageDeleteConfirmModifier(engine: engine, showConfirmDelete: $showConfirmDelete, confirmedItems: $confirmedItems))
    }

    private var totalCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(tr("Total size", "الحجم الكلي", ckb: "قەبارەی گشتی", kmr: "Mezinahiya giştî"))
                .font(.footnote).foregroundStyle(MirsaPalette.textSecondary)
            Text(engine.totalText)
                .font(.system(size: 34, weight: .bold, design: .rounded))
                .monospacedDigit()
            if engine.allCategoriesComplete && engine.total > 0 {
                GeometryReader { geo in
                    HStack(spacing: 2) {
                        ForEach(sortedCategories) { category in
                            let size = engine.sizes[category] ?? 0
                            if size > 0 {
                                category.color
                                    .frame(width: max(2, geo.size.width * CGFloat(size) / CGFloat(engine.total)))
                            }
                        }
                    }
                }
                .frame(height: 10)
                .clipShape(Capsule())
            } else if !engine.scanning && engine.scanAttempted && !engine.allCategoriesComplete {
                Label(tr("Lower-bound total — at least one category reached scan limits or could not be read.", "الإجمالي حدّ أدنى — فئة واحدة على الأقل وصلت لحد الفحص أو تعذرت قراءتها."), systemImage: "exclamationmark.circle")
                    .font(.footnote).foregroundStyle(MirsaPalette.textSecondary)
            }
            if engine.signingRunning {
                Label(tr("Signing in progress — wait for it to finish before deleting projects, originals or tweaks.", "في توقيع شغال — استنى يخلص قبل ما تمسح مشاريع أو ملفات أصلية أو تويكات.", ckb: "واژووکردن بەردەوامە — چاوەڕێ بکە تەواو ببێت پێش سڕینەوەی پڕۆژەکان یان فایلە ئەسڵییەکان یان تویکەکان.", kmr: "Îmzekirin didome — li bendê be heta biqede berî ku tu proje, orîjînal an tweak jê bibî."), systemImage: "exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(.orange)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .mirsaStorageCard(tint: MirsaPalette.accent)
    }

    private func categoryRow(_ category: MirsaStorageCategory) -> some View {
        let state = engine.categoryStates[category] ?? .pending
        return NavigationLink {
            MirsaStorageCategoryView(category: category)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: category.icon)
                    .font(.title3)
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(category.color, in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(category.name).font(.headline)
                        Spacer()
                        Text(engine.categorySizeText(for: category))
                            .font(.subheadline.weight(.semibold)).monospacedDigit()
                    }
                    HStack {
                        Text(category.description)
                            .font(.footnote).foregroundStyle(MirsaPalette.textSecondary)
                            .lineLimit(2)
                        Spacer()
                        if engine.allCategoriesComplete && engine.total > 0 {
                            Text("\(Int((Double(engine.sizes[category] ?? 0) / Double(engine.total)) * 100))%")
                                .font(.footnote).foregroundStyle(MirsaPalette.textSecondary).monospacedDigit()
                        }
                    }
                    if let reason = state.reasonText {
                        Text(tr("Partial", "جزئي") + ": " + reason)
                            .font(.caption).foregroundStyle(.orange)
                            .lineLimit(2)
                    } else if state == .cancelled && engine.sizes[category] == nil {
                        Text(tr("Cancelled before measuring", "تم الإلغاء قبل القياس"))
                            .font(.caption).foregroundStyle(MirsaPalette.textSecondary)
                    }
                    HStack {
                        Text(category.badge.label)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(category.badge.color)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(category.badge.color.opacity(0.15), in: Capsule())
                        let selectedCount = (engine.items[category] ?? []).filter { engine.selection.contains($0.url) }.count
                        if selectedCount > 0 {
                            Text(tr5("\(selectedCount) selected", "\(selectedCount) محدد", de: "\(selectedCount) ausgewählt", ckb: "\(selectedCount) هەڵبژێردراو", kmr: "\(selectedCount) hilbijartî"))
                                .font(.caption).foregroundStyle(MirsaPalette.accentSoft)
                        }
                        Spacer()
                        Image(systemName: "chevron.forward")
                            .font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                }
            }
            .padding()
            .mirsaStorageCard()
        }
        .buttonStyle(.plain)
    }
}

private struct MirsaStorageCategoryView: View {
    let category: MirsaStorageCategory
    @ObservedObject private var engine = MirsaStorageEngine.shared
    @State private var showConfirmDelete = false
    @State private var confirmedItems: [MirsaStorageItem] = []

    private var categoryItems: [MirsaStorageItem] { engine.items[category] ?? [] }
    private var categoryState: MirsaStorageCategoryState { engine.categoryStates[category] ?? .pending }

    var body: some View {
        List {
            if let reason = categoryState.reasonText {
                Section {
                    Label(tr("Partial inventory (\(reason)). Listed items below can still be selected and deleted.", "القائمة غير مكتملة (\(reason)). العناصر الظاهرة بالأسفل قابلة للتحديد والحذف."), systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(.orange)
                }
            } else if categoryState == .cancelled {
                Section {
                    Label(tr("Scan cancelled. Listed items below can still be selected and deleted.", "تم إلغاء الفحص. العناصر الظاهرة بالأسفل قابلة للتحديد والحذف."), systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(MirsaPalette.textSecondary)
                }
            }
            if categoryItems.isEmpty {
                Text(tr("No files", "ما في ملفات", ckb: "هیچ فایلێک نییە", kmr: "Pel tune ne"))
                    .foregroundStyle(MirsaPalette.textSecondary)
            }
            ForEach(displayGroups, id: \.key) { group in
                if group.items.count > 1 {
                    let groupSelected = group.items.filter { engine.selection.contains($0.url) }.count
                    DisclosureGroup {
                        ForEach(group.items) { item in itemRow(item) }
                    } label: {
                        VStack(alignment: .leading) {
                            Text(group.items[0].name).font(.subheadline)
                            Text(
                                groupSelected > 0
                                    ? tr("\(group.items.count) identical copies (\(groupSelected) selected)", "\(group.items.count) نسخ متطابقة (\(groupSelected) محددة)")
                                    : tr("\(group.items.count) identical copies (expand to select files)", "\(group.items.count) نسخ متطابقة (افتح لتحديد الملفات)")
                            )
                            .font(.caption).foregroundStyle(groupSelected > 0 ? MirsaPalette.accentSoft : .secondary)
                        }
                    }
                } else if let item = group.items.first {
                    itemRow(item)
                }
            }
        }
        .navigationTitle(category.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button(tr("Select all", "تحديد الكل", ckb: "هەمووی هەڵبژێرە", kmr: "Hemû hilbijêre")) {
                        engine.selectAll(in: category)
                    }
                    .disabled(!category.allowsDeletion || engine.scanning || engine.deleting)
                    Button(tr("Deselect all", "إلغاء تحديد الكل", ckb: "هەڵبژاردنی هەموو لاببە", kmr: "Hilbijartina hemû rakin")) {
                        engine.deselectAll(in: category)
                    }
                } label: {
                    Label(tr("Select", "تحديد", ckb: "هەڵبژاردن", kmr: "Hilbijartin"), systemImage: "checkmark.circle")
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if category.allowsDeletion {
                MirsaStorageCleanBar(engine: engine, showConfirmDelete: $showConfirmDelete, confirmedItems: $confirmedItems)
            }
        }
        .modifier(MirsaStorageDeleteConfirmModifier(engine: engine, showConfirmDelete: $showConfirmDelete, confirmedItems: $confirmedItems))
    }

    private var displayGroups: [(key: String, items: [MirsaStorageItem])] {
        var positions: [String: Int] = [:]
        var groups: [(key: String, items: [MirsaStorageItem])] = []
        for item in categoryItems {
            let key = item.contentDigest.map { "\(item.size):\($0)" } ?? item.url.path
            if let position = positions[key] { groups[position].items.append(item) }
            else { positions[key] = groups.count; groups.append((key, [item])) }
        }
        return groups
    }

    private func itemRow(_ item: MirsaStorageItem) -> some View {
        let inUse = engine.isInUse(item)
        return Button {
            if engine.selection.contains(item.url) { engine.selection.remove(item.url) }
            else { engine.selection.insert(item.url) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: engine.selection.contains(item.url) ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(engine.selection.contains(item.url) ? MirsaPalette.accent : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name).font(.subheadline).lineLimit(2)
                    if let detail = item.detail {
                        Text(detail).font(.caption).foregroundStyle(MirsaPalette.textSecondary).lineLimit(1)
                    }
                    if item.isPartial {
                        Text(tr("Partial count", "عدّ جزئي")).font(.caption).foregroundStyle(.orange)
                    }
                    if inUse {
                        Text(tr("In use", "قيد الاستعمال", ckb: "لە بەکارهێناندایە", kmr: "Di bikaranînê de ye"))
                            .font(.caption.weight(.semibold)).foregroundStyle(.orange)
                    }
                }
                Spacer()
                Text((item.isPartial ? "≥ " : "") + MirsaStorageEngine.format(item.size))
                    .font(.subheadline).monospacedDigit()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(inUse || engine.scanning || engine.deleting)
    }

}
