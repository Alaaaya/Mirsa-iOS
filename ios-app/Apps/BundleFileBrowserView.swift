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
    enum CreateKind { case folder, file }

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
            Section(directory.isEmpty ? MirsaTr.lit("App bundle") : directory) {
                ForEach(entries) { e in row(e) }
            }
            if let error { Section { Text(error).foregroundStyle(.red).font(.footnote) } }
        }.mirsaListBackground()
        .navigationTitle(directory.isEmpty ? MirsaTr.lit("Files") : BundlePath.lastComponent(directory))
        .toolbar {
            ToolbarItemGroup {
                NavigationLink { BundleSearchView(manager: manager, directory: directory, onChange: onChange) } label: { Image(systemName: "magnifyingglass") }
                Menu {
                    Button { createName = ""; creating = .folder } label: { Label(MirsaTr.ft("New folder"), systemImage: "folder.badge.plus") }
                    Button { createName = ""; creating = .file } label: { Label(MirsaTr.ft("New file"), systemImage: "doc.badge.plus") }
                    Button { importing = true } label: { Label(MirsaTr.ft("Import file"), systemImage: "square.and.arrow.down") }
                    if hasClipboard, let p = BundleFileManager.Clipboard.path {
                        Button { paste(p) } label: { Label(MirsaTr.ft("Paste here"), systemImage: "doc.on.clipboard") }
                    }
                } label: { Image(systemName: "plus.circle") }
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
    }

    @ViewBuilder private func row(_ e: BundleEntry) -> some View {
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
        do { entries = try manager.list(directory) } catch { self.error = String(describing: error) }
        var counts: [String: Int] = [:]
        for e in entries where e.kind == .directory {
            if let kids = try? manager.list(e.path) { counts[e.path] = kids.count }
        }
        folderCounts = counts
    }
}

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
