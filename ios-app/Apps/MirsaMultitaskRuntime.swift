import UIKit

// MARK: - Mirsa Multitask: runtime glue
//
// Written from scratch for Mirsa (see MirsaMultitaskCore.swift for the design notes).
//
// Guest side: GuestLoader.m calls `mirsa_multitask_guest_prepare` before it points
// HOME at the guest's data folder and swaps +[NSBundle mainBundle], so the settings,
// Mirsa's bundle id and Mirsa's own home are read while they are still Mirsa's. It
// calls `mirsa_multitask_guest_arm` once the guest loaded, right before its entry
// point; the overlay is installed when the guest's window scene becomes active.
//
// Host side: when Mirsa itself becomes active it merges a handle drag made inside a
// container into its defaults, launches the app a switch asked for (through
// AppsStore, with all of its signing and safety checks), or offers "Restore" after a
// close.
//
// Files: only MTPathGuard-approved paths inside Mirsa's own Library. No networking.

/// Host facts captured before a container app takes over this process.
struct MTHostContext {
    let hostHome: URL
    let hostBundleID: String
    let appID: String
    let appName: String
    let handle: MTHandlePosition
    let language: MTLanguage
    let style: MTThemeStyle
    /// NSUserActivityTypes the guest declares; restoration only delivers these.
    let userActivityTypes: [String]
    /// The running container bundle (read-only; its folder holds the other bundles).
    let bundlePath: String
}

/// The feature's own state file and snapshot cache. Every write and delete is
/// checked against MTPathGuard first.
final class MTStateStore {
    let hostHome: URL
    init(hostHome: URL) { self.hostHome = hostHome }

    private var homePath: String { hostHome.path }
    var stateURL: URL { MTPathGuard.stateFile(hostHome: hostHome) }

    func load() -> MTState { MTState.decode(try? Data(contentsOf: stateURL)) }

    @discardableResult
    func save(_ state: MTState) -> Bool { write(state.encoded(), to: stateURL) }

    @discardableResult
    func update(_ body: (inout MTState) -> Void) -> MTState {
        var state = load()
        body(&state)
        save(state)
        return state
    }

    func snapshotURL(appID: String) -> URL? {
        guard let url = MTPathGuard.snapshotFile(hostHome: hostHome, appID: appID),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    func writeSnapshot(_ data: Data?, appID: String) {
        guard let data, let url = MTPathGuard.snapshotFile(hostHome: hostHome, appID: appID) else { return }
        write(data, to: url)
    }

    func removeSnapshot(appID: String) {
        guard let url = MTPathGuard.snapshotFile(hostHome: hostHome, appID: appID) else { return }
        remove(url)
    }

    func removeAllSnapshots() {
        let dir = MTPathGuard.snapshotDirectory(hostHome: hostHome)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        for name in names where name.hasSuffix(".jpg") { remove(dir.appendingPathComponent(name)) }
    }

    /// Settings › Multitask › Clear history: recents, restore records, snapshots.
    func clearHistory() {
        update { state in
            state.recents.removeAll()
            state.shelf.clear()
            state.pending = nil
            state.pendingRestore = nil
        }
        removeAllSnapshots()
    }

    @discardableResult
    private func write(_ data: Data, to url: URL) -> Bool {
        guard MTPathGuard.isAllowedWrite(url.path, hostHome: homePath) else { return false }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return true
        } catch {
            return false
        }
    }

