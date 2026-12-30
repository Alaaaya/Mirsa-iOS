import Foundation
import SwiftUI
import Network
import AppIntents
import UserNotifications
import UIKit
import UniformTypeIdentifiers

/// Bilingual helper for the extras below.
func tr(_ en: String, _ ar: String) -> String { MirsaTr.pick(en, ar) }
func tr(_ en: String, _ ar: String, ckb: String, kmr: String) -> String {
    switch L.lang { case .english: return en; case .german: return MirsaTr.deByEnglish[en] ?? en; case .arabic: return ar; case .sorani: return ckb; case .kurmanji: return kmr }
}

extension AppsStore {
    func cancelDownload() {
        guard isDownloading else { return }
        if let operation = downloadOperationID { MirsaOperationProgress.shared.finish(operation) }
        MirsaInstallActivity.shared.cancel()
        downloadTask?.cancel()
        isDownloading = false
        downloadHasKnownSize = false
        progress = 0
        busy = nil
    }

    /// URLSession deletes partial downloads on cancellation (no resume data).
    /// The returned complete file belongs to the caller and must be removed.
    func downloadIPA(from url: URL, message: String, appID: String? = nil) async throws -> URL {
        guard downloadTask == nil, busy == nil else { throw CancellationError() }
        let id = UUID()
        let knownID = appID.flatMap { candidate in apps.contains(where: { $0.id == candidate }) ? candidate : nil }
        let operation = MirsaOperationProgress.shared.begin(appID: knownID, phase: .downloading,
            cancel: { [weak self] in self?.cancelDownload() })
        downloadOperationID = operation
        defer {
            MirsaOperationProgress.shared.finish(operation)
            if downloadOperationID == operation { downloadOperationID = nil }
        }
        downloadID = id
        sourceDownloadURL = url
        busy = message
        progress = 0
        downloadHasKnownSize = false
        isDownloading = true
        MirsaInstallActivity.shared.begin(title: message, phase: .downloading)
        let task = Task<URL, Error> {
            try await BackgroundIPADownloads.shared.download(url) { [weak self] received, expected in
                guard let self, self.downloadID == id, self.isDownloading else { return }
                MirsaOperationProgress.shared.update(operation, phase: .downloading,
                    fraction: expected > 0 ? Double(received) / Double(expected) : nil)
                if self.downloadHasKnownSize != (expected > 0) { self.downloadHasKnownSize = expected > 0 }
                InstallTracker.shared.set(self.installToken, phase: .downloading, fraction: expected > 0 ? Double(received) / Double(expected) : nil)
                self.progress = expected > 0 ? min(1, max(0, Double(received) / Double(expected))) : 0
            }
        }
        downloadTask = task
        defer {
            downloadID = nil
            sourceDownloadURL = nil
            downloadTask = nil
            isDownloading = false
            downloadHasKnownSize = false
            progress = 0
            busy = nil
        }
        do {
        return try await withTaskCancellationHandler {
            let file = try await task.value
            do {
                try Task.checkCancellation()
                if task.isCancelled { throw CancellationError() }
                return file
            } catch {
                try? FileManager.default.removeItem(at: file)
                throw error
            }
        } onCancel: {
            task.cancel()
        }
        } catch {
            MirsaCompletionFeedback.shared.finish(operationID: operation, outcome: MirsaCompletionFeedback.outcome(for: error))
            throw error
        }
    }
}

// MARK: - Install from a link + expiry reminders

extension AppsStore {
    /// Downloads an IPA and imports it. When `location` is given (or the app is
    /// already managed) it installs straight away; otherwise the usual
    /// Container / Real App choice sheet appears.
    @discardableResult
    func installFromURL(_ url: URL, location: AppLocation? = nil, vm: AppViewModel? = nil, appID: String? = nil) async -> Bool {
        let vm = vm ?? AppViewModel.shared
        guard downloadTask == nil, busy == nil else { return false }
        let token = InstallTracker.shared.begin(key: InstallTracker.urlKey(url), cancel: { [weak self] in self?.cancelDownload() })
        installToken = token
        defer { InstallTracker.shared.end(token); if installToken == token { installToken = nil } }
        let file: URL
        do {
            file = try await downloadIPA(from: url, message: tr("Downloading…", "عم ينزّل…"), appID: appID)
        } catch {
            if !(error is CancellationError) && (error as? URLError)?.code != .cancelled {
                self.error = error.localizedDescription
            }
            return false
        }
        busy = nil
        defer { try? FileManager.default.removeItem(at: file) }
        InstallTracker.shared.set(token, phase: .preparing)
        await importIPA(from: file)
        guard let p = pending else { return false }
        let target = location ?? apps.first(where: { $0.id == p.bundleID })?.location
        guard let target else { return false }  // user picks in the sheet; not installed yet
        InstallTracker.shared.set(token, phase: .installing)
        let committed = await commitPending(to: target, vm: vm)
        if committed { scheduleExpiryReminders() }
        return committed
    }

