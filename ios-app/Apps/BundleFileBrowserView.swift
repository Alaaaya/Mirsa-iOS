import SwiftUI
import ImageIO

/// Self-contained file browser for an extracted bundle. Embed with:
/// BundleFileBrowserView(manager: m, onChange: { persist(m.overlay) })
struct BundleFileBrowserView: View {
    let manager: BundleFileManager
    var directory: String = ""
    var onChange: () -> Void = {}
    @State private var entries: [BundleEntry] = []
    @State private var error: String?
    @State private var confirmDelete: BundleEntry?
    @State private var renaming: BundleEntry?
    @State private var newName = ""
    @State private var importing = false
    @State private var revision = 0
    @State private var creating: CreateKind?
    @State private var createName = ""
    @State private var hasClipboard = BundleFileManager.Clipboard.path != nil
    /// Direct-child counts for folder rows ("12 عنصر"), loaded with the listing.
    @State private var folderCounts: [String: Int] = [:]
    /// Long file-tool work (install / import / sign / package) + its result.
    @State private var busy = false
    @State private var notice: String?
    @State private var hexTarget: HexTarget?
    @State private var dumpTarget: DumpTarget?
    enum CreateKind { case folder, file }

    // MARK: - Patch #63: file manager (multi-select, sort, hidden, downloads)
    @State private var selecting = false
    @State private var selected: Set<String> = []
    @AppStorage("mirsa.files.sort") private var sortRaw = "name"
    @AppStorage("mirsa.files.showHidden") private var showHidden = false
    @State private var entryDates: [String: Date] = [:]
    @State private var showLinkSheet = false
    @State private var showWebDAV = false
    @State private var showDownloads = false
    @State private var showWiFi = false
    @State private var confirmDeleteSelected = false

    private enum FileSort: String, CaseIterable { case name, size, date, type }
    private var sortOrder: FileSort { FileSort(rawValue: sortRaw) ?? .name }

