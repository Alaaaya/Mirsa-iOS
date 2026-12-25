import Foundation
import UIKit
import SwiftUI
import os

// MARK: - Mirsa Multitask: fast switch runtime
//
// Written from scratch for Mirsa (design notes in MirsaMultitaskFastSwitch.swift).
// Same single-process design as GuestLoader.m: no extension, no extra App ID.
//
//   Guest A, switch tapped: capture A's frame, prewarm B (read-only, bundle only),
//     write pending + single-use fast marker + warm facts, end the process.
//   Host start: fresh marker for the pending app → show B's last frame at once, skip
//     the home UI and deferrable start-up work, launch B through AppsStore.launch
//     (every check unchanged) as soon as the library is ready, hand B's cover to the
//     loader's start. No marker, an old one or a mismatch → Mirsa starts as before.
//   Guest B start: B's last frame stays on top until B drew its first frames, then
//     cross-fades away.
//
// Files: only MTStateStore (MTPathGuard) and snapshot reads in Mirsa's own Library;
// container bundles are only read, never their data folders. Timing goes to the
// local unified log (os_signpost / Logger). No networking.

enum MTSwitchLog {
    static let logger = Logger(subsystem: "com.alaa.mirsa", category: "multitask-switch")
    static let signposter = OSSignposter(subsystem: "com.alaa.mirsa", category: "multitask-switch")

    static func event(_ name: StaticString, _ message: String) {
        signposter.emitEvent(name)
        logger.info("\(message, privacy: .public)")
    }
}

@_silgen_name("MirsaMultitaskPrewarmBundle")
func MirsaMultitaskPrewarmBundle(_ bundlePath: UnsafePointer<CChar>, _ flags: Int32,
                                 _ facts: UnsafeMutablePointer<Int64>, _ factCount: Int32) -> Int32

/// Read-only preparation of a container bundle for its next load.
enum MTPrewarm {
    struct Options: OptionSet {
        let rawValue: Int32
        static let readAhead = Options(rawValue: 1)
        static let attachSignature = Options(rawValue: 2)
        static let full: Options = [.readAhead, .attachSignature]
    }

    struct Result {
        var status: Int32
        var facts: [Int64]
        var record: MTWarmRecord?
        var milliseconds: Int
    }

