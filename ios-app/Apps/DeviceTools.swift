import SwiftUI

// MARK: - Device tools (over the pairing tunnel): battery, storage,
// provisioning profiles, crash logs and the Media folder.

@MainActor
final class DeviceToolsModel: ObservableObject {
    @Published var loading = false
    @Published var error: String?

    func run(_ kind: String, arg: String = "", outPath: String = "") async -> Any? {
        loading = true
        defer { loading = false }
        do {
            return try await Task.detached { try SideloadService.devTool(kind, arg: arg, outPath: outPath) }.value
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }

    static var exportsDir: URL {
        let u = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Exports", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
}

private func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
private func num(_ v: Any?) -> Double? {
    if let n = v as? NSNumber { return n.doubleValue }
    if let s = v as? String { return Double(s) }
    return nil
}

private extension View {
    func toolAlert(_ m: DeviceToolsModel) -> some View {
        alert(tr("Device", "الجهاز"), isPresented: Binding(get: { m.error != nil }, set: { if !$0 { m.error = nil } })) {
            Button(MirsaTr.lit("OK")) { m.error = nil }
        } message: { Text(m.error ?? "") }
    }
}

struct DeviceToolsView: View {
    var body: some View {
        NavigationStack {
            Form { Group {
                Section {
                    NavigationLink { BatteryView() } label: { Label(tr("Battery health", "صحة البطارية"), systemImage: "battery.75percent") }
                    NavigationLink { StorageView() } label: { Label(tr("Storage by app", "المساحة لكل تطبيق"), systemImage: "internaldrive") }
                    NavigationLink { ProfilesView() } label: { Label(tr("Provisioning profiles", "البروفايلات"), systemImage: "checkmark.seal") }
                    NavigationLink { CrashLogsView() } label: { Label(tr("Crash logs", "سجلات الكراش"), systemImage: "exclamationmark.triangle") }
                    NavigationLink { MediaFilesView(path: "/") } label: { Label(tr("Media files", "ملفات الوسائط"), systemImage: "folder") }
                } footer: {
                    Text(tr("These need LocalDevVPN and Mirsa's pairing, over Wi-Fi or cellular.",
                            "هدول بدهم LocalDevVPN والاقتران تبع Mirsa، على واي فاي أو بيانات الهاتف."))
                }
            }.listRowBackground(MirsaPalette.row) }
            .navigationTitle(tr("Device", "الجهاز"))
            .mirsaScreen()
            .mirsaDockClearance()
        }
    }
}

// MARK: Battery

struct BatteryView: View {
    @StateObject private var m = DeviceToolsModel()
    @State private var rows: [(String, String)] = []

    var body: some View {
        Form { Group {
            if m.loading { ProgressView() }
            ForEach(rows, id: \.0) { r in
                HStack { Text(r.0); Spacer(); Text(r.1).foregroundStyle(MirsaPalette.textSecondary) }
            }
        }.listRowBackground(MirsaPalette.row) }
        .navigationTitle(tr("Battery health", "صحة البطارية"))
        .task { await load() }
        .refreshable { await load() }
        .toolAlert(m)
        .mirsaScreen()
        .mirsaDockClearance()
    }

    private func load() async {
        guard let o = await m.run("battery") as? [String: Any] else { return }
        // IORegistry answers either the entry itself or wrapped in "IORegistry".
        var io = (o["ioreg"] as? [String: Any]) ?? [:]
        if let inner = io["IORegistry"] as? [String: Any] { io = inner }
        let gas = (o["gasgauge"] as? [String: Any]) ?? [:]
        let design = num(io["DesignCapacity"]) ?? num(gas["DesignCapacity"])
        let full = num(io["AppleRawMaxCapacity"]) ?? num(io["NominalChargeCapacity"]) ?? num(gas["FullChargeCapacity"])
        var r: [(String, String)] = []
        if let d = design, let f = full, d > 0 {
            r.append((tr("Health", "الصحة"), String(format: "%.0f%%", min(100, f / d * 100))))
        }
        if let f = full { r.append((tr("Full charge capacity", "السعة الكاملة"), String(format: "%.0f mAh", f))) }
        if let d = design { r.append((tr("Design capacity", "السعة الأصلية"), String(format: "%.0f mAh", d))) }
        if let c = num(io["CycleCount"]) ?? num(gas["CycleCount"]) { r.append((tr("Cycles", "الدورات"), String(format: "%.0f", c))) }
        if let t = num(io["Temperature"]) { r.append((tr("Temperature", "الحرارة"), String(format: "%.1f °C", t / 100))) }
        if let p = num(io["CurrentCapacity"]) { r.append((tr("Charge", "الشحن"), String(format: "%.0f%%", p))) }
        if let v = num(io["Voltage"]) { r.append((tr("Voltage", "الفولت"), String(format: "%.2f V", v / 1000))) }
        if let c = io["IsCharging"] as? Bool { r.append((tr("Charging", "عم يشحن"), c ? tr("Yes", "إي") : tr("No", "لأ"))) }
        if r.isEmpty { m.error = tr("iOS didn't return battery data.", "iOS ما رجّع معلومات البطارية.") }
        rows = r
    }
}

// MARK: Storage

struct StorageView: View {
    @StateObject private var m = DeviceToolsModel()
    struct Row: Identifiable { let id: String; let name: String; let app: Int64; let data: Int64 }
    @State private var rows: [Row] = []

    var body: some View {
        Form { Group {
            if m.loading {
                MirsaStatusPlaceholder(kind: .loading, title: tr("Loading storage…", "عم تتحمّل المساحة…"))
            } else if rows.isEmpty {
                MirsaStatusPlaceholder(kind: .empty,
                                       title: tr("No app storage data yet.", "لسا ما في بيانات مساحة للتطبيقات."),
                                       detail: tr("Pull to refresh after pairing and LocalDevVPN are ready.",
                                                  "اسحب للتحديث بعد ما يجهز الاقتران وLocalDevVPN."))
            } else {
                Section(tr("Total: ", "المجموع: ") + MirsaBidi.isolateLTR(bytes(rows.reduce(0) { $0 + $1.app + $1.data }))) {
                    ForEach(rows) { r in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(r.name).lineLimit(2).mirsaNaturalDirection(r.name)
                                Spacer()
                                Text(MirsaBidi.isolateLTR(bytes(r.app + r.data))).bold().mirsaLTRIdentifier()
                            }
                            Text(tr("App ", "التطبيق ") + MirsaBidi.isolateLTR(bytes(r.app)) + " · " + tr("Data ", "البيانات ") + MirsaBidi.isolateLTR(bytes(r.data)))
                                .font(.caption).foregroundStyle(MirsaPalette.textSecondary)
                        }
                    }
                }
            }
        }.listRowBackground(MirsaPalette.row) }
        .navigationTitle(tr("Storage by app", "المساحة لكل تطبيق"))
        .task { await load() }
        .refreshable { await load() }
        .toolAlert(m)
        .mirsaScreen()
        .mirsaDockClearance()
    }