    var body: some View {
        List {
            if !manager.overlay.isEmpty {
                Section(MirsaTr.lit("Staged (applied at signing)")) {
                    ForEach(Array(manager.overlay.ops.enumerated()), id: \.offset) { i, op in
                        Text(op.summary).font(.footnote)
                            .swipeActions { Button(MirsaTr.lit("Undo")) { manager.unstage(at: i); reload() }.tint(.orange) }
                    }
                }
            }
            if busy {
                Section { HStack { ProgressView(); Text(MirsaTr.ft("Working…")).font(.footnote).foregroundStyle(.secondary) } }
            }
            if let notice {
                Section { Text(notice).font(.footnote).foregroundStyle(.green) }
            }
            Section(directory.isEmpty ? MirsaTr.lit("App bundle") : directory) {
                ForEach(entries) { e in row(e) }
            }
            if let error { Section { Text(error).foregroundStyle(.red).font(.footnote) } }
        }.mirsaListBackground()
        .navigationTitle(directory.isEmpty ? MirsaTr.lit("Files") : BundlePath.lastComponent(directory))
        .toolbar {
            ToolbarItemGroup {
                NavigationLink { BundleSearchView(manager: manager, directory: directory, onChange: onChange) } label: { Image(systemName: "magnifyingglass") }
                // Patch #63: download (link / WebDAV / downloads page).
                Menu {
                    Button { showLinkSheet = true } label: { Label(MirsaTr.ft("Enter link"), systemImage: "link") }
                    Button { showWebDAV = true } label: { Label(MirsaTr.ft("Remote WebDAV"), systemImage: "server.rack") }
                    Button { showDownloads = true } label: { Label(MirsaTr.ft("Downloads"), systemImage: "arrow.down.circle") }
                } label: { Image(systemName: "arrow.down.circle") }
                // Patch #63: the create/import actions moved here from the
                // old "+" menu, next to multi-select, sort and hidden files,
                // so there is one "more" menu and no duplicated items.
                Menu {
                    Button { selecting = true; selected = [] } label: { Label(MirsaTr.ft("Select"), systemImage: "checkmark.circle") }
                    Button { createName = ""; creating = .folder } label: { Label(MirsaTr.ft("New folder"), systemImage: "folder.badge.plus") }
                    Button { createName = ""; creating = .file } label: { Label(MirsaTr.ft("New file"), systemImage: "doc.badge.plus") }
                    Button { importing = true } label: { Label(MirsaTr.ft("Import file"), systemImage: "square.and.arrow.down") }
                    if hasClipboard, let p = BundleFileManager.Clipboard.path {
                        Button { paste(p) } label: { Label(MirsaTr.ft("Paste here"), systemImage: "doc.on.clipboard") }
                    }
                    Menu(MirsaTr.ft("Sort")) {
                        sortButton(.name, MirsaTr.ft("Sort by name"))
                        sortButton(.size, MirsaTr.ft("Sort by size"))
                        sortButton(.date, MirsaTr.ft("Sort by date"))
                        sortButton(.type, MirsaTr.ft("Sort by type"))
                    }
                    Toggle(MirsaTr.ft("Show hidden"), isOn: $showHidden)
                } label: { Image(systemName: "ellipsis.circle") }
                // Patch #63: Wi-Fi transfer from a computer (existing server).
                Button { showWiFi = true } label: { Image(systemName: "wifi") }
            }
            if selecting {
                ToolbarItemGroup(placement: .bottomBar) {
                    Button(MirsaTr.ft("Select all")) { selected = Set(entries.map(\.path)) }
                    Spacer()
                    Text(MirsaTr.ft("%d selected", selected.count))
                        .font(.footnote).foregroundStyle(.secondary)
                    Spacer()
                    if !selected.isEmpty {
                        ShareLink(items: selectedURLs) {
                            Label(MirsaTr.ft("Share"), systemImage: "square.and.arrow.up")
                        }
                    }
                    Button(MirsaTr.ft("Delete"), role: .destructive) { confirmDeleteSelected = true }
                        .disabled(selected.isEmpty)
                    Button(MirsaTr.ft("Cancel")) { selecting = false; selected = [] }
                }
            }
        }
        .alert(creating == .folder ? MirsaTr.ft("New folder") : MirsaTr.ft("New file"), isPresented: Binding(get: { creating != nil }, set: { if !$0 { creating = nil } })) {
            TextField(MirsaTr.lit("Name"), text: $createName)
            Button(MirsaTr.ft("Create")) {
                let kind = creating
                run { if kind == .folder { try manager.stageMakeDirectory(in: directory, name: createName) } else { try manager.stageNewFile(in: directory, name: createName) } }
            }
            Button(MirsaTr.lit("Cancel"), role: .cancel) {}
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item]) { result in
            guard case let .success(url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource(); defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            run { try manager.stageImport(from: url, intoDirectory: directory) }
        }
        .alert(MirsaTr.lit("Delete?"), isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            Button(MirsaTr.lit("Delete when signing"), role: .destructive) { if let e = confirmDelete { run { try manager.stageDelete(e.path) } } }
            Button(MirsaTr.lit("Cancel"), role: .cancel) {}
        } message: { Text(MirsaTr.lit("The original bundle is not changed. This is only applied to the signing copy.")) }
        .alert(MirsaTr.lit("Rename"), isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField(MirsaTr.lit("Name"), text: $newName)
            Button(MirsaTr.lit("Rename")) { if let e = renaming { run { try manager.stageRename(e.path, to: newName) } } }
            Button(MirsaTr.lit("Cancel"), role: .cancel) {}
        }
        .onAppear(perform: reload)
        .sheet(item: $hexTarget) { t in
            NavigationStack {
                PagedHexEditorView(url: t.url, displayName: t.entry.name, onSaveCopy: { tmp in
                    try manager.stageImport(from: tmp, intoDirectory: directory)
                }, onSaved: { onChange(); reload() })
            }
        }
        .sheet(item: $dumpTarget) { t in
            NavigationStack { ClassDumpView(url: t.url, title: t.title) }
        }
        // Patch #63: download (link), WebDAV, downloads page, Wi-Fi transfer.
        .sheet(isPresented: $showLinkSheet) {
            MirsaFileDownloadLinkSheet { url in
                MirsaFileDownloads.shared.start(url: url, onComplete: stageDownloadedFile)
            }
        }
        .sheet(isPresented: $showWebDAV) {
            MirsaWebDAVView(onFile: stageDownloadedFile)
        }
        .sheet(isPresented: $showDownloads) {
            MirsaFileDownloadsView()
        }
        .sheet(isPresented: $showWiFi) {
            NavigationStack { WebUploadView() }
        }
        .alert(MirsaTr.ft("Delete selected"), isPresented: $confirmDeleteSelected) {
            Button(MirsaTr.ft("Delete"), role: .destructive) { deleteSelected() }
            Button(MirsaTr.ft("Cancel"), role: .cancel) {}
        } message: {
            Text(MirsaTr.ft("%d selected", selected.count))
        }
        .onChange(of: showHidden) { _ in reload() }
        .onReceive(NotificationCenter.default.publisher(for: .mirsaFileDownloadCompleted)) { _ in
            notice = MirsaTr.ft("Download finished")
            reload()
        }
    }