    /// Runs on any queue. Reads the bundle only; returns the warm record when it looks loadable.
    static func run(appID: String, bundlePath: String, options: Options, readInfo: Bool = true, now: Date = Date()) -> Result {
        let start = Date()
        var facts = [Int64](repeating: 0, count: MTBundleFingerprint.factCount)
        let status = bundlePath.withCString { path in
            facts.withUnsafeMutableBufferPointer { buffer in
                MirsaMultitaskPrewarmBundle(path, options.rawValue, buffer.baseAddress!, Int32(MTBundleFingerprint.factCount))
            }
        }
        var record: MTWarmRecord?
        if readInfo, status == 0, let fingerprint = MTBundleFingerprint(appID: appID, facts: facts) {
            let info = NSDictionary(contentsOfFile: bundlePath + "/Info.plist") as? [String: Any] ?? [:]
            let name = (info["CFBundleDisplayName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? (info["CFBundleName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? appID
            record = MTWarmRecord(fingerprint: fingerprint, validatedAt: now,
                                  entryOffset: facts[MTBundleFingerprint.Fact.entryOffset.rawValue],
                                  hasCodeSignature: facts[MTBundleFingerprint.Fact.hasCodeSignature.rawValue] == 1,
                                  name: name, userActivityTypes: info["NSUserActivityTypes"] as? [String] ?? [])
        }
        let ms = MTSwitchTiming.milliseconds(from: start, to: Date()) ?? 0
        return Result(status: status, facts: facts, record: record, milliseconds: ms)
    }

    /// Only the fingerprint (no read-ahead, no signature work): is a cached record still valid?
    static func currentFingerprint(appID: String, bundlePath: String) -> MTBundleFingerprint? {
        let result = run(appID: appID, bundlePath: bundlePath, options: [], readInfo: false)
        return MTBundleFingerprint(appID: appID, facts: result.facts)
    }

    static func describe(_ r: Result) -> String {
        let f = r.facts
        func fact(_ k: MTBundleFingerprint.Fact) -> Int64 { f.count > k.rawValue ? f[k.rawValue] : 0 }
        return "status=\(r.status) files=\(fact(.warmedFiles)) mb=\(fact(.warmedBytes) / 1_048_576) sig=\(fact(.signatureAttached)) ms=\(r.milliseconds)"
    }
}

// MARK: Guest side

@MainActor
enum MTGuestFastSwitch {
    /// Cover to show over this guest until its first frame (consumed by arm()).
    static var cover: MTLaunchCover?
    /// Timing marks carried from the switch (numbers only).
    static var marks: [MTSwitchStage: Date] = [:]
    private static var lastBackgroundPrewarm: String?

    static func decodeMarks(_ raw: [String: Date]?) -> [MTSwitchStage: Date] {
        var out: [MTSwitchStage: Date] = [:]
        for (k, v) in raw ?? [:] { if let stage = MTSwitchStage(rawValue: k) { out[stage] = v } }
        return out
    }

    /// Guest A, right before it ends for a switch or a restore: prewarm the target and
    /// return the marker + warm facts to store with the pending launch. Nil (normal
    /// start) when the target bundle does not look loadable.
    static func prepareSwitch(to appID: String, context: MTHostContext, tapAt: Date) -> (MTFastSwitchMarker, MTWarmRecord)? {
        guard let path = MTPrewarmLimits.siblingBundlePath(runningBundlePath: context.bundlePath, targetAppID: appID) else { return nil }
        let result = MTPrewarm.run(appID: appID, bundlePath: path, options: .full)
        MTSwitchLog.event("prewarm-before-exit", "prewarm before exit " + MTPrewarm.describe(result))
        guard let record = result.record, record.looksLaunchable else { return nil }
        let now = Date()
        return (MTFastSwitchMarker(appID: appID, nonce: UUID().uuidString, createdAt: now, tapAt: tapAt), record)
    }

    /// While an app runs: get the app a quick switch or the switcher would open next
    /// ready, at low priority, read-only: fingerprint it and register its executable's
    /// signature with the kernel. No read-ahead here (keeps the page cache for the
    /// running app); that happens once the owner picks. Once per target.
    static func prewarmLikelyNext(_ appIDs: [String], context: MTHostContext) {
        for appID in appIDs.prefix(2) where appID != context.appID && appID != lastBackgroundPrewarm {
            guard let path = MTPrewarmLimits.siblingBundlePath(runningBundlePath: context.bundlePath, targetAppID: appID) else { continue }
            lastBackgroundPrewarm = appID
            DispatchQueue.global(qos: .utility).async {
                let result = MTPrewarm.run(appID: appID, bundlePath: path, options: .attachSignature)
                MTSwitchLog.event("prewarm-next", "prewarm next " + MTPrewarm.describe(result))
            }
        }
    }
}

/// The last frame over a starting guest until its first frames are on screen.
@MainActor
final class MTGuestLaunchCover {
    private var machine = MTCoverMachine()
    private let view = UIView()
    private var link: CADisplayLink?
    private var framesSeen = 0
    private var startedAt = Date()
    private weak var host: UIView?
    private var guestWindows: () -> [UIWindow]
    private var onFinished: () -> Void

    init(guestWindows: @escaping () -> [UIWindow], onFinished: @escaping () -> Void) {
        self.guestWindows = guestWindows
        self.onFinished = onFinished
    }

    func show(in host: UIView, snapshot: UIImage?, name: String, language: MTLanguage, style: MTThemeStyle) {
        guard case .show(let content)? = machine.start(hasSnapshot: snapshot != nil).first else { return }
        self.host = host
        startedAt = Date()
        view.frame = host.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.backgroundColor = UIColor(mtHex: style.glassTintHex).withAlphaComponent(1)
        view.isUserInteractionEnabled = true // taps wait for the live app
        if content == .snapshot, let snapshot {
            let image = UIImageView(image: snapshot)
            image.contentMode = .scaleAspectFill
            image.clipsToBounds = true
            image.frame = view.bounds
            image.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(image)
        } else {
            let label = UILabel()
            label.text = MTStrings.f(.openingApp, language, name)
            label.textColor = UIColor(mtHex: style.inkHex)
            label.font = .preferredFont(forTextStyle: .headline)
            label.textAlignment = .center
            label.numberOfLines = 2
            label.semanticContentAttribute = language.isRTL ? .forceRightToLeft : .forceLeftToRight
            label.frame = view.bounds.insetBy(dx: 24, dy: 0)
            label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(label)
        }
        view.accessibilityLabel = MTStrings.f(.openingApp, language, name)
        view.isAccessibilityElement = true
        host.insertSubview(view, at: 0)
        let link = CADisplayLink(target: MTDisplayLinkProxy { [weak self] in self?.tick() }, selector: #selector(MTDisplayLinkProxy.step))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    private func tick() {
        let elapsed = Date().timeIntervalSince(startedAt)
        // The guest has a visible window with content: count its frames.
        let drawn = guestWindows().contains { $0.rootViewController?.viewIfLoaded?.window != nil }
        if drawn { framesSeen += 1 }
        if framesSeen >= MTCoverMachine.framesBeforeReveal {
            apply(machine.firstFrame())
        } else if elapsed >= MTCoverMachine.guestMaxCoverSeconds {
            apply(machine.timeout(isHost: false))
        }
    }

    private func apply(_ effects: [MTCoverEffect]) {
        for effect in effects {
            switch effect {
            case .crossFade:
                link?.invalidate(); link = nil
                MTGuestFastSwitch.marks[.guestFirstFrame] = Date()
                MTSwitchLog.event("guest-first-frame", "switch timing " + MTSwitchTiming.summary(MTGuestFastSwitch.marks))
                UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : MTCoverMachine.crossFadeSeconds,
                               delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
                    self.view.alpha = 0
                } completion: { _ in
                    MainActor.assumeIsolated { self.apply(self.machine.fadeFinished()) }
                }
            case .remove:
                link?.invalidate(); link = nil
                view.removeFromSuperview()
                onFinished()
            case .show, .fallbackHome:
                break
            }
        }
    }
}

/// CADisplayLink retains its target; this proxy keeps the cover free to go away.
final class MTDisplayLinkProxy: NSObject {
    private let body: @MainActor () -> Void
    init(_ body: @escaping @MainActor () -> Void) { self.body = body }
    @objc func step() { MainActor.assumeIsolated { body() } }
}

// MARK: Host side

/// The lean host start for a multitask switch. Decides once, at Mirsa's init.
@MainActor
final class MTFastSwitchHost: ObservableObject {
    static let shared = MTFastSwitchHost()

    /// True while Mirsa shows the target's cover instead of its home.
    @Published private(set) var active = false
    private(set) var appID: String?
    private(set) var appName = ""
    private(set) var snapshot: UIImage?
    private(set) var language: MTLanguage = .ar
    private(set) var style = MTThemeStyle.forTheme(nil)
    private var began = false
    private var handedOff = false
    private var machine = MTCoverMachine()
    private var marks: [MTSwitchStage: Date] = [:]
    private var interval: OSSignpostIntervalState?

    /// Retry cadence for the launch while the library settles (normal start: 0.5 s).
    var launchRetryInterval: TimeInterval { active ? 0.05 : 0.5 }
    var launchRetryLimit: Int { active ? 160 : 20 }

    /// Mirsa's init, before any scene: consume the marker (always, single use) and decide.
    func begin() {
        guard !began else { return }
        began = true
        let now = Date()
        guard !AppsStore.isSetupMode, !MirsaUITestHarness.active else { return }
        let enabled = MirsaMultitaskHostBridge.isEnabled
        let store = MirsaMultitaskHostBridge.makeStore()
        var decision = MTFastSwitchDecision.normal(.noMarker)
        var tapAt: Date?
        var name: String?
        var cached: MTWarmRecord?
        let hadMarker = store.load().fastSwitch != nil
        if hadMarker {
            store.update { state in
                decision = MTFastSwitchPolicy.decide(enabled: enabled, marker: state.fastSwitch, pending: state.pending,
                                                     lastUsedNonce: state.fastSwitchUsedNonce, now: now)
                tapAt = state.fastSwitch?.tapAt
                if let marker = state.fastSwitch { state.fastSwitchUsedNonce = marker.nonce }
                state.fastSwitch = nil
                if case .fast(let id, _) = decision {
                    name = state.recents.app(id)?.name
                    cached = state.warm?.fingerprint.appID == id ? state.warm : nil
                } else {
                    state.launchCover = nil
                    state.timeline = nil
                }
            }
        }
        guard case .fast(let id, _) = decision else {
            if hadMarker { MTSwitchLog.event("host-normal", "host start normal: \(decisionReason(decision))") }
            return
        }
        appID = id
        language = MirsaMultitaskHostBridge.language
        style = MTThemeStyle.forTheme(UserDefaults.standard.string(forKey: MirsaMultitaskKeys.theme))
        snapshot = store.snapshotURL(appID: id).flatMap { UIImage(contentsOfFile: $0.path) }
        appName = name ?? cached?.name ?? id
        marks = [.hostStart: now, .hostDecision: Date()]
        if let tapAt { marks[.tap] = tapAt }
        _ = machine.start(hasSnapshot: snapshot != nil)
        interval = MTSwitchLog.signposter.beginInterval("host-fast-switch")
        active = true
        MTSwitchLog.event("host-fast", "host start fast: snapshot=\(snapshot != nil)")
        prewarmAtRelaunch(appID: id, cached: cached)
        DispatchQueue.main.asyncAfter(deadline: .now() + MTCoverMachine.hostMaxCoverSeconds) { [weak self] in
            MainActor.assumeIsolated { self?.watchdog() }
        }
    }

    private func decisionReason(_ d: MTFastSwitchDecision) -> String {
        if case .normal(let r) = d { return r.rawValue }
        return "fast"
    }

    /// Right at relaunch: check the cached facts against the bundle on disk and warm it
    /// again (page cache, signature). Never skips a check AppsStore.launch makes.
    private func prewarmAtRelaunch(appID: String, cached: MTWarmRecord?) {
        guard let path = AppsStore.shared.multitaskBundlePath(for: appID) else { return }
        let store = MirsaMultitaskHostBridge.makeStore()
        DispatchQueue.global(qos: .userInitiated).async {
            let result = MTPrewarm.run(appID: appID, bundlePath: path, options: .full)
            let hit = cached?.usable(for: result.record?.fingerprint, now: Date()) ?? false
            MTSwitchLog.event("prewarm-at-relaunch", "prewarm at relaunch cache=\(hit ? "hit" : "miss") " + MTPrewarm.describe(result))
            guard !hit, let record = result.record else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { _ = store.update { $0.warm = record } }
            }
        }
    }

    /// Called right before AppsStore.launch: the guest start of this app gets the cover.
    func willLaunch(appID: String) {
        guard active, appID == self.appID else { return }
        marks[.launchRequested] = Date()
        let raw = Dictionary(uniqueKeysWithValues: marks.map { ($0.key.rawValue, $0.value) })
        MirsaMultitaskHostBridge.makeStore().update { state in
            state.launchCover = MTLaunchCover(appID: appID, requestedAt: Date(), tapAt: self.marks[.tap])
            state.timeline = raw
        }
    }

    /// Right after AppsStore.launch returned.
    func didLaunch(appID: String, store: AppsStore) {
        guard active, appID == self.appID else { return }
        if store.guestLaunchHandedOff {
            handedOff = true
            marks[.handedOff] = Date()
            MirsaMultitaskHostBridge.makeStore().update { state in
                state.timeline?[MTSwitchStage.handedOff.rawValue] = self.marks[.handedOff]
            }
            MTSwitchLog.event("host-handed-off", "switch timing " + MTSwitchTiming.summary(marks))
            if let interval { MTSwitchLog.signposter.endInterval("host-fast-switch", interval) }
            return
        }
        clearCover()
        if store.busy != nil {
            // A re-sign (or another operation launch() started) took over: show Mirsa with its progress.
            finish()
        } else {
            // A check refused the launch: Mirsa home, its own error, and a short notice.
            fail(message: true)
        }
    }

    /// The target is gone or the library never became ready.
    func launchGaveUp(appID: String) {
        guard active, appID == self.appID else { return }
        clearCover()
        fail(message: true)
    }

    private func watchdog() {
        guard active else { return }
        MTSwitchLog.event("host-watchdog", "host fast switch did not end in time handedOff=\(handedOff)")
        clearCover()
        fail(message: !handedOff || AppsStore.shared.error != nil)
    }

    private func clearCover() {
        MirsaMultitaskHostBridge.makeStore().update { state in
            state.launchCover = nil
            state.timeline = nil
        }
    }

    private func finish() {
        guard active else { return }
        _ = machine.firstFrame()
        active = false
    }

    private func fail(message: Bool) {
        guard active else { return }
        let effects = machine.fail()
        active = false
        if effects.contains(.fallbackHome), message {
            let text = MTStrings.f(.switchFailed, language, appName)
            let style = self.style
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                MainActor.assumeIsolated { MTNoticeBanner.show(text: text, style: style) }
            }
        }
    }
}

