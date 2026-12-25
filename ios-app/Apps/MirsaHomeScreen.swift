import SwiftUI

struct MirsaHomeScreen<Menu: View>: View {
    /// Visible apps only (hidden ones already filtered out by the parent).
    let apps: [ManagedApp]
    /// Every app ID including hidden ones. Required: hidden folder members and hidden docked apps are preserved.
    let allAppIDs: [String]
    let onLaunch: (ManagedApp) -> Void
    let onSettings: () -> Void
    let onImport: () -> Void
    let onImportLink: () -> Void
    let onDownloads: () -> Void
    @ViewBuilder let menu: (ManagedApp) -> Menu
    @AppStorage("mirsa.home.wallpaper") private var wallpaper = "ocean"
    @AppStorage("mirsa.home.dockIDs") private var dockIDs = "[]"
    @StateObject private var layoutStore = MirsaHomeLayoutStore(namespace: "main", legacyOrderKey: "mirsa.home.orderIDs")
    @State private var openFolder: String?
    @State private var page = 0
    @State private var editing = false
    @State private var jiggle = false
    @State private var edgeTimer: Task<Void, Never>?
    // Patch #67 — the empty-dock hint: one small bubble above the dock
    // (never inside it, never over the tab bar), shown once while the
    // dock is empty and gone a few seconds later.
    @State private var showDockHint = false
    @State private var dockHintTask: Task<Void, Never>?

