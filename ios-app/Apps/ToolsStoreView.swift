import SwiftUI
import UniformTypeIdentifiers
import PhotosUI

// MARK: - Actions shared by the store page and the item sheet

private struct ToolsStoreFile: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

/// Runs every item action through Mirsa's existing flows:
/// wallpapers → AppViewModel.importTendieFiles / flashSelectedTendies (Tendies engine) and the existing respring view,
/// tweaks → IPATweakLibrary and the existing ForgeChatInjectSheet (container / real app / certificate projects),
/// sounds and fonts → the system share sheet (Save to Files).
@MainActor
final class ToolsStoreActions: ObservableObject {
    /// Which view currently owns presentations ("main" or "sheet"), so a sheet and its parent never present together.
    @Published var activeHost = "main"
    @Published var busyID: String?
    @Published fileprivate var injectFile: ToolsStoreFile?
    @Published fileprivate var shareFile: ToolsStoreFile?
    @Published var pendingWallpaper: UUID?
    @Published var offerRespring = false
    @Published var message: String?
    let respring = MirsaWallpaperRespringPresentation()
    weak var vm: AppViewModel?
    private var respringArmed = false

    private var model: AppViewModel? { vm ?? AppViewModel.shared }

    func isBusy(_ item: ToolsStoreItem) -> Bool { busyID == item.id }

    private func run(_ item: ToolsStoreItem, _ work: @escaping @MainActor () async throws -> Void) {
        guard busyID == nil else { return }
        busyID = item.id
        Task { @MainActor in
            defer { self.busyID = nil }
            do { try await work() }
            catch {
                if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
                self.message = error.localizedDescription
            }
        }
    }

    /// Download: tweaks go to the tweak library, wallpapers to the wallpaper list, sounds and fonts to the share sheet.
    func download(_ item: ToolsStoreItem) {
        guard let kind = item.kind else { message = ToolsStoreText.badFile; return }
        run(item) {
            let file = try await ToolsStoreClient.fetchFile(item)
            let folder = file.deletingLastPathComponent()
            switch kind {
            case .tweaks, .appTweaks, .fonts:
                defer { MirsaManagedTmp.end(folder) }
                // Same import as Mirsa AI's inject path (no multi-pick prompt here: a package with several
                // code files reports the library's own "selection required" message instead).
                _ = try await IPATweakLibrary.shared.addFile(file, displayName: item.title)
                self.message = ToolsStoreText.addedToLibrary
            case .wallpapers:
                defer { MirsaManagedTmp.end(folder) }
                guard let model = self.model else { throw ToolsStoreError.unavailable }
                let ids = await model.importTendieFiles(urls: [file])
                if !ids.isEmpty { self.message = ToolsStoreText.addedToWallpapers }
            case .sounds:
                self.shareFile = ToolsStoreFile(url: file)   // folder ends when the share sheet closes
            }
        }
    }

    /// Inject: the file goes through the same sheet Mirsa AI uses for its tweak files.
    func inject(_ item: ToolsStoreItem) {
        run(item) {
            let file = try await ToolsStoreClient.fetchFile(item)
            self.injectFile = ToolsStoreFile(url: file)   // folder ends when the inject sheet closes
        }
    }

    /// Apply: import into the wallpaper list, then ask before copying it with the Tendies engine.
    func apply(_ item: ToolsStoreItem) {
        guard let model = self.model else { message = ToolsStoreText.unavailable; return }
        if case .running = model.tendiesFlashPhase { message = ToolsStoreText.wallpaperBusy; return }
        run(item) {
            let file = try await ToolsStoreClient.fetchFile(item)
            defer { MirsaManagedTmp.end(file.deletingLastPathComponent()) }
            let ids = await model.importTendieFiles(urls: [file])
            guard let id = ids.first else { return }   // import errors are already shown by the app's notice
            self.pendingWallpaper = id
        }
    }

    /// Confirmed install: select only the imported wallpaper (as the Wallpapers page does for a picked file) and copy it.
    func confirmApply() {
        guard let id = pendingWallpaper, let model = self.model else { pendingWallpaper = nil; return }
        pendingWallpaper = nil
        if case .running = model.tendiesFlashPhase { message = ToolsStoreText.wallpaperBusy; return }
        for index in model.tendieItems.indices {
            model.tendieItems[index].isSelected = model.tendieItems[index].id == id
        }
        model.saveTendieItems()
        model.errorMessage = nil
        Task { @MainActor in
            await model.flashSelectedTendies()
            if case .done(ok: true) = model.tendiesFlashPhase {
                if model.tendiesInstalledNew {
                    self.respringArmed = true
                    model.tendiesFlashLog.append("REFRESH PROMPT offered from Tools Store; awaiting explicit restart or not-now choice.")
                    self.offerRespring = true
                } else {
                    self.message = ToolsStoreText.wallpaperApplied
                }
            }
        }
    }

    func confirmRespring() {
        offerRespring = false
        guard respringArmed, let model = self.model else { return }
        respringArmed = false
        model.tendiesFlashLog.append("REFRESH TAP restart confirmation (Tools Store)")
        respring.start { model.tendiesFlashLog.append($0) }
    }

    func declineRespring() {
        offerRespring = false
        respringArmed = false
        model?.tendiesFlashLog.append("REFRESH declined by user; no restart requested.")
    }

    func logRespring(_ line: String) {
        MirsaWallpaperEvidence.record(line)
        model?.tendiesFlashLog.append(line)
    }

    fileprivate func endFile(_ file: ToolsStoreFile, keep: Bool = false) {
        if !keep { MirsaManagedTmp.end(file.url.deletingLastPathComponent()) }
    }
}

/// Presentations for store actions. Attached to the page and to the item sheet; only the active host presents.
private struct ToolsStorePresenters: ViewModifier {
    let host: String
    @ObservedObject var actions: ToolsStoreActions
    @ObservedObject var respring: MirsaWallpaperRespringPresentation

    private var active: Bool { actions.activeHost == host }
    private func ws(_ k: MirsaWallpaperActionStrings.Key) -> String { MirsaWallpaperActionStrings.text(k) }

    func body(content: Content) -> some View {
        content
            .sheet(item: Binding(get: { active ? actions.injectFile : nil }, set: { value in
                if value == nil, active { actions.injectFile = nil }
            })) { file in
                ForgeChatInjectSheet(file: file.url) { keep in actions.endFile(file, keep: keep) }
            }
            .sheet(item: Binding(get: { active ? actions.shareFile : nil }, set: { value in
                if value == nil, active, let file = actions.shareFile { actions.endFile(file); actions.shareFile = nil }
            })) { file in
                ForgeChatShare(url: file.url).presentationDetents([.medium, .large])
            }
            .alert(ws(.installTitle), isPresented: Binding(get: { active && actions.pendingWallpaper != nil }, set: { _ in
                // Cleared by the buttons themselves, so a dismissal that lands before the action cannot drop the confirmation.
            })) {
                Button(ws(.installConfirm)) { actions.confirmApply() }
                Button(ws(.cancel), role: .cancel) { actions.pendingWallpaper = nil }
            } message: { Text(ws(.installBody)) }
            .alert(ws(.respringTitle), isPresented: Binding(get: { active && actions.offerRespring }, set: { if !$0, active { actions.offerRespring = false } })) {
                Button(ws(.respringConfirm), role: .destructive) { actions.confirmRespring() }
                Button(ws(.respringLater), role: .cancel) { actions.declineRespring() }
            } message: { Text(ws(.respringBody)) }
            .alert(SourcesText.notice, isPresented: Binding(get: { active && actions.message != nil }, set: { if !$0, active { actions.message = nil } })) {
                Button(SourcesText.ok) { actions.message = nil }
            } message: { Text(actions.message ?? "") }
            // Same presentation as the Wallpapers page: one retained flag, WebKit payload, explicit cancel.
            .fullScreenCover(isPresented: Binding(get: { active && respring.isPresented }, set: { if !$0 { respring.isPresented = false } }), onDismiss: {
                actions.logRespring("REFRESH AFTER cover dismissed · system respring and picker visibility require device confirmation")
            }) {
                ZStack(alignment: .topTrailing) {
                    MirsaWallpaperRespringView(event: { line in actions.logRespring(line) }).ignoresSafeArea()
                    Button(ws(.cancel)) { respring.isPresented = false }
                        .padding().background(.black.opacity(0.8)).foregroundStyle(.white)
                }.interactiveDismissDisabled()
            }
    }
}

// MARK: - Store page