    @ViewBuilder private func row(_ e: BundleEntry) -> some View {
        if selecting {
            // Patch #63: in selection mode a tap toggles the row instead of
            // navigating; no context menu or swipe actions.
            Button { toggleSelection(e) } label: {
                HStack {
                    Image(systemName: selected.contains(e.path) ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected.contains(e.path) ? MirsaPalette.accent : .secondary)
                    rowLabel(e)
                }
            }
            .buttonStyle(.plain)
        } else {
            let reason = manager.protectedReason(e.path)
            Group {
            switch e.kind {
            case .directory:
                NavigationLink { BundleFileBrowserView(manager: manager, directory: e.path, onChange: onChange) } label: {
                    rowLabel(e)
                }
            case .plist, .text:
                NavigationLink { Group { if e.kind == .plist { StructuredPlistEditor(manager: manager, entry: e, onChange: { onChange(); reload() }) } else { CodeEditorView(manager: manager, entry: e, onChange: { onChange(); reload() }) } } } label: {
                    rowLabel(e)
                }
            case .binary:
                NavigationLink { BinaryFileToolsView(manager: manager, entry: e, onChange: { onChange(); reload() }) } label: {
                    rowLabel(e)
                }
            }
        }
        .contextMenu {
            // File-tool menus (patch #45): the actions depend on the type.
            if isIPA(e) {
                Button { installIPA(e) } label: { Label(MirsaTr.ft("Install"), systemImage: "arrow.down.app") }
                Button { importIPA(e) } label: { Label(MirsaTr.ft("Import to app library"), systemImage: "square.and.arrow.down.on.square") }
                Button { openHex(e) } label: { Label(MirsaTr.ft("Hex editor"), systemImage: "number") }
                Divider()
            } else if isAppFolder(e) {
                Button { signApp(e) } label: { Label(MirsaTr.ft("Sign"), systemImage: "signature") }
                Button { packageApp(e) } label: { Label(MirsaTr.ft("Package as IPA"), systemImage: "archivebox") }
                Button { dumpApp(e) } label: { Label(MirsaTr.ft("Class dump"), systemImage: "list.bullet.rectangle") }
                Divider()
            } else if e.kind != .directory {
                Button { openHex(e) } label: { Label(MirsaTr.ft("Hex editor"), systemImage: "number") }
                if isMachOFile(e) {
                    Button { dumpFile(e) } label: { Label(MirsaTr.ft("Class dump"), systemImage: "list.bullet.rectangle") }
                }
                if let url = try? manager.fileURL(of: e.path) {
                    ShareLink(item: url) { Label(MirsaTr.ft("Share"), systemImage: "square.and.arrow.up") }
                }
                if reason == nil {
                    Button(role: .destructive) { confirmDelete = e } label: { Label(MirsaTr.ft("Delete"), systemImage: "trash") }
                }
                Divider()
            } else if reason == nil {
                Button(role: .destructive) { confirmDelete = e } label: { Label(MirsaTr.ft("Delete"), systemImage: "trash") }
                Divider()
            }
            Button { BundleFileManager.Clipboard.path = e.path; BundleFileManager.Clipboard.isCut = false; hasClipboard = true } label: { Label(MirsaTr.ft("Copy"), systemImage: "doc.on.doc") }
            if reason == nil { Button { BundleFileManager.Clipboard.path = e.path; BundleFileManager.Clipboard.isCut = true; hasClipboard = true } label: { Label(MirsaTr.ft("Cut"), systemImage: "scissors") } }
            Button { run { try manager.stageZip(e.path, intoDirectory: directory) } } label: { Label(MirsaTr.ft("Compress to zip"), systemImage: "archivebox") }
            if e.kind != .directory, e.name.lowercased().hasSuffix(".zip") || e.name.lowercased().hasSuffix(".ipa") {
                Button { run { try manager.stageUnzip(e.path, intoDirectory: directory) } } label: { Label(MirsaTr.ft("Extract here"), systemImage: "archivebox.fill") }
            }
        }
        .swipeActions {
            if reason == nil {
                Button(MirsaTr.lit("Delete"), role: .destructive) { confirmDelete = e }
                Button(MirsaTr.lit("Rename")) { newName = e.name; renaming = e }.tint(.blue)
            } else { Button(MirsaTr.lit("Protected")) { error = reason }.tint(.gray) }
        }
        }
    }