    /// One local notification per real app (and Mirsa itself), a day before it expires.
    func scheduleExpiryReminders() {
        // Seeded UI fixtures must not schedule real notifications or present an
        // unrelated system permission sheet during composer/rotation assertions.
        guard !MirsaUITestHarness.active else { return }
        let center = UNUserNotificationCenter.current()
        var items: [(String, String, Date)] = realApps.compactMap { a in a.expires.map { (a.id, a.name, $0) } }
        if let own = ownExpiry { items.append(("mirsa.self", "Mirsa", own)) }
        center.getPendingNotificationRequests { reqs in
            center.removePendingNotificationRequests(withIdentifiers: reqs.map(\.identifier).filter { $0.hasPrefix("mirsa.expiry.") })
            center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
                guard granted else { return }
                for (id, name, exp) in items {
                    let fire = exp.addingTimeInterval(-86_400)
                    guard fire > Date() else { continue }
                    let c = UNMutableNotificationContent()
                    c.title = "Mirsa"
                    c.body = MirsaTr.f("expiresTomorrow", name)
                    c.sound = .default
                    let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
                    center.add(UNNotificationRequest(identifier: "mirsa.expiry.\(id)", content: c,
                                                     trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)))
                }
            }
        }
    }
}

// MARK: - GitHub auto-updates

struct GitHubSource: Codable, Identifiable, Hashable {
    var repo: String            // owner/name
    var lastTag: String?
    var appID: String?          // bundle id installed from it
    var availableTag: String?   // discovery only, not installation consent
    var availableAssetURL: URL?
    var id: String { repo }
}

@MainActor
final class GitHubWatcher: ObservableObject {
    static let shared = GitHubWatcher()
    @Published var sources: [GitHubSource] = [] { didSet { persist() } }
    @Published var checking = false
    @Published var lastResult: String?
    @Published var autoInstall: Bool = UserDefaults.standard.object(forKey: "gh.autoInstall") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoInstall, forKey: "gh.autoInstall") }
    }

    private init() {
        if let d = UserDefaults.standard.data(forKey: "gh.sources"),
           let s = try? JSONDecoder().decode([GitHubSource].self, from: d) { sources = s }
    }
    private func persist() {
        if let d = try? JSONEncoder().encode(sources) { UserDefaults.standard.set(d, forKey: "gh.sources") }
    }

    /// Accepts "owner/repo" or any github.com URL of the repo.
    static func normalize(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for p in ["https://", "http://", "www.", "github.com/"] where s.lowercased().hasPrefix(p) { s.removeFirst(p.count) }
        if s.lowercased().hasPrefix("github.com/") { s.removeFirst("github.com/".count) }
        let parts = s.split(separator: "/").map(String.init)
        guard parts.count >= 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        return "\(parts[0])/\(parts[1].replacingOccurrences(of: ".git", with: ""))"
    }

    func add(_ raw: String) -> Bool {
        guard let r = Self.normalize(raw), !sources.contains(where: { $0.repo.lowercased() == r.lowercased() }) else { return false }
        sources.append(GitHubSource(repo: r))
        return true
    }

    private struct Release: Decodable {
        struct Asset: Decodable { let name: String; let browser_download_url: URL }
        let tag_name: String
        let assets: [Asset]
    }

    private func latest(_ repo: String) async throws -> Release {
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Mirsa", forHTTPHeaderField: "User-Agent")
        let (d, r) = try await URLSession.shared.data(for: req)
        if let h = r as? HTTPURLResponse, h.statusCode != 200 {
            throw NSError(domain: "GitHub", code: h.statusCode, userInfo: [NSLocalizedDescriptionKey: "GitHub \(h.statusCode)"])
        }
        return try JSONDecoder().decode(Release.self, from: d)
    }

    /// Checks every source; only updates known installed real apps when `install` is true.
    /// Containers remain discovery-only until an approved noninteractive replacement route exists.
    /// Returns how many updates were found.
    @discardableResult
    func checkAll(install: Bool) async -> Int {
        guard !checking else { return 0 }
        checking = true; defer { checking = false }
        var found = 0
        let store = AppsStore.shared
        for i in sources.indices {
            let s = sources[i]
            guard let rel = try? await latest(s.repo),
                  let asset = rel.assets.first(where: { $0.name.lowercased().hasSuffix(".ipa") }) else { continue }
            guard rel.tag_name != s.lastTag else { continue }
            found += 1
            // Discovery must not prepare an import that nobody can commit.
            // Only an existing source-to-installed-app mapping authorizes unattended work.
            sources[i].availableTag = rel.tag_name
            sources[i].availableAssetURL = asset.browser_download_url
            // Container replacement requires an explicit preserve-data/copy decision.
            // Re-signing an existing container does not apply a downloaded release.
            guard install, store.pending == nil,
                  let appID = s.appID,
                  let known = store.apps.first(where: { $0.id == appID })?.location,
                  known == .real else { continue }
            if await store.installFromURL(asset.browser_download_url, location: known, appID: appID) {
                sources[i].lastTag = rel.tag_name
                sources[i].availableTag = nil
                sources[i].availableAssetURL = nil
            }
        }
        lastResult = found == 0 ? tr("Everything is up to date", "كلشي محدّث")
                                : MirsaTr.p("updates", found)
        return found
    }
}