struct ToolsStoreView: View {
    @EnvironmentObject var vm: AppViewModel
    @Environment(\.mirsaDockBottomSafeArea) private var dockBottomSafeArea
    @StateObject private var model = ToolsStoreModel()
    @StateObject private var actions = ToolsStoreActions()
    @ObservedObject private var saved = ToolsStoreSaved.shared
    @ObservedObject private var admin = ToolsStoreAdminModel.shared
    @State private var showSaved = false
    @State private var showUpload = false
    @State private var showAdmin = false
    @State private var showAdminSettings = false
    @State private var selected: ToolsStoreItem?
    @State private var loadedOnce = false
    /// When categories / admin / my-uploads were last fetched by `.task`. The task
    /// re-runs on every appearance (back from a pushed page, tab switch); within a
    /// minute it reuses what is already on screen instead of three new requests.
    @State private var lastMetaRefresh = Date.distantPast
    @AppStorage(SourcesTheme.key) private var themeRaw = SourcesTheme.aurora.rawValue
    private var theme: SourcesTheme { SourcesTheme(rawValue: themeRaw) ?? .aurora }
    private var wallpaperSourceBusy: Bool {
        if case .running = vm.tendiesFlashPhase { return true }
        return false
    }

    var body: some View {
        let t = theme
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header(t)
                reviewBanner(t)
                // Patch #12/#14: admin-only. isAdmin comes from the server
                // (admin_whoami); a 403 from admin_pending still hides this
                // whole row as a safety belt: no button, no counter, nothing
                // at all for regular users.
                if admin.isAdmin {
                    Button { showAdmin = true } label: {
                        HStack {
                            Label(ToolsStoreText.adminPending, systemImage: "tray.full")
                                .font(.system(size: 15, weight: .bold)).foregroundStyle(t.text)
                            Spacer(minLength: 0)
                            Text("\(admin.items.count)")
                                .font(.system(size: 13, weight: .bold)).foregroundStyle(MirsaPalette.onAccent)
                                .padding(.horizontal, 9).padding(.vertical, 4)
                                .background(Capsule().fill(t.accentGradient))
                        }
                        .padding(12)
                        .sourcesGlass(t, radius: 18)
                    }
                    .buttonStyle(.mirsaPress)
                    .accessibilityIdentifier("tools-store-admin-pending")
                }
                SourcesSearchField(placeholder: ToolsStoreText.search, theme: t, text: $model.query, identifier: "tools-store-search")
                    .onSubmit { model.reload() }
                categoryBar(t)
                if model.category == .wallpapers && !showSaved {
                    WallpaperSourcesView(busy: wallpaperSourceBusy) { archive, name in
                        guard !wallpaperSourceBusy else {
                            throw NSError(domain: "MirsaWallpaper", code: 1, userInfo: [NSLocalizedDescriptionKey: MirsaWallpaperActionStrings.text(.busy)])
                        }
                        let ids = await vm.importTendieFiles(urls: [archive])
                        guard !ids.isEmpty else {
                            let reason = vm.errorMessage ?? WallpaperSourceText.text(.importFailed)
                            vm.errorMessage = nil
                            throw NSError(domain: "MirsaWallpaper", code: 2, userInfo: [NSLocalizedDescriptionKey: reason])
                        }
                        for index in vm.tendieItems.indices {
                            vm.tendieItems[index].isSelected = ids.contains(vm.tendieItems[index].id)
                            if ids.contains(vm.tendieItems[index].id) { vm.tendieItems[index].name = name }
                        }
                        vm.saveTendieItems()
                    }
                }
                // External directory placeholders stay retained in code/data, not in the store UI.
                if showSaved {
                    savedSection(t)
                } else if !model.isConfigured {
                    unavailableCard(t, message: ToolsStoreText.notConfigured)
                } else {
                    catalogue(t)
                }
            }
            .padding(.horizontal, MirsaSpacing.page)
            .padding(.top, 4)
            // Reserve space for the final card INSIDE the scrollable content.
            // Padding the ScrollView itself cuts its viewport above the dock.
            .padding(.bottom, 40 + MirsaTabBarMetrics.scrollClearance(dockBottomSafeArea))
        }
        // The Tools tab already receives the dock safe-area reservation. Let
        // this scrolling surface draw through it, all the way to the window edge.
        .ignoresSafeArea(.container, edges: .bottom)
        .mirsaHidesScrollEdgeEffect()
        .scrollDismissesKeyboard(.interactively)
        .refreshable { model.reload(); await model.refreshAvailableCategories() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            // Preview URLs are private and expire (about 10 minutes): refetch for fresh ones.
            if model.isConfigured { model.reload() }
        }
        .background(SourcesThemeBackground(theme: t))
        .tint(t.accent[0])
        .environment(\.colorScheme, t.colorScheme)
        .modifier(ToolsStorePresenters(host: "main", actions: actions, respring: actions.respring))
        .sheet(item: $selected, onDismiss: { actions.activeHost = "main" }) { item in
            ToolsStoreItemSheet(item: item, actions: actions, model: model)
        }
        .sheet(isPresented: $showUpload) {
            ToolsStoreUploadSheet(initialCategory: model.category)
        }
        .sheet(isPresented: $showAdmin) {
            ToolsStoreAdminListView(admin: admin)
        }
        .sheet(isPresented: $showAdminSettings) {
            ToolsStoreAdminSettingsView(admin: admin)
        }
        .onAppear {
            actions.vm = vm
            if !loadedOnce { loadedOnce = true; model.reload() }
        }
        .task {
            guard Date().timeIntervalSince(lastMetaRefresh) > 60 else { return }
            lastMetaRefresh = Date()
            await model.refreshAvailableCategories(); await admin.refresh(); await model.refreshMyUploads()
        }
        .onChange(of: model.category) { _, _ in model.reload() }
        .onChange(of: model.query) { _, q in if q.isEmpty { model.reload() } }
        .accessibilityIdentifier("tools-store-root")
    }

    private func header(_ t: SourcesTheme) -> some View {
        HStack(alignment: .bottom, spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                Text(ToolsStoreText.subtitle).font(.system(size: 12, weight: .medium)).foregroundStyle(t.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(ToolsStoreText.title).font(.system(size: 28, weight: .heavy, design: .rounded)).foregroundStyle(t.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .layoutPriority(1)
            Spacer(minLength: 4)
            SourcesThemeMenu()
            Button { withAnimation(.easeInOut(duration: 0.2)) { showSaved.toggle() } } label: {
                SourcesCircleLabel(systemName: showSaved ? "bookmark.fill" : "bookmark", theme: t)
            }
            .buttonStyle(.mirsaPress)
            .accessibilityLabel(ToolsStoreText.saved)
            .accessibilityIdentifier("tools-store-saved")
            Button { showUpload = true } label: {
                SourcesCircleLabel(systemName: "arrow.up", theme: t, filled: true)
            }
            .buttonStyle(.mirsaPress)
            .accessibilityLabel(ToolsStoreText.upload)
            .accessibilityIdentifier("tools-store-upload")
            Button { showAdminSettings = true } label: {
                SourcesCircleLabel(systemName: "gearshape", theme: t)
            }
            .buttonStyle(.mirsaPress)
            .accessibilityLabel(ToolsStoreText.adminSettings)
            .accessibilityIdentifier("tools-store-admin-settings")
        }
        .padding(.top, 6)
    }

    private func reviewBanner(_ t: SourcesTheme) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "checkmark.shield.fill")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(t.accentGradient)
            VStack(alignment: .leading, spacing: 2) {
                Text(ToolsStoreText.reviewTitle).font(.system(size: 13, weight: .bold)).foregroundStyle(t.text)
                Text(ToolsStoreText.reviewBanner).font(.system(size: 12)).foregroundStyle(t.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(LinearGradient(colors: [t.accent[0].opacity(t.isLight ? 0.12 : 0.28), t.accent[1].opacity(t.isLight ? 0.06 : 0.12)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(t.stroke))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("tools-store-review-banner")
    }

    private func categoryBar(_ t: SourcesTheme) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                ForEach(model.availableCategories) { c in
                    let selected = !showSaved && model.category == c
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { showSaved = false; model.category = c }
                    } label: {
                        Label(c.title, systemImage: c.icon)
                            .font(.system(size: 13, weight: .bold))
                            .fixedSize(horizontal: true, vertical: true)
                            .foregroundStyle(selected ? MirsaPalette.onAccent : t.text)
                            .padding(.horizontal, 13).padding(.vertical, 8)
                            .background {
                                if selected { Capsule().fill(t.accentGradient) }
                                else { Capsule().fill(t.card).overlay(Capsule().stroke(t.stroke)) }
                            }
                    }
                    .accessibilityIdentifier("tools-store-filter-" + c.rawValue)
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("tools-store-cat-" + c.rawValue)
                }
            }
            .padding(.vertical, 2)
        }
    }

    @ViewBuilder
    private func catalogue(_ t: SourcesTheme) -> some View {
        switch model.phase {
        case .idle, .loading:
            HStack { Spacer(); ProgressView().tint(t.text); Spacer() }.padding(.vertical, 40)
        case .failed(let message):
            unavailableCard(t, message: message)
        case .loaded:
            if model.top.isEmpty && model.newest.isEmpty {
                emptyCard(t, ToolsStoreText.empty)
            } else {
                if !model.top.isEmpty {
                    sectionTitle(ToolsStoreText.mostDownloaded, icon: "flame.fill", t: t)
                    carousel(model.top, t: t)
                }
                let rated = model.topRated
                if !rated.isEmpty {
                    sectionTitle(ToolsStoreText.topRated, icon: "star.fill", t: t)
                    carousel(rated, t: t)
                }
                if !model.newest.isEmpty {
                    sectionTitle(ToolsStoreText.newest, icon: "sparkles", t: t)
                    LazyVStack(spacing: 10) {
                        ForEach(model.newest) { item in
                            ToolsStoreItemRow(item: item, actions: actions, theme: t) { selected = item }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func savedSection(_ t: SourcesTheme) -> some View {
        if saved.items.isEmpty {
            emptyCard(t, ToolsStoreText.emptySaved)
        } else {
            sectionTitle(ToolsStoreText.saved, icon: "bookmark.fill", t: t)
            LazyVStack(spacing: 10) {
                ForEach(saved.items.filter { $0.kind != .sounds && ($0.kind != .fonts || $0.fileExtension == "dylib") }) { item in
                    ToolsStoreItemRow(item: item, actions: actions, theme: t) { selected = item }
                }
            }
        }
    }

    private func sectionTitle(_ title: String, icon: String, t: SourcesTheme) -> some View {
        Label(title, systemImage: icon)
            .font(.system(size: 18, weight: .bold))
            .foregroundStyle(t.text)
            .padding(.top, 4)
            .accessibilityAddTraits(.isHeader)
    }

    private func carousel(_ items: [ToolsStoreItem], t: SourcesTheme) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 10) {
                ForEach(items) { item in
                    ToolsStoreCard(item: item, theme: t) { selected = item }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func unavailableCard(_ t: SourcesTheme, message: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "bag.badge.questionmark").font(.system(size: 34)).foregroundStyle(t.accentGradient)
            Text(ToolsStoreText.unavailableTitle).font(.headline).foregroundStyle(t.text)
            Text(message).font(.subheadline).foregroundStyle(t.secondary).multilineTextAlignment(.center)
            if model.isConfigured {
                Button(ToolsStoreText.retry) { model.reload() }
                    .font(.subheadline.weight(.bold))
                    .buttonStyle(.mirsaPress)
                    .foregroundStyle(t.accent[0])
            }
        }
        .frame(maxWidth: .infinity)
        .padding(22)
        .sourcesGlass(t, radius: 22)
        .accessibilityIdentifier("tools-store-unavailable")
    }

    private func emptyCard(_ t: SourcesTheme, _ text: String) -> some View {
        Text(text).font(.subheadline).foregroundStyle(t.secondary)
            .frame(maxWidth: .infinity).padding(22)
            .sourcesGlass(t, radius: 22)
            .accessibilityIdentifier("tools-store-empty")
    }
}

// MARK: - Pieces

/// Read-only star display (supports halves).
struct ToolsStoreStars: View {
    let value: Double
    var size: CGFloat = 11
    var body: some View {
        HStack(spacing: 1) {
            ForEach(1...5, id: \.self) { i in
                let v = value - Double(i - 1)
                Image(systemName: v >= 0.75 ? "star.fill" : (v >= 0.25 ? "star.leadinghalf.filled" : "star"))
                    .font(.system(size: size, weight: .semibold))
                    .foregroundStyle(Color(sourcesRGB: 0xFBBF24))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(format: "%.1f / 5", value))
    }
}

private struct ToolsStorePreview: View {
    let item: ToolsStoreItem
    let theme: SourcesTheme
    let size: CGFloat
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .fill(LinearGradient(colors: theme.accent.map { $0.opacity(0.85) }, startPoint: .topLeading, endPoint: .bottomTrailing))
            Image(systemName: item.kind?.icon ?? "shippingbox.fill")
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(.white)
            if let url = item.cardStill {
                // Cached + downsampled (rows re-render while scrolling; AsyncImage refetched each time).
                MirsaRemoteImage(url: url, maxPixel: size * 3) { Color.clear }
            } else if let first = item.gallery.first, first.isVideo, let v = first.mediaURL {
                ToolsStoreLoopingVideo(url: v).frame(width: size, height: size).allowsHitTesting(false)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
        .accessibilityHidden(true)
    }
}

private struct ToolsStoreCard: View {
    let item: ToolsStoreItem
    let theme: SourcesTheme
    let open: () -> Void
    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 6) {
                ToolsStorePreview(item: item, theme: theme, size: 64)
                Text(item.title).font(.system(size: 14, weight: .bold)).foregroundStyle(theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                if let target = item.targetTitle {
                    Text(ToolsStoreText.forApp + " " + target).font(.system(size: 11)).foregroundStyle(theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 4) {
                    ToolsStoreStars(value: item.ratingAvg, size: 9)
                    if item.ratingCount > 0 {
                        Text(item.ratingCount.formatted()).font(.system(size: 10)).foregroundStyle(theme.secondary)
                    }
                }
                Label(item.downloads.formatted(), systemImage: "arrow.down.circle")
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(theme.secondary)
            }
            .frame(width: 132, alignment: .leading)
            .padding(12)
            .sourcesGlass(theme, radius: 20)
        }
        .buttonStyle(.mirsaPress)
        .accessibilityIdentifier("tools-store-card-" + item.id)
    }
}

/// One item with its actions. Every item has Download and Save; wallpapers add Apply, tweaks add Inject.
private struct ToolsStoreItemRow: View {
    let item: ToolsStoreItem
    @ObservedObject var actions: ToolsStoreActions
    let theme: SourcesTheme
    let open: () -> Void
    @ObservedObject private var saved = ToolsStoreSaved.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: open) {
                HStack(spacing: 12) {
                    ToolsStorePreview(item: item, theme: theme, size: 54)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title).font(.system(size: 15.5, weight: .bold)).foregroundStyle(theme.text)
                            .fixedSize(horizontal: false, vertical: true)
                        let meta = [item.targetTitle.map { ToolsStoreText.forApp + " " + $0 },
                                    item.version.flatMap { $0.isEmpty ? nil : "v" + $0 },
                                    item.authorName.flatMap { $0.isEmpty ? nil : ToolsStoreText.by + " " + $0 }]
                            .compactMap { $0 }.joined(separator: " · ")
                        if !meta.isEmpty {
                            Text(meta).font(.system(size: 12)).foregroundStyle(theme.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        HStack(spacing: 6) {
                            ToolsStoreStars(value: item.ratingAvg)
                            Text(item.ratingCount.formatted()).font(.system(size: 11)).foregroundStyle(theme.secondary)
                            Label(item.downloads.formatted(), systemImage: "arrow.down.circle")
                                .font(.system(size: 11, weight: .semibold)).foregroundStyle(theme.secondary)
                                .labelStyle(.titleAndIcon)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            ToolsStoreActionBar(item: item, actions: actions, theme: theme)
        }
        .padding(12)
        .sourcesGlass(theme, radius: 20)
        .accessibilityIdentifier("tools-store-item-" + item.id)
    }
}

private struct ToolsStoreActionBar: View {
    let item: ToolsStoreItem
    @ObservedObject var actions: ToolsStoreActions
    let theme: SourcesTheme
    @ObservedObject private var saved = ToolsStoreSaved.shared

    var body: some View {
        let busy = actions.isBusy(item)
        let locked = actions.busyID != nil
        HStack(spacing: 8) {
            if busy {
                ProgressView().tint(theme.text).frame(maxWidth: .infinity, minHeight: 36)
            } else {
                switch item.kind {
                case .wallpapers?:
                    primary(ToolsStoreText.apply, icon: "paintbrush.pointed.fill") { actions.apply(item) }
                    secondary(ToolsStoreText.download, icon: "arrow.down.to.line") { actions.download(item) }
                case .tweaks?, .appTweaks?:
                    primary(ToolsStoreText.inject, icon: "syringe.fill") { actions.inject(item) }
                    secondary(ToolsStoreText.download, icon: "arrow.down.to.line") { actions.download(item) }
                default:
                    primary(ToolsStoreText.download, icon: "arrow.down.to.line") { actions.download(item) }
                }
            }
            Button { saved.toggle(item) } label: {
                Image(systemName: saved.isSaved(item.id) ? "bookmark.fill" : "bookmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(saved.isSaved(item.id) ? theme.accent[0] : theme.text)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(theme.card).overlay(Circle().stroke(theme.stroke)))
            }
            .buttonStyle(.mirsaPress)
            .accessibilityLabel(saved.isSaved(item.id) ? ToolsStoreText.unsave : ToolsStoreText.save)
            .accessibilityIdentifier("tools-store-save-" + item.id)
        }
        .disabled(locked && !busy)
    }

    private func primary(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(MirsaPalette.onAccent)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: 36)
                .background(Capsule().fill(theme.accentGradient))
                .shadow(color: theme.accent[0].opacity(0.35), radius: 8, y: 4)
        }
        .buttonStyle(.mirsaPress)
    }

    private func secondary(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(theme.text)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: 36)
                .background(Capsule().fill(theme.card).overlay(Capsule().stroke(theme.stroke)))
        }
        .buttonStyle(.mirsaPress)
    }
}

// MARK: - Item sheet (details + rating)

private struct ToolsStoreItemSheet: View {
    @State var item: ToolsStoreItem
    @ObservedObject var actions: ToolsStoreActions
    @ObservedObject var model: ToolsStoreModel
    @ObservedObject private var admin = ToolsStoreAdminModel.shared
    @State private var rating: Int?
    @State private var rateError: String?
    @State private var ratingBusy = false
    @State private var showEdit = false
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SourcesTheme.key) private var themeRaw = SourcesTheme.aurora.rawValue
    private var theme: SourcesTheme { SourcesTheme(rawValue: themeRaw) ?? .aurora }
    /// Patch #13: the Edit button shows for an admin, or for the user who uploaded
    /// this item (myUploads). The server re-checks on every edit.
    private var canEdit: Bool { admin.isAdmin || model.myUploadIDs.contains(item.id) }

    var body: some View {
        let t = theme
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 14) {
                    ToolsStorePreview(item: item, theme: t, size: 84)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.title).font(.system(size: 22, weight: .bold)).foregroundStyle(t.text)
                            .fixedSize(horizontal: false, vertical: true)
                        if let c = item.kind { Label(c.title, systemImage: c.icon).font(.system(size: 12)).foregroundStyle(t.secondary) }
                        if let target = item.targetTitle {
                            Text(ToolsStoreText.forApp + " " + target).font(.system(size: 12)).foregroundStyle(t.secondary)
                        }
                        if let author = item.authorName, !author.isEmpty {
                            Text(ToolsStoreText.by + " " + author).font(.system(size: 12)).foregroundStyle(t.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                    if canEdit {
                        Button { showEdit = true } label: {
                            Image(systemName: "pencil").font(.system(size: 14, weight: .bold)).foregroundStyle(t.text)
                                .frame(width: 34, height: 34).background(Circle().fill(t.card))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(SourcesText.edit)
                        .accessibilityIdentifier("tools-store-edit-" + item.id)
                    }
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").font(.system(size: 14, weight: .bold)).foregroundStyle(t.text)
                            .frame(width: 34, height: 34).background(Circle().fill(t.card))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(ToolsStoreText.close)
                }

                HStack(spacing: 0) {
                    infoCell(String(format: "%.1f", item.ratingAvg), item.ratingCount.formatted() + " " + ToolsStoreText.ratings, t)
                    Rectangle().fill(t.stroke).frame(width: 1, height: 34)
                    infoCell(item.downloads.formatted(), ToolsStoreText.downloads, t)
                    if let v = item.version, !v.isEmpty {
                        Rectangle().fill(t.stroke).frame(width: 1, height: 34)
                        infoCell(v, SourcesText.version, t)
                    }
                    if let s = item.fileSize, s > 0 {
                        Rectangle().fill(t.stroke).frame(width: 1, height: 34)
                        infoCell(ByteCountFormatter.string(fromByteCount: s, countStyle: .file), SourcesText.size, t)
                    }
                }
                .padding(.vertical, 8)
                .overlay(alignment: .top) { Rectangle().fill(t.stroke).frame(height: 1) }
                .overlay(alignment: .bottom) { Rectangle().fill(t.stroke).frame(height: 1) }

                ToolsStoreActionBar(item: item, actions: actions, theme: t)

                if item.kind == .fonts {
                    Text(ToolsStoreText.fontHint).font(.footnote).foregroundStyle(t.secondary).fixedSize(horizontal: false, vertical: true)
                } else if item.kind == .sounds {
                    Text(ToolsStoreText.soundHint).font(.footnote).foregroundStyle(t.secondary).fixedSize(horizontal: false, vertical: true)
                }

                if !item.gallery.isEmpty {
                    ToolsStorePreviewGallery(items: item.gallery, card: t.card)
                }

                if let d = item.description?.trimmingCharacters(in: .whitespacesAndNewlines), !d.isEmpty {
                    Text(SourcesText.about).font(.system(size: 18, weight: .bold)).foregroundStyle(t.text)
                    Text(d).font(.system(size: 14)).foregroundStyle(t.text.opacity(0.88)).fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text(ToolsStoreText.yourRating).font(.system(size: 18, weight: .bold)).foregroundStyle(t.text)
                    HStack(spacing: 10) {
                        ForEach(1...5, id: \.self) { star in
                            Button { rate(star) } label: {
                                Image(systemName: (rating ?? 0) >= star ? "star.fill" : "star")
                                    .font(.system(size: 28, weight: .semibold))
                                    .foregroundStyle(Color(sourcesRGB: 0xFBBF24))
                            }
                            .buttonStyle(.mirsaPress)
                            .disabled(ratingBusy || item.status.map { $0 != "approved" } ?? false)
                            .accessibilityLabel("\(star)")
                            .accessibilityIdentifier("tools-store-rate-\(star)")
                        }
                        if ratingBusy { ProgressView().tint(t.text) }
                    }
                    Text(rateError ?? ToolsStoreText.rateThis).font(.footnote)
                        .foregroundStyle(rateError == nil ? t.secondary : Color.orange)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .sourcesGlass(t, radius: 18)
            }
            .padding(.horizontal, 18).padding(.top, 24).padding(.bottom, 30)
        }
        .background(LinearGradient(colors: t.sheetBase, startPoint: .top, endPoint: .bottom).ignoresSafeArea())
        .tint(t.accent[0])
        .environment(\.colorScheme, t.colorScheme)
        .modifier(ToolsStorePresenters(host: "sheet", actions: actions, respring: actions.respring))
        .presentationDetents([.large, .medium])
        .presentationDragIndicator(.visible)
        .onAppear {
            rating = item.myRating
            actions.activeHost = "sheet"
        }
        .onDisappear { actions.activeHost = "main" }
        .sheet(isPresented: $showEdit) {
            ToolsStoreEditSheet(itemID: item.id) { fresh in
                item = fresh
                model.update(fresh)
            }
        }
    }

    private func infoCell(_ value: String, _ label: String, _ t: SourcesTheme) -> some View {
        VStack(spacing: 3) {
            Text(value).font(.system(size: 15, weight: .bold)).foregroundStyle(t.text).lineLimit(1).minimumScaleFactor(0.6)
            Text(label).font(.system(size: 10)).foregroundStyle(t.secondary).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
    }

    private func rate(_ stars: Int) {
        guard !ratingBusy else { return }
        ratingBusy = true
        rateError = nil
        let previous = rating
        rating = stars
        Task { @MainActor in
            defer { ratingBusy = false }
            do {
                let result = try await ToolsStoreClient.rate(item.id, stars: stars)
                var updated = item
                updated.ratingAvg = result.ratingAvg
                updated.ratingCount = result.ratingCount
                updated.myRating = result.myRating ?? stars
                item = updated
                model.update(updated)
            } catch {
                rating = previous
                rateError = error.localizedDescription
            }
        }
    }
}

// MARK: - Edit an item (patch #13)

/// Edit sheet for one store item (admin, or the user who uploaded it). The server
/// decides who may edit: item_get answers 403 otherwise and the sheet shows the error.
/// Saving uploads a replacement file and any new previews first, then commits
/// everything in one item_edit; the status the server returns decides the result line.
private struct ToolsStoreEditSheet: View {
    let itemID: String
    var onSaved: (ToolsStoreItem) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SourcesTheme.key) private var themeRaw = SourcesTheme.aurora.rawValue
    private var theme: SourcesTheme { SourcesTheme(rawValue: themeRaw) ?? .aurora }

    @State private var item: ToolsStoreItem?
    @State private var loadError: String?
    @State private var didLoad = false
    @State private var title = ""
    @State private var details = ""
    @State private var version = ""
    @State private var target: ToolsStoreTargetApp = .youtube
    @State private var customBundle = ""
    @State private var replaceFile: URL?
    @State private var pickingFile = false
    @State private var pickedPhotos: [PhotosPickerItem] = []
    @State private var newPreviews: [ToolsStorePickedPreview] = []
    @State private var previews: [ToolsStorePreviewMedia] = []
    @State private var deletedIDs: Set<String> = []
    @State private var coverID: String?
    @State private var saving = false
    @State private var result: String?
    @State private var failure: String?

    private var adminToken: String? { ToolsStoreAdminToken.load() }
    private var keptPreviews: [ToolsStorePreviewMedia] { previews.filter { !deletedIDs.contains($0.id) } }
    private var canSave: Bool {
        item != nil && !saving && title.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2
    }
    private var targetValue: String? {
        guard item?.kind == .appTweaks else { return nil }
        if target == .other {
            let b = customBundle.trimmingCharacters(in: .whitespacesAndNewlines)
            return b.isEmpty ? nil : b
        }
        return target.rawValue
    }

    var body: some View {
        let t = theme
        NavigationStack {
            Group {
                if let item {
                    Form {
                        Section {
                            TextField(ToolsStoreText.itemTitle, text: $title)
                            TextField(ToolsStoreText.itemDescription, text: $details, axis: .vertical).lineLimit(3...8)
                            TextField(ToolsStoreText.itemVersion, text: $version)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                            if item.kind == .appTweaks {
                                Picker(ToolsStoreText.targetApp, selection: $target) {
                                    ForEach(ToolsStoreTargetApp.allCases) { a in Text(a.title).tag(a) }
                                }
                                if target == .other {
                                    TextField(ToolsStoreText.bundleID, text: $customBundle)
                                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                                }
                            }
                        }
                        Section {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(ToolsStoreText.currentFile).font(.caption).foregroundStyle(MirsaPalette.textSecondary)
                                    Text(item.fileName).font(.subheadline.weight(.semibold)).lineLimit(1)
                                    if let s = item.fileSize, s > 0 {
                                        Text(ByteCountFormatter.string(fromByteCount: s, countStyle: .file)).font(.caption).foregroundStyle(MirsaPalette.textSecondary)
                                    }
                                }
                                Spacer()
                                if let f = replaceFile {
                                    Button { replaceFile = nil } label: {
                                        Image(systemName: "xmark.circle.fill").foregroundStyle(MirsaPalette.textSecondary)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(ToolsStoreText.cancel)
                                    Text(f.lastPathComponent).font(.caption).foregroundStyle(t.accent[0]).lineLimit(1)
                                }
                            }
                            Button { pickingFile = true } label: {
                                Label(ToolsStoreText.replaceFile, systemImage: "doc.badge.plus")
                            }
                            .accessibilityIdentifier("tools-store-edit-replace-file")
                            if let kind = item.kind {
                                Text(ToolsStoreText.allowedTypes + ": " + kind.allowedExtensions.sorted().map { "." + $0 }.joined(separator: ", "))
                                    .font(.caption).foregroundStyle(MirsaPalette.textSecondary)
                            }
                        }
                        Section {
                            PhotosPicker(selection: $pickedPhotos, maxSelectionCount: max(1, 4 - keptPreviews.count), matching: .any(of: [.images, .videos])) {
                                Label(ToolsStoreText.addPhotos, systemImage: "photo.on.rectangle.angled")
                            }
                            .disabled(keptPreviews.count + newPreviews.count >= 4)
                            .accessibilityIdentifier("tools-store-edit-preview-picker")
                            ForEach(keptPreviews.indices, id: \.self) { i in
                                previewRow(keptPreviews[i], index: i, t: t)
                            }
                            ForEach(newPreviews) { p in
                                newPreviewRow(p, t: t)
                            }
                            if keptPreviews.isEmpty && newPreviews.isEmpty {
                                Text(ToolsStoreText.empty).font(.footnote).foregroundStyle(MirsaPalette.textSecondary)
                            }
                        }
                        Section {
                            Button { save() } label: {
                                HStack {
                                    Spacer()
                                    if saving {
                                        ProgressView()
                                        Text(ToolsStoreText.saving)
                                    } else {
                                        Label(ToolsStoreText.saveChanges, systemImage: "checkmark").font(.headline)
                                    }
                                    Spacer()
                                }
                            }
                            .disabled(!canSave)
                            .accessibilityIdentifier("tools-store-edit-save")
                            if let result { Text(result).font(.footnote).foregroundStyle(t.success) }
                            if let failure { Text(failure).font(.footnote).foregroundStyle(.orange) }
                        }
                    }
                    .scrollContentBackground(.hidden)
                } else if let loadError {
                    VStack(spacing: 12) {
                        Text(loadError).font(.subheadline).foregroundStyle(MirsaPalette.textSecondary).multilineTextAlignment(.center)
                        Button(ToolsStoreText.retry) { didLoad = false; load() }.font(.subheadline.weight(.bold)).foregroundStyle(t.accent[0])
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .scrollContentBackground(.hidden)
            .background(LinearGradient(colors: t.sheetBase, startPoint: .top, endPoint: .bottom).ignoresSafeArea())
            .navigationTitle(ToolsStoreText.editTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(ToolsStoreText.close) { dismiss() }.disabled(saving)
                }
            }
            .fileImporter(isPresented: $pickingFile, allowedContentTypes: [.item], allowsMultipleSelection: false) { picked in
                failure = nil
                switch picked {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    if let kind = item?.kind, kind.allowedExtensions.contains(url.pathExtension.lowercased()) {
                        replaceFile = url
                    } else {
                        replaceFile = nil
                        failure = ToolsStoreError.badFile.localizedDescription
                    }
                case .failure(let error):
                    failure = error.localizedDescription
                }
            }
            .onChange(of: pickedPhotos) { items in
                Task { @MainActor in
                    var out: [ToolsStorePickedPreview] = []
                    var videos = keptPreviews.filter { $0.isVideo }.count
                    for it in items {
                        if let p = await ToolsStorePickedPreview.load(it) {
                            if p.kind == "video" { videos += 1; if videos > 1 { continue } }
                            out.append(p)
                        }
                    }
                    newPreviews = Array((newPreviews + out).prefix(max(0, 4 - keptPreviews.count)))
                    pickedPhotos = []
                }
            }
            .task { load() }
        }
        .tint(t.accent[0])
        .environment(\.colorScheme, t.colorScheme)
        .interactiveDismissDisabled(saving)
    }

    private func load() {
        guard !didLoad else { return }
        didLoad = true
        Task { @MainActor in
            do {
                let fresh = try await ToolsStoreClient.itemGet(itemID, adminToken: adminToken)
                item = fresh
                title = fresh.title
                details = fresh.description ?? ""
                version = fresh.version ?? ""
                if let t = fresh.targetApp {
                    target = ToolsStoreTargetApp(rawValue: t.lowercased()) ?? .other
                    if target == .other { customBundle = t }
                }
                previews = fresh.previews
                coverID = fresh.previews.first(where: { $0.isCover })?.id
            } catch {
                loadError = error.localizedDescription
            }
        }
    }

    private func previewRow(_ m: ToolsStorePreviewMedia, index: Int, t: SourcesTheme) -> some View {
        HStack(spacing: 10) {
            ToolsStorePreviewImage(media: m, maxPixel: 200, contentMode: .fill)
                .frame(width: 56, height: 56).clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(m.isVideo ? ToolsStoreText.video : ToolsStoreText.photo).font(.subheadline.weight(.semibold))
                if m.id == coverID {
                    Text(ToolsStoreText.cover).font(.caption).foregroundStyle(t.accent[0])
                }
            }
            Spacer()
            if !m.isVideo {
                Button { coverID = (coverID == m.id) ? nil : m.id } label: {
                    Image(systemName: coverID == m.id ? "star.fill" : "star")
                }
                .buttonStyle(.plain)
                .accessibilityLabel(coverID == m.id ? ToolsStoreText.removeCover : ToolsStoreText.setAsCover)
            }
            Button { movePreview(m, by: -1) } label: { Image(systemName: "chevron.up") }
                .buttonStyle(.plain).disabled(index == 0)
                .accessibilityLabel(ToolsStoreText.moveUp)
            Button { movePreview(m, by: 1) } label: { Image(systemName: "chevron.down") }
                .buttonStyle(.plain).disabled(index == keptPreviews.count - 1)
                .accessibilityLabel(ToolsStoreText.moveDown)
            Button {
                deletedIDs.insert(m.id)
                if coverID == m.id { coverID = nil }
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.plain).foregroundStyle(.red)
            .accessibilityLabel(ToolsStoreText.removePhoto)
        }
    }

    private func newPreviewRow(_ p: ToolsStorePickedPreview, t: SourcesTheme) -> some View {
        HStack(spacing: 10) {
            if let th = p.thumb {
                Image(uiImage: th).resizable().scaledToFill().frame(width: 56, height: 56).clipShape(RoundedRectangle(cornerRadius: 8))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(p.kind == "video" ? ToolsStoreText.video : ToolsStoreText.photo).font(.subheadline.weight(.semibold))
                if coverID == p.id.uuidString {
                    Text(ToolsStoreText.cover).font(.caption).foregroundStyle(t.accent[0])
                }
            }
            Spacer()
            if p.kind != "video" {
                Button { coverID = (coverID == p.id.uuidString) ? nil : p.id.uuidString } label: {
                    Image(systemName: coverID == p.id.uuidString ? "star.fill" : "star")
                }
                .buttonStyle(.plain)
                .accessibilityLabel(coverID == p.id.uuidString ? ToolsStoreText.removeCover : ToolsStoreText.setAsCover)
            }
            Button {
                newPreviews.removeAll { $0.id == p.id }
                if coverID == p.id.uuidString { coverID = nil }
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.plain).foregroundStyle(.red)
            .accessibilityLabel(ToolsStoreText.removePhoto)
        }
    }

    private func movePreview(_ m: ToolsStorePreviewMedia, by delta: Int) {
        var kept = keptPreviews
        guard let i = kept.firstIndex(where: { $0.id == m.id }) else { return }
        let j = i + delta
        guard kept.indices.contains(j) else { return }
        kept.swapAt(i, j)
        previews = kept + previews.filter { deletedIDs.contains($0.id) }
    }

    private func save() {
        guard let item, canSave else { return }
        saving = true; result = nil; failure = nil
        Task { @MainActor in
            defer { saving = false }
            do {
                let token = adminToken
                // 1. Replacement file: copy to a private temp file first (same as the
                // upload sheet — never depend on a security-scoped URL staying open),
                // then stage it on the server and PUT the bytes.
                var replacePath: String?
                var replaceName: String?
                var replaceFileSize: Int64?
                if let file = replaceFile {
                    let tmp = FileManager.default.temporaryDirectory
                        .appendingPathComponent("tools-store-edit-" + UUID().uuidString + "." + file.pathExtension)
                    let scoped = file.startAccessingSecurityScopedResource()
                    defer { if scoped { file.stopAccessingSecurityScopedResource() } }
                    try FileManager.default.copyItem(at: file, to: tmp)
                    defer { try? FileManager.default.removeItem(at: tmp) }
                    let begin = try await ToolsStoreClient.editFileBegin(id: item.id, file: tmp, adminToken: token)
                    try await ToolsStoreClient.putFile(tmp, to: begin.uploadURL, contentType: "application/octet-stream")
                    replacePath = begin.replacePath
                    replaceName = file.lastPathComponent
                    replaceFileSize = Int64((try? tmp.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                }
                // 2. New previews: upload each, keep the server ids in pick order.
                var newIDs: [String: String] = [:]
                for p in newPreviews {
                    let pid = try await ToolsStoreClient.uploadPreview(p, itemID: item.id, adminToken: token)
                    newIDs[p.id.uuidString] = pid
                }
                // 3. Commit everything in one item_edit.
                var fields: [String: Any] = [:]
                let newTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
                if newTitle != item.title { fields["title"] = newTitle }
                let newDetails = details.trimmingCharacters(in: .whitespacesAndNewlines)
                if newDetails != (item.description ?? "") { fields["description"] = newDetails }
                let newVersion = version.trimmingCharacters(in: .whitespacesAndNewlines)
                if newVersion != (item.version ?? "") { fields["version"] = newVersion.isEmpty ? NSNull() : newVersion }
                if item.kind == .appTweaks, let tv = targetValue, tv != item.targetApp { fields["target_app"] = tv }
                if let rp = replacePath, let rn = replaceName, let rs = replaceFileSize {
                    fields["replace_path"] = rp
                    fields["replace_file_name"] = rn
                    fields["replace_file_size"] = rs
                }
                if !deletedIDs.isEmpty { fields["delete_preview_ids"] = Array(deletedIDs) }
                let finalOrder = keptPreviews.map(\.id) + newPreviews.compactMap { newIDs[$0.id.uuidString] }
                if !newPreviews.isEmpty || !deletedIDs.isEmpty || finalOrder != item.previews.map(\.id) {
                    fields["preview_order"] = finalOrder
                }
                let oldCover = item.previews.first(where: { $0.isCover })?.id
                let mappedCover: String? = coverID.map { newIDs[$0] ?? $0 }
                if mappedCover != oldCover {
                    if let m = mappedCover { fields["icon_preview_id"] = m } else { fields["icon_preview_id"] = NSNull() }
                }
                let status = try await ToolsStoreClient.editItem(id: item.id, fields: fields, adminToken: token)
                switch status {
                case "approved": result = ToolsStoreText.published
                case "held": result = ToolsStoreText.editHeld
                default: result = ToolsStoreText.submitted
                }
                if let fresh = try? await ToolsStoreClient.itemGet(item.id, adminToken: token) {
                    onSaved(fresh)
                }
            } catch {
                failure = ToolsStoreText.editFailed + " " + error.localizedDescription
            }
        }
    }
}

// MARK: - Upload

private struct ToolsStoreUploadSheet: View {
    @State private var category: ToolsStoreCategory
    @State private var title = ""
    @State private var details = ""
    @State private var version = ""
    @State private var author = ""
    @State private var target: ToolsStoreTargetApp = .youtube
    @State private var customBundle = ""
    @State private var file: URL?
    @State private var picking = false
    @State private var pickedPhotos: [PhotosPickerItem] = []
    @State private var previews: [ToolsStorePickedPreview] = []
    @State private var confirmed = false
    @State private var uploading = false
    @State private var progress: Double = 0
    @State private var result: String?
    @State private var failure: String?
    @State private var mine: [ToolsStoreItem] = []
    @State private var editItem: ToolsStoreItem?
    /// Patch #14: the button label follows the server-verified isAdmin
    /// (admin_whoami). A stored token alone never renames Submit to Publish;
    /// whether the upload really publishes is decided by the server's reply.
    @ObservedObject private var admin = ToolsStoreAdminModel.shared
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SourcesTheme.key) private var themeRaw = SourcesTheme.aurora.rawValue
    private var theme: SourcesTheme { SourcesTheme(rawValue: themeRaw) ?? .aurora }

    init(initialCategory: ToolsStoreCategory) {
        _category = State(initialValue: initialCategory)
    }

    private var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var targetValue: String? {
        guard category == .appTweaks else { return nil }
        if target == .other {
            let b = customBundle.trimmingCharacters(in: .whitespacesAndNewlines)
            return b.isEmpty ? nil : b
        }
        return target.rawValue
    }
    private var canSubmit: Bool {
        ToolsStoreConfig.isConfigured && !uploading && confirmed && file != nil && trimmedTitle.count >= 2
            && (category != .appTweaks || targetValue != nil)
    }

    var body: some View {
        let t = theme
        NavigationStack {
            Form {
                Section {
                    Label {
                        Text(ToolsStoreText.reviewBanner).font(.footnote).fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "checkmark.shield.fill").foregroundStyle(t.accentGradient)
                    }
                    .accessibilityIdentifier("tools-store-upload-review-notice")
                    if !ToolsStoreConfig.isConfigured {
                        Text(ToolsStoreText.notConfigured).font(.footnote).foregroundStyle(.orange)
                    }
                }
                Section {
                    PhotosPicker(selection: $pickedPhotos, maxSelectionCount: 4, matching: .any(of: [.images, .videos])) {
                        Label(category == .wallpapers ? tr("Preview (needed if none found in file)", "معاينة (لازمة إذا ما في وحدة بالملف)") : tr("Preview (optional)", "معاينة (اختياري)"), systemImage: "photo.on.rectangle.angled")
                    }
                    .accessibilityIdentifier("tools-store-upload-preview-picker")
                    if !previews.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack {
                                ForEach(previews) { p in
                                    ZStack(alignment: .bottomTrailing) {
                                        if let th = p.thumb { Image(uiImage: th).resizable().scaledToFill().frame(width: 72, height: 96).clipShape(RoundedRectangle(cornerRadius: 10)) }
                                        if p.kind == "video" { Image(systemName: "play.fill").font(.caption2).padding(4).background(.black.opacity(0.6), in: Circle()).foregroundStyle(.white).padding(4) }
                                    }
                                }
                            }
                        }
                    }
                }
                .onChange(of: pickedPhotos) { items in
                    Task { @MainActor in
                        var out: [ToolsStorePickedPreview] = []
                        var videos = 0
                        for it in items {
                            if let p = await ToolsStorePickedPreview.load(it) {
                                if p.kind == "video" { videos += 1; if videos > 1 { continue } }
                                out.append(p)
                            }
                        }
                        previews = out
                    }
                }
                Section {
                    Picker(ToolsStoreText.category, selection: $category) {
                        ForEach(ToolsStoreCategory.visibleCases) { c in Label(c.title, systemImage: c.icon).tag(c) }
                    }
                    TextField(ToolsStoreText.itemTitle, text: $title)
                    TextField(ToolsStoreText.itemDescription, text: $details, axis: .vertical).lineLimit(3...8)
                    TextField(ToolsStoreText.itemVersion, text: $version)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField(ToolsStoreText.authorName, text: $author)
                    if category == .appTweaks {
                        Picker(ToolsStoreText.targetApp, selection: $target) {
                            ForEach(ToolsStoreTargetApp.allCases) { a in Text(a.title).tag(a) }
                        }
                        if target == .other {
                            TextField(ToolsStoreText.bundleID, text: $customBundle)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                        }
                    }
                }
                Section {
                    Button { picking = true } label: {
                        Label(file?.lastPathComponent ?? ToolsStoreText.chooseFile, systemImage: "doc.badge.plus")
                    }
                    Text(ToolsStoreText.allowedTypes + ": " + category.allowedExtensions.sorted().map { "." + $0 }.joined(separator: ", "))
                        .font(.caption).foregroundStyle(MirsaPalette.textSecondary)
                    Toggle(ToolsStoreText.confirmRights, isOn: $confirmed).font(.footnote)
                }
                Section {
                    Button {
                        submit()
                    } label: {
                        HStack {
                            Spacer()
                            if uploading {
                                ProgressView(value: progress).frame(width: 120)
                                Text(ToolsStoreText.uploading)
                            } else {
                                Label(admin.isAdmin ? ToolsStoreText.publish : ToolsStoreText.submit, systemImage: "paperplane.fill").font(.headline)
                            }
                            Spacer()
                        }
                    }
                    .disabled(!canSubmit)
                    .accessibilityIdentifier("tools-store-upload-submit")
                    if let result { Text(result).font(.footnote).foregroundStyle(t.success) }
                    if let failure { Text(failure).font(.footnote).foregroundStyle(.orange) }
                }
                if !mine.isEmpty {
                    Section(ToolsStoreText.myUploads) {
                        ForEach(mine) { item in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title).font(.subheadline.weight(.semibold))
                                    if let note = item.reviewNote, !note.isEmpty {
                                        Text(note).font(.caption).foregroundStyle(MirsaPalette.textSecondary)
                                    }
                                }
                                Spacer()
                                Text(statusTitle(item.status)).font(.caption.weight(.bold))
                                    .foregroundStyle(statusColor(item.status))
                                // Patch #13: these are the user's own uploads, so Edit is always shown here.
                                Button { editItem = item } label: {
                                    Image(systemName: "pencil").font(.system(size: 13, weight: .semibold))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(SourcesText.edit)
                                .accessibilityIdentifier("tools-store-edit-mine-" + item.id)
                            }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(LinearGradient(colors: t.sheetBase, startPoint: .top, endPoint: .bottom).ignoresSafeArea())
            .navigationTitle(ToolsStoreText.uploadTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(ToolsStoreText.close) { dismiss() }.disabled(uploading)
                }
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.item], allowsMultipleSelection: false) { picked in
                failure = nil
                switch picked {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    if category.allowedExtensions.contains(url.pathExtension.lowercased()) { file = url }
                    else { file = nil; failure = ToolsStoreError.badFile.localizedDescription }
                case .failure(let error):
                    failure = error.localizedDescription
                }
            }
            .onChange(of: category) { _, c in
                if let f = file, !c.allowedExtensions.contains(f.pathExtension.lowercased()) { file = nil }
            }
            .task { await loadMine() }
            .sheet(item: $editItem) { item in
                ToolsStoreEditSheet(itemID: item.id) { _ in Task { await loadMine() } }
            }
        }
        .tint(t.accent[0])
        .environment(\.colorScheme, t.colorScheme)
        .interactiveDismissDisabled(uploading)
    }

    private func statusTitle(_ s: String?) -> String {
        switch s {
        case "approved": return ToolsStoreText.statusApproved
        case "held": return ToolsStoreText.statusHeld
        case "rejected": return ToolsStoreText.statusRejected
        case "uploading": return ToolsStoreText.statusUploading
        default: return ToolsStoreText.statusPending
        }
    }

    private func statusColor(_ s: String?) -> Color {
        switch s {
        case "approved": return .green
        case "held", "rejected": return .red
        default: return .orange
        }
    }

    private func loadMine() async {
        guard ToolsStoreConfig.isConfigured else { return }
        mine = (try? await ToolsStoreClient.myUploads()) ?? []
    }

    /// Copies the picked file into a private temporary folder first, so the upload never depends on a
    /// security-scoped URL staying open.
    private func submit() {
        guard canSubmit, let picked = file else { return }
        uploading = true; progress = 0; result = nil; failure = nil
        let draftCategory = category, draftTitle = trimmedTitle, draftDetails = details, draftVersion = version
        let draftAuthor = author, draftTarget = targetValue, draftPreviews = previews
        Task { @MainActor in
            defer { uploading = false }
            var folder: URL?
            do {
                let dir = try MirsaManagedTmp.begin("tools-upload")
                folder = dir
                let local = dir.appendingPathComponent(ToolsStoreClient.safeFileName(picked.lastPathComponent, fallbackExtension: picked.pathExtension.lowercased()))
                let scoped = picked.startAccessingSecurityScopedResource()
                defer { if scoped { picked.stopAccessingSecurityScopedResource() } }
                try FileManager.default.copyItem(at: picked, to: local)
                let draft = ToolsStoreClient.UploadDraft(category: draftCategory, title: draftTitle, description: draftDetails,
                                                         version: draftVersion, targetApp: draftTarget, authorName: draftAuthor, file: local,
                                                         previews: draftPreviews, previewRequired: draftCategory == .wallpapers)
                let status = try await ToolsStoreClient.upload(draft) { value in
                    Task { @MainActor in progress = value }
                }
                // The server decides: approved means the admin upload self-published,
                // anything else means it is pending review like a regular upload.
                result = status == "approved" ? ToolsStoreText.published : ToolsStoreText.submitted
                title = ""; details = ""; version = ""; file = nil; confirmed = false; previews = []; pickedPhotos = []
                await loadMine()
            } catch {
                failure = error.localizedDescription
            }
            if let folder { MirsaManagedTmp.end(folder) }
        }
    }
}