    private func load() async {
        guard let list = await m.run("storage") as? [[String: Any]] else { return }
        rows = list.compactMap { a in
            guard let id = a["CFBundleIdentifier"] as? String else { return nil }
            let name = (a["CFBundleDisplayName"] as? String) ?? (a["CFBundleName"] as? String) ?? id
            return Row(id: id, name: name, app: Int64(num(a["StaticDiskUsage"]) ?? 0), data: Int64(num(a["DynamicDiskUsage"]) ?? 0))
        }.sorted { $0.app + $0.data > $1.app + $1.data }
    }
}

// MARK: Profiles

struct ProfilesView: View {
    @StateObject private var m = DeviceToolsModel()
    struct P: Identifiable { let id: String; let name: String; let team: String; let expires: Date? }
    @State private var list: [P] = []

    var body: some View {
        Form { Group {
            if m.loading {
                MirsaStatusPlaceholder(kind: .loading, title: tr("Loading profiles…", "عم تتحمّل البروفايلات…"))
            } else if list.isEmpty {
                MirsaStatusPlaceholder(kind: .empty,
                                       title: tr("No provisioning profiles found.", "ما لقينا بروفايلات تثبيت."),
                                       detail: tr("Profiles appear here after pairing and LocalDevVPN are ready.",
                                                  "البروفايلات بتظهر هون بعد ما يجهز الاقتران وLocalDevVPN."))
            }
            let expired = list.filter { ($0.expires ?? .distantFuture) < Date() }
            if !expired.isEmpty {
                Section {
                    Button(role: .destructive) {
                        Task { for p in expired { _ = await m.run("profile_remove", arg: p.id) }; await load() }
                    } label: { Label(MirsaTr.p("removeExpired", expired.count), systemImage: "trash") }
                }
            }
            if !list.isEmpty {
                Section {
                    ForEach(list) { p in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.name).lineLimit(2).mirsaNaturalDirection(p.name)
                            Text(MirsaBidi.isolateLTR(p.team) + " · " + expiryText(p.expires)).font(.caption)
                                .foregroundStyle((p.expires ?? .distantFuture) < Date() ? MirsaPalette.danger : MirsaPalette.textSecondary)
                        }
                        .swipeActions {
                            Button(role: .destructive) {
                                Task { _ = await m.run("profile_remove", arg: p.id); await load() }
                            } label: { Label(tr("Delete", "حذف"), systemImage: "trash") }
                        }
                    }
                } footer: {
                    Text(tr("Removing a profile stops the app that uses it from opening until it is renewed.",
                            "حذف البروفايل بيوقف التطبيق اللي بيستعمله لحد ما ينجدّد."))
                }
            }
        }.listRowBackground(MirsaPalette.row) }
        .navigationTitle(tr("Provisioning profiles", "البروفايلات"))
        .task { await load() }
        .refreshable { await load() }
        .toolAlert(m)
        .mirsaScreen()
        .mirsaDockClearance()
    }

    private func expiryText(_ d: Date?) -> String {
        guard let d else { return "—" }
        let days = Int(ceil(d.timeIntervalSinceNow / 86_400))
        return days < 0 ? tr("Expired", "منتهي") : MirsaTr.p("daysLeft", days)
    }

    private static let profileISO = ISO8601DateFormatter()
    private func load() async {
        guard let arr = await m.run("profiles") as? [[String: Any]] else { return }
        list = arr.compactMap { d in
            guard let id = d["uuid"] as? String else { return nil }
            return P(id: id, name: (d["name"] as? String) ?? (d["appIDName"] as? String) ?? id,
                     team: (d["team"] as? String) ?? "", expires: (d["expires"] as? String).flatMap(Self.profileISO.date(from:)))
        }.sorted { ($0.expires ?? .distantFuture) < ($1.expires ?? .distantFuture) }
    }
}