// MARK: - Upload from a computer on the same Wi-Fi

@MainActor
final class WebUploadServer: ObservableObject {
    static let shared = WebUploadServer()
    @Published var running = false
    @Published var received: String?
    @Published var selectedRoot: URL?
    @Published var failure: String?
    @Published private var port: UInt16?
    private var transport: LocalFileServer43Transport?
    private var token = ""
    private var generation = UUID()
    private var backgroundObserver: NSObjectProtocol?

    private init() {
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in Task { @MainActor in self?.stop() } }
    }
    var address: String? {
        guard running, let port, let host = Self.wifiIPv4() else { return nil }
        return "http://\(host):\(port)/s/\(token)/"
    }
    func selectRoot(_ url: URL) {
        stop(); selectedRoot = nil
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do { try LocalFileServer43RootPolicy.validate(url); selectedRoot = url; failure = nil }
        catch { failure = tr("Native app folders cannot be shared", "مجلدات بيانات التطبيق ما فيك تشاركها") }
    }
    func selectAppFolder() {
        do {
            let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Shared Files", isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            selectRoot(url)
        } catch { failure = tr("Could not open folder", "ما قدرت افتح المجلد") }
    }
    func toggle() { running ? stop() : start() }
    func start() {
        guard transport == nil, let selectedRoot else { return }
        guard let host = Self.wifiIPv4() else {
            failure = tr("Connect to Wi-Fi first", "اتصل بالواي فاي أولاً"); return
        }
        do {
            token = UUID().uuidString.replacingOccurrences(of: "-", with: "") + UUID().uuidString.replacingOccurrences(of: "-", with: "")
            let id = UUID(); generation = id; failure = nil
            let service = try LocalFileServer43Transport(root: selectedRoot, token: token)
            service.ready = { [weak self] port in Task { @MainActor in
                guard let self, self.generation == id else { return }
                self.port = port; self.running = true
            } }
            service.failed = { [weak self] in Task { @MainActor in
                guard let self, self.generation == id else { return }
                self.stop(); self.failure = tr("Sharing stopped unexpectedly", "المشاركة توقفت بشكل غير متوقع")
            } }
            service.imported = { url, cleanup in Task { @MainActor in
                defer { cleanup() }
                guard WebUploadServer.shared.generation == id else { return }
                WebUploadServer.shared.received = url.lastPathComponent
                await AppsStore.shared.importIPA(from: url)
            } }
            transport = service
            try service.start(host: host)
            UIApplication.shared.isIdleTimerDisabled = true
        } catch {
            stop(); failure = tr("Could not start folder sharing", "ما قدرت شغّل مشاركة المجلد")
        }
    }
    func stop() {
        generation = UUID(); transport?.stop(); transport = nil
        running = false; port = nil; token = ""
        UIApplication.shared.isIdleTimerDisabled = false
    }

    nonisolated static func wifiIPv4() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = p {
            let i = cur.pointee
            if i.ifa_addr.pointee.sa_family == UInt8(AF_INET), String(cString: i.ifa_name) == "en0" {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                getnameinfo(i.ifa_addr, socklen_t(i.ifa_addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
                return String(cString: host)
            }
            p = i.ifa_next
        }
        return nil
    }

}

