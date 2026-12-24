import SwiftUI
import Network
import UIKit

// MARK: - Downloads library: every imported IPA is kept (last 2 versions per app)

struct DownloadItem: Codable, Identifiable, Hashable {
    var id: String { bundleID + "/" + version }
    let bundleID: String
    let name: String
    let version: String
    let size: Int64
    let date: Date
}

@MainActor
final class DownloadsLibrary: ObservableObject {
    static let shared = DownloadsLibrary()
    static let keepPerApp = 2
    @Published private(set) var items: [DownloadItem] = []

    static var root: URL {
        let u = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    private static func safe(_ s: String) -> String {
        s.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
    }
    static func folder(_ bid: String, _ version: String) -> URL {
        root.appendingPathComponent(safe(bid), isDirectory: true).appendingPathComponent(safe(version), isDirectory: true)
    }
    static func ipaURL(_ i: DownloadItem) -> URL { folder(i.bundleID, i.version).appendingPathComponent("\(safe(i.name))-\(safe(i.version)).ipa") }
    static func iconURL(_ i: DownloadItem) -> URL { folder(i.bundleID, i.version).appendingPathComponent("icon.png") }

    init() { reload() }

    func reload() {
        let fm = FileManager.default
        var out: [DownloadItem] = []
        for app in (try? fm.contentsOfDirectory(at: Self.root, includingPropertiesForKeys: nil)) ?? [] {
            for ver in (try? fm.contentsOfDirectory(at: app, includingPropertiesForKeys: nil)) ?? [] {
                if let d = try? Data(contentsOf: ver.appendingPathComponent("meta.json")),
                   let i = try? JSONDecoder().decode(DownloadItem.self, from: d),
                   fm.fileExists(atPath: Self.ipaURL(i).path) {
                    out.append(i)
                }
            }
        }
        items = out.sorted { $0.date > $1.date }
    }

    /// Keep a copy of an imported IPA. Ignored when the file already lives in the library.
    func add(ipa: URL, bundleID: String, name: String, version: String, size: Int64, icon: UIImage?) {
        let fm = FileManager.default
        if ipa.standardizedFileURL.path.hasPrefix(Self.root.standardizedFileURL.path) { return }
        let item = DownloadItem(bundleID: bundleID, name: name, version: version, size: size, date: Date())
        let dir = Self.folder(bundleID, version)
        try? fm.removeItem(at: dir)
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try fm.copyItem(at: ipa, to: Self.ipaURL(item))
            if let png = icon?.pngData() { try? png.write(to: Self.iconURL(item)) }
            try JSONEncoder().encode(item).write(to: dir.appendingPathComponent("meta.json"))
        } catch {
            try? fm.removeItem(at: dir)
            return
        }
        // Prune: newest `keepPerApp` versions of this app.
        reload()
        let mine = items.filter { $0.bundleID == bundleID }.sorted { $0.date > $1.date }
        for old in mine.dropFirst(Self.keepPerApp) { try? fm.removeItem(at: Self.folder(old.bundleID, old.version)) }
        reload()
    }

    func remove(_ i: DownloadItem) {
        try? FileManager.default.removeItem(at: Self.folder(i.bundleID, i.version))
        reload()
    }

    var totalSize: Int64 { items.reduce(0) { $0 + $1.size } }
}

struct DownloadsList: View {
    @ObservedObject var lib = DownloadsLibrary.shared
    @ObservedObject var store: AppsStore
    @State private var hexItem: DownloadItem?
    @State private var notice: String?
    // Patch #68 — native swipe actions + selection mode. Delete removes the
    // IPA folder only (IPA + meta + icon); the installed app is untouched.
    @State private var selecting = false
    @State private var selected: Set<String> = []
    @State private var deleting: DownloadItem?
    @State private var deletingMany: [DownloadItem]?