    /// Name on top, size (files) or item count (folders) underneath in
    /// small type. Names stay exactly as stored; only the icon is new.
    @ViewBuilder private func rowLabel(_ e: BundleEntry) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(e.name).lineLimit(1)
                if let sub = rowSubtitle(e) {
                    Text(sub).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        } icon: {
            BundleEntryIcon(manager: manager, entry: e)
        }
    }

    private func rowSubtitle(_ e: BundleEntry) -> String? {
        if e.kind == .directory {
            guard let n = folderCounts[e.path] else { return nil }
            return MirsaTr.count(n, .item)
        }
        return ByteCountFormatter.string(fromByteCount: Int64(e.size), countStyle: .file)
    }
    private func paste(_ p: String) {
        let cut = BundleFileManager.Clipboard.isCut
        run {
            let base = BundlePath.lastComponent(p)
            var name = base, i = 1
            while manager.exists(BundlePath.join(directory, name)) && !cut {
                i += 1; name = base + " " + String(i)
            }
            if cut { try manager.stageMove(p, toDirectory: directory); BundleFileManager.Clipboard.path = nil; hasClipboard = false }
            else { try manager.stageCopy(p, toDirectory: directory, name: name) }
        }
    }
    private func run(_ work: () throws -> Void) {
        do { try work(); error = nil; onChange() } catch { self.error = String(describing: error) }
        reload()
    }
    private func reload() {
        do {
            var list = try manager.list(directory)
            if !showHidden { list = list.filter { !$0.name.hasPrefix(".") } }
            var dates: [String: Date] = [:]
            for e in list {
                if let url = try? manager.fileURL(of: e.path),
                   let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                   let date = attrs[.modificationDate] as? Date {
                    dates[e.path] = date
                }
            }
            entryDates = dates
            entries = sorted(list)
        } catch { self.error = String(describing: error) }
        var counts: [String: Int] = [:]
        for e in entries where e.kind == .directory {
            if let kids = try? manager.list(e.path) { counts[e.path] = kids.count }
        }
        folderCounts = counts
    }

    /// Patch #63: sort (name / largest first / newest first / type, folders
    /// first). The name tie-break keeps the order stable.
    private func sorted(_ list: [BundleEntry]) -> [BundleEntry] {
        let byName: (BundleEntry, BundleEntry) -> Bool = {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        switch sortOrder {
        case .name:
            return list.sorted(by: byName)
        case .size:
            return list.sorted { $0.size == $1.size ? byName($0, $1) : $0.size > $1.size }
        case .date:
            return list.sorted {
                let d0 = entryDates[$0.path] ?? .distantPast
                let d1 = entryDates[$1.path] ?? .distantPast
                return d0 == d1 ? byName($0, $1) : d0 > d1
            }
        case .type:
            return list.sorted {
                let k0 = kindOrder($0.kind), k1 = kindOrder($1.kind)
                return k0 == k1 ? byName($0, $1) : k0 < k1
            }
        }
    }

    private func kindOrder(_ kind: BundleFileKind) -> Int {
        switch kind {
        case .directory: return 0
        case .plist: return 1
        case .text: return 2
        case .binary: return 3
        }
    }

    // MARK: - Patch #63 helpers

    private func sortButton(_ order: FileSort, _ label: String) -> some View {
        Button {
            sortRaw = order.rawValue
            reload()
        } label: {
            HStack {
                Text(label)
                if sortOrder == order { Image(systemName: "checkmark") }
            }
        }
    }

    private func toggleSelection(_ e: BundleEntry) {
        if selected.contains(e.path) { selected.remove(e.path) }
        else { selected.insert(e.path) }
    }

    /// URLs of the selected entries (files only — folders cannot be shared).
    private var selectedURLs: [URL] {
        entries.filter { selected.contains($0.path) && $0.kind != .directory }
            .compactMap { try? manager.fileURL(of: $0.path) }
    }

    /// Deletes the selected entries (protected ones are skipped and reported).
    private func deleteSelected() {
        var failures: [String] = []
        for path in selected {
            do { try manager.stageDelete(path) }
            catch { failures.append(path) }
        }
        if !failures.isEmpty {
            error = MirsaTr.ft("Could not delete %d item(s)", failures.count)
        }
        selecting = false
        selected = []
        onChange()
        reload()
    }

    /// Stages a downloaded file (link or WebDAV) into this folder. On failure
    /// the file falls back to Download Inbox so it is not lost. The caller
    /// (the download manager) owns the temp file until this runs.
    private func stageDownloadedFile(_ file: URL) {
        let name = file.lastPathComponent
        do {
            try manager.stageImport(from: file, intoDirectory: directory)
            onChange()
            try? FileManager.default.removeItem(at: file)
        } catch {
            let inbox = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Download Inbox", isDirectory: true)
            try? FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
            let dest = inbox.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: dest.path) {
                try? FileManager.default.removeItem(at: dest)
            }
            try? FileManager.default.moveItem(at: file, to: dest)
        }
    }

    // MARK: - file tools (patch #45)

    private func isIPA(_ e: BundleEntry) -> Bool {
        e.kind != .directory && e.name.lowercased().hasSuffix(".ipa")
    }
    private func isAppFolder(_ e: BundleEntry) -> Bool {
        e.kind == .directory && e.name.lowercased().hasSuffix(".app")
    }
    /// A loose Mach-O file: a dylib, or an extensionless binary (the main
    /// executable usually has no extension). Anything else reports
    /// "not a Mach-O" in the dump view instead of crashing.
    private func isMachOFile(_ e: BundleEntry) -> Bool {
        guard e.kind == .binary else { return false }
        let ext = (e.name as NSString).pathExtension.lowercased()
        return ext == "dylib" || ext.isEmpty
    }

    private func openHex(_ e: BundleEntry) {
        run { hexTarget = HexTarget(entry: e, url: try manager.fileURL(of: e.path)) }
    }
    private func dumpFile(_ e: BundleEntry) {
        run { dumpTarget = DumpTarget(url: try manager.fileURL(of: e.path), title: e.name) }
    }
    /// Class dump of an .app folder targets its main executable
    /// (CFBundleExecutable in its Info.plist).
    private func dumpApp(_ e: BundleEntry) {
        run {
            let appURL = try manager.fileURL(of: e.path)
            let info = try IPAEditorService.info(in: appURL)
            guard let exe = info["CFBundleExecutable"] as? String, !exe.isEmpty else {
                throw BundleFileError.notFound("CFBundleExecutable")
            }
            let binaryURL = appURL.appendingPathComponent(exe)
            guard FileManager.default.isReadableFile(atPath: binaryURL.path) else {
                throw BundleFileError.notFound(exe)
            }
            dumpTarget = DumpTarget(url: binaryURL, title: e.name)
        }
    }

    /// Long work (install / import / sign / package) with a busy indicator
    /// and a green success line; errors land in the red section as usual.
    private func runAsync(_ work: @escaping () async throws -> String?) {
        busy = true; notice = nil; error = nil
        Task {
            do {
                if let msg = try await work() { notice = msg }
                onChange()
            } catch { self.error = String(describing: error) }
            busy = false
            reload()
        }
    }

    /// Installs a signed IPA straight from the bundle (unsigned IPAs fail
    /// with a clear message from the installer itself).
    private func installIPA(_ e: BundleEntry) {
        runAsync {
            let url = try self.manager.fileURL(of: e.path)
            try await CertificateOTA.installSignedArchive(url: url)
            return MirsaTr.ft("iOS installer opened — finish the install on screen.")
        }
    }

    /// Imports an IPA into the app library (Projects) without installing it.
    private func importIPA(_ e: BundleEntry) {
        runAsync {
            let url = try self.manager.fileURL(of: e.path)
            try await PersonalAppsLibrary.shared.add(url, signed: false)
            return MirsaTr.ft("Added to the app library (Projects).")
        }
    }

    /// "Sign" for an .app folder: package it as an IPA and add it as a new
    /// project. Signing itself happens in the project detail view, one tap
    /// away — the browser has no signing UI of its own.
    private func signApp(_ e: BundleEntry) {
        runAsync {
            let ipa = try await Task.detached { try self.manager.packageIPA(appPath: e.path) }.value
            defer { try? FileManager.default.removeItem(at: ipa) }
            try await PersonalAppsLibrary.shared.add(ipa, signed: false)
            return MirsaTr.ft("Added to Projects — open it there to sign it.")
        }
    }

    /// Packages an .app folder as Payload/<name>.app and stages the .ipa
    /// next to it in this directory.
    private func packageApp(_ e: BundleEntry) {
        runAsync {
            let ipa = try await Task.detached { try self.manager.packageIPA(appPath: e.path) }.value
            defer { try? FileManager.default.removeItem(at: ipa) }
            let name = String(e.name.dropLast(4)) + ".ipa"
            try self.manager.stageImport(from: ipa, intoDirectory: self.directory, name: name)
            return MirsaTr.ft("Saved %@", name)
        }
    }
}

