import SwiftUI

/// Personal-apps home grid with the same folder + jiggle-reorder abilities as the main home.
/// `apps` are the visible apps (hidden ones already filtered by the parent). `allAppIDs` is the full
/// ID list: hidden apps keep their folder membership, only IDs missing from `allAppIDs` are pruned.
struct PersonalAppsHome<Menu: View, Overlay: View>: View {
    let apps: [PersonalLibraryApp]
    let allAppIDs: [UUID]
    let onOpen: (PersonalLibraryApp) -> Void
    @ViewBuilder let menu: (PersonalLibraryApp) -> Menu
    /// Optional per-icon overlay (for example the signing-ring state). Parent supplies it.
    @ViewBuilder let iconOverlay: (PersonalLibraryApp) -> Overlay
    /// Called when the user confirms deleting the selected apps. The parent owns
    /// the confirmation dialog and reuses the single-delete path per app.
    let onDeleteSelected: ([PersonalLibraryApp]) -> Void
    @ObservedObject var library: PersonalAppsLibrary
    @StateObject private var store = MirsaHomeLayoutStore(namespace: "personal")
    @State private var editing = false
    @State private var jiggle = false
    @State private var openFolder: String?
    /// Multi-select mode: taps toggle selection instead of opening, and the
    /// delete bar below deletes the selection via the parent. Never active
    /// together with reorder (`editing`) mode.
    @State private var selecting = false
    @State private var selectedIDs: Set<String> = []

    init(apps: [PersonalLibraryApp], allAppIDs: [UUID], library: PersonalAppsLibrary,
         onOpen: @escaping (PersonalLibraryApp) -> Void,
         @ViewBuilder menu: @escaping (PersonalLibraryApp) -> Menu,
         @ViewBuilder iconOverlay: @escaping (PersonalLibraryApp) -> Overlay,
         onDeleteSelected: @escaping ([PersonalLibraryApp]) -> Void = { _ in }) {
        self.apps = apps; self.allAppIDs = allAppIDs; self.library = library
        self.onOpen = onOpen; self.menu = menu; self.iconOverlay = iconOverlay
        self.onDeleteSelected = onDeleteSelected
    }

    private var visibleIDs: Set<String> { Set(apps.map { $0.id.uuidString }) }
    private func app(_ id: String) -> PersonalLibraryApp? { apps.first { $0.id.uuidString == id } }
    /// Position of a top-level item in the parent's sorted order. Folders
    /// sit where their best-ranked member sits; unknown IDs go last.
    private func sortKey(_ item: MirsaHomeItem, order: [String: Int]) -> Int {
        switch item {
        case .app(let id): return order[id] ?? .max
        case .folder(let f): return f.appIDs.compactMap { order[$0] }.min() ?? .max
        }
    }
    private func reconcile() {
        store.reconcile(visible: apps.map { $0.id.uuidString }, all: allAppIDs.map(\.uuidString))
        // Deleted (or newly hidden) apps drop out of the selection.
        selectedIDs = selectedIDs.intersection(Set(apps.filter { $0.projectPolicy.allowsMutation }.map { $0.id.uuidString }))
    }
    private func startEditing() {
        guard !editing else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        withAnimation { editing = true; selecting = false; selectedIDs.removeAll() }
        jiggle = false
        DispatchQueue.main.async { jiggle = true }
    }
    private var allVisibleSelected: Bool { !selectableApps.isEmpty && selectedIDs.count == selectableApps.count }
    private var selectableApps: [PersonalLibraryApp] { apps.filter { $0.projectPolicy.allowsMutation } }
    private var selectedApps: [PersonalLibraryApp] { apps.filter { selectedIDs.contains($0.id.uuidString) } }
    private func toggleSelect(_ a: PersonalLibraryApp) {
        guard a.projectPolicy.allowsMutation else { return }
        let id = a.id.uuidString
        withAnimation { if selectedIDs.contains(id) { selectedIDs.remove(id) } else { selectedIDs.insert(id) } }
    }
    private func startSelecting() {
        guard !selecting else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        withAnimation { editing = false; jiggle = false; selecting = true }
    }
    private func stopSelecting() {
        withAnimation { selecting = false; selectedIDs.removeAll() }
    }
    private func selectAllVisible() {
        withAnimation { selectedIDs = allVisibleSelected ? [] : Set(selectableApps.map { $0.id.uuidString }) }
    }