// MARK: - Shortcuts: install from a link

struct InstallFromLinkIntent: AppIntent {
    static var title: LocalizedStringResource = "Install IPA from Link"
    static var description = IntentDescription("Downloads an IPA from a link, signs it and installs it with Mirsa.")
    static var openAppWhenRun: Bool = true

    @Parameter(title: "IPA link") var link: URL
    @Parameter(title: "Install as real app", default: true) var asReal: Bool

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let store = AppsStore.shared
        guard await store.ensureSession() else {
            return .result(dialog: IntentDialog(stringLiteral: L.t("err.notSignedIn")))
        }
        let ok = await store.installFromURL(link, location: asReal ? .real : .container)
        if !ok, let e = store.error { store.error = nil; return .result(dialog: IntentDialog(stringLiteral: e)) }
        return .result(dialog: IntentDialog(stringLiteral: tr("Installed", "تم التثبيت")))
    }
}

// MARK: - Settings views

struct ExpiryListView: View {
    @ObservedObject var store: AppsStore
    var body: some View {
        let own = store.ownExpiry
        ForEach(store.realApps) { a in row(a.name, a.expires) }
        row("Mirsa", own)
        Button { store.scheduleExpiryReminders() } label: {
            Label(tr("Remind me a day before", "نبّهني قبل بيوم"), systemImage: "bell.badge")
        }
    }

    private func row(_ name: String, _ exp: Date?) -> some View {
        let days = exp.map { max(0, Int(ceil($0.timeIntervalSinceNow / 86_400))) }
        return HStack {
            Text(name)
            Spacer()
            if let days {
                Text(MirsaTr.p("days", days))
                    .font(.callout.weight(.bold).monospacedDigit())
                    .foregroundStyle(days <= 2 ? .red : (days <= 4 ? .orange : .green))
            } else {
                Text("—").foregroundStyle(MirsaPalette.textSecondary)
            }
        }
    }
}

struct GitHubSourcesView: View {
    @ObservedObject var gh = GitHubWatcher.shared
    @State private var input = ""
    var body: some View {
        Form { Group {
            Section {
                HStack {
                    TextField("owner/repo", text: $input)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button(tr("Add", "أضف")) { if gh.add(input) { input = "" } }
                        .disabled(GitHubWatcher.normalize(input) == nil)
                }
            } footer: {
                Text(tr("Mirsa installs the .ipa from each repo's latest release, and updates it when a new one comes out.",
                        "Mirsa بيثبّت ملف ‎.ipa من آخر إصدار بكل مستودع، وبيحدّثه أول ما ينزل إصدار جديد."))
            }
            if !gh.sources.isEmpty {
                Section(tr("Repositories", "المستودعات")) {
                    ForEach(gh.sources) { s in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.repo).font(.body.weight(.semibold))
                            Text(s.lastTag ?? tr("Not installed yet", "لسا ما تثبّت")).font(.caption).foregroundStyle(MirsaPalette.textSecondary)
                        }
                    }
                    .onDelete { gh.sources.remove(atOffsets: $0) }
                }
            }
            Section {
                Toggle(tr("Install updates automatically", "ثبّت التحديثات تلقائياً"), isOn: $gh.autoInstall)
                Button {
                    Task { await gh.checkAll(install: true) }
                } label: {
                    HStack {
                        Label(tr("Check now", "افحص هلّق"), systemImage: "arrow.triangle.2.circlepath")
                        Spacer()
                        if gh.checking { ProgressView() }
                    }
                }
                .disabled(gh.checking || gh.sources.isEmpty)
                if let r = gh.lastResult { Text(r).font(.footnote).foregroundStyle(MirsaPalette.textSecondary) }
            }
        }.listRowBackground(MirsaPalette.row) }
        .mirsaScreen()
        .navigationTitle(tr("GitHub Updates", "تحديثات GitHub"))
    }
}