private struct HexTarget: Identifiable { let entry: BundleEntry; let url: URL; var id: String { entry.path } }
private struct DumpTarget: Identifiable { let url: URL; let title: String; var id: String { url.path } }

/// Type-coloured row icon (patch #7): images purple, folders blue,
/// plist/JSON orange, executables and libraries red, text grey, the rest
/// light blue. Image files show a small preview of the image itself
/// (downsampled via ImageIO, never a full decode); a purple photo glyph
/// is the fallback when no preview loads.
private struct BundleEntryIcon: View {
    let manager: BundleFileManager
    let entry: BundleEntry
    @State private var thumbnail: UIImage?
    @State private var loadedPath: String?

    private enum IconKind { case image, folder, plist, executable, text, other }

    private var kind: IconKind {
        if entry.kind == .directory {
            return entry.name.lowercased().hasSuffix(".framework") ? .executable : .folder
        }
        let ext = (entry.name as NSString).pathExtension.lowercased()
        if ["png", "jpg", "jpeg", "gif", "webp", "heic", "tif", "tiff", "bmp", "ico"].contains(ext) { return .image }
        if ext == "plist" || ext == "json" || entry.kind == .plist { return .plist }
        if ["dylib", "a", "o", "so", "bin"].contains(ext) { return .executable }
        if entry.kind == .binary && ext.isEmpty { return .executable }
        if entry.kind == .text { return .text }
        return .other
    }