#if DEBUG
/// Fixture host for native preview screenshots. Evidence only: item JSON is local, image path comes from -MirsaPreviewFixture.
struct ToolsStorePreviewShotHost: View {
    let detail: Bool
    @StateObject private var actions = ToolsStoreActions()
    @StateObject private var model = ToolsStoreModel()
    @AppStorage(SourcesTheme.key) private var themeRaw = SourcesTheme.aurora.rawValue
    private var theme: SourcesTheme { SourcesTheme(rawValue: themeRaw) ?? .aurora }
    private var item: ToolsStoreItem {
        let path = UserDefaults.standard.string(forKey: "MirsaPreviewFixture") ?? ""
        let json = """
        {"id":"fixture-naruto","category":"wallpapers","title":"Naruto","description":"Fixture entry with real Naruto package preview pixels.","file_name":"Naruto.tendies","file_size":1234567,"downloads":12,"previews":[{"id":"p1","kind":"image","url":"file://\(path)","content_type":"image/jpeg"}]}
        """
        return try! JSONDecoder().decode(ToolsStoreItem.self, from: Data(json.utf8))
    }
    var body: some View {
        if detail {
            ToolsStoreItemSheet(item: item, actions: actions, model: model)
        } else {
            ScrollView {
                VStack(spacing: 16) {
                    ScrollView(.horizontal) { HStack { ToolsStoreCard(item: item, theme: theme, open: {}) }.padding() }
                    ToolsStoreItemRow(item: item, actions: actions, theme: theme, open: {}).padding()
                }
            }
            .background(Color.black.ignoresSafeArea())
        }
    }
}
#endif