struct WebUploadView: View {
    @ObservedObject var server = WebUploadServer.shared
    @State private var choosingFolder = false
    var body: some View {
        Form { Group {
            Section {
                if let root = server.selectedRoot {
                    Label(root.lastPathComponent, systemImage: "folder")
                }
                Button(tr("Choose shared folder", "اختار مجلد للمشاركة")) { choosingFolder = true }
                    .disabled(server.running)
                Button(tr("Use app shared folder", "استخدم مجلد المشاركة بالتطبيق")) { server.selectAppFolder() }
                    .disabled(server.running)
                Toggle(tr("Receive from computer", "استقبل من الكمبيوتر"), isOn: Binding(
                    get: { server.running }, set: { $0 ? server.start() : server.stop() }))
                    .disabled(server.selectedRoot == nil)
                if let failure = server.failure { Text(failure).foregroundStyle(.red) }
                if server.running {
                    if let a = server.address {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(tr("Open this on your computer:", "افتح هاد بمتصفح الكمبيوتر:")).font(.footnote).foregroundStyle(MirsaPalette.textSecondary)
                            Text(a).font(.footnote.monospaced()).textSelection(.enabled)
                            ShareLink(item: a) { Label(tr("Share session link", "شارك رابط الجلسة"), systemImage: "square.and.arrow.up") }
                            Text(tr("Use the same URL for WebDAV. Files never leave the selected folder. The link grants access; keep it private. Sharing stops in the background.", "نفس الرابط لـ WebDAV. الوصول بس للمجلد المختار. الرابط بيعطي صلاحية، خليه خاص. المشاركة بتوقف بالخلفية.")).font(.caption).foregroundStyle(MirsaPalette.textSecondary)
                        }
                    } else {
                        Text(tr("Connect to Wi-Fi first", "اتصل بالواي فاي أولاً")).foregroundStyle(.orange)
                    }
                }
                if let r = server.received {
                    Label(MirsaTr.f("received", "\(r)"), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                }
            } footer: {
                Text(tr("Keep Mirsa open. Drop an .ipa on the page and choose Container or Real App here.",
                        "خلّي Mirsa مفتوح. اسحب ملف ‎.ipa عالصفحة، وبعدين اختار Container أو تطبيق حقيقي من هون."))
            }
        }.listRowBackground(MirsaPalette.row) }
        .mirsaScreen()
        .navigationTitle(tr("Upload from Computer", "رفع من الكمبيوتر"))
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { server.selectRoot(url) }
        }
    }
}

// MARK: - Mirsa updates itself

/// Checks GitHub Releases of Mirsa's own repo on launch. When a newer build is
/// out it shows a sheet; "Update now" downloads it and installs it over this
/// copy with the user's Apple ID (iOS closes Mirsa for a moment while it
/// installs; data stays because the bundle id is the same).
@MainActor
final class MirsaUpdater: ObservableObject {
    static let shared = MirsaUpdater()
    static let repo = "Alaaaya/Mirsa-iOS"

    struct Release: Identifiable, Decodable {
        struct Asset: Decodable { let name: String; let browser_download_url: URL }
        let tag_name: String
        let name: String?
        let body: String?
        let assets: [Asset]
        var id: String { tag_name }
        var build: String { tag_name }
        var ipa: URL? { (assets.first(where: { $0.name == "Mirsa.ipa" }) ?? assets.first(where: { $0.name.lowercased().hasSuffix(".ipa") && !$0.name.contains("Setup") }))?.browser_download_url }
    }

    @Published var available: Release?
    @Published var installing = false

