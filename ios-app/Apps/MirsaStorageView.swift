import SwiftUI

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

    /// Pre-selected after every scan. Only cache is ever pre-selected:
    /// certificates and projects are manual-only with confirmation.
    var preselected: Bool { self == .cache }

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
    @Published private(set) var total: Int64 = 0
    @Published private(set) var scanning = false
    @Published private(set) var scannedAt: Date?
    @Published var selection = Set<URL>()
    @Published var lastResult: String?

    private var scanTask: Task<Void, Never>?

    var totalText: String {
        scannedAt == nil ? "…" : Self.format(total)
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

    func scan() {
        scanTask?.cancel()
        scanning = true
        lastResult = nil
        // Snapshots taken on the MainActor: the detached walk must never touch
        // @MainActor state or tr() (language store) from a background thread.
        let libraryApps = PersonalAppsLibrary.shared.apps
        let tweakItems = IPATweakLibrary.shared.items
        let labels = ScanLabels(
            icon: tr("Icon", "الأيقونة", ckb: "ئایکۆن", kmr: "Îkon"),
            settings: tr("Settings", "الإعدادات", ckb: "ڕێکخستنەکان", kmr: "Mîheng"),
            installedApp: tr("Installed app", "التطبيق المثبّت", ckb: "ئەپی دامەزراو", kmr: "Sepana sazkirî"),
            appData: tr("App data", "بيانات التطبيق", ckb: "داتای ئەپ", kmr: "Daneyên sepanê"),
            appIcons: tr("App icons", "أيقونات التطبيقات", ckb: "ئایکۆنە ئەپەکان", kmr: "Îkonên sepanan"),
            files: tr("files", "ملفات", ckb: "فایلەکان", kmr: "Pel"))
        scanTask = Task {
            for category in MirsaStorageCategory.allCases {
                if Task.isCancelled { break }
                let found = await Task.detached(priority: .userInitiated) {
                    Self.scanCategory(category, libraryApps: libraryApps, tweakItems: tweakItems, labels: labels)
                }.value
                if Task.isCancelled { break }
                sizes[category] = found.reduce(0) { $0 + $1.size }
                items[category] = found
                total = sizes.values.reduce(0, +)
                if category.preselected {
                    for item in found where !isInUse(item) { selection.insert(item.url) }
                }
            }
            scannedAt = Date()
            scanning = false
        }
    }

    /// Localized suffixes, resolved on the MainActor before the background walk.
    private struct ScanLabels: Sendable {
        let icon, settings, installedApp, appData, appIcons, files: String
    }

    private nonisolated static func scanCategory(_ category: MirsaStorageCategory, libraryApps: [PersonalLibraryApp], tweakItems: [IPATweak], labels: ScanLabels) -> [MirsaStorageItem] {
        switch category {
        case .projects: return scanProjects(libraryApps: libraryApps, labels: labels)
        case .signed: return scanSigned()
        case .originals: return scanOriginals(libraryApps: libraryApps)
        case .tweaks: return scanTweaks(tweakItems: tweakItems, labels: labels)
        case .cache: return scanCache()
        case .translations: return scanTranslations()
        case .certificates: return scanCertificates()
        }
    }

    // MARK: Per-category enumeration (background thread)

    private nonisolated static func scanProjects(libraryApps: [PersonalLibraryApp], labels: ScanLabels) -> [MirsaStorageItem] {
        let fm = FileManager.default
        let library = libraryApps
        var out: [MirsaStorageItem] = []
        // New per-project folders: Documents/Projects/<uuid>/
        for folder in childDirs(of: projectsRoot) {
            let app = library.first { $0.id.uuidString == folder.lastPathComponent }
            out.append(MirsaStorageItem(url: folder,
                                        name: app?.name ?? folder.lastPathComponent,
                                        detail: app?.bundleID,
                                        size: treeSize(folder, excludingNames: translationFileNames),
                                        category: .projects,
                                        libraryAppID: app?.id,
                                        tweakID: nil))
        }
        // Legacy flat files: Application Support/MirsaPersonalApps/<uuid>.ipa (+ icon/project json)
        for file in childFiles(of: personalAppsRoot) where !protectedNames.contains(file.lastPathComponent) {
            let stem = file.deletingPathExtension().lastPathComponent
            let uuid = UUID(uuidString: stem) ?? UUID(uuidString: stem.replacingOccurrences(of: "icon-", with: "").replacingOccurrences(of: "project-", with: ""))
            let app = uuid.flatMap { id in library.first { $0.id == id } }
            let name: String
            if file.pathExtension.lowercased() == "ipa" { name = app?.name ?? file.lastPathComponent }
            else if file.lastPathComponent.hasPrefix("icon-") { name = (app?.name ?? stem) + " • " + labels.icon
            } else if file.lastPathComponent.hasPrefix("project-") { name = (app?.name ?? stem) + " • " + labels.settings
            } else { name = file.lastPathComponent }
            out.append(MirsaStorageItem(url: file, name: name, detail: app?.bundleID,
                                        size: fileSize(file), category: .projects,
                                        libraryAppID: file.pathExtension.lowercased() == "ipa" ? app?.id : nil,
                                        tweakID: nil))
        }
        // Installed app containers: AirCardApps/Container/Applications/<id>.app + Container/Data/<id>
        let container = airCardRoot.appendingPathComponent("Container", isDirectory: true)
        for bundle in childDirs(of: container.appendingPathComponent("Applications", isDirectory: true)) {
            let id = UUID(uuidString: bundle.deletingPathExtension().lastPathComponent)
            let app = id.flatMap { uuid in library.first { $0.id == uuid } }
            out.append(MirsaStorageItem(url: bundle,
                                        name: (app?.name ?? bundle.lastPathComponent) + " • " + labels.installedApp,
                                        detail: app?.bundleID,
                                        size: treeSize(bundle, excludingNames: translationFileNames),
                                        category: .projects, libraryAppID: nil, tweakID: nil))
        }
        for data in childDirs(of: container.appendingPathComponent("Data", isDirectory: true)) {
            let id = UUID(uuidString: data.lastPathComponent)
            let app = id.flatMap { uuid in library.first { $0.id == uuid } }
            out.append(MirsaStorageItem(url: data,
                                        name: (app?.name ?? data.lastPathComponent) + " • " + labels.appData,
                                        detail: app?.bundleID,
                                        size: treeSize(data, excludingNames: translationFileNames),
                                        category: .projects, libraryAppID: nil, tweakID: nil))
        }
        // Library icons, one item (regenerable).
        let icons = airCardRoot.appendingPathComponent("Icons", isDirectory: true)
        if fm.fileExists(atPath: icons.path) {
            out.append(MirsaStorageItem(url: icons,
                                        name: labels.appIcons,
                                        detail: nil, size: treeSize(icons),
                                        category: .projects, libraryAppID: nil, tweakID: nil))
        }
        return out.sorted { $0.size > $1.size }
    }

    private nonisolated static func scanSigned() -> [MirsaStorageItem] {
        return childDirs(of: signedExportsRoot).map { folder in
            let ipa = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))?
                .first { $0.pathExtension.lowercased() == "ipa" }
            let name = ipa?.deletingPathExtension().lastPathComponent ?? folder.lastPathComponent
            return MirsaStorageItem(url: folder, name: name, detail: nil,
                                    size: treeSize(folder, excludingNames: translationFileNames),
                                    category: .signed, libraryAppID: nil, tweakID: nil)
        }.sorted { $0.size > $1.size }
    }

    private nonisolated static func scanOriginals(libraryApps: [PersonalLibraryApp]) -> [MirsaStorageItem] {
        let library = libraryApps
        let dir = airCardRoot.appendingPathComponent("Originals", isDirectory: true)
        return childFiles(of: dir).map { file in
            let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent)
            let app = id.flatMap { uuid in library.first { $0.id == uuid } }
            return MirsaStorageItem(url: file, name: app?.name ?? file.lastPathComponent,
                                    detail: app?.bundleID, size: fileSize(file),
                                    category: .originals, libraryAppID: nil, tweakID: nil)
        }.sorted { $0.size > $1.size }
    }

    private nonisolated static func scanTweaks(tweakItems: [IPATweak], labels: ScanLabels) -> [MirsaStorageItem] {
        let known = tweakItems
        return childDirs(of: tweakLibraryRoot).map { folder in
            let id = UUID(uuidString: folder.lastPathComponent)
            let tweak = id.flatMap { uuid in known.first { $0.id == uuid } }
            return MirsaStorageItem(url: folder, name: tweak?.name ?? folder.lastPathComponent,
                                    detail: tweak.map { "\($0.roots.count) " + labels.files },
                                    size: treeSize(folder), category: .tweaks,
                                    libraryAppID: nil, tweakID: id)
        }.sorted { $0.size > $1.size }
    }

    private nonisolated static func scanCache() -> [MirsaStorageItem] {
        var out: [MirsaStorageItem] = []
        for dir in childDirs(of: MirsaManagedTmp.root) {
            out.append(MirsaStorageItem(url: dir, name: dir.lastPathComponent, detail: nil,
                                        size: treeSize(dir), category: .cache,
                                        libraryAppID: nil, tweakID: nil))
        }
        for entry in childDirs(of: caches) + childFiles(of: caches) {
            guard entry.lastPathComponent.localizedCaseInsensitiveContains("mirsa") else { continue }
            let size = (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                ? treeSize(entry) : fileSize(entry)
            out.append(MirsaStorageItem(url: entry, name: entry.lastPathComponent, detail: nil,
                                        size: size, category: .cache,
                                        libraryAppID: nil, tweakID: nil))
        }
        return out.sorted { $0.size > $1.size }
    }

    private nonisolated static func scanTranslations() -> [MirsaStorageItem] {
        var out: [MirsaStorageItem] = []
        let roots = [signedExportsRoot, airCardRoot.appendingPathComponent("Container", isDirectory: true)]
        for root in roots {
            for file in collectFiles(under: root, matching: translationFileNames) {
                out.append(MirsaStorageItem(url: file, name: file.lastPathComponent,
                                            detail: file.deletingLastPathComponent().lastPathComponent,
                                            size: fileSize(file), category: .translations,
                                            libraryAppID: nil, tweakID: nil))
            }
        }
        return out.sorted { $0.size > $1.size }
    }

    private nonisolated static func scanCertificates() -> [MirsaStorageItem] {
        let exts: Set<String> = ["p12", "mobileprovision", "cer", "crt"]
        var out: [MirsaStorageItem] = []
        for file in childFiles(of: documents) where exts.contains(file.pathExtension.lowercased()) {
            out.append(MirsaStorageItem(url: file, name: file.lastPathComponent, detail: nil,
                                        size: fileSize(file), category: .certificates,
                                        libraryAppID: nil, tweakID: nil))
        }
        for file in childFiles(of: appSupport) where exts.contains(file.pathExtension.lowercased()) {
            out.append(MirsaStorageItem(url: file, name: file.lastPathComponent, detail: nil,
                                        size: fileSize(file), category: .certificates,
                                        libraryAppID: nil, tweakID: nil))
        }
        return out.sorted { $0.size > $1.size }
    }

    // MARK: Filesystem helpers (background thread, symlink-safe)

    private nonisolated static func childDirs(of url: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]))?
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]))?.isDirectory == true
                && (try? $0.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true } ?? []
    }

    private nonisolated static func childFiles(of url: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]))?
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]))?.isRegularFile == true
                && (try? $0.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true } ?? []
    }

    private nonisolated static func fileSize(_ url: URL) -> Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    /// Iterative walk: never follows symlinks, never leaves the given tree.
    private nonisolated static func treeSize(_ url: URL, excludingNames: Set<String> = []) -> Int64 {
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey, .fileSizeKey]
        var total: Int64 = 0
        var stack = [url]
        while let dir = stack.popLast() {
            guard let children = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: Array(keys)) else { continue }
            for child in children {
                guard let v = try? child.resourceValues(forKeys: keys), v.isSymbolicLink != true else { continue }
                if v.isDirectory == true { stack.append(child) }
                else if v.isRegularFile == true, !excludingNames.contains(child.lastPathComponent) {
                    total += Int64(v.fileSize ?? 0)
                }
            }
        }
        return total
    }

    private nonisolated static func collectFiles(under root: URL, matching names: Set<String>) -> [URL] {
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey]
        var found: [URL] = []
        var stack = [root]
        while let dir = stack.popLast() {
            guard let children = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: Array(keys)) else { continue }
            for child in children {
                guard let v = try? child.resourceValues(forKeys: keys), v.isSymbolicLink != true else { continue }
                if v.isDirectory == true { stack.append(child) }
                else if v.isRegularFile == true, names.contains(child.lastPathComponent) { found.append(child) }
            }
        }
        return found
    }

    // MARK: In-use guard (rule 6)

    /// True when a signing is actively using this item: a leased temp workspace,
    /// the signing's source IPA (or its parent folder), or a referenced tweak.
    func isInUse(_ item: MirsaStorageItem) -> Bool {
        if MirsaManagedTmp.isActive(item.url.path) { return true }
        let queue = SigningQueue.shared
        guard queue.running else { return false }
        for qi in queue.items where qi.state == .waiting || qi.state == .signing {
            if qi.ipa == item.url || qi.ipa.path.hasPrefix(item.url.path + "/") { return true }
            // Patch #77 (build fix): PersonalProjectOptions has no tweakIDs —
            // the selected components are stable "uuid:path" ids, so a tweak
            // is in use when any of them belongs to this tweak's UUID.
            if item.category == .tweaks, let id = item.tweakID,
               qi.options.selectedComponentIDs.contains(where: { $0 == id.uuidString || $0.hasPrefix(id.uuidString + ":") }) { return true }
        }
        return false
    }

    var signingRunning: Bool { SigningQueue.shared.running }

    // MARK: Delete

    private func isInsideKnownRoots(_ url: URL) -> Bool {
        // Patch #77 (build fix): the roots are `private nonisolated static`
        // on MirsaStorageEngine (#75) — an instance method must name the type.
        let roots = [MirsaStorageEngine.signedExportsRoot, MirsaStorageEngine.airCardRoot,
                     MirsaStorageEngine.tweakLibraryRoot, MirsaStorageEngine.personalAppsRoot,
                     MirsaStorageEngine.projectsRoot, MirsaStorageEngine.documents,
                     MirsaStorageEngine.appSupport, MirsaStorageEngine.caches, MirsaManagedTmp.root]
        let path = url.path
        return roots.contains { path == $0.path || path.hasPrefix($0.path + "/") }
    }

    func deleteSelected() async -> (deleted: Int, blocked: Int, freed: Int64) {
        let selected = selection
        var deleted = 0, blocked = 0
        var freed: Int64 = 0
        for url in selected {
            guard let item = allItems.first(where: { $0.url == url }) else { continue }
            if isInUse(item) || !isInsideKnownRoots(url) { blocked += 1; continue }
            do {
                try deleteItem(item)
                freed += item.size
                deleted += 1
            } catch { blocked += 1 }
        }
        selection.subtract(selected)
        scan()
        return (deleted, blocked, freed)
    }

    private func deleteItem(_ item: MirsaStorageItem) throws {
        let ownership = PortableBackup43Ownership.shared
        let mutation = try ownership.beginMutation()
        defer { ownership.endMutation(mutation) }

        // Library APIs keep their indexes consistent; plain files just go away.
        if item.category == .projects, let id = item.libraryAppID,
           let app = PersonalAppsLibrary.shared.apps.first(where: { $0.id == id }) {
            try PersonalAppsLibrary.shared.delete(app)
            // delete() removes the IPA/icon/draft; the folder itself may remain.
            try? FileManager.default.removeItem(at: item.url)
            return
        }
        if item.category == .tweaks, let id = item.tweakID,
           let tweak = IPATweakLibrary.shared.items.first(where: { $0.id == id }) {
            try IPATweakLibrary.shared.delete(tweak)
            return
        }
        if item.category == .signed { clearSignedPointer(forExportFolder: item.url) }
        try FileManager.default.removeItem(at: item.url)
    }

    /// A deleted signed export must not leave a stale per-project pointer behind.
    private func clearSignedPointer(forExportFolder folder: URL) {
        let name = folder.lastPathComponent
        for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasPrefix("mirsa.project.signed.") {
            if let value = UserDefaults.standard.string(forKey: key), value.hasPrefix(name + "/") {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
    }
}

// MARK: - Views

/// Pushed from a settings NavigationStack — no NavigationStack of its own
/// (nesting a second stack would duplicate the bar and back button).
struct MirsaStorageView: View {
    @ObservedObject private var engine = MirsaStorageEngine.shared
    @State private var showConfirmDelete = false

    private var sortedCategories: [MirsaStorageCategory] {
        MirsaStorageCategory.allCases.sorted {
            (engine.sizes[$0] ?? 0) > (engine.sizes[$1] ?? 0)
        }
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
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if let result = engine.lastResult {
                    Text(result).font(.footnote).foregroundStyle(.secondary)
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
                .disabled(engine.scanning)
            }
        }
        .safeAreaInset(edge: .bottom) {
            cleanButton
                .padding(.horizontal)
                .padding(.bottom, 8)
                .background(Color(uiColor: .systemBackground))
        }
        .onAppear {
            if engine.scannedAt == nil { engine.scan() }
        }
        .alert(tr("Delete selected files?", "تمسح الملفات المحددة؟", ckb: "فایلە هەڵبژێردراوەکان بسڕیتەوە؟", kmr: "Pelên hilbijartî jê bibî?"),
               isPresented: $showConfirmDelete) {
            Button(tr("Delete", "حذف", ckb: "سڕینەوە", kmr: "Jê bibe"), role: .destructive) {
                Task {
                    let (deleted, blocked, freed) = await engine.deleteSelected()
                    var result = tr5("Cleaned \(deleted) items • freed \(MirsaStorageEngine.format(freed))", "تم تنظيف \(deleted) عناصر • تحرّر \(MirsaStorageEngine.format(freed))", de: "\(deleted) Objekte bereinigt • \(MirsaStorageEngine.format(freed)) freigegeben", ckb: "\(deleted) بابەت پاککرایەوە • \(MirsaStorageEngine.format(freed)) ئازاد کرا", kmr: "\(deleted) tişt hatin paqijkirin • \(MirsaStorageEngine.format(freed)) azad bû")
                    if blocked > 0 {
                        result += "\n" + tr5("\(blocked) items skipped (in use or protected).", "\(blocked) عناصر انتركوا (قيد الاستعمال أو محميين).", de: "\(blocked) Objekte übersprungen (in Verwendung oder geschützt).", ckb: "\(blocked) بابەت بازدراون (لە بەکارهێناندان یان پارێزراون).", kmr: "\(blocked) tişt hatin berdan (di bikaranînê de ne an parastî ne).")
                    }
                    engine.lastResult = result
                }
            }
            Button(tr("Cancel", "إلغاء", ckb: "هەڵپەساردن", kmr: "Betal bike"), role: .cancel) {}
        } message: {
            Text(deleteConfirmMessage)
        }
    }

    private var deleteConfirmMessage: String {
        let selected = engine.allItems.filter { engine.selection.contains($0.url) }
        let hasDangerous = selected.contains { $0.category == .projects || $0.category == .certificates }
        let base = tr5("Delete \(selected.count) selected items (\(MirsaStorageEngine.format(engine.selectedSize)))?", "تمسح \(selected.count) عناصر محددة (\(MirsaStorageEngine.format(engine.selectedSize)))؟", de: "\(selected.count) ausgewählte Elemente löschen (\(MirsaStorageEngine.format(engine.selectedSize)))?", ckb: "\(selected.count) بابەتی هەڵبژێردراو بسڕیتەوە (\(MirsaStorageEngine.format(engine.selectedSize)))؟", kmr: "\(selected.count) tiştên hilbijartî jê bibî (\(MirsaStorageEngine.format(engine.selectedSize)))?")
        if hasDangerous {
            return base + "\n" + tr("Projects and certificates cannot be recovered.", "المشاريع والشهادات ما بيرجعوا.", ckb: "پڕۆژە و بڕوانامەکان ناگەڕێنەوە.", kmr: "Proje û sertîfîka venagerin.")
        }
        return base
    }

    private var totalCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(tr("Total size", "الحجم الكلي", ckb: "قەبارەی گشتی", kmr: "Mezinahiya giştî"))
                .font(.footnote).foregroundStyle(.secondary)
            Text(MirsaStorageEngine.format(engine.total))
                .font(.system(size: 34, weight: .bold, design: .rounded))
                .monospacedDigit()
            if engine.total > 0 {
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
        NavigationLink {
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
                        Text(MirsaStorageEngine.format(engine.sizes[category] ?? 0))
                            .font(.subheadline.weight(.semibold)).monospacedDigit()
                    }
                    HStack {
                        Text(category.description)
                            .font(.footnote).foregroundStyle(.secondary)
                            .lineLimit(2)
                        Spacer()
                        if engine.total > 0 {
                            Text("\(Int((Double(engine.sizes[category] ?? 0) / Double(engine.total)) * 100))%")
                                .font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                    HStack {
                        Text(category.badge.label)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(category.badge.color)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(category.badge.color.opacity(0.15), in: Capsule())
                        let selectedCount = (engine.items[category] ?? []).count { engine.selection.contains($0.url) }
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

    private var cleanButton: some View {
        Button {
            showConfirmDelete = true
        } label: {
            Text(tr("Clean selected", "تنظيف المحدد", ckb: "پاککردنەوەی هەڵبژێردراوەکان", kmr: "Hilbijartî paqij bike") + " • " + MirsaStorageEngine.format(engine.selectedSize))
                .font(.headline)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(engine.selection.isEmpty ? Color.gray : MirsaPalette.accent, in: RoundedRectangle(cornerRadius: 14))
        }
        .disabled(engine.selection.isEmpty)
    }
}

private struct MirsaStorageCategoryView: View {
    let category: MirsaStorageCategory
    @ObservedObject private var engine = MirsaStorageEngine.shared

    private var categoryItems: [MirsaStorageItem] { engine.items[category] ?? [] }

    var body: some View {
        List {
            if categoryItems.isEmpty {
                Text(tr("No files", "ما في ملفات", ckb: "هیچ فایلێک نییە", kmr: "Pel tune ne"))
                    .foregroundStyle(.secondary)
            }
            ForEach(categoryItems) { item in
                let inUse = engine.isInUse(item)
                Button {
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
                                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            if inUse {
                                Text(tr("In use", "قيد الاستعمال", ckb: "لە بەکارهێناندایە", kmr: "Di bikaranînê de ye"))
                                    .font(.caption.weight(.semibold)).foregroundStyle(.orange)
                            }
                        }
                        Spacer()
                        Text(MirsaStorageEngine.format(item.size))
                            .font(.subheadline).monospacedDigit()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(inUse)
            }
        }
        .navigationTitle(category.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button(tr("Select all", "تحديد الكل", ckb: "هەمووی هەڵبژێرە", kmr: "Hemû hilbijêre")) {
                        for item in categoryItems where !engine.isInUse(item) { engine.selection.insert(item.url) }
                    }
                    Button(tr("Deselect all", "إلغاء تحديد الكل", ckb: "هەڵبژاردنی هەموو لاببە", kmr: "Hilbijartina hemû rakin")) {
                        for item in categoryItems { engine.selection.remove(item.url) }
                    }
                } label: {
                    Label(tr("Select", "تحديد", ckb: "هەڵبژاردن", kmr: "Hilbijartin"), systemImage: "checkmark.circle")
                }
            }
        }
    }
}