    private func remove(_ url: URL) {
        guard MTPathGuard.isAllowedWrite(url.path, hostHome: homePath) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

// MARK: Guest side

@MainActor
enum MirsaMultitaskGuest {
    private(set) static var context: MTHostContext?
    private(set) static var store: MTStateStore?
    /// Restoration waiting to be applied to this guest, consumed by the overlay.
    static var pendingRestore: MTRestoreRecord?
    private static var observers: [NSObjectProtocol] = []

    /// Before the guest owns HOME and the main bundle. Reads only Mirsa's own settings
    /// and the guest bundle's Info.plist; never its data folder. No-op while off.
    static func prepare(bundlePath: String) {
        context = nil
        store = nil
        let defaults = UserDefaults.standard
        guard MTGate.enabled(from: defaults.object(forKey: MirsaMultitaskKeys.enabled)) else { return }
        let appID = (URL(fileURLWithPath: bundlePath).lastPathComponent as NSString).deletingPathExtension
        guard MTPathGuard.isSafeComponent(appID),
              let hostBundleID = Bundle.main.bundleIdentifier, !hostBundleID.isEmpty else { return }
        let home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).resolvingSymlinksInPath()
        let store = MTStateStore(hostHome: home)
        let state = store.load()
        let language = MTLanguage.from(defaults.string(forKey: MirsaMultitaskKeys.language))
        // Fast switch: bundle facts prewarming validated moments ago are reused only for
        // the identical executable and Info.plist (MTWarmRecord.usable); otherwise read fresh.
        let warm = state.warm.flatMap { record -> MTWarmRecord? in
            guard record.fingerprint.appID == appID,
                  record.usable(for: MTPrewarm.currentFingerprint(appID: appID, bundlePath: bundlePath), now: Date()) else { return nil }
            return record
        }
        let info = warm == nil ? (Bundle(path: bundlePath)?.infoDictionary ?? [:]) : [:]
        let name = warm?.name ?? (info["CFBundleDisplayName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? (info["CFBundleName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? appID
        MTGuestFastSwitch.marks = MTGuestFastSwitch.decodeMarks(state.timeline)
        if !MTGuestFastSwitch.marks.isEmpty { MTGuestFastSwitch.marks[.guestPrepare] = Date() }
        if state.timeline != nil || state.launchCover != nil {
            MTSwitchLog.event("guest-prepare", "guest prepare warmCache=\(warm != nil ? "hit" : "miss")")
        }
        context = MTHostContext(
            hostHome: home,
            hostBundleID: hostBundleID,
            appID: appID,
            appName: name,
            handle: MTHandleResolver.resolve(defaultsRaw: defaults.string(forKey: MirsaMultitaskKeys.handle),
                                             journal: state.handleJournal, rtl: language.isRTL),
            language: language,
            style: MTThemeStyle.forTheme(defaults.string(forKey: MirsaMultitaskKeys.theme)),
            userActivityTypes: warm?.userActivityTypes ?? info["NSUserActivityTypes"] as? [String] ?? [],
            bundlePath: bundlePath)
        self.store = store
    }

    /// The guest loaded: record it as the running app and install the overlay as soon
    /// as its window scene is active.
    static func arm() {
        guard let context, let store, MTGate.overlayAllowed(enabled: true, guestRunning: true) else { return }
        let now = Date()
        store.update { state in
            state.recents.activate(appID: context.appID, name: context.appName, at: now)
            if let record = state.pendingRestore, record.appID == context.appID { pendingRestore = record }
            state.pendingRestore = nil
            state.pending = nil
            // Fast switch: the cover is single use and only for this app.
            if let cover = state.launchCover, cover.applies(to: context.appID, now: now) { MTGuestFastSwitch.cover = cover }
            state.launchCover = nil
            state.timeline = nil
            state.fastSwitch = nil
            state.shelf.prune(now: now)
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: UIScene.didActivateNotification, object: nil, queue: .main) { note in
            let scene = note.object as? UIWindowScene
            MainActor.assumeIsolated { if let scene { MTOverlay.install(in: scene) } }
        })
        // In-process launches start with the scene already active.
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                if let active = scenes.first(where: { $0.activationState == .foregroundActive }) {
                    MTOverlay.install(in: active)
                }
            }
        }
    }
}

@_cdecl("mirsa_multitask_guest_prepare")
public func mirsaMultitaskGuestPrepare(_ bundlePath: UnsafePointer<CChar>?) {
    guard let bundlePath else { return }
    let path = String(cString: bundlePath)
    MainActor.assumeIsolated { MirsaMultitaskGuest.prepare(bundlePath: path) }
}