    static var currentBuild: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
    }

    /// Legacy GitHub tags and feed marketing versions are not actual IPA builds.
    /// Explicit installation inspects the shipped plist; discovery never calls this.
    private func actualBuild(_ rel: Release) async -> String? {
        guard let url = rel.ipa else { return nil }
        do {
            let file = try await updaterDownload(url)
            defer { MirsaManagedTmp.end(file.deletingLastPathComponent()) }
            try MirsaUpdateSource.verifyDigest(file, source: url)
            let facts = try await Self.verifiedUpdate(file)
            // A newer build number with an older marketing version is a downgrade.
            guard UpdaterMetadata.acceptsUpdate(remoteBuild: facts.build, installedBuild: Self.currentBuild,
                                                remoteVersion: facts.version, installedVersion: Self.currentVersion) else { return nil }
            return facts.build
        } catch { return nil }
    }

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    /// Owner manifest first (exact build + checksum); GitHub "latest" only when no
    /// manifest is configured. Either way the downgrade guard below decides.
    private func latestRelease() async -> Release? {
        if MirsaUpdateSource.configuredURL != nil {
            guard let m = await MirsaUpdateSource.fetch(),
                  UpdaterMetadata.acceptsUpdate(remoteBuild: m.build, installedBuild: Self.currentBuild,
                                                remoteVersion: m.version, installedVersion: Self.currentVersion) else { return nil }
            MirsaUpdateSource.expect(m.sha256, for: m.ipa_url)
            let body = (try? JSONSerialization.data(withJSONObject: ["releaseNotes": m.notes ?? [:]]))
                .flatMap { String(data: $0, encoding: .utf8) }
            return Release(tag_name: m.build, name: "Mirsa " + m.version, body: body,
                           assets: [Release.Asset(name: "Mirsa.ipa", browser_download_url: m.ipa_url)])
        }
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest")!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Mirsa", forHTTPHeaderField: "User-Agent")
        guard let (d, r) = try? await URLSession.shared.data(for: req),
              (r as? HTTPURLResponse)?.statusCode == 200,
              let rel = try? JSONDecoder().decode(Release.self, from: d), rel.ipa != nil else { return nil }
        return rel
    }

    private func updaterDownload(_ url: URL) async throws -> URL {
        let downloader = DiscoveryDownloader(limits: .init(maxBytes: 128 * 1024 * 1024,
            maxRedirects: 5, requestTimeout: 30, totalTimeout: 120))
        return try await downloader.download(url, progress: { _ in })
    }

    private static func verifiedUpdate(_ file: URL) async throws -> IPAFacts {
        try Task.checkCancellation()
        let facts = try await Task.detached {
            var limits = IPALimits()
            limits.maxFileSize = 128 * 1024 * 1024
            limits.maxTotalUncompressed = 512 * 1024 * 1024
            limits.maxEntries = 10_000
            limits.maxExecutable = 128 * 1024 * 1024
            limits.maxPlist = 1024 * 1024
            limits.maxCompressionRatio = 200
            limits.maxPathDepth = 32
            limits.rejectSymlinks = true
            // Existing bounded, memory-mapped archive reader, no extraction to disk.
            return try IPAValidator.validate(file: file, expectedBundleID: "com.alaa.mirsa",
                expectedVersion: nil, deviceOS: nil, limits: limits)
        }.value
        try Task.checkCancellation()
        return facts
    }

    /// "Later" only hides the prompt until Mirsa is opened again.
    private var snoozedUntil: Date?
    @Published var checking = false

    private var checkInFlight = false

    func check(force: Bool = false) async {
        guard !checkInFlight else { return }
        checkInFlight = true
        defer { checkInFlight = false }
        guard !AppsStore.isSetupMode, !MirsaUITestHarness.active, available == nil, !installing else { return }
        if !force, let u = snoozedUntil, u > Date() { return }
        // Discovery reads metadata only. A candidate is not a verified IPA;
        // explicit installation still checks digest, bundle identity and versions.
        let build: String
        let version: String
        let url: URL
        let body: String?
        if MirsaUpdateSource.configuredURL != nil {
            guard let manifest = await MirsaUpdateSource.fetch() else { return }
            build = manifest.build; version = manifest.version; url = manifest.ipa_url
            MirsaUpdateSource.expect(manifest.sha256, for: url)
            body = (try? JSONSerialization.data(withJSONObject: ["releaseNotes": manifest.notes ?? [:]]))
                .flatMap { String(data: $0, encoding: .utf8) }
        } else {
            guard let feed = try? await MirsaSourceFeed.fetch(),
                  let apps = feed.root["apps"] as? [[String: Any]],
                  let app = apps.first(where: { $0["bundleIdentifier"] as? String == "com.alaa.mirsa" }),
                  let entry = (app["versions"] as? [[String: Any]])?.first,
                  let advertisedBuild = entry["buildVersion"] as? String,
                  let advertisedVersion = entry["version"] as? String,
                  let link = entry["downloadURL"] as? String,
                  let assetURL = URL(string: link),
                  assetURL.scheme == "https", assetURL.host?.isEmpty == false,
                  assetURL.user == nil, assetURL.password == nil else { return }
            build = advertisedBuild; version = advertisedVersion; url = assetURL
            body = nil
        }
        guard !Task.isCancelled,
              UpdaterMetadata.acceptsUpdate(remoteBuild: build, installedBuild: Self.currentBuild,
                                            remoteVersion: version, installedVersion: Self.currentVersion) else { return }
        // Never use a GitHub tag as evidence of the archive's actual build.
        available = Release(tag_name: build, name: "Mirsa " + version, body: body,
                            assets: [Release.Asset(name: "Mirsa.ipa", browser_download_url: url)])
    }

    /// Hide the prompt for now; it comes back the next time Mirsa is opened.
    func later(_ rel: Release) { snoozedUntil = Date().addingTimeInterval(60); available = nil }

    /// Settings button: check now and, if there's a newer build, install it straight away.
    func updateNow(vm: AppViewModel) async {
        let store = AppsStore.shared
        checking = true; defer { checking = false }
        available = nil
        snoozedUntil = nil
        guard let rel = await latestRelease() else {
            store.error = MirsaUpdateSource.configuredURL == nil
                ? tr("Couldn't check for updates. Check your internet.", "ما قدرت أفحص التحديثات. تأكد من الإنترنت.")
                : MirsaTr.f("upToDate", "\(Self.currentBuild)")
            return
        }
        guard let remoteBuild = await actualBuild(rel) else {
            store.error = tr("Could not verify the update build.", "ما قدرت أتأكد من رقم نسخة التحديث.")
            return
        }
        guard UpdaterMetadata.isNewer(remote: remoteBuild, installed: Self.currentBuild) else {
            store.error = MirsaTr.f("upToDate", "\(Self.currentBuild)")
            return
        }
        await install(rel, vm: vm)
    }

    func install(_ rel: Release, vm: AppViewModel) async {
        guard UpdateNetworkPath.shared.permitsUpdate else {
            AppsStore.shared.error = UpdateNetworkPath.shared.blockedExplanation
            return
        }
        guard let url = rel.ipa,
              UpdaterMetadata.isNewer(remote: await actualBuild(rel), installed: Self.currentBuild) else { return }
        let store = AppsStore.shared
        installing = true; defer { installing = false }
        available = nil
        guard store.downloadTask == nil, store.busy == nil, !store.containerJITInProgress else { return }
        // Reserve before downloading so a later await cannot steal the helper lock.
        store.busy = tr("Downloading update…", "عم ينزّل التحديث…")
        let updToken = InstallTracker.shared.begin(key: "mirsa-update")
        defer { InstallTracker.shared.end(updToken) }
        let fm = FileManager.default
        do {
            let work = try MirsaManagedTmp.begin("updater")
            defer { MirsaManagedTmp.end(work) }
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            let ipa = try await updaterDownload(url)
            defer { MirsaManagedTmp.end(ipa.deletingLastPathComponent()) }
            InstallTracker.shared.set(updToken, phase: .preparing)
            try MirsaUpdateSource.verifyDigest(ipa, source: url)
            let verified = try await Self.verifiedUpdate(ipa)
            guard UpdaterMetadata.acceptsUpdate(remoteBuild: verified.build, installedBuild: Self.currentBuild,
                                                remoteVersion: verified.version, installedVersion: Self.currentVersion) else {
                throw NSError(domain: "Mirsa", code: 2, userInfo: [NSLocalizedDescriptionKey: tr(
                    "The update is not newer than this copy (installed \(Self.currentBuild)). Nothing was installed.",
                    "التحديث مو أحدث من نسختك (المثبّتة \(Self.currentBuild)). ما تثبّت شي.")])
            }
            try Task.checkCancellation()
            store.busy = tr("Importing…", "عم يجهّز الملف…")
            let out = work.appendingPathComponent("x-\(UUID().uuidString)", isDirectory: true) // must not pre-exist
            try await Task.detached { try IPAEditorService.run("extract", input: ipa, output: out) }.value
            try Task.checkCancellation()
            let payload = out.appendingPathComponent("Payload", isDirectory: true)
            guard let app = (try? fm.contentsOfDirectory(at: payload, includingPropertiesForKeys: nil))?
                    .first(where: { $0.pathExtension == "app" }) else {
                throw NSError(domain: "Mirsa", code: 1, userInfo: [NSLocalizedDescriptionKey: "The update file is not a valid IPA"])
            }
            let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: app.appendingPathComponent("Info.plist")), format: nil) as? [String: Any]
            guard info?["CFBundleIdentifier"] as? String == "com.alaa.mirsa",
                  UpdaterMetadata.isNewer(remote: info?["CFBundleVersion"] as? String, installed: Self.currentBuild) else {
                throw NSError(domain: "Mirsa", code: 2, userInfo: [NSLocalizedDescriptionKey: tr("The downloaded update is not newer than this copy.", "التحديث اللي نزل مو أحدث من نسختك.")])
            }
            store.busy = nil
            InstallTracker.shared.set(updToken, phase: .installing)
            await store.installSelf(vm: vm, from: app)
        } catch {
            store.busy = nil
            if !(error is CancellationError) && (error as? URLError)?.code != .cancelled {
                store.error = error.localizedDescription
            }
        }
    }
}