// MARK: Crash logs

struct CrashLogsView: View {
    @StateObject private var m = DeviceToolsModel()
    @State private var names: [String] = []
    @State private var query = ""
    @State private var opened: CrashFile?
    @State private var deleting = false
    @State private var confirmDeleteAll = false
    struct CrashFile: Identifiable { let id = UUID(); let name: String; let url: URL; let text: String }

    var body: some View {
        let shown = (query.isEmpty ? names : names.filter { $0.localizedCaseInsensitiveContains(query) })
        List {
            if m.loading {
                MirsaStatusPlaceholder(kind: .loading, title: tr("Loading crash logs…", "عم تتحمّل سجلات الكراش…"))
            } else if shown.isEmpty {
                MirsaStatusPlaceholder(kind: .empty,
                                       title: query.isEmpty
                                       ? tr("No crash logs on this iPhone.", "ما في سجلات كراش على هالآيفون.")
                                       : tr("No crash logs match this search.", "ما في سجلات كراش مطابقة لهالبحث."))
            }
            ForEach(shown, id: \.self) { n in
                Button { Task { await open(n) } } label: {
                    Text(MirsaBidi.isolateLTR(n)).font(.footnote).lineLimit(2).mirsaLTRIdentifier()
                }
                    .swipeActions {
                        Button(role: .destructive) { Task { await remove([n]) } } label: {
                            Label(MirsaTr.lit("Delete"), systemImage: "trash")
                        }
                    }
                    .contextMenu {
                        Button(role: .destructive) { Task { await remove([n]) } } label: {
                            Label(MirsaTr.lit("Delete"), systemImage: "trash")
                        }
                    }
            }
        }
        .disabled(deleting || m.loading)
        .searchable(text: $query)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(MirsaTr.lit("Delete all"), role: .destructive) { confirmDeleteAll = true }
                    .disabled(names.isEmpty || deleting || m.loading)
            }
        }
        .alert(MirsaTr.lit("Delete all crash logs?"), isPresented: $confirmDeleteAll) {
            Button(MirsaTr.lit("Cancel"), role: .cancel) {}
            Button(MirsaTr.lit("Delete all"), role: .destructive) { Task { await remove(names) } }
        }
        .navigationTitle(tr("Crash logs", "سجلات الكراش"))
        .task { await load() }
        .refreshable { await load() }
        .sheet(item: $opened) { f in
            NavigationStack {
                ScrollView { Text(f.text).font(.system(size: 11, design: .monospaced)).textSelection(.enabled).padding() }
                    .navigationTitle(f.name).navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .topBarTrailing) { ShareLink(item: f.url) } }
            }
        }
        .toolAlert(m)
        .mirsaScreen()
        .mirsaDockClearance()
    }

    @MainActor
    private func remove(_ targets: [String]) async {
        guard !deleting, !targets.isEmpty else { return }
        deleting = true
        defer { deleting = false }
        m.error = nil
        do {
            let data = try JSONEncoder().encode(targets)
            let arg = String(decoding: data, as: UTF8.self)
            let result = await m.run("crash_remove", arg: arg)
            let failure = result == nil ? m.error : nil
            // Refresh even after a partial failure, without losing the deletion error.
            await load()
            if let failure {
                m.error = MirsaTr.lit("Couldn't delete crash logs. Enable LocalDevVPN and check pairing, then try again.") + "\n\n" + failure
            }
        } catch {
            m.error = error.localizedDescription
        }
    }

    private func load() async {
        guard let arr = await m.run("crashes") as? [String] else { return }
        names = arr.filter { $0.hasSuffix(".ips") || $0.hasSuffix(".crash") || $0.hasSuffix(".log") }.sorted(by: >)
        if names.isEmpty { names = arr.sorted(by: >) }
    }

    private func open(_ name: String) async {
        let out = DeviceToolsModel.exportsDir.appendingPathComponent(name)
        guard await m.run("crash_pull", arg: name, outPath: out.path) != nil || FileManager.default.fileExists(atPath: out.path) else { return }
        let text = (try? String(contentsOf: out, encoding: .utf8)) ?? tr("Couldn't read the file.", "ما قدرت اقرأ الملف.")
        // Feed the per-app viewer; attribution only via bundle id inside the report, provenance = paired device.
        if let d = try? Data(contentsOf: out, options: .mappedIfSafe) { _ = try? MirsaTelemetryStore.shared.importCrash(d, provenance: .pairedDevice) }
        opened = CrashFile(name: name, url: out, text: text)
    }
}