// MARK: - Admin review (patch #12)
//
// The admin section exists only while a stored Keychain token proves admin: a 403 from
// admin_pending hides the button, the counter and this list entirely. Regular users
// never see any of it. Held items (Kat did not approve) stay in the queue with Kat's
// note shown above the item.

private struct ToolsStoreAdminListView: View {
    @ObservedObject var admin: ToolsStoreAdminModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SourcesTheme.key) private var themeRaw = SourcesTheme.aurora.rawValue
    private var theme: SourcesTheme { SourcesTheme(rawValue: themeRaw) ?? .aurora }

    var body: some View {
        let t = theme
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let notice = admin.notice {
                        Text(notice).font(.subheadline.weight(.semibold)).foregroundStyle(t.text)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12).sourcesGlass(t, radius: 16)
                            .accessibilityIdentifier("tools-store-admin-notice")
                    }
                    switch admin.phase {
                    case .loading:
                        HStack { Spacer(); ProgressView().tint(t.text); Spacer() }.padding(.vertical, 40)
                    case .failed(let message):
                        VStack(spacing: 10) {
                            Text(message).font(.subheadline).foregroundStyle(MirsaPalette.textSecondary).multilineTextAlignment(.center)
                            Button(ToolsStoreText.retry) { Task { await admin.refresh() } }
                                .font(.subheadline.weight(.bold)).foregroundStyle(t.accent[0])
                        }
                        .frame(maxWidth: .infinity).padding(22).sourcesGlass(t, radius: 22)
                    case .loaded, .idle:
                        if admin.items.isEmpty {
                            Text(ToolsStoreText.adminEmpty).font(.subheadline).foregroundStyle(t.secondary)
                                .frame(maxWidth: .infinity).padding(22).sourcesGlass(t, radius: 22)
                                .accessibilityIdentifier("tools-store-admin-empty")
                        } else {
                            ForEach(admin.items) { item in
                                ToolsStoreAdminItemCard(item: item, admin: admin, theme: t)
                            }
                        }
                    }
                }
                .padding(.horizontal, 18).padding(.top, 12).padding(.bottom, 30)
            }
            .background(LinearGradient(colors: t.sheetBase, startPoint: .top, endPoint: .bottom).ignoresSafeArea())
            .navigationTitle(ToolsStoreText.adminPending + " (\(admin.items.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(ToolsStoreText.close) { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { Task { await admin.refresh() } } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel(ToolsStoreText.retry)
                    .accessibilityIdentifier("tools-store-admin-refresh")
                }
            }
        }
        .tint(t.accent[0])
        .environment(\.colorScheme, t.colorScheme)
        .environment(\.layoutDirection, .leftToRight)
        .task { await admin.refresh() }
    }
}