    private var color: Color {
        switch kind {
        case .image: return .purple
        case .folder: return .blue
        case .plist: return .orange
        case .executable: return .red
        case .text: return .gray
        case .other: return Color(red: 0.4, green: 0.7, blue: 1.0)
        }
    }

    private var systemImage: String {
        switch kind {
        case .image: return "photo"
        case .folder: return "folder.fill"
        case .plist: return "curlybraces"
        case .executable: return "gearshape.fill"
        case .text: return "doc.text"
        case .other: return "diamond"
        }
    }

    var body: some View {
        ZStack {
            if let thumbnail {
                Image(uiImage: thumbnail).resizable().scaledToFill()
            } else {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(color.opacity(0.22))
                Image(systemName: systemImage).font(.system(size: 20, weight: .semibold)).foregroundStyle(color)
            }
        }
        .frame(width: 44, height: 44)
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .task(id: entry.path) {
            guard kind == .image, loadedPath != entry.path else { return }
            thumbnail = await Self.loadThumbnail(manager: manager, entry: entry)
            loadedPath = entry.path
        }
        .accessibilityHidden(true)
    }

    /// ImageIO downsamples to 88px without decoding the full image, and
    /// the read is capped at 8 MiB, so a huge bundle image cannot spike
    /// memory. The overlay-aware URL shows a staged replacement image.
    private static func loadThumbnail(manager: BundleFileManager, entry: BundleEntry) async -> UIImage? {
        await Task.detached {
            guard let url = try? manager.fileURL(of: entry.path),
                  let data = try? BundleFileManager.readLimited(url, 8 * 1024 * 1024),
                  let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 88,
                kCGImageSourceCreateThumbnailWithTransform: true
            ]
            guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            return UIImage(cgImage: cg)
        }.value
    }
}