@_cdecl("mirsa_multitask_guest_arm")
public func mirsaMultitaskGuestArm() {
    MainActor.assumeIsolated { MirsaMultitaskGuest.arm() }
}

/// GuestLoader.m: clears the launch's crash marker so a deliberate switch is not
/// reported as a crash on the next start.
@_silgen_name("MirsaGuestEndedDeliberately")
func MirsaGuestEndedDeliberately()

@_silgen_name("MirsaMultitaskRelaunchHost")
func MirsaMultitaskRelaunchHost(_ hostBundleID: UnsafePointer<CChar>) -> Int32

// MARK: Host side

@MainActor
enum MirsaMultitaskHostBridge {
    private static var lastOfferedClose: Date?

    static var isEnabled: Bool {
        MTGate.hostBridgeAllowed(enabled: MTGate.enabled(from: UserDefaults.standard.object(forKey: MirsaMultitaskKeys.enabled)))
    }

    static var language: MTLanguage { MTLanguage.from(AppLanguageStore.snapshot.rawValue) }

    static func makeStore() -> MTStateStore {
        MTStateStore(hostHome: URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).resolvingSymlinksInPath())
    }

    /// Mirsa's scene became active (cold start after a container, or a normal return).
    static func hostBecameActive() {
        guard isEnabled else { return }
        let now = Date()
        var launch: MTPendingLaunch?
        var offer: MTRestoreRecord?
        makeStore().update { state in
            if let journal = state.handleJournal {
                UserDefaults.standard.set(journal.encoded, forKey: MirsaMultitaskKeys.handle)
                state.handleJournal = nil
            }
            state.shelf.prune(now: now)
            if let pending = state.pending {
                state.pending = nil
                if pending.isFresh(now: now) { launch = pending }
            }
            if launch == nil { offer = state.shelf.offer(now: now) }
        }
        if let launch {
            launchWhenReady(appID: launch.appID, attempt: 0)
        } else if MTFastSwitchHost.shared.active {
            // The fast switch already took its launch; no restore offer over the cover.
        } else if let offer, offer.reason != .resume, lastOfferedClose != offer.closedAt {
            lastOfferedClose = offer.closedAt
            MTRestoreBanner.show(record: offer, language: language,
                                 style: MTThemeStyle.forTheme(UserDefaults.standard.string(forKey: MirsaMultitaskKeys.theme)))
        }
    }

    /// Restore a closed app: its scene is applied once it runs again.
    static func restore(_ appID: String) {
        guard isEnabled else { return }
        makeStore().update { state in
            if let record = state.shelf.take(appID) { state.pendingRestore = record }
        }
        launchWhenReady(appID: appID, attempt: 0)
    }

    static func recentlyClosed() -> [MTRestoreRecord] {
        var state = makeStore().load()
        state.shelf.prune(now: Date())
        return state.shelf.records.filter { $0.reason != .resume }
    }

    static func clearHistory() { makeStore().clearHistory() }

    /// Launch through AppsStore, the same path as a tap on the app's icon, once the
    /// library is loaded and nothing else is running.
    private static func launchWhenReady(appID: String, attempt: Int) {
        let store = AppsStore.shared
        let fast = MTFastSwitchHost.shared
        if UIApplication.shared.applicationState == .active, store.busy == nil,
           let app = store.apps.first(where: { $0.id == appID && $0.location == .container }) {
            fast.willLaunch(appID: appID)
            store.launch(app)
            fast.didLaunch(appID: appID, store: store)
            return
        }
        guard attempt < fast.launchRetryLimit else {
            fast.launchGaveUp(appID: appID)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + fast.launchRetryInterval) {
            MainActor.assumeIsolated { launchWhenReady(appID: appID, attempt: attempt + 1) }
        }
    }
}