private struct ToolsStoreAdminItemCard: View {
    let item: ToolsStoreItem
    @ObservedObject var admin: ToolsStoreAdminModel
    let theme: SourcesTheme
    @State private var note = ""
    @State private var fileReviewed = false
    @State private var previewsReviewed = false
    @State private var copiedSHA = false
    @State private var showEdit = false

    private var trimmedNote: String { note.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canApprove: Bool { fileReviewed && previewsReviewed && trimmedNote.count >= 3 }
    private var busy: Bool { admin.busyID == item.id }

    var body: some View {
        let t = theme
        VStack(alignment: .leading, spacing: 10) {
            if item.status == "held", let katNote = item.reviewNote, !katNote.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 15, weight: .semibold)).foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ToolsStoreText.adminKatNote).font(.system(size: 13, weight: .bold)).foregroundStyle(t.text)
                        Text(katNote).font(.system(size: 13)).foregroundStyle(t.text.opacity(0.88))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.orange.opacity(0.12)))
                .accessibilityIdentifier("tools-store-admin-kat-note-" + item.id)
            }
            HStack(alignment: .top, spacing: 8) {
                Text(item.title).font(.system(size: 17, weight: .bold)).foregroundStyle(t.text)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                // Patch #13: an admin edit publishes at once, so the item leaves the queue.
                Button { showEdit = true } label: {
                    Image(systemName: "pencil").font(.system(size: 13, weight: .semibold)).foregroundStyle(t.accent[0])
                }
                .buttonStyle(.plain)
                .accessibilityLabel(SourcesText.edit)
                .accessibilityIdentifier("tools-store-admin-edit-" + item.id)
            }
            metaRow(ToolsStoreText.targetApp, item.targetTitle ?? item.targetApp ?? "—", t)
            metaRow(SourcesText.version, item.version?.isEmpty == false ? item.version! : "—", t)
            if let author = item.authorName, !author.isEmpty {
                metaRow(ToolsStoreText.by, author, t)
            }
            metaRow(ToolsStoreText.adminUploaderDevice, shortDevice(item.uploaderDevice), t)
            if let size = item.fileSize, size > 0 {
                metaRow(SourcesText.size, ByteCountFormatter.string(fromByteCount: size, countStyle: .file), t)
            }
            HStack(alignment: .top, spacing: 6) {
                Text("SHA-256").font(.system(size: 12, weight: .bold)).foregroundStyle(t.secondary)
                    .frame(width: 110, alignment: .leading)
                if let sha = item.fileSHA256, !sha.isEmpty {
                    Text(sha).font(.system(size: 11, design: .monospaced)).foregroundStyle(t.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    Spacer(minLength: 0)
                    Button { UIPasteboard.general.string = sha; copiedSHA = true } label: {
                        Image(systemName: copiedSHA ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 13, weight: .semibold)).foregroundStyle(t.accent[0])
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(ToolsStoreText.adminCopySHA)
                    .accessibilityIdentifier("tools-store-admin-copy-sha-" + item.id)
                } else {
                    Text("—").font(.system(size: 12)).foregroundStyle(t.secondary)
                }
            }
            if let source = item.sourceURL {
                Link(destination: source) {
                    HStack(spacing: 6) {
                        Text(ToolsStoreText.adminSource).font(.system(size: 12, weight: .bold)).foregroundStyle(t.secondary)
                            .frame(width: 110, alignment: .leading)
                        Text(source.absoluteString).font(.system(size: 12)).foregroundStyle(t.accent[0])
                            .lineLimit(1).truncationMode(.middle)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("tools-store-admin-source-" + item.id)
            }
            if !item.gallery.isEmpty {
                ToolsStorePreviewGallery(items: item.gallery, card: t.card)
            }
            TextField(ToolsStoreText.adminNote, text: $note, axis: .vertical)
                .lineLimit(2...4)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(t.card))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(t.stroke))
                .accessibilityIdentifier("tools-store-admin-note-" + item.id)
            Toggle(ToolsStoreText.adminFileReviewed, isOn: $fileReviewed)
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(t.text)
                .accessibilityIdentifier("tools-store-admin-file-reviewed-" + item.id)
            Toggle(ToolsStoreText.adminPreviewsReviewed, isOn: $previewsReviewed)
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(t.text)
                .accessibilityIdentifier("tools-store-admin-previews-reviewed-" + item.id)
            if !canApprove {
                Text(ToolsStoreText.adminReviewNoteRequired).font(.caption).foregroundStyle(MirsaPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button {
                    Task { await admin.review(item, decision: "approve", note: trimmedNote,
                                              fileReviewed: fileReviewed, previewsReviewed: previewsReviewed) }
                } label: {
                    Label(ToolsStoreText.adminApprove, systemImage: "checkmark")
                        .font(.system(size: 13, weight: .bold)).foregroundStyle(MirsaPalette.onAccent)
                        .padding(.vertical, 8).frame(maxWidth: .infinity, minHeight: 36)
                        .background(Capsule().fill(t.accentGradient))
                }
                .buttonStyle(.mirsaPress)
                .disabled(!canApprove || busy)
                .accessibilityIdentifier("tools-store-admin-approve-" + item.id)
                Button(role: .destructive) {
                    Task { await admin.review(item, decision: "reject", note: trimmedNote,
                                              fileReviewed: fileReviewed, previewsReviewed: previewsReviewed) }
                } label: {
                    Label(ToolsStoreText.adminReject, systemImage: "xmark")
                        .font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                        .padding(.vertical, 8).frame(maxWidth: .infinity, minHeight: 36)
                        .background(Capsule().fill(Color.red.gradient))
                }
                .buttonStyle(.mirsaPress)
                .disabled(busy)
                .accessibilityIdentifier("tools-store-admin-reject-" + item.id)
            }
            if busy { ProgressView().tint(t.text).frame(maxWidth: .infinity) }
        }
        .padding(12)
        .sourcesGlass(t, radius: 20)
        .accessibilityIdentifier("tools-store-admin-item-" + item.id)
        .sheet(isPresented: $showEdit) {
            ToolsStoreEditSheet(itemID: item.id) { fresh in
                if fresh.status == "approved" { admin.drop(fresh.id) }
            }
        }
    }

    private func metaRow(_ label: String, _ value: String, _ t: SourcesTheme) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(label).font(.system(size: 12, weight: .bold)).foregroundStyle(t.secondary)
                .frame(width: 110, alignment: .leading)
            Text(value).font(.system(size: 12)).foregroundStyle(t.text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func shortDevice(_ device: String?) -> String {
        guard let d = device?.trimmingCharacters(in: .whitespacesAndNewlines), !d.isEmpty else { return "—" }
        return d.count > 8 ? String(d.prefix(8)) + "…" : d
    }
}