struct BundleFileEditorView: View {
    let manager: BundleFileManager
    let entry: BundleEntry
    var onChange: () -> Void = {}
    @State private var text = ""
    @State private var format: PropertyListSerialization.PropertyListFormat = .xml
    @State private var message: String?
    @State private var warnings: [String] = []
    @State private var showWarnings = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading) {
            if entry.kind == .plist { Text(format == .binary ? MirsaTr.lit("Binary plist (saved as binary, shown as XML)") : MirsaTr.lit("XML plist")).font(.caption).foregroundStyle(.secondary).padding(.horizontal) }
            TextEditor(text: $text).font(.system(.footnote, design: .monospaced)).autocorrectionDisabled().textInputAutocapitalization(.never)
            if let message { Text(message).font(.footnote).foregroundStyle(.red).padding(.horizontal) }
        }
        .navigationTitle(entry.name)
        .toolbar { Button(MirsaTr.lit("Edit")) { save() } }
        .alert(MirsaTr.lit("Staged with warnings"), isPresented: $showWarnings) {
            Button(MirsaTr.lit("OK")) { dismiss() }
        } message: { Text(warnings.joined(separator: "\n")) }
        .onAppear(perform: load)
    }
    private func load() {
        do {
            switch try manager.read(entry.path) {
            case let .plist(d): format = d.format; text = try d.xmlText()
            case let .text(t): text = t
            default: message = MirsaTr.lit("Not editable.")
            }
        } catch { message = String(describing: error) }
    }
    private func save() {
        do {
            let w = entry.kind == .plist
                ? try manager.stageWrite(entry.path, plist: try PlistDocument(xmlText: text, preserving: format))
                : try manager.stageWrite(entry.path, text: text)
            onChange()
            if w.isEmpty { dismiss() } else { warnings = w; showWarnings = true }
        } catch { message = String(describing: error) }
    }
}