    var body: some View {
        if lib.items.isEmpty {
            ContentUnavailableView {
                Label(tr("No downloads yet", "ما في تنزيلات لسا"), systemImage: "arrow.down.circle").foregroundStyle(MirsaPalette.textPrimary)
            } description: {
                Text(tr("Every IPA you install from a source or a file is kept here, the last two versions of each app.",
                        "كل IPA بتنصّبه من سورس أو ملف بينحفظ هون، آخر نسختين من كل تطبيق."))
                    .foregroundStyle(MirsaPalette.textPrimary.opacity(0.7))
            }
            .padding(.vertical, 30)
            .frame(maxWidth: .infinity)
            .appsGlass(cornerRadius: 28)
        } else {
            VStack(spacing: 0) {
                if selecting { selectionBar } else { selectButton }
                List {
                    ForEach(lib.items) { i in
                        row(i)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                            // Patch #68 — native swipe actions: Share (purple)
                            // on the leading edge, Delete (red) on the trailing
                            // edge. A full swipe runs Delete (confirmation first).
                            .swipeActions(edge: .leading, allowsFullSwipe: false) {
                                Button { share(i) } label: {
                                    Label(tr("Share", "مشاركة"), systemImage: "square.and.arrow.up")
                                }
                                .tint(MirsaPalette.accent)
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) { deleting = i } label: {
                                    Label(tr("Delete", "حذف"), systemImage: "trash")
                                }
                            }
                    }
                    Text(tr("Total ", "المجموع ") + ByteCountFormatter.string(fromByteCount: lib.totalSize, countStyle: .file))
                        .font(.caption).foregroundStyle(MirsaPalette.textPrimary.opacity(0.5))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .scrollIndicators(.hidden)
                // Patch #68 — pull the list down to reveal the selection bar.
                .refreshable { selecting = true }
            }
            .sheet(item: $hexItem) { i in
                NavigationStack {
                    PagedHexEditorView(url: DownloadsLibrary.ipaURL(i), displayName: i.name, onSaveCopy: { tmp in
                        let dir = DownloadsLibrary.folder(i.bundleID, i.version)
                        let dest = dir.appendingPathComponent(tmp.lastPathComponent)
                        guard !FileManager.default.fileExists(atPath: dest.path) else {
                            throw BundleFileError.alreadyExists(tmp.lastPathComponent)
                        }
                        try FileManager.default.copyItem(at: tmp, to: dest)
                    }, onSaved: {
                        notice = tr("Saved a copy next to the original file.", "انحفظت نسخة جنب الملف الأصلي.")
                    })
                }
            }
            .alert(tr("Mirsa", "مرسى"), isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
                Button(tr("OK", "تمام")) {}
            } message: { Text(notice ?? "") }
            .confirmationDialog(tr("Delete this download?", "حذف هالتنزيل؟"),
                                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible, presenting: deleting) { i in
                Button(tr("Delete", "حذف"), role: .destructive) {
                    lib.remove(i); selected.remove(i.id); deleting = nil
                }
            } message: { i in
                // The IPA folder only — the installed app stays untouched.
                Text(i.name + " · " + i.version)
            }
            .confirmationDialog(tr("Delete the selected downloads?", "حذف التنزيلات المحددة؟"),
                                isPresented: Binding(get: { deletingMany != nil }, set: { if !$0 { deletingMany = nil } }),
                                titleVisibility: .visible, presenting: deletingMany) { items in
                Button(tr("Delete", "حذف") + " (\(items.count))", role: .destructive) {
                    for i in items { lib.remove(i) }
                    selected.removeAll(); selecting = false; deletingMany = nil
                }
            } message: { items in
                Text(items.prefix(3).map(\.name).joined(separator: "، ") + (items.count > 3 ? "، …" : ""))
            }
        }
    }