private struct ToolsStoreAdminSettingsView: View {
    @ObservedObject var admin: ToolsStoreAdminModel
    @State private var token = ""
    @State private var message: String?
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SourcesTheme.key) private var themeRaw = SourcesTheme.aurora.rawValue
    private var theme: SourcesTheme { SourcesTheme(rawValue: themeRaw) ?? .aurora }

    var body: some View {
        let t = theme
        NavigationStack {
            Form {
                Section {
                    SecureField(ToolsStoreText.adminToken, text: $token)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("tools-store-admin-token")
                    Text(ToolsStoreText.adminTokenHint).font(.footnote).foregroundStyle(MirsaPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Section {
                    Button(ToolsStoreText.save) { save() }
                        .disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("tools-store-admin-token-save")
                    if admin.hasToken {
                        Button(ToolsStoreText.adminRemoveToken, role: .destructive) { clear() }
                            .accessibilityIdentifier("tools-store-admin-token-remove")
                    }
                }
                if let message {
                    Text(message).font(.footnote).foregroundStyle(t.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .scrollContentBackground(.hidden)
            .background(LinearGradient(colors: t.sheetBase, startPoint: .top, endPoint: .bottom).ignoresSafeArea())
            .navigationTitle(ToolsStoreText.adminSettings)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(ToolsStoreText.close) { dismiss() }
                }
            }
        }
        .tint(t.accent[0])
        .environment(\.colorScheme, t.colorScheme)
        .environment(\.layoutDirection, .leftToRight)
    }

    private func save() {
        // The stored token is never read back into this field.
        if ToolsStoreAdminToken.save(token) {
            message = ToolsStoreText.adminTokenSaved
            token = ""
            Task { await admin.refresh() }
        } else {
            message = ToolsStoreText.adminTokenInvalid
        }
    }

    private func clear() {
        ToolsStoreAdminToken.delete()
        message = ToolsStoreText.adminTokenCleared
        Task { await admin.refresh() }
    }
}