/// Mirsa's own cover for the host start of a switch: the target's last frame.
struct MTFastSwitchCoverView: View {
    @ObservedObject var host: MTFastSwitchHost

    var body: some View {
        ZStack {
            Color(uiColor: UIColor(mtHex: host.style.glassTintHex)).ignoresSafeArea()
            if let image = host.snapshot {
                Image(uiImage: image).resizable().aspectRatio(contentMode: .fill).ignoresSafeArea()
            } else {
                VStack(spacing: 12) {
                    ProgressView().tint(Color(uiColor: UIColor(mtHex: host.style.inkHex)))
                    Text(MTStrings.f(.openingApp, host.language, host.appName))
                        .font(.headline)
                        .foregroundStyle(Color(uiColor: UIColor(mtHex: host.style.inkHex)))
                        .multilineTextAlignment(.center)
                }
                .padding(24)
                .environment(\.layoutDirection, host.language.isRTL ? .rightToLeft : .leftToRight)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(MTStrings.f(.openingApp, host.language, host.appName))
        .statusBarHidden(host.snapshot != nil)
    }
}

/// A short notice over Mirsa (the switch failed and Mirsa opened instead).
@MainActor
enum MTNoticeBanner {
    private static var window: MTPassthroughWindow?

    static func show(text: String, style: MTThemeStyle) {
        guard window == nil,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive }) else { return }
        let w = MTPassthroughWindow(windowScene: scene)
        w.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.alert.rawValue + 10)
        w.backgroundColor = .clear
        let host = UIViewController()
        host.view.backgroundColor = .clear
        w.rootViewController = host
        let pill = MTGlass.makeView(style: style, clear: false, interactive: false)
        pill.clipsToBounds = true
        pill.layer.cornerRadius = 22
        pill.layer.cornerCurve = .continuous
        let label = UILabel()
        label.text = text
        label.numberOfLines = 2
        label.textAlignment = .center
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = UIColor(mtHex: style.inkHex)
        pill.contentView.addSubview(label)
        host.view.addSubview(pill)
        let width = scene.coordinateSpace.bounds.width - 40
        let fit = label.sizeThatFits(CGSize(width: width - 32, height: 80))
        pill.frame = CGRect(x: 20, y: 60, width: width, height: max(44, fit.height + 20))
        label.frame = pill.contentView.bounds.insetBy(dx: 16, dy: 0)
        label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        pill.isUserInteractionEnabled = false
        w.isHidden = false
        window = w
        UIAccessibility.post(notification: .announcement, argument: text)
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            MainActor.assumeIsolated {
                window?.isHidden = true
                window = nil
            }
        }
    }
}