    /// Patch #68 — the selection bar (Select all / Delete selected / Cancel).
    /// Shown while selecting; a "Select" button in the list header enters it.
    private var selectionBar: some View {
        HStack(spacing: 10) {
            Button(tr("Select all", "تحديد الكل")) {
                selected = Set(lib.items.map(\.id))
            }
            .buttonStyle(.mirsaSecondary)
            Button {
                deletingMany = lib.items.filter { selected.contains($0.id) }
            } label: {
                Text(tr("Delete selected", "حذف المحدد") + " (\(selected.count))")
            }
            .buttonStyle(.mirsaSecondary)
            .disabled(selected.isEmpty)
            Spacer()
            Button(tr("Cancel", "إلغاء")) {
                selecting = false; selected.removeAll()
            }
            .buttonStyle(.mirsaSecondary)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    /// Patch #68 — the "Select" entry point, shown above the list when not
    /// selecting (the pull-down gesture enters it too).
    private var selectButton: some View {
        HStack {
            Spacer()
            Button(tr("Select", "تحديد")) { selecting = true }
                .buttonStyle(.mirsaSecondary)
        }
        .padding(.horizontal, 16).padding(.vertical, 6)
    }

    private func share(_ i: DownloadItem) {
        // ShareLink needs a view; the swipe action opens the share sheet
        // through the same URL the context menu shares.
        shareURL = DownloadsLibrary.ipaURL(i)
    }
    @State private var shareURL: URL?

    private func row(_ i: DownloadItem) -> some View {
        let installed = store.apps.first { $0.id == i.bundleID }
        return HStack(spacing: 12) {
            // Patch #68 — selection circle in selection mode.
            if selecting {
                Button { toggleSelect(i) } label: {
                    Image(systemName: selected.contains(i.id) ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 22))
                        .foregroundStyle(selected.contains(i.id) ? MirsaPalette.accent : .white.opacity(0.5))
                }
                .buttonStyle(.plain)
            }
            Group {
                if let img = MirsaIconCache.image(id: "download|" + i.id, path: DownloadsLibrary.iconURL(i).path) {
                    Image(uiImage: img).resizable()
                } else {
                    Image(systemName: "app.dashed").resizable().scaledToFit().padding(10).foregroundStyle(MirsaPalette.textPrimary.opacity(0.6))
                }
            }
            .frame(width: 48, height: 48)
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(i.name).font(.headline).foregroundStyle(MirsaPalette.textPrimary).lineLimit(1)
                Text("\(i.version) · " + ByteCountFormatter.string(fromByteCount: i.size, countStyle: .file)
                     + " · " + i.date.formatted(date: .abbreviated, time: .omitted))
                    .font(.caption).foregroundStyle(MirsaPalette.textPrimary.opacity(0.6)).lineLimit(1)
                if let installed {
                    Text(installed.version == i.version ? tr("Installed", "منصّب") : MirsaTr.f("installedVer", installed.version))
                        .font(.caption2.weight(.semibold)).foregroundStyle(.green.opacity(0.85))
                }
            }
            Spacer()
            Button { install(i) } label: {
                Text(installed?.version == i.version ? tr("Reinstall", "أعد") : tr("Install", "نصّب"))
                    .font(.caption.weight(.bold)).foregroundStyle(MirsaPalette.textPrimary)
                    .padding(.horizontal, 12).padding(.vertical, 7)
            }
            .buttonStyle(.mirsaPress)
            .appsGlassCapsule(tint: Color(red: 0.45, green: 0.4, blue: 1))
        }
        .padding(12)
        .appsGlass(cornerRadius: 20)
        .contentShape(Rectangle())
        .onTapGesture { if selecting { toggleSelect(i) } }
        .contextMenu {
            Button { install(i) } label: { Label(tr("Install", "نصّب"), systemImage: "arrow.down.app") }
            Button { importToLibrary(i) } label: { Label(tr("Import to app library", "استيراد لمكتبة التطبيقات"), systemImage: "square.and.arrow.down.on.square") }
            Button { hexItem = i } label: { Label(tr("Hex editor", "محرر Hex"), systemImage: "number") }
            ShareLink(item: DownloadsLibrary.ipaURL(i)) { Label(tr("Share IPA", "شارك الـIPA"), systemImage: "square.and.arrow.up") }
            Divider()
            Button(role: .destructive) { deleting = i } label: { Label(tr("Delete", "حذف"), systemImage: "trash") }
        }
        .sheet(isPresented: Binding(get: { shareURL != nil }, set: { if !$0 { shareURL = nil } })) {
            if let url = shareURL { ShareSheet(items: [url]) }
        }
    }

    private func toggleSelect(_ i: DownloadItem) {
        if selected.contains(i.id) { selected.remove(i.id) } else { selected.insert(i.id) }
    }

    private func install(_ i: DownloadItem) {
        Task { await store.importIPA(from: DownloadsLibrary.ipaURL(i)) }
    }

    /// Adds the downloaded IPA to the app library (Projects) without
    /// installing it — unlike Install, which opens the install flow.
    private func importToLibrary(_ i: DownloadItem) {
        Task {
            do {
                try await PersonalAppsLibrary.shared.add(DownloadsLibrary.ipaURL(i), signed: false)
                notice = tr("Added to the app library (Projects).", "انضاف لمكتبة التطبيقات (المشاريع).")
            } catch { notice = String(describing: error) }
        }
    }
}

// MARK: - Home Screen shortcut for a Container app (web clip profile, like LiveContainer)

@MainActor
enum HomeShortcut {
    private static var listener: NWListener?
    private static var bgTask: UIBackgroundTaskIdentifier = .invalid