    private func savePinned(_ ids: [String]) {
        if let d = try? JSONEncoder().encode(ids), let v = String(data: d, encoding: .utf8) {
            withAnimation(.easeInOut(duration: 0.2)) { dockIDs = v }
        }
    }
    private func unpinIfPinned(_ id: String) {
        if pinnedIDs.contains(id) { savePinned(pinnedIDs.filter { $0 != id }) }
    }
    private func pinByDrop(_ id: String) {
        guard apps.contains(where: { $0.id == id }) else { return }
        let known = Set(allAppIDs)
        var ids = pinnedIDs.filter { $0 != id && known.contains($0) }
        guard ids.count < 4 else { return }
        ids.append(id); savePinned(ids)
    }
    private func edge(_ delta: Int, count: Int, targeted: Bool) {
        edgeTimer?.cancel()
        guard targeted else { return }
        edgeTimer = Task {
            try? await Task.sleep(nanoseconds: 600_000_000)
            if !Task.isCancelled { await MainActor.run { withAnimation { page = max(0, min(count - 1, page + delta)) } } }
        }
    }
    /// Patch #67 — show the empty-dock hint once above the dock, then hide
    /// it after a few seconds. It only ever appears while the dock is empty.
    private func flashDockHint() {
        dockHintTask?.cancel()
        guard dockApps.isEmpty else { showDockHint = false; return }
        withAnimation(.easeOut(duration: 0.25)) { showDockHint = true }
        dockHintTask = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if !Task.isCancelled { await MainActor.run { withAnimation(.easeOut(duration: 0.3)) { showDockHint = false } } }
        }
    }

    private var pinnedIDs: [String] {
        guard let data = dockIDs.data(using: .utf8) else { return [] }
        return (try? JSONDecoder().decode([String].self, from: data)) ?? []
    }
    private var dockApps: [ManagedApp] {
        pinnedIDs.compactMap { id in apps.first { $0.id == id } }.prefix(4).map { $0 }
    }
    private var gridApps: [ManagedApp] { apps.filter { !pinnedIDs.contains($0.id) } }
    private var gridItems: [MirsaHomeItem] {
        layoutStore.layout.displayItems(visible: Set(gridApps.map(\.id)))
    }
    private func appByID(_ id: String) -> ManagedApp? { apps.first { $0.id == id } }
    private func reconcileLayout() {
        layoutStore.reconcile(visible: apps.map(\.id), all: allAppIDs, excluded: Set(pinnedIDs))
    }
    private var colors: [Color] {
        switch wallpaper {
        case "sunset": return [Color(red: 0.65, green: 0.26, blue: 0.20), Color(red: 0.27, green: 0.12, blue: 0.26), .black]
        case "graphite": return [Color(white: 0.27), Color(white: 0.10), .black]
        default: return [Color(red: 0.13, green: 0.42, blue: 0.62), Color(red: 0.05, green: 0.21, blue: 0.36), Color(red: 0.02, green: 0.06, blue: 0.13)]
        }
    }

    /// Patch #77 (build fix): one home page, split out of `body` — the
    /// TabView + grid + empty state + end zone in a single expression made
    /// the type checker time out (CI 46802755213).
    @ViewBuilder
    private func homePage(index: Int, items: [MirsaHomeItem], capacity: Int, count: Int) -> some View {
        VStack {
            MirsaHomeItemsGrid(store: layoutStore,
                               items: Array(items.dropFirst(index * capacity).prefix(capacity)),
                               editing: editing, jiggle: jiggle, columns: 4,
                               onOpenFolder: { id in withAnimation(.easeOut(duration: 0.2)) { openFolder = id } },
                               onPlaced: { unpinIfPinned($0) },
                               tile: { id in if let app = appByID(id) { tile(app, compact: false) } },
                               icon: { id in if let app = appByID(id) { appIcon(app) } })
            if index == count - 1 { MirsaHomeEndZone(store: layoutStore, editing: editing, onPlaced: { unpinIfPinned($0) }) }
            if gridApps.isEmpty {
                VStack(spacing: 16) {
                    Image(systemName: "square.grid.3x3").font(.largeTitle)
                    Text(apps.isEmpty ? L.t("empty.title") : tr("Your apps are in the dock", "تطبيقاتك بالدوك"))
                    SwiftUI.Menu {
                        Button(tr("From Files", "من الملفات"), action: onImport)
                        Button(tr("From link", "من رابط"), action: onImportLink)
                    } label: { Text(L.t("empty.import")) }.buttonStyle(.mirsaSecondary)
                }.padding(.top, 40)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .tag(index)
    }

    var body: some View {
        GeometryReader { geo in
            // Patch #67 — the dock sits above the native tab bar (#60):
            // its bottom edge is tabBarClearance above the screen bottom,
            // so the dock, the page dots and the hint never hide behind it.
            // The grid capacity shrinks by the same amount.
            // Patch #67 — 4 columns, like the iOS Home Screen, so the icons
            // fill the grid instead of leaving the page empty.
            let rows = max(1, Int(max(100, geo.size.height - (168 + MirsaSpacing.tabBarClearance)) / 118))
            let capacity = rows * 4
            let items = gridItems
            let count = max(1, (items.count + capacity - 1) / capacity)
            VStack(spacing: 12) {
                HStack {
                    Text("Mirsa").font(.title3.weight(.semibold))
                    Spacer()
                    if editing {
                        Button { withAnimation { editing = false } } label: {
                            Text(tr("Done", "تم")).fontWeight(.semibold).padding(.horizontal, 16).frame(height: 36)
                                .background(MirsaPalette.textPrimary.opacity(0.2), in: Capsule())
                        }
                    }
                    SwiftUI.Menu {
                        Button(tr("From Files", "من الملفات"), action: onImport)
                        Button(tr("From link", "من رابط"), action: onImportLink)
                    } label: { Image(systemName: "plus").frame(width: 44, height: 44) }
                        .accessibilityLabel(L.t("empty.import"))
                    LanguageGlobeMenu(size: 44)
                    Button(action: onSettings) { Image(systemName: "gearshape").frame(width: 44, height: 44) }
                        .accessibilityLabel(L.t("settings.title"))
                }
                .padding(.horizontal, 18)
                TabView(selection: $page) {
                    ForEach(0..<count, id: \.self) { index in
                        homePage(index: index, items: items, capacity: capacity, count: count)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .overlay {
                    if editing {
                        HStack {
                            Color.clear.frame(width: 28).contentShape(Rectangle())
                                .dropDestination(for: String.self) { _, _ in false } isTargeted: { edge(-1, count: count, targeted: $0) }
                            Spacer()
                            Color.clear.frame(width: 28).contentShape(Rectangle())
                                .dropDestination(for: String.self) { _, _ in false } isTargeted: { edge(1, count: count, targeted: $0) }
                        }
                    }
                }
                HStack(spacing: 8) {
                    ForEach(0..<count, id: \.self) { index in
                        Button { withAnimation { page = index } } label: {
                            Circle().fill(MirsaPalette.textPrimary.opacity(index == page ? 1 : 0.3)).frame(width: 7, height: 7)
                                .padding(.vertical, 8)
                        }
                        .accessibilityLabel(MirsaTr.f("page", index + 1))
                        .accessibilityAddTraits(index == page ? .isSelected : [])
                    }
                }
                // Patch #67 — the empty-dock hint lives here, above the dock:
                // one bubble, shown once, gone after a few seconds.
                if showDockHint {
                    HStack(spacing: 6) {
                        Image(systemName: "hand.tap").font(.caption)
                        Text(tr("Hold an app to pin it here", "اضغط مطوّل عالتطبيق لتثبّته هون")).font(.caption2)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(.ultraThinMaterial, in: Capsule())
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
                HStack(spacing: 12) {
                    ForEach(dockApps) { app in tile(app, compact: true) }
                    if dockApps.isEmpty {
                        Spacer()
                    }
                    Button(action: onDownloads) {
                        Image(systemName: "arrow.down.circle").font(.title2).frame(width: 44, height: 58)
                    }.accessibilityLabel(tr("Downloads", "التنزيلات"))
                }
                .padding(12)
                .frame(maxWidth: .infinity, minHeight: 88)
                .appsGlass(cornerRadius: 30)
                .padding(.horizontal, 16)
                // Patch #67 — above the native tab bar (#60), not behind it.
                .padding(.bottom, MirsaSpacing.tabBarClearance)
                .dropDestination(for: String.self) { items, _ in
                    guard editing, let id = items.first.flatMap(MirsaHomeLayout.parseApp) else { return false }
                    pinByDrop(id); return true
                }
                .onChange(of: count) { _, newValue in page = min(page, newValue - 1) }
            }
            .overlay {
                if let fid = openFolder {
                    MirsaFolderOverlay(store: layoutStore, folderID: fid, visible: Set(gridApps.map(\.id)),
                                       onClose: { withAnimation(.easeOut(duration: 0.2)) { openFolder = nil } },
                                       tile: { id in if let app = appByID(id) { tile(app, compact: false) } })
                }
            }
            .background {
                LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                    .overlay(alignment: .topTrailing) {
                        RadialGradient(colors: [MirsaPalette.textPrimary.opacity(0.10), .clear],
                                       center: UnitPoint(x: 0.95, y: 0.05), startRadius: 0, endRadius: geo.size.width * 0.9)
                    }
                    .ignoresSafeArea()
            }
        }
        .onAppear { reconcileLayout(); flashDockHint() }
        .onChange(of: apps.map(\.id)) { _, _ in reconcileLayout() }
        .onChange(of: allAppIDs) { _, _ in reconcileLayout() }
        .onChange(of: dockIDs) { _, _ in reconcileLayout(); flashDockHint() }
        .onDisappear { edgeTimer?.cancel(); edgeTimer = nil; dockHintTask?.cancel(); dockHintTask = nil }
        .foregroundStyle(MirsaPalette.textPrimary)
        .environment(\.layoutDirection, .leftToRight)
    }

    private func appIcon(_ app: ManagedApp) -> some View {
        Group {
            if let icon = MirsaIconCache.image(id: app.id, path: AppsStore.iconURL(app.id).path) {
                Image(uiImage: icon).resizable().scaledToFill()
            } else {
                Color.indigo.overlay(Text(String(app.name.prefix(1))).font(.caption.bold()))
            }
        }
    }

    private func tile(_ app: ManagedApp, compact: Bool) -> some View {
        MirsaHomeTileShell(appID: app.id, name: app.name, enabled: !editing, onTap: { onLaunch(app) }) {
            VStack(spacing: 8) {
                Group {
                    if let icon = MirsaIconCache.image(id: app.id, path: AppsStore.iconURL(app.id).path) {
                        Image(uiImage: icon).resizable().scaledToFill()
                    } else {
                        Color.indigo.overlay(Text(String(app.name.prefix(1))).font(MirsaFont.sheetTitle))
                    }
                }
                .frame(width: compact ? 48 : 64, height: compact ? 48 : 64)
                .clipShape(RoundedRectangle(cornerRadius: compact ? 12 : 16, style: .continuous))
                .overlay { MirsaHomeOperationBadge(appID: app.id, cornerRadius: compact ? 12 : 16) }
                .shadow(color: .black.opacity(0.2), radius: 6, y: 4)
                if !compact {
                    Text(app.name).font(.system(size: 13, weight: .medium))
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            .padding(.horizontal, compact ? 0 : 8)
            .frame(maxWidth: .infinity)
            .frame(height: compact ? 58 : 110)
        }
        .rotationEffect(.degrees(editing ? (jiggle ? 1.6 : -1.6) : 0))
        .animation(editing ? .easeInOut(duration: 0.12).repeatForever(autoreverses: true) : .default, value: jiggle)
        .modifier(DockDrag(enabled: editing && compact, id: app.id))
        .modifier(MirsaEditLongPress(editing: editing) {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            withAnimation { editing = true }
            jiggle = false
            DispatchQueue.main.async { jiggle = true }
        })
        .modifier(MirsaHomeContextMenu(editing: editing) {
            Button { pin(app) } label: {
                Label(pinnedIDs.contains(app.id) ? tr("Remove from dock", "إزالة من الدوك") : tr("Pin to dock", "تثبيت بالدوك"),
                      systemImage: pinnedIDs.contains(app.id) ? "pin.slash" : "pin")
            }
            .disabled(!pinnedIDs.contains(app.id) && pinnedIDs.filter { Set(allAppIDs).contains($0) }.count >= 4)
            Button { withAnimation { editing = true }; jiggle = false; DispatchQueue.main.async { jiggle = true } } label: {
                Label(tr("Arrange apps", "ترتيب التطبيقات"), systemImage: "square.grid.3x3")
            }
            Divider()
            menu(app)
        })
    }

    private func pin(_ app: ManagedApp) {
        let known = Set(allAppIDs)
        var ids = pinnedIDs.filter { known.contains($0) }
        if ids.contains(app.id) { ids.removeAll { $0 == app.id } }
        else if ids.count < 4 { ids.append(app.id) }
        if let data = try? JSONEncoder().encode(ids), let value = String(data: data, encoding: .utf8) {
            withAnimation(.easeInOut(duration: 0.2)) { dockIDs = value }
        }
    }
}


private struct DockDrag: ViewModifier {
    let enabled: Bool
    let id: String
    func body(content: Content) -> some View {
        if enabled { content.draggable(MirsaHomeLayout.appItemID(id)) } else { content }
    }
}


// MARK: - Shared grid + folders (used by main and personal homes)

/// Grid page content. `tile` renders a full app cell, `icon` only its icon (for folder previews).
/// Patch #67 — `columns` is 4 on the main home (like the iOS Home Screen,
/// so the icons fill the grid) and 3 on the projects grid (unchanged).
struct MirsaHomeItemsGrid<Tile: View, Icon: View>: View {
    @ObservedObject var store: MirsaHomeLayoutStore
    let items: [MirsaHomeItem]
    let editing: Bool
    let jiggle: Bool
    // Patch #83: no default here — the explicit init assigns `columns`
    // (a `let` with a default cannot also be assigned in init).
    let columns: Int
    let onOpenFolder: (String) -> Void
    /// Called after an app was dropped into the grid (main home unpins docked apps here).
    var onPlaced: (String) -> Void = { _ in }
    @ViewBuilder let tile: (String) -> Tile
    @ViewBuilder let icon: (String) -> Icon

    /// Patch #79 (build fix): explicit initializer — the memberwise init did
    /// not accept the `columns:` argument (CI 46838673240).
    init(store: MirsaHomeLayoutStore, items: [MirsaHomeItem], editing: Bool, jiggle: Bool, columns: Int = 3,
         onOpenFolder: @escaping (String) -> Void, onPlaced: @escaping (String) -> Void = { _ in },
         @ViewBuilder tile: @escaping (String) -> Tile, @ViewBuilder icon: @escaping (String) -> Icon) {
        self.store = store
        self.items = items
        self.editing = editing
        self.jiggle = jiggle
        self.columns = columns
        self.onOpenFolder = onOpenFolder
        self.onPlaced = onPlaced
        self.tile = tile
        self.icon = icon
    }

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns), spacing: 8) {
            ForEach(items) { item in
                MirsaHomeCell(editing: editing, itemID: item.id,
                              onReorder: { dragged in reorder(dragged, before: item.id) },
                              onOnto: { dragged in dropOnto(dragged, target: item.id) }) {
                    switch item {
                    case .app(let id): tile(id)
                    case .folder(let f): folderCell(f)
                    }
                }
            }
        }
    }

    private func reorder(_ dragged: String, before target: String) -> Bool {
        var ok = false
        withAnimation(.spring(duration: 0.3)) { store.mutate { ok = $0.move(dragged, before: target) } }
        if ok, let a = MirsaHomeLayout.parseApp(dragged) { onPlaced(a) }
        return ok
    }
    private func dropOnto(_ dragged: String, target: String) -> Bool {
        var ok = false
        let name = tr("Folder", "مجلد")
        withAnimation(.spring(duration: 0.3)) { store.mutate { ok = $0.drop(dragged, onto: target, newFolderName: name) } }
        if ok, let a = MirsaHomeLayout.parseApp(dragged) { onPlaced(a) }
        return ok
    }

    private func folderCell(_ f: MirsaHomeFolder) -> some View {
        Button { if !editing { onOpenFolder(f.id) } } label: {
            VStack(spacing: 8) {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(26), spacing: 4), count: 2), spacing: 4) {
                    ForEach(Array(f.appIDs.prefix(4)), id: \.self) { id in
                        icon(id).frame(width: 26, height: 26)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                }
                .frame(width: 64, height: 64)
                .background(MirsaPalette.textPrimary.opacity(0.14), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                Text(f.name).font(.system(size: 13, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity).frame(height: 110)

        }
        .buttonStyle(.plain)
        .accessibilityLabel(f.name)
        .rotationEffect(.degrees(editing ? (jiggle ? 1.6 : -1.6) : 0))
        .animation(editing ? .easeInOut(duration: 0.12).repeatForever(autoreverses: true) : .default, value: jiggle)
    }
}

/// One grid cell. When editing it is draggable and has two drop zones: a thin left strip that
/// reorders, and the rest which drops onto the item (folder create / join).
struct MirsaHomeCell<Content: View>: View {
    let editing: Bool
    let itemID: String
    let onReorder: (String) -> Bool
    let onOnto: (String) -> Bool
    @ViewBuilder let content: () -> Content
    @State private var reorderHover = false
    @State private var ontoHover = false
    @State private var cellWidth: CGFloat = 1

    var body: some View {
        if editing {
            content()
                // The icon-only tile has transparent margins. Include those margins in
                // hit testing so the left reorder strip remains an actual drop target.
                .contentShape(Rectangle())
                .draggable(itemID)
                .scaleEffect(ontoHover ? 1.06 : 1)
                .animation(.easeOut(duration: 0.15), value: ontoHover)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { cellWidth = $0 }
                .dropDestination(for: String.self) { items, location in
                    guard let d = items.first else { return false }
                    reorderHover = false; ontoHover = false
                    return location.x < cellWidth * 0.26 ? onReorder(d) : onOnto(d)
                } isTargeted: { targeted in
                    ontoHover = targeted
                    if !targeted { reorderHover = false }
                }
                .overlay {
                    if ontoHover {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .stroke(MirsaPalette.textPrimary.opacity(0.8), lineWidth: 2).allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .leading) {
                    if reorderHover { Capsule().fill(.white).frame(width: 3).padding(.vertical, 6).offset(x: -5) }
                }
        } else { content() }
    }
}

/// Zone at the end of the grid so items can be dropped last.
struct MirsaHomeEndZone: View {
    @ObservedObject var store: MirsaHomeLayoutStore
    let editing: Bool
    var onPlaced: (String) -> Void = { _ in }
    var body: some View {
        if editing {
            Color.clear.frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                .dropDestination(for: String.self) { items, _ in
                    guard let d = items.first else { return false }
                    var ok = false
                    withAnimation(.spring(duration: 0.3)) { store.mutate { ok = $0.move(d, before: nil) } }
                    if ok, let a = MirsaHomeLayout.parseApp(d) { onPlaced(a) }
                    return ok
                }
        }
    }
}

/// Glass overlay that shows one folder: editable name, drag apps within, drop outside to remove.
struct MirsaFolderOverlay<Tile: View>: View {
    @ObservedObject var store: MirsaHomeLayoutStore
    let folderID: String
    let visible: Set<String>
    /// Optional caller sort order (app UUID strings, best first). When given,
    /// members show in that order; otherwise the stored manual order stands
    /// (main home). The projects grid passes its sorted order here.
    /// Patch #83: no default here — the explicit init assigns `order`
    /// (a `let` with a default cannot also be assigned in init).
    let order: [String]?
    let onClose: () -> Void
    @ViewBuilder let tile: (String) -> Tile

    /// Explicit initializer (#62): the memberwise initializer did not accept
    /// `order` (CI: "extra argument 'order' in call"), so the sort order is
    /// wired here. `order` defaults to nil for the main-home call site,
    /// which keeps the stored manual order.
    init(store: MirsaHomeLayoutStore, folderID: String, visible: Set<String>, order: [String]? = nil, onClose: @escaping () -> Void, @ViewBuilder tile: @escaping (String) -> Tile) {
        self.store = store
        self.folderID = folderID
        self.visible = visible
        self.order = order
        self.onClose = onClose
        self.tile = tile
    }

    private var folder: MirsaHomeFolder? { store.layout.folder(folderID) }
    /// Members in the caller's sort order when one is given, otherwise the
    /// stored manual order.
    private func orderedMembers(_ f: MirsaHomeFolder) -> [String] {
        let ids = f.appIDs.filter { visible.contains($0) }
        guard let order else { return ids }
        let pos = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
        return ids.sorted { (pos[$0] ?? .max) < (pos[$1] ?? .max) }
    }
    private var name: Binding<String> {
        Binding(get: { folder?.name ?? "" }, set: { v in store.mutate { $0.rename(folder: folderID, to: v) } })
    }

    var body: some View {
        if let f = folder {
            ZStack {
                Color.black.opacity(0.45).ignoresSafeArea()
                    .onTapGesture(perform: onClose)
                    .dropDestination(for: String.self) { items, _ in
                        guard let a = items.first.flatMap(MirsaHomeLayout.parseApp) else { return false }
                        withAnimation { store.mutate { _ = $0.removeFromFolder(a, folder: folderID) } }
                        return true
                    }
                VStack(spacing: 14) {
                    TextField(tr("Folder", "مجلد"), text: name)
                        .font(.title3.weight(.semibold)).multilineTextAlignment(.center)
                        .textInputAutocapitalization(.words)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                        ForEach(orderedMembers(f), id: \.self) { id in
                            tile(id)
                                .draggable(MirsaHomeLayout.appItemID(id))
                                .dropDestination(for: String.self) { items, _ in
                                    guard let a = items.first.flatMap(MirsaHomeLayout.parseApp) else { return false }
                                    withAnimation { store.mutate { _ = $0.moveInFolder(a, folder: folderID, before: id) } }
                                    return true
                                }
                        }
                    }
                    Text(tr("Drag an app outside to remove it", "اسحب التطبيق لبرا ليطلع من المجلد"))
                        .font(.caption).opacity(0.7)
                }
                .padding(18)
                .frame(maxWidth: 360)
                .appsGlass(cornerRadius: 32)
                .padding(.horizontal, 20)
                .dropDestination(for: String.self) { items, _ in
                    guard let a = items.first.flatMap(MirsaHomeLayout.parseApp) else { return false }
                    withAnimation { store.mutate { _ = $0.moveInFolder(a, folder: folderID, before: nil) } }
                    return true
                }
            }
            .foregroundStyle(MirsaPalette.textPrimary)
            .environment(\.layoutDirection, .leftToRight)
            .transition(.opacity)
        } else {
            Color.clear.onAppear(perform: onClose)
        }
    }
}


// MARK: - Operation progress (shared by main and personal homes)

/// Tappable tile without an outer Button, so the cancel button inside the badge is not nested.
/// Tapping is ignored while an operation is active for this app.
struct MirsaHomeTileShell<Content: View>: View {
    let appID: String
    let name: String
    let enabled: Bool
    let onTap: () -> Void
    @ViewBuilder let content: () -> Content
    @ObservedObject private var progress = MirsaOperationProgress.shared

    var body: some View {
        let entry = progress.entry(for: appID)
        let busy = entry != nil
        content()
            .contentShape(Rectangle())
            .modifier(MirsaHomeTap(enabled: enabled && !busy, action: onTap))
            .accessibilityElement(children: .contain)
            .accessibilityLabel(entry.map { MirsaHomeOperationBadge.label(name: name, entry: $0) } ?? name)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default) { if enabled && !busy { onTap() } }
    }
}

/// Dim + real fraction (or indeterminate spinner) + cancel button when cancellation is allowed.
struct MirsaHomeOperationBadge: View {
    let appID: String
    var cornerRadius: CGFloat = 16
    @ObservedObject private var progress = MirsaOperationProgress.shared

    static func label(name: String, entry e: MirsaOperationProgress.Entry) -> String {
        let phase: String
        switch e.phase {
        case .downloading: phase = tr("Downloading", "جاري التنزيل")
        case .preparing: phase = tr("Preparing", "جاري التحضير")
        case .signing: phase = tr("Signing", "جاري التوقيع")
        case .installing: phase = tr("Installing", "جاري التثبيت")
        case .updating: phase = tr("Updating", "جاري التحديث")
        }
        let pct = e.fraction.map { " \(Int($0 * 100))%" } ?? ""
        return name + ", " + (e.stageLabel ?? phase) + pct + (e.canCancel ? "" : ", " + tr("cannot be cancelled", "ما بيتلغى"))
    }

    var body: some View {
        if let e = progress.entry(for: appID) {
            ZStack {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(.black.opacity(0.92))
                MirsaLiquidProgress(value: e.fraction, diameter: 48)
                if e.canCancel {
                    Button { progress.cancel(e.id) } label: {
                        Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(MirsaPalette.textPrimary)
                            .frame(width: 44, height: 44).contentShape(Rectangle()).offset(x: 19, y: 19)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tr("Cancel download", "إلغاء التنزيل"))
                }
            }
            .environment(\.layoutDirection, .leftToRight)
        }
    }
}


/// Decoded icon cache outside views so animation/editing never reloads or flashes the icon.
@MainActor
enum MirsaIconCache {
    // One strongly retained decoded image per stable app/path. Missing or locked
    // files must not replace a previously loaded icon with a placeholder.
    private struct Entry {
        let revision: Date
        let image: UIImage
        var checkedAt: Date
    }
    private static var images: [String: Entry] = [:]
    /// This runs from tile bodies. It used to stat() the icon file on every render,
    /// i.e. once per tile per frame while the grid jiggles or a page scrolls. A
    /// cached icon is now re-validated against the file at most every few seconds.
    private static let revalidateInterval: TimeInterval = 3
    static func image(id: String, path: String) -> UIImage? {
        let key = id + "|" + path
        let previous = images[key]
        let now = Date()
        if let previous, now.timeIntervalSince(previous.checkedAt) < revalidateInterval { return previous.image }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let revision = attributes[.modificationDate] as? Date else { return previous?.image }
        if var previous, previous.revision == revision {
            previous.checkedAt = now
            images[key] = previous
            return previous.image
        }
        guard let image = UIImage(contentsOfFile: path) else { return previous?.image }
        let decoded = image.preparingForDisplay() ?? image
        images[key] = Entry(revision: revision, image: decoded, checkedAt: now)
        return decoded
    }
}

struct MirsaHomeContextMenu<Items: View>: ViewModifier {
    let editing: Bool
    @ViewBuilder let items: () -> Items
    @ViewBuilder func body(content: Content) -> some View {
        if editing { content } else { content.contextMenu(menuItems: items) }
    }
}

private struct MirsaHomeTap: ViewModifier {
    let enabled: Bool
    let action: () -> Void
    @ViewBuilder func body(content: Content) -> some View {
        if enabled { content.onTapGesture(perform: action) } else { content }
    }
}



/// Long press only exists while NOT editing, so it never competes with drag.
struct MirsaEditLongPress: ViewModifier {
    let editing: Bool
    let action: () -> Void
    @ViewBuilder func body(content: Content) -> some View {
        if editing { content } else { content.onLongPressGesture(minimumDuration: 0.5, perform: action) }
    }
}