struct MirsaUpdateSheet: View {
    let release: MirsaUpdater.Release
    @ObservedObject var updater: MirsaUpdater
    @ObservedObject private var updateNetwork = UpdateNetworkPath.shared
    let onUpdate: () -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 18) {
            HStack(spacing: 14) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 40)).foregroundStyle(MirsaPalette.success)
                VStack(alignment: .leading, spacing: 4) {
                    Text(tr("New version available", "في نسخة جديدة")).font(MirsaFont.sheetTitle)
                    Text(MirsaTr.f("build", "\(release.build)")).foregroundStyle(MirsaPalette.textSecondary)
                }
                Spacer()
            }
            // Short notes hug their content; long notes scroll inside the card.
            ViewThatFits(in: .vertical) {
                releaseNotes
                ScrollView { releaseNotes }
            }
            .mirsaCard(radius: MirsaRadius.m)
            Text(UpdateNetworkPath.requirement)
                .font(.footnote)
                .foregroundStyle(updateNetwork.permitsUpdate ? MirsaPalette.textSecondary : MirsaPalette.warning)
                .multilineTextAlignment(.center)
            if !updateNetwork.permitsUpdate {
                Label(updateNetwork.blockedExplanation, systemImage: "wifi.exclamationmark")
                    .font(.footnote).foregroundStyle(MirsaPalette.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("update-wifi-required")
            }
            Spacer(minLength: 0)
            Button {
                guard updateNetwork.permitsUpdate else { return }
                onUpdate()
            } label: {
                Text(tr("Update now", "حدّث هلّق")).frame(maxWidth: .infinity)
            }
            .buttonStyle(.mirsaPrimary)
            .controlSize(.large)
            .disabled(!updateNetwork.permitsUpdate)
            if let ipa = release.ipa {
                Button { openURL(ipa) } label: {
                    Label(tr("Download IPA manually", "نزّل الـ IPA يدوياً"), systemImage: "arrow.down.circle")
                }.font(.subheadline)
            }
            Button(tr("Later", "لاحقاً")) { updater.later(release) }
                .font(.subheadline).foregroundStyle(MirsaPalette.textSecondary)
        }
        .padding(MirsaSpacing.xl)
        .preferredColorScheme(MirsaPalette.scheme)
    }

    private var releaseNotes: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(tr("What's new", "شو الجديد")).font(MirsaFont.cardTitle)
            Text(UpdaterMetadata.notes(body: release.body, language: L.isArabic ? "ar" : "en") ?? tr("Release notes are not available for this version.", "تفاصيل التغييرات مو متوفرة لهالنسخة."))
                .font(.subheadline).foregroundStyle(MirsaPalette.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(MirsaSpacing.card)
    }
}