    static func add(_ app: ManagedApp) -> String? {
        guard let profile = profileData(app) else { return tr("Couldn't build the shortcut.", "ما قدرت اعمل الاختصار.") }
        listener?.cancel(); listener = nil
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        guard let l = try? NWListener(using: params) else { return tr("Couldn't start the local server.", "ما قدرت شغّل السيرفر المحلي.") }
        l.newConnectionHandler = { conn in serve(conn, profile: profile) }
        l.stateUpdateHandler = { st in
            guard case .ready = st, let port = l.port?.rawValue else { return }
            Task { @MainActor in
                if let u = URL(string: "http://127.0.0.1:\(port)/\(app.id).mobileconfig") { UIApplication.shared.open(u) }
            }
        }
        bgTask = UIApplication.shared.beginBackgroundTask { endBG() }
        l.start(queue: .global())
        listener = l
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 90_000_000_000)
            listener?.cancel(); listener = nil; endBG()
        }
        return nil
    }

    private static func endBG() {
        if bgTask != .invalid { UIApplication.shared.endBackgroundTask(bgTask); bgTask = .invalid }
    }

    nonisolated private static func serve(_ conn: NWConnection, profile: Data) {
        conn.start(queue: .global())
        conn.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { _, _, _, _ in
            let head = "HTTP/1.1 200 OK\r\nContent-Type: application/x-apple-aspen-config\r\nContent-Length: \(profile.count)\r\nConnection: close\r\n\r\n"
            var body = Data(head.utf8); body.append(profile)
            conn.send(content: body, completion: .contentProcessed { _ in conn.cancel() })
        }
    }

    private static func profileData(_ app: ManagedApp) -> Data? {
        var iconData: Data?
        if let img = UIImage(contentsOfFile: AppsStore.iconURL(app.id).path) {
            let size = CGSize(width: 180, height: 180)
            let r = UIGraphicsImageRenderer(size: size, format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }())
            iconData = r.pngData { _ in img.draw(in: CGRect(origin: .zero, size: size)) }
        }
        var clip: [String: Any] = [
            "PayloadType": "com.apple.webClip.managed",
            "PayloadVersion": 1,
            "PayloadIdentifier": "com.alaa.mirsa.webclip.\(app.id)",
            "PayloadUUID": UUID().uuidString,
            "PayloadDisplayName": app.name,
            "Label": app.name,
            "URL": launchURL(for: app.id).absoluteString,
            "IsRemovable": true,
            "FullScreen": true,
            "IgnoreManifestScope": true,
        ]
        if let iconData { clip["Icon"] = iconData; clip["Precomposed"] = true }
        let root: [String: Any] = [
            "PayloadContent": [clip],
            "PayloadDisplayName": "\(app.name) · Mirsa",
            "PayloadDescription": MirsaTr.f("opens", app.name),
            "PayloadIdentifier": "com.alaa.mirsa.shortcut.\(app.id)",
            "PayloadType": "Configuration",
            "PayloadUUID": UUID().uuidString,
            "PayloadVersion": 1,
            "PayloadRemovalDisallowed": false,
        ]
        return try? PropertyListSerialization.data(fromPropertyList: root, format: .xml, options: 0)
    }

    /// Mirsa-only scheme. The Setup app never registers it, so a Home Screen
    /// shortcut can't open Setup by mistake. Legacy "mirsa" links still parse.
    static let launchScheme = "mirsa-container"

    static func launchURL(for id: String) -> URL {
        var c = URLComponents()
        c.scheme = launchScheme; c.host = "launch"
        c.queryItems = [URLQueryItem(name: "bundle", value: id)]
        return c.url!
    }

    /// Returns the container id only for a well-formed launch link.
    static func containerID(from url: URL) -> String? {
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = c.scheme?.lowercased(), scheme == launchScheme || scheme == "mirsa",
              c.host == "launch", c.user == nil, c.password == nil, c.port == nil,
              c.path.isEmpty, c.fragment == nil,
              let items = c.queryItems, items.count == 1,
              let item = items.first, item.name == "bundle" || item.name == "app",
              let bid = item.value, !bid.isEmpty, bid.count <= 255,
              bid != ".", bid != "..",
              !bid.unicodeScalars.contains(where: {
                  CharacterSet.controlCharacters.contains($0) ||
                  CharacterSet.whitespacesAndNewlines.contains($0) ||
                  "/\\:?&#=".unicodeScalars.contains($0)
              })
        else { return nil }
        return bid
    }

    private static let route = HomeShortcutLaunchRoute { bid in
        let store = AppsStore.shared
        guard let app = store.apps.first(where: { $0.id == bid }) else {
            store.error = tr("That app isn't in Mirsa anymore.", "هالتطبيق ما عاد موجود بـMirsa.")
            return
        }
        store.launch(app)
    }

    /// Loading the store is synchronous, but cold URL delivery can precede the root view.
    static func applicationReady() {
        _ = AppsStore.shared
        route.markReady()
    }

    /// mirsa-container://launch?bundle=<id>
    static func handle(_ url: URL) -> Bool {
        guard let bid = containerID(from: url) else { return false }
        route.receive(bid)
        return true
    }
}


// The same one-shot queue is used by cold URL receipt and the already-running app.
@MainActor
final class HomeShortcutLaunchRoute {
    private var ready = false
    private var pending: [String] = []
    private let launch: (String) -> Void

    init(launch: @escaping (String) -> Void) { self.launch = launch }

    func receive(_ containerID: String) {
        pending.append(containerID)
        drain()
    }

    func markReady() {
        ready = true
        drain()
    }

    private func drain() {
        guard ready else { return }
        let requests = pending
        pending.removeAll()
        for id in requests { launch(id) }
    }
}