    /// Display items in the parent's sorted order (#46): the layout store's
    /// manual order only breaks ties; a folder sits where its best-ranked
    /// member sits. Without this the grid kept the store's order and the
    /// sort menu only moved the checkmark.
    private var displayItems: [MirsaHomeItem] {
        let order = Dictionary(uniqueKeysWithValues: apps.enumerated().map { ($1.id.uuidString, $0) })
        return store.layout.displayItems(visible: visibleIDs).sorted { sortKey($0, order: order) < sortKey($1, order: order) }
    }

    /// Header row while reordering or multi-selecting (#49: split out of
    /// `body` so the compiler type-checks it on its own).
    @ViewBuilder private var headerView: some View {
        if editing {
            HStack {
                Spacer()
                Button { withAnimation { editing = false } } label: {
                    Text(tr("Done", "تم")).fontWeight(.semibold).padding(.horizontal, 16).frame(height: 36)
                        .background(MirsaPalette.textPrimary.opacity(0.2), in: Capsule())
                }
            }
        } else if selecting {
            HStack {
                Button { selectAllVisible() } label: {
                    Text(allVisibleSelected ? tr("Deselect all", "إلغاء تحديد الكل") : tr("Select all", "تحديد الكل"))
                        .fontWeight(.semibold).padding(.horizontal, 16).frame(height: 36)
                        .background(.white.opacity(0.2), in: Capsule())
                }
                Spacer()
                Text("\(selectedIDs.count) \(tr("selected", "محددة"))")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.white.opacity(0.8))
                Spacer()
                Button { stopSelecting() } label: {
                    Text(tr("Cancel", "إلغاء")).fontWeight(.semibold).padding(.horizontal, 16).frame(height: 36)
                        .background(.white.opacity(0.2), in: Capsule())
                }
            }
        }
    }

    @ViewBuilder private var gridView: some View {
        MirsaHomeItemsGrid(store: store, items: displayItems, editing: editing, jiggle: jiggle,
                           onOpenFolder: { id in withAnimation(.easeOut(duration: 0.2)) { openFolder = id } },
                           tile: { id in if let a = app(id) { tile(a) } },
                           icon: { id in if let a = app(id) { PersonalHomeIcon(app: a, library: library) } })
        MirsaHomeEndZone(store: store, editing: editing)
    }

    /// Bulk-delete bar: only while something is selected, gone when empty.
    @ViewBuilder private var deleteBar: some View {
        if selecting && !selectedIDs.isEmpty {
            VStack {
                Spacer()
                Button { onDeleteSelected(selectedApps) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "trash")
                        Text(tr("Delete", "حذف") + " (\(selectedIDs.count))").fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity).frame(height: 48)
                    .background(MirsaPalette.danger, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .disabled(selectedApps.contains { !$0.projectPolicy.allowsMutation })
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            }
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    /// Bottom inset while the bulk-delete bar floats above the grid (#50:
    /// hoisted out of `body` — the compiler timed out type-checking it inline).
    private var bottomPad: CGFloat { (selecting && !selectedIDs.isEmpty) ? 64 : 0 }
    /// App IDs in the parent's order, hoisted out of `body` (#50): used by
    /// the grid animation and the reconcile watcher.
    private var appIDs: [UUID] { apps.map(\.id) }
    /// App UUID strings in the parent's order, for the folder overlay.
    private var appIDStrings: [String] { apps.map { $0.id.uuidString } }

    /// The open folder's overlay, hoisted out of `body` (#50) with the
    /// closures written with explicit types.
    @ViewBuilder private func folderOverlay(_ fid: String) -> some View {
        let closeOverlay: () -> Void = { withAnimation(.easeOut(duration: 0.2)) { openFolder = nil } }
        MirsaFolderOverlay(store: store, folderID: fid, visible: visibleIDs, order: appIDStrings,
                                  onClose: closeOverlay,
                                  tile: { (id: String) in if let a = app(id) { tile(a) } })
    }

    var body: some View {
        ZStack {
            ScrollView {
                VStack(spacing: 12) {
                    headerView
                    gridView
                }
                .padding(16)
                // Room for the floating delete bar so it never covers the last row.
                .padding(.bottom, bottomPad)
                .animation(.easeInOut(duration: 0.25), value: appIDs)
            }
            if let fid = openFolder {
                folderOverlay(fid)
            }
            deleteBar
        }
        .onAppear(perform: reconcile)
        .onChange(of: appIDs) { _, _ in reconcile() }
        .onChange(of: apps.map { $0.projectPolicy }) { _, _ in reconcile() }
        .onChange(of: allAppIDs) { _, _ in reconcile() }
        .environment(\.layoutDirection, .leftToRight)
    }

    private func tile(_ a: PersonalLibraryApp) -> some View {
        MirsaHomeTileShell(appID: a.id.uuidString, name: a.name, enabled: !editing,
                           onTap: { selecting ? toggleSelect(a) : onOpen(a) }) {
            VStack(spacing: 8) {
                PersonalHomeIcon(app: a, library: library)
                    .frame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay { MirsaHomeOperationBadge(appID: a.id.uuidString) }
                    .overlay { iconOverlay(a) }
                    .overlay(alignment: .topLeading) { if a.projectPolicy.isLocked { PersonalProjectLockBadge() } }
                    .overlay(alignment: .topTrailing) { if selecting { selectionBadge(for: a) } }
                    .overlay {
                        if selecting && selectedIDs.contains(a.id.uuidString) {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .stroke(MirsaPalette.accent, lineWidth: 2.5)
                        }
                    }
                    .shadow(color: .black.opacity(0.2), radius: 6, y: 4)
                Text(a.name).font(.system(size: 13, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity).frame(height: 110)
        }
        .rotationEffect(.degrees(editing ? (jiggle ? 1.6 : -1.6) : 0))
        .animation(editing ? .easeInOut(duration: 0.12).repeatForever(autoreverses: true) : .default, value: jiggle)
        .modifier(MirsaEditLongPress(editing: editing || selecting) { startEditing() })
        .modifier(MirsaHomeContextMenu(editing: editing || selecting) {
            Button { startSelecting() } label: {
                Label(tr("Select", "تحديد"), systemImage: "checkmark.circle")
            }
            Button { startEditing() } label: {
                Label(tr("Arrange apps", "ترتيب التطبيقات"), systemImage: "square.grid.3x3")
            }
            Divider()
            menu(a)
        })
    }

    /// Checkmark badge shown on every icon while selecting: accent-filled with
    /// a check when selected, an empty ring otherwise.
    private func selectionBadge(for a: PersonalLibraryApp) -> some View {
        let selected = selectedIDs.contains(a.id.uuidString)
        return ZStack {
            Circle().fill(selected ? MirsaPalette.accent : Color.black.opacity(0.45))
            Circle().stroke(.white.opacity(selected ? 0 : 0.8), lineWidth: 1.5)
            if selected {
                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
            }
        }
        .frame(width: 24, height: 24)
        .offset(x: 6, y: -6)
        .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
        .accessibilityHidden(true)
    }
}

extension PersonalAppsHome where Overlay == EmptyView {
    init(apps: [PersonalLibraryApp], allAppIDs: [UUID], library: PersonalAppsLibrary,
         onOpen: @escaping (PersonalLibraryApp) -> Void,
         @ViewBuilder menu: @escaping (PersonalLibraryApp) -> Menu,
         onDeleteSelected: @escaping ([PersonalLibraryApp]) -> Void = { _ in }) {
        self.init(apps: apps, allAppIDs: allAppIDs, library: library, onOpen: onOpen, menu: menu,
                  iconOverlay: { _ in EmptyView() }, onDeleteSelected: onDeleteSelected)
    }
}

private struct PersonalHomeIcon: View {
    let app: PersonalLibraryApp
    @ObservedObject var library: PersonalAppsLibrary
    @State private var image: UIImage?
    private var cached: UIImage? { MirsaIconCache.image(id: app.id.uuidString, path: library.iconURL(app).path) }
    var body: some View {
        let shown = cached ?? image
        Group {
            if let image = shown { Image(uiImage: image).resizable().scaledToFill() }
            else { Color.indigo.overlay(Text(String(app.name.prefix(1))).font(.title3.bold())) }
        }
        .task(id: app.id) {
            if let c = cached { image = c }
            if image == nil { image = library.icon(for: app) }
            if let refreshed = await library.ensureIcon(for: app) { image = refreshed }
        }
    }
}