// MARK: Media files (AFC, /var/mobile/Media)

struct MediaFilesView: View {
    let path: String
    @StateObject private var m = DeviceToolsModel()
    struct Entry: Identifiable { var id: String { path }; let name: String; let path: String; let dir: Bool; let size: Int64 }
    @State private var entries: [Entry] = []
    @State private var shareURL: URL?

    var body: some View {
        List {
            if m.loading { ProgressView() }
            ForEach(entries) { e in
                if e.dir {
                    NavigationLink { MediaFilesView(path: e.path) } label: { Label(e.name, systemImage: "folder") }
                } else {
                    Button { Task { await pull(e) } } label: {
                        HStack {
                            Label(e.name, systemImage: "doc").lineLimit(1)
                            Spacer()
                            Text(bytes(e.size)).font(.caption).foregroundStyle(MirsaPalette.textSecondary)
                        }
                    }
                    .swipeActions {
                        Button(role: .destructive) {
                            Task { _ = await m.run("afc_remove", arg: e.path); await load() }
                        } label: { Label(tr("Delete", "حذف"), systemImage: "trash") }
                    }
                }
            }
        }
        .navigationTitle(path == "/" ? tr("Media files", "ملفات الوسائط") : (path as NSString).lastPathComponent)
        .task { await load() }
        .refreshable { await load() }
        .sheet(item: Binding(get: { shareURL.map { ShareItem(url: $0) } }, set: { if $0 == nil { shareURL = nil } })) { s in
            MirsaShareSheet(items: [s.url])
        }
        .toolAlert(m)
        .mirsaScreen()
        .mirsaDockClearance()
    }

    private func load() async {
        guard let arr = await m.run("afc_ls", arg: path) as? [[String: Any]] else { return }
        entries = arr.compactMap { d in
            guard let n = d["name"] as? String, let p = d["path"] as? String else { return nil }
            return Entry(name: n, path: p, dir: (d["dir"] as? Bool) ?? false, size: Int64(num(d["size"]) ?? 0))
        }.sorted { ($0.dir ? 0 : 1, $0.name.lowercased()) < ($1.dir ? 0 : 1, $1.name.lowercased()) }
    }

    private func pull(_ e: Entry) async {
        let out = DeviceToolsModel.exportsDir.appendingPathComponent(e.name)
        try? FileManager.default.removeItem(at: out)
        if await m.run("afc_pull", arg: e.path, outPath: out.path) != nil { shareURL = out }
    }
}

private struct ShareItem: Identifiable { var id: URL { url }; let url: URL }

private struct MirsaShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
