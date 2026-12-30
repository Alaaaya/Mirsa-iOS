import Foundation

// MARK: - Mirsa Multitask: pure model (Foundation only)
//
// Written from scratch for Mirsa. No third-party multitasking code was used or read.
//
// How Mirsa runs containers (GuestLoader.m) shapes everything here:
//   * One container app runs per process. The guest's executable is dlopen()ed into
//     Mirsa's own process, takes over the app delegate and the window scene, and
//     HOME / CFFIXED_USER_HOME / TMPDIR point at the guest's data folder.
//   * Leaving a guest (switching apps, going back to Mirsa) therefore means ending the
//     process and letting Mirsa start again (the same LaunchServices relaunch the Apps
//     tab already uses), then Mirsa launches the next container through AppsStore.
//   * Only the app in the foreground is really running, so only its card is live.
//     Other cards show the last frame Mirsa captured when that app was left.
//   * While a guest runs, defaults/HOME belong to the guest. Multitask state is
//     therefore written only to a file inside Mirsa's own Library, at a path pinned
//     before the guest takes over, and never to any container data directory.
//
// This file holds the logic that can be tested without UIKit: handle geometry,
// gesture classification, the switcher state machine, recents and the
// last-two-apps toggle, restore records, RTL mirroring, strings and theme tokens.

// MARK: Settings and gating

enum MirsaMultitaskKeys {
    /// Settings › Multitask. Off until the owner turns it on.
    static let enabled = "mirsa.multitask.enabled"
    static let enabledDefault = false
    /// Handle position, per device, in Mirsa's own defaults ("edge:fraction").
    static let handle = "mirsa.multitask.handle"
    /// App switcher presentation: "classic" (default), "spatialGlass" or "coverFlow".
    static let switcherStyle = "mirsa.multitask.switcherStyle"
    /// Multi-select open methods: comma separated tokens ("handle,bubble,pill,hold").
    static let openMethods = "mirsa.multitask.openMethods"
    /// Floating bubble position ("left:fraction" or "right:fraction").
    static let bubblePosition = "mirsa.multitask.bubblePosition"
    /// Existing Mirsa settings the overlay reads (snapshot taken in host mode).
    static let theme = "mirsa.theme"
    static let language = "mirsa.appLanguage"
}

// MARK: Switcher presentation style

/// How the app switcher lays out its cards. Classic is the 3.4 strip and the default;
/// Spatial Liquid Glass and Cover Flow are opt-in from Settings › Multitask.
enum MTSwitcherStyle: String, CaseIterable, Equatable {
    case classic
    case spatialGlass
    case coverFlow

    /// Existing users keep the classic switcher until they pick another style.
    static let `default`: MTSwitcherStyle = .classic

    /// Stored value → style. A missing or unknown value keeps the classic switcher.
    static func resolve(raw: String?) -> MTSwitcherStyle {
        guard let raw, let style = MTSwitcherStyle(rawValue: raw) else { return MTSwitcherStyle.default }
        return style
    }

    /// The two glass decks share the deck renderer; classic keeps its own strip.
    var isDeck: Bool { self != .classic }
}

// MARK: Open methods (multi-select)

/// Ways to open the app switcher. More than one may be on at the same time; the
/// glass handle is the default and the one existing users already have.
struct MTOpenMethods: OptionSet, Equatable {
    let rawValue: Int

    init(rawValue: Int) { self.rawValue = rawValue }

    static let glassHandle = MTOpenMethods(rawValue: 1 << 0)
    static let floatingBubble = MTOpenMethods(rawValue: 1 << 1)
    static let topStatusPill = MTOpenMethods(rawValue: 1 << 2)
    static let bottomHold = MTOpenMethods(rawValue: 1 << 3)

    static let all: MTOpenMethods = [.glassHandle, .floatingBubble, .topStatusPill, .bottomHold]
    /// Existing 3.4 behaviour: only the glass handle is on.
    static let defaultSet: MTOpenMethods = [.glassHandle]

    /// Stable order for the Settings list and for the stored string.
    static let ordered: [MTOpenMethods] = [.glassHandle, .floatingBubble, .topStatusPill, .bottomHold]

    var token: String {
        if self == .glassHandle { return "handle" }
        if self == .floatingBubble { return "bubble" }
        if self == .topStatusPill { return "pill" }
        if self == .bottomHold { return "hold" }
        return ""
    }

    init(token: String) {
        switch token {
        case "handle": self = .glassHandle
        case "bubble": self = .floatingBubble
        case "pill": self = .topStatusPill
        case "hold": self = .bottomHold
        default: self = []
        }
    }

    /// Comma separated tokens in `ordered` order ("handle,pill").
    var encoded: String {
        MTOpenMethods.ordered.filter { contains($0) }.map(\.token).joined(separator: ",")
    }

    /// Stored value → set. Missing, unknown or empty values keep the handle-only default
    /// so the switcher can never become unreachable.
    static func resolve(raw: String?) -> MTOpenMethods {
        guard let raw else { return .defaultSet }
        var set = MTOpenMethods(rawValue: 0)
        for part in raw.split(separator: ",") {
            set.formUnion(MTOpenMethods(token: String(part).trimmingCharacters(in: .whitespaces)))
        }
        return set.isEmpty ? .defaultSet : set
    }

    /// Turning one method on or off. Turning the last one off returns to the default
    /// (glass handle) instead of leaving no way to open the switcher.
    static func updated(_ current: MTOpenMethods, option: MTOpenMethods, on: Bool) -> MTOpenMethods {
        var next = current
        if on { _ = next.insert(option) } else { next.remove(option) }
        return next.isEmpty ? .defaultSet : next
    }
}

// MARK: Floating bubble position

/// Geometry of the AssistiveTouch-style floating glass bubble. It snaps to the nearest
/// left or right edge and remembers its fraction along that edge.
enum MTBubbleLayout {
    static let diameter = 54.0
    static let inset = 8.0

    static func snap(center: MTPoint, in bounds: MTSize, safe: MTInsets = .zero) -> MTHandlePosition {
        let w = max(bounds.width, 1), h = max(bounds.height, 1)
        let x = min(max(center.x, 0), w), y = min(max(center.y, 0), h)
        let edge: MTEdge = (x - safe.left) <= ((w - safe.right) - x) ? .left : .right
        let span = max(h - safe.top - safe.bottom - diameter, 1)
        let fraction = (y - safe.top - diameter / 2) / span
        return MTHandlePosition(edge: edge, fraction: fraction)
    }

    static func center(for position: MTHandlePosition, in bounds: MTSize, safe: MTInsets = .zero) -> MTPoint {
        let span = max(bounds.height - safe.top - safe.bottom - diameter, 0)
        let normalized = (MTHandlePosition.clamp(position.fraction) - MTHandlePosition.minFraction) / (MTHandlePosition.maxFraction - MTHandlePosition.minFraction)
        let y = safe.top + diameter / 2 + span * normalized
        let x = position.edge == .left ? safe.left + inset + diameter / 2 : bounds.width - safe.right - inset - diameter / 2
        return MTPoint(x: x, y: y)
    }

    static func resolve(defaultsRaw: String?, journal: MTHandlePosition?, rtl: Bool) -> MTHandlePosition {
        if let journal, journal.edge == .left || journal.edge == .right { return journal }
        if let stored = MTHandlePosition(encoded: defaultsRaw), stored.edge == .left || stored.edge == .right { return stored }
        return MTHandlePosition(edge: rtl ? .right : .left, fraction: 0.55)
    }
}

// MARK: Bottom swipe-and-hold (iPhone style)

enum MTBottomSwipeOutcome: Equatable {
    case ignore
    case openSwitcher
    case holdOpen
    case quickSwitch(MTQuickDirection)
}

/// Classifies bottom-edge upward swipes. With the swipe-and-hold method off this is the
/// exact 3.4 behaviour (a swift upward swipe opens the switcher). With it on, a quick
/// swipe is left to the system (it goes Home); holding the finger in the middle opens
/// the switcher instead.
enum MTBottomSwipeClassifier {
    /// How long the finger must rest mid-screen before the hold counts as deliberate.
    static let holdDelay: TimeInterval = 0.30
    /// A resting finger is slower than this (points per second).
    static let restingVelocity = 260.0
    /// Vertical travel must leave the bottom band, and must not be a full-screen swipe.
    static let minTravel = 56.0
    static let maxTravelFraction = 0.85

    static func classify(_ s: MTGestureSample, rtl: Bool, holdEnabled: Bool) -> MTBottomSwipeOutcome {
        guard MTGestureClassifier.origin(of: s.start, in: s.bounds) == .bottomEdge else { return .ignore }
        let dx = s.translation.x, dy = s.translation.y
        let ax = abs(dx), ay = abs(dy)
        // Horizontal bottom-edge swipes keep switching between the last two apps either way.
        if ax >= MTGestureClassifier.minTravel && ax > ay * 1.5 {
            return .quickSwitch(MTGestureClassifier.direction(dx: dx, rtl: rtl))
        }
        guard !holdEnabled else { return .ignore }
        return MTGestureClassifier.classify(s, rtl: rtl).outcome
    }

    /// While the finger is still down: is it resting in the middle long enough to open?
    static func heldLongEnough(translation: MTPoint, velocity: MTPoint, elapsed: TimeInterval, bounds: MTSize) -> Bool {
        let upward = -translation.y
        let speed = (velocity.x * velocity.x + velocity.y * velocity.y).squareRoot()
        guard upward >= minTravel, upward <= bounds.height * maxTravelFraction else { return false }
        guard elapsed >= holdDelay else { return false }
        return speed <= restingVelocity
    }
}

private extension MTGestureIntent {
    var outcome: MTBottomSwipeOutcome {
        switch self {
        case .none: return .ignore
        case .openSwitcher: return .openSwitcher
        case .quickSwitch(let d): return .quickSwitch(d)
        }
    }
}

// MARK: Graceful guest flush before the process ends

/// The standard in-process lifecycle steps a guest app gets before Mirsa ends its
/// process to switch apps / go back. Only notifications: no extra App ID, no new
/// entitlement, no container data read or written.
enum MTGuestFlushStep: String, CaseIterable, Equatable {
    case willResignActive
    case scenesWillDeactivate
    case didEnterBackground
    case scenesDidEnterBackground
    case willTerminate
    case synchronizeDefaults
}

/// Ordered, single-shot plan for the guest flush in `leave()`.
struct MTGuestFlushPlan: Equatable {
    /// Exact order the guest sees: app resigns active, its scenes deactivate and enter
    /// background, then terminate + synchronize right before the process ends.
    static let steps: [MTGuestFlushStep] = [
        .willResignActive, .scenesWillDeactivate, .didEnterBackground,
        .scenesDidEnterBackground, .willTerminate, .synchronizeDefaults,
    ]
    /// Short settle time (seconds) so main-queue observers of the background
    /// notifications can run before the host relaunch / exit.
    static let settleDelay: TimeInterval = 0.14
    /// Grace period after the host relaunch is queued.
    static let relaunchDelay: TimeInterval = 0.4

    private(set) var hasFlushed = false

    init() {}

    /// The ordered steps the first time it is called; empty afterwards, so a second
    /// `leave()` can never post the notifications twice.
    mutating func begin() -> [MTGuestFlushStep] {
        guard !hasFlushed else { return [] }
        hasFlushed = true
        return MTGuestFlushPlan.steps
    }
}

enum MTGate {
    /// A stored value (Bool or NSNumber, or nothing) → is the feature on.
    static func enabled(from raw: Any?) -> Bool {
        if let b = raw as? Bool { return b }
        if let n = raw as? NSNumber { return n.boolValue }
        return MirsaMultitaskKeys.enabledDefault
    }
    /// The handle, the switcher and the edge gestures exist only when the toggle is on
    /// and a container app owns this process.
    static func overlayAllowed(enabled: Bool, guestRunning: Bool) -> Bool { enabled && guestRunning }
    /// Mirsa's own side (pending switch, restore banner) also follows the toggle.
    static func hostBridgeAllowed(enabled: Bool) -> Bool { enabled }
}

// MARK: Geometry (Double based so it is identical on every platform)

struct MTPoint: Equatable { var x: Double; var y: Double }
struct MTSize: Equatable { var width: Double; var height: Double }
struct MTInsets: Equatable {
    var top: Double = 0, left: Double = 0, bottom: Double = 0, right: Double = 0
    static let zero = MTInsets()
}

enum MTEdge: String, Codable, CaseIterable {
    case left, right, top, bottom
    var isVertical: Bool { self == .left || self == .right }
}

/// The handle lives on one physical screen edge at a fraction along it
/// (top→bottom on the left/right edges, left→right on the top/bottom edges).
/// Positions are physical and resolution independent, so rotation and a change of
/// language never move a handle the owner placed.
struct MTHandlePosition: Codable, Equatable {
    var edge: MTEdge
    var fraction: Double

    static let minFraction = 0.08
    static let maxFraction = 0.92

    init(edge: MTEdge, fraction: Double) {
        self.edge = edge
        self.fraction = MTHandlePosition.clamp(fraction)
    }

    /// First run: the trailing edge, a little above the middle (left in Arabic/Sorani).
    static func defaultPosition(rtl: Bool) -> MTHandlePosition {
        MTHandlePosition(edge: rtl ? .left : .right, fraction: 0.38)
    }

    static func clamp(_ f: Double) -> Double {
        guard f.isFinite else { return 0.5 }
        return min(max(f, minFraction), maxFraction)
    }

    var encoded: String { "\(edge.rawValue):\(String(format: "%.4f", fraction))" }

    init?(encoded: String?) {
        guard let encoded else { return nil }
        let parts = encoded.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let edge = MTEdge(rawValue: String(parts[0])),
              let f = Double(parts[1]), f.isFinite else { return nil }
        self.init(edge: edge, fraction: f)
    }

    /// Where a dragged handle lands: the nearest edge of the safe area, keeping its
    /// position along that edge.
    static func snap(center: MTPoint, in bounds: MTSize, safe: MTInsets = .zero) -> MTHandlePosition {
        let w = max(bounds.width, 1), h = max(bounds.height, 1)
        let x = min(max(center.x, 0), w), y = min(max(center.y, 0), h)
        let distances: [(MTEdge, Double)] = [
            (.left, x - safe.left),
            (.right, (w - safe.right) - x),
            (.top, y - safe.top),
            (.bottom, (h - safe.bottom) - y),
        ]
        // Ties prefer the side edges, which keep the handle away from status bar and home bar.
        let edge = distances.min { a, b in
            if abs(a.1 - b.1) < 0.5 { return a.0.isVertical && !b.0.isVertical }
            return a.1 < b.1
        }!.0
        let fraction: Double
        if edge.isVertical {
            let span = max(h - safe.top - safe.bottom, 1)
            fraction = (y - safe.top) / span
        } else {
            let span = max(w - safe.left - safe.right, 1)
            fraction = (x - safe.left) / span
        }
        return MTHandlePosition(edge: edge, fraction: fraction)
    }

    /// Centre of a handle `length` long and `thickness` thick at this position.
    func center(in bounds: MTSize, safe: MTInsets = .zero, length: Double, thickness: Double, inset: Double = 4) -> MTPoint {
        let w = bounds.width, h = bounds.height
        switch edge {
        case .left, .right:
            let span = max(h - safe.top - safe.bottom - length, 0)
            let y = safe.top + length / 2 + span * MTHandlePosition.normalized(fraction)
            let x = edge == .left ? safe.left + inset + thickness / 2 : w - safe.right - inset - thickness / 2
            return MTPoint(x: x, y: y)
        case .top, .bottom:
            let span = max(w - safe.left - safe.right - length, 0)
            let x = safe.left + length / 2 + span * MTHandlePosition.normalized(fraction)
            let y = edge == .top ? safe.top + inset + thickness / 2 : h - safe.bottom - inset - thickness / 2
            return MTPoint(x: x, y: y)
        }
    }

    private static func normalized(_ f: Double) -> Double { (clamp(f) - minFraction) / (maxFraction - minFraction) }
}

enum MTHandleResolver {
    /// The position to draw. A drag saved while a container ran (journal) is newer than
    /// the value in Mirsa's defaults; with neither, the default for the language.
    static func resolve(defaultsRaw: String?, journal: MTHandlePosition?, rtl: Bool) -> MTHandlePosition {
        if let journal { return journal }
        if let stored = MTHandlePosition(encoded: defaultsRaw) { return stored }
        return .defaultPosition(rtl: rtl)
    }
}

// MARK: Gestures

enum MTQuickDirection: String, Equatable { case previous, next }

enum MTGestureIntent: Equatable {
    case none
    case openSwitcher
    case quickSwitch(MTQuickDirection)
}

enum MTGestureOrigin: Equatable { case bottomEdge, leftEdge, rightEdge, interior }

struct MTGestureSample: Equatable {
    var start: MTPoint
    var translation: MTPoint
    var velocity: MTPoint = MTPoint(x: 0, y: 0)
    var bounds: MTSize
}

enum MTGestureClassifier {
    /// Width of the band along the bottom and the side edges where a swipe may start.
    static let edgeBand = 28.0
    /// Side-edge quick switch only starts in the lower part of the screen, so the
    /// guest app's own back-swipe along the rest of the left/right edge keeps working.
    static let sideZoneFraction = 0.30
    static let minTravel = 56.0
    static let flickVelocity = 700.0

    static func origin(of start: MTPoint, in bounds: MTSize) -> MTGestureOrigin {
        if start.y >= bounds.height - edgeBand { return .bottomEdge }
        let inSideZone = start.y >= bounds.height * (1 - sideZoneFraction)
        if inSideZone && start.x <= edgeBand { return .leftEdge }
        if inSideZone && start.x >= bounds.width - edgeBand { return .rightEdge }
        return .interior
    }

    /// Should a recogniser even begin here (keeps the rest of the screen untouched).
    static func mayBegin(at start: MTPoint, in bounds: MTSize) -> Bool {
        origin(of: start, in: bounds) != .interior
    }

    /// Physical "towards the right" swipe means previous app in left-to-right languages,
    /// and the mirror in Arabic/Sorani, like the iPhone home bar.
    static func direction(dx: Double, rtl: Bool) -> MTQuickDirection {
        let towardsRight = dx > 0
        return (towardsRight != rtl) ? .previous : .next
    }

    static func classify(_ s: MTGestureSample, rtl: Bool) -> MTGestureIntent {
        let dx = s.translation.x, dy = s.translation.y
        let ax = abs(dx), ay = abs(dy)
        switch origin(of: s.start, in: s.bounds) {
        case .interior:
            return .none
        case .bottomEdge:
            let upward = -dy
            if upward >= minTravel && upward > ax * 1.2 { return .openSwitcher }
            if -s.velocity.y >= flickVelocity && upward >= minTravel / 2 && upward > ax { return .openSwitcher }
            if ax >= minTravel && ax > ay * 1.5 { return .quickSwitch(direction(dx: dx, rtl: rtl)) }
            return .none
        case .leftEdge:
            // From the left edge the finger must move right, mostly horizontally.
            if dx >= minTravel && ax > ay * 1.5 { return .quickSwitch(direction(dx: dx, rtl: rtl)) }
            return .none
        case .rightEdge:
            if -dx >= minTravel && ax > ay * 1.5 { return .quickSwitch(direction(dx: dx, rtl: rtl)) }
            return .none
        }
    }
}

// MARK: Scene / route information Mirsa can keep without touching container data

struct MTSceneInfo: Codable, Equatable {
    /// NSUserActivity the guest reported for state restoration, if any.
    var activityType: String?
    var activityTitle: String?
    /// Property-list-safe userInfo as JSON, capped at `maxUserInfoBytes`.
    var userInfoJSON: String?
    /// Selected tab of a root UITabBarController.
    var tabIndex: Int?
    /// Titles / class names from the root to the visible screen ("last route").
    var route: [String] = []

    static let maxUserInfoBytes = 8 * 1024
    static let maxRouteItems = 6
    static let maxRouteItemLength = 64

    init(activityType: String? = nil, activityTitle: String? = nil, userInfoJSON: String? = nil,
         tabIndex: Int? = nil, route: [String] = []) {
        self.activityType = activityType.flatMap { $0.isEmpty ? nil : String($0.prefix(256)) }
        self.activityTitle = activityTitle.flatMap { $0.isEmpty ? nil : String($0.prefix(256)) }
        if let json = userInfoJSON, json.utf8.count <= MTSceneInfo.maxUserInfoBytes { self.userInfoJSON = json } else { self.userInfoJSON = nil }
        self.tabIndex = tabIndex.flatMap { $0 >= 0 ? $0 : nil }
        self.route = route.prefix(MTSceneInfo.maxRouteItems).map { String($0.prefix(MTSceneInfo.maxRouteItemLength)) }
    }

    /// JSON for a userInfo dictionary, or nil when it is not plain JSON data or too big.
    static func userInfoJSON(_ info: [AnyHashable: Any]?) -> String? {
        guard let info, !info.isEmpty else { return nil }
        var plain: [String: Any] = [:]
        for (k, v) in info { if let key = k as? String { plain[key] = v } }
        guard !plain.isEmpty, JSONSerialization.isValidJSONObject(plain),
              let data = try? JSONSerialization.data(withJSONObject: plain, options: [.sortedKeys]),
              data.count <= maxUserInfoBytes else { return nil }
        return String(data: data, encoding: .utf8)
    }

    var isEmpty: Bool { activityType == nil && tabIndex == nil && route.isEmpty }
    /// A short human route for the restore row ("Library › Album").
    var routeSummary: String? { route.isEmpty ? nil : route.suffix(2).joined(separator: " › ") }
}

// MARK: Recents and the last-two-apps toggle

struct MTRecentApp: Codable, Equatable {
    var appID: String
    var name: String
    var lastActive: Date
    var scene: MTSceneInfo?
}

struct MTRecents: Codable, Equatable {
    static let cap = 12
    /// Most recent first.
    private(set) var apps: [MTRecentApp] = []

    init(apps: [MTRecentApp] = []) { self.apps = Array(apps.prefix(MTRecents.cap)) }

    var ids: [String] { apps.map(\.appID) }
    func app(_ id: String) -> MTRecentApp? { apps.first { $0.appID == id } }

    mutating func activate(appID: String, name: String, at date: Date) {
        let scene = app(appID)?.scene
        apps.removeAll { $0.appID == appID }
        apps.insert(MTRecentApp(appID: appID, name: name, lastActive: date, scene: scene), at: 0)
        if apps.count > MTRecents.cap { apps.removeLast(apps.count - MTRecents.cap) }
    }

    mutating func updateScene(appID: String, scene: MTSceneInfo?) {
        guard let i = apps.firstIndex(where: { $0.appID == appID }) else { return }
        apps[i].scene = scene
    }

    @discardableResult
    mutating func remove(_ appID: String) -> MTRecentApp? {
        guard let i = apps.firstIndex(where: { $0.appID == appID }) else { return nil }
        return apps.remove(at: i)
    }

    mutating func removeAll() { apps.removeAll() }

    /// The other app of the last two: with the current app on top, the one before it;
    /// from Mirsa (no current app), the most recent one.
    func quickSwitchTarget(current: String?) -> String? {
        guard let first = apps.first else { return nil }
        if let current, first.appID == current { return apps.count > 1 ? apps[1].appID : nil }
        if let current, first.appID != current { return first.appID }
        return first.appID
    }
}

// MARK: Restore after an accidental close

/// `resume` is not a close: it carries a suspended app's last scene to its next launch.
enum MTCloseReason: String, Codable { case swipedUp, closeAll, resume }

struct MTRestoreRecord: Codable, Equatable {
    var appID: String
    var name: String
    var closedAt: Date
    var reason: MTCloseReason
    var scene: MTSceneInfo?
}

struct MTRestoreShelf: Codable, Equatable {
    static let cap = 10
    static let lifetime: TimeInterval = 24 * 60 * 60
    /// How long after a close the "Restore" offer is shown on its own.
    static let offerWindow: TimeInterval = 45

    /// Newest first.
    private(set) var records: [MTRestoreRecord] = []

    init(records: [MTRestoreRecord] = []) { self.records = Array(records.prefix(MTRestoreShelf.cap)) }

    mutating func add(_ record: MTRestoreRecord) {
        records.removeAll { $0.appID == record.appID }
        records.insert(record, at: 0)
        if records.count > MTRestoreShelf.cap { records.removeLast(records.count - MTRestoreShelf.cap) }
    }

    mutating func prune(now: Date) {
        records.removeAll { now.timeIntervalSince($0.closedAt) > MTRestoreShelf.lifetime || $0.closedAt.timeIntervalSince(now) > 60 }
    }

    /// The record to offer right now, if a close just happened.
    func offer(now: Date) -> MTRestoreRecord? {
        guard let newest = records.first else { return nil }
        let age = now.timeIntervalSince(newest.closedAt)
        return (age >= -5 && age <= MTRestoreShelf.offerWindow) ? newest : nil
    }

    @discardableResult
    mutating func take(_ appID: String) -> MTRestoreRecord? {
        guard let i = records.firstIndex(where: { $0.appID == appID }) else { return nil }
        return records.remove(at: i)
    }

    mutating func clear() { records.removeAll() }
}

// MARK: Hand-off to the next process

/// Written by the guest process right before it ends; read by Mirsa when it starts.
struct MTPendingLaunch: Codable, Equatable {
    var appID: String
    var requestedAt: Date
    var restore: Bool

    static let maxAge: TimeInterval = 120

    func isFresh(now: Date) -> Bool {
        let age = now.timeIntervalSince(requestedAt)
        return age >= -5 && age <= MTPendingLaunch.maxAge
    }
}

// MARK: Persisted state (one JSON file in Mirsa's own Application Support)

struct MTState: Codable, Equatable {
    static let currentVersion = 1
    var version: Int = MTState.currentVersion
    var recents = MTRecents()
    var shelf = MTRestoreShelf()
    var pending: MTPendingLaunch?
    /// Restoration to apply once the restored app is running.
    var pendingRestore: MTRestoreRecord?
    /// Handle position dragged while a container ran; merged into defaults by Mirsa.
    var handleJournal: MTHandlePosition?
    /// Floating bubble position dragged while a container ran; merged by Mirsa.
    var bubbleJournal: MTHandlePosition?

    static func decode(_ data: Data?) -> MTState {
        guard let data, !data.isEmpty else { return MTState() }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        guard let s = try? d.decode(MTState.self, from: data), s.version == currentVersion else { return MTState() }
        return s
    }

    func encoded() -> Data {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        e.outputFormatting = [.sortedKeys]
        return (try? e.encode(self)) ?? Data()
    }
}

// MARK: Where the feature may write

enum MTPathGuard {
    static let folder = "MirsaMultitask"

    /// Bundle IDs and Mirsa's container ids: letters, digits, dot, dash, underscore.
    static func isSafeComponent(_ s: String) -> Bool {
        guard !s.isEmpty, s.utf8.count <= 200, s != ".", s != ".." else { return false }
        return s.unicodeScalars.allSatisfy { c in
            (c >= "a" && c <= "z") || (c >= "A" && c <= "Z") || (c >= "0" && c <= "9") || c == "." || c == "-" || c == "_"
        }
    }

    static func stateDirectory(hostHome: URL) -> URL {
        hostHome.appendingPathComponent("Library/Application Support", isDirectory: true)
            .appendingPathComponent(folder, isDirectory: true)
    }
    static func stateFile(hostHome: URL) -> URL { stateDirectory(hostHome: hostHome).appendingPathComponent("state.json") }
    static func snapshotDirectory(hostHome: URL) -> URL {
        hostHome.appendingPathComponent("Library/Caches", isDirectory: true)
            .appendingPathComponent(folder, isDirectory: true)
            .appendingPathComponent("snapshots", isDirectory: true)
    }
    static func snapshotFile(hostHome: URL, appID: String) -> URL? {
        guard isSafeComponent(appID) else { return nil }
        return snapshotDirectory(hostHome: hostHome).appendingPathComponent(appID + ".jpg")
    }

    /// The only places this feature writes or deletes: its own two folders inside
    /// Mirsa's Library. Anything under Mirsa's container tree is refused.
    static func isAllowedWrite(_ path: String, hostHome: String) -> Bool {
        guard hostHome.hasPrefix("/"), path.hasPrefix("/") else { return false }
        let comps = path.split(separator: "/").map(String.init)
        if comps.contains("..") || comps.contains(".") { return false }
        // Mirsa's container tree (Container/Applications, Container/Data) is never a target.
        if comps.contains("Container") { return false }
        let home = hostHome.hasSuffix("/") ? String(hostHome.dropLast()) : hostHome
        let allowed = [home + "/Library/Application Support/" + folder + "/",
                       home + "/Library/Caches/" + folder + "/"]
        return allowed.contains { path.hasPrefix($0) && path.count > $0.count }
    }
}

// MARK: Switcher state machine

enum MTLeaveReason: String, Equatable { case minimize, back }

enum MTSwitcherPhase: Equatable {
    case hidden
    case presented
    case confirmingCloseAll
    /// The process is about to end (switch / go back). Every further event is ignored.
    case leaving
}

enum MTEvent: Equatable {
    case open
    case dismiss
    case tapCard(String)
    case swipeUpCard(String)
    case minimizeAll
    case closeAllTapped
    case closeAllConfirmed
    case closeAllCancelled
    case backToMirsa
    case quickSwitch(MTQuickDirection)
    case restore(String)
}

enum MTEffect: Equatable {
    case present
    case dismiss
    case askCloseAllConfirmation
    /// Hand the app to Mirsa for launch (ends this process).
    case switchTo(String)
    /// Remove a card and keep a restore record. `returnsToHost` when it was the running app.
    case closeCard(String, returnsToHost: Bool)
    /// Remove every card (restore records kept) and return to Mirsa.
    case closeAll([String])
    case returnToHost(MTLeaveReason)
    case restore(String)
}

struct MTSwitcher: Equatable {
    private(set) var phase: MTSwitcherPhase = .hidden
    private(set) var recents: MTRecents
    let currentAppID: String?
    private(set) var shelf: MTRestoreShelf

    init(recents: MTRecents, currentAppID: String?, shelf: MTRestoreShelf = MTRestoreShelf()) {
        self.recents = recents
        self.currentAppID = currentAppID
        self.shelf = shelf
    }

    var canCloseAll: Bool { !recents.apps.isEmpty }

    /// Fresh scene information for an app (the running one, captured when the switcher opens).
    mutating func updateScene(appID: String, scene: MTSceneInfo?) { recents.updateScene(appID: appID, scene: scene) }

    /// The record that carries a suspended app's last scene to its next launch.
    func resumeRecord(for appID: String, now: Date) -> MTRestoreRecord? {
        guard let app = recents.app(appID), let scene = app.scene, !scene.isEmpty else { return nil }
        return MTRestoreRecord(appID: appID, name: app.name, closedAt: now, reason: .resume, scene: scene)
    }

    mutating func handle(_ event: MTEvent, now: Date = Date()) -> [MTEffect] {
        if phase == .leaving { return [] }
        switch (phase, event) {
        case (.hidden, .open):
            phase = .presented
            return [.present]
        case (.presented, .dismiss), (.confirmingCloseAll, .dismiss):
            phase = .hidden
            return [.dismiss]
        case (.presented, .tapCard(let id)):
            if id == currentAppID { phase = .hidden; return [.dismiss] }
            guard recents.app(id) != nil else { return [] }
            phase = .leaving
            return [.switchTo(id)]
        case (.presented, .swipeUpCard(let id)):
            guard let removed = recents.remove(id) else { return [] }
            shelf.add(MTRestoreRecord(appID: id, name: removed.name, closedAt: now, reason: .swipedUp, scene: removed.scene))
            if id == currentAppID {
                phase = .leaving
                return [.closeCard(id, returnsToHost: true)]
            }
            return [.closeCard(id, returnsToHost: false)]
        case (.presented, .minimizeAll):
            phase = .leaving
            return [.returnToHost(.minimize)]
        case (.presented, .closeAllTapped):
            guard canCloseAll else { return [] }
            phase = .confirmingCloseAll
            return [.askCloseAllConfirmation]
        case (.confirmingCloseAll, .closeAllCancelled):
            phase = .presented
            return []
        case (.confirmingCloseAll, .closeAllConfirmed):
            let ids = recents.ids
            for app in recents.apps {
                shelf.add(MTRestoreRecord(appID: app.appID, name: app.name, closedAt: now, reason: .closeAll, scene: app.scene))
            }
            recents.removeAll()
            phase = .leaving
            return [.closeAll(ids)]
        case (.presented, .backToMirsa), (.hidden, .backToMirsa):
            phase = .leaving
            return [.returnToHost(.back)]
        case (.hidden, .quickSwitch), (.presented, .quickSwitch):
            guard let target = recents.quickSwitchTarget(current: currentAppID), target != currentAppID else { return [] }
            phase = .leaving
            return [.switchTo(target)]
        case (.presented, .restore(let id)), (.hidden, .restore(let id)):
            guard shelf.records.contains(where: { $0.appID == id }) else { return [] }
            phase = .leaving
            return [.restore(id)]
        default:
            return []
        }
    }
}

// MARK: Cards and RTL layout

struct MTCard: Equatable {
    var appID: String
    var name: String
    /// The running app: its snapshot refreshes while the switcher is open.
    var isLive: Bool
    var hasSnapshot: Bool
}

enum MTLayout {
    /// Cards in recency order: the running app first, then the others, most recent first.
    static func cards(recents: MTRecents, current: String?, snapshotExists: (String) -> Bool) -> [MTCard] {
        var list = recents.apps
        if let current, let i = list.firstIndex(where: { $0.appID == current }), i != 0 {
            let app = list.remove(at: i); list.insert(app, at: 0)
        }
        return list.map { MTCard(appID: $0.appID, name: $0.name, isLive: $0.appID == current, hasSnapshot: snapshotExists($0.appID)) }
    }

    /// Physical left-to-right order of cards on screen: reading order, mirrored in RTL.
    static func visualOrder<T>(_ items: [T], rtl: Bool) -> [T] { rtl ? items.reversed() : items }

    /// Where the card strip starts scrolled (0 = left end, 1 = right end): the first card
    /// sits at the reading start.
    static func initialScrollFraction(rtl: Bool) -> Double { rtl ? 1 : 0 }

    /// Order of the bottom buttons in reading order. Physical order follows the language.
    static let buttonOrder: [MTEvent] = [.minimizeAll, .closeAllTapped, .backToMirsa]

    /// Reading order of the compact Spatial Liquid Glass / Cover Flow dock: back first,
    /// close all in the coral middle, minimize last.
    static let deckDockOrder: [MTEvent] = [.backToMirsa, .closeAllTapped, .minimizeAll]

    /// Spatial Liquid Glass deck geometry (fractions of the screen width).
    static let spatialCardWidthFraction = 0.60
    static let spatialCardAspect = 2.02
    static let spatialDeckStepFraction = 0.56
    static let spatialDeckVisibleRange = 1.75

    /// Cover Flow deck geometry.
    static let coverFlowCardWidthFraction = 0.50
    static let coverFlowCardAspect = 2.06
    static let coverFlowDeckStepFraction = 0.70
    static let coverFlowDeckVisibleRange = 1.60

    /// Corner radius of cards in the two glass decks.
    static let deckCardCornerRadius = 28.0
}

// MARK: Language

enum MTLanguage: String, CaseIterable {
    case ar, en, de, ckb, kmr
    /// Mirsa's default UI language is Arabic.
    static func from(_ raw: String?) -> MTLanguage { raw.flatMap(MTLanguage.init(rawValue:)) ?? .ar }
    var isRTL: Bool { self == .ar || self == .ckb }
}

enum MTStringKey: String, CaseIterable {
    case handleLabel, handleHint, switcherTitle, live, suspended, noApps
    case minimizeAll, closeAll, backToMirsa
    case closeAllTitle, closeAllMessage, closeAllConfirm, cancel
    case closeAppHint, restore, restoreOffer, recentlyClosed, switching
    case settingsTitle, settingsToggle, settingsFooter, settingsClear, settingsNothing
    case returnFailed
    case switcherStyle, switcherStyleClassic, switcherStyleSpatialGlass, switcherStyleCoverFlow
    case openMethodsTitle, openMethodHandle, openMethodBubble, openMethodTopPill, openMethodBottomHold
    case openMethodsFooter, bubbleLabel, bubbleHint, topPillLabel, topPillHint
}

enum MTStrings {
    // en, ar, de, ckb, kmr
    private static let table: [MTStringKey: [MTLanguage: String]] = [
        .handleLabel: [.en: "Multitask", .ar: "تعدد المهام", .de: "Multitasking", .ckb: "فرە ئەرک", .kmr: "Pirkarî"],
        .handleHint: [.en: "Tap to open the app switcher. Drag to move it to another edge.",
                      .ar: "اضغط لفتح مبدّل التطبيقات. اسحبه لتنقله لحافة ثانية.",
                      .de: "Tippen öffnet den App-Umschalter. Ziehen setzt ihn an einen anderen Rand.",
                      .ckb: "بۆ کردنەوەی گۆڕەری ئەپەکان دابگرە. ڕایبکێشە بۆ لایەکی تر.",
                      .kmr: "Ji bo guhêrbara sepanan bitikîne. Bikişîne da ku bibe ber qeraxeke din."],
        .switcherTitle: [.en: "Open apps", .ar: "التطبيقات المفتوحة", .de: "Offene Apps", .ckb: "ئەپە کراوەکان", .kmr: "Sepanên vekirî"],
        .live: [.en: "Live", .ar: "مباشر", .de: "Live", .ckb: "ڕاستەوخۆ", .kmr: "Zindî"],
        .suspended: [.en: "Last seen", .ar: "آخر لقطة", .de: "Zuletzt gesehen", .ckb: "دوایین وێنە", .kmr: "Dîtina dawî"],
        .noApps: [.en: "No other apps yet", .ar: "ما في تطبيقات ثانية بعد", .de: "Noch keine anderen Apps", .ckb: "هێشتا ئەپی تر نییە", .kmr: "Hêj sepanên din tune ne"],
        .minimizeAll: [.en: "Minimize all", .ar: "تصغير الكل", .de: "Alle minimieren", .ckb: "هەمووی بچووک بکەوە", .kmr: "Hemûyan biçûk bike"],
        .closeAll: [.en: "Close all", .ar: "إغلاق الكل", .de: "Alle schließen", .ckb: "هەمووی دابخە", .kmr: "Hemûyan bigire"],
        .backToMirsa: [.en: "Back to Mirsa", .ar: "رجوع لمرسى", .de: "Zurück zu Mirsa", .ckb: "گەڕانەوە بۆ میرسا", .kmr: "Vegere Mirsa"],
        .closeAllTitle: [.en: "Close all apps?", .ar: "تسكّر كل التطبيقات؟", .de: "Alle Apps schließen?", .ckb: "هەموو ئەپەکان دابخرێن؟", .kmr: "Hemû sepan bên girtin?"],
        .closeAllMessage: [.en: "Every open app closes and you return to Mirsa. You can restore them from Settings › Multitask.",
                           .ar: "كل التطبيقات المفتوحة رح تتسكّر وترجع لمرسى. فيك ترجّعها من الإعدادات › تعدد المهام.",
                           .de: "Alle offenen Apps werden geschlossen und du kehrst zu Mirsa zurück. Wiederherstellen unter Einstellungen › Multitasking.",
                           .ckb: "هەموو ئەپە کراوەکان دادەخرێن و دەگەڕێیتەوە بۆ میرسا. لە ڕێکخستنەکان › فرە ئەرک دەتوانیت بیانگەڕێنیتەوە.",
                           .kmr: "Hemû sepanên vekirî tên girtin û tu vedigerî Mirsa. Ji Mîheng › Pirkarî dikarî wan vegerînî."],
        .closeAllConfirm: [.en: "Close all", .ar: "إغلاق الكل", .de: "Alle schließen", .ckb: "هەمووی دابخە", .kmr: "Hemûyan bigire"],
        .cancel: [.en: "Cancel", .ar: "إلغاء", .de: "Abbrechen", .ckb: "پاشگەزبوونەوە", .kmr: "Betal bike"],
        .closeAppHint: [.en: "Swipe up to close", .ar: "اسحب لفوق للإغلاق", .de: "Zum Schließen nach oben wischen", .ckb: "بۆ داخستن بەرەو سەرەوە ڕابکێشە", .kmr: "Ji bo girtinê ber bi jor ve bikişîne"],
        .restore: [.en: "Restore", .ar: "استرجاع", .de: "Wiederherstellen", .ckb: "گەڕاندنەوە", .kmr: "Vegerîne"],
        .restoreOffer: [.en: "%@ was closed", .ar: "تسكّر %@", .de: "%@ wurde geschlossen", .ckb: "%@ داخرا", .kmr: "%@ hate girtin"],
        .recentlyClosed: [.en: "Recently closed", .ar: "المغلقة مؤخراً", .de: "Zuletzt geschlossen", .ckb: "تازە داخراوەکان", .kmr: "Nû hatine girtin"],
        .switching: [.en: "Switching…", .ar: "عم ينقل…", .de: "Wechsle…", .ckb: "دەگوازرێتەوە…", .kmr: "Tê guhertin…"],
        .settingsTitle: [.en: "Multitask", .ar: "تعدد المهام", .de: "Multitasking", .ckb: "فرە ئەرک", .kmr: "Pirkarî"],
        .settingsToggle: [.en: "Multitask for containers", .ar: "تعدد المهام للحاويات", .de: "Multitasking für Container", .ckb: "فرە ئەرک بۆ کۆنتەینەرەکان", .kmr: "Pirkarî ji bo konteyneran"],
        .settingsFooter: [.en: "Container apps open full screen with a glass handle. Tap it or swipe up from the bottom edge for the app switcher; swipe sideways along the bottom to jump between your last two apps. Only the app in front runs; other cards show their last frame. Nothing leaves this device and container data is never touched.",
                          .ar: "تطبيقات الحاوية بتفتح بكامل الشاشة مع مقبض زجاجي. اضغطه أو اسحب من الحافة التحتية لفوق لتفتح مبدّل التطبيقات، واسحب يمين ويسار على الحافة التحتية لتنتقل بين آخر تطبيقين. بس التطبيق اللي قدامك شغّال، والبطاقات الثانية بتعرض آخر لقطة إلها. ولا شي بيطلع من جهازك وبيانات الحاوية ما بتنلمس.",
                          .de: "Container-Apps öffnen im Vollbild mit einem Glasgriff. Tippe darauf oder wische vom unteren Rand nach oben für den App-Umschalter; wische unten seitlich, um zwischen den letzten zwei Apps zu wechseln. Nur die App im Vordergrund läuft; andere Karten zeigen ihr letztes Bild. Nichts verlässt das Gerät, Container-Daten werden nie angefasst.",
                          .ckb: "ئەپەکانی کۆنتەینەر بە پڕاوپڕی شاشە دەکرێنەوە لەگەڵ دەسگرێکی شووشەیی. دایبگرە یان لە لێواری خوارەوە بەرەو سەرەوە ڕابکێشە بۆ گۆڕەری ئەپەکان؛ لە خوارەوە بە لادا ڕابکێشە بۆ گۆڕین لە نێوان دوایین دوو ئەپ. تەنها ئەپی پێشەوە کار دەکات؛ کارتەکانی تر دوایین وێنەیان پیشان دەدەن. هیچ شتێک لەم ئامێرە دەرناچێت و داتای کۆنتەینەر دەستی لێ نادرێت.",
                          .kmr: "Sepanên konteynerê bi tevahiya ekranê û bi destikekî camî vedibin. Ji bo guhêrbara sepanan wê bitikîne an ji qeraxa jêrîn ber bi jor ve bikişîne; li jêr ber bi alî ve bikişîne da ku di navbera du sepanên dawî de biguherî. Tenê sepana li pêş dixebite; kartên din wêneya xwe ya dawî nîşan didin. Tiştek ji vê amûrê dernakeve û daneyên konteynerê qet nayên destdan."],
        .settingsClear: [.en: "Clear multitask history", .ar: "امسح سجل تعدد المهام", .de: "Multitasking-Verlauf löschen", .ckb: "مێژووی فرە ئەرک بسڕەوە", .kmr: "Dîroka pirkariyê paqij bike"],
        .settingsNothing: [.en: "Nothing closed recently", .ar: "ما في شي مسكّر مؤخراً", .de: "Nichts kürzlich geschlossen", .ckb: "هیچ شتێک بەم دواییانە دانەخراوە", .kmr: "Di van demên dawî de tiştek nehatiye girtin"],
        .returnFailed: [.en: "Open Mirsa from the Home Screen to continue.", .ar: "افتح مرسى من الشاشة الرئيسية لتكمل.", .de: "Öffne Mirsa über den Home-Bildschirm, um fortzufahren.", .ckb: "میرسا لە شاشەی سەرەکی بکەرەوە بۆ بەردەوامبوون.", .kmr: "Ji bo berdewamiyê Mirsa ji ekrana sereke veke."],
        .switcherStyle: [.en: "Switcher style", .ar: "شكل مبدّل التطبيقات", .de: "Umschalter-Stil", .ckb: "شێوازی گۆڕەری ئەپەکان", .kmr: "Şêwaza guhêrbara sepanan"],
        .switcherStyleClassic: [.en: "Classic", .ar: "كلاسيكي", .de: "Klassisch", .ckb: "کلاسیک", .kmr: "Klasîk"],
        .switcherStyleSpatialGlass: [.en: "Spatial Liquid Glass", .ar: "زجاج سائل مكاني", .de: "Räumliches Liquid Glass", .ckb: "شووشەیی بۆشایی", .kmr: "Camî ya Fezayî"],
        .switcherStyleCoverFlow: [.en: "Cover Flow", .ar: "كفر فلو", .de: "Cover Flow", .ckb: "کەڤەر فلۆ", .kmr: "Cover Flow"],
        .openMethodsTitle: [.en: "Open method", .ar: "طريقة الفتح", .de: "Öffnen über", .ckb: "ڕێگای کردنەوە", .kmr: "Rêbaza vekirinê"],
        .openMethodHandle: [.en: "Glass handle", .ar: "الشريط الزجاجي", .de: "Glasgriff", .ckb: "دەسگری شووشەیی", .kmr: "Destikê camî"],
        .openMethodBubble: [.en: "Floating glass bubble", .ar: "فقاعة زجاجية عائمة", .de: "Schwebende Glasblase", .ckb: "بڵقی شووشەیی سەروەر", .kmr: "Baboka camî ya herikbar"],
        .openMethodTopPill: [.en: "Top status pill", .ar: "حبة زجاجية أعلى الشاشة", .de: "Obere Status-Pille", .ckb: "حەبی شووشەیی سەرەوە", .kmr: "Heboka camî ya jorîn"],
        .openMethodBottomHold: [.en: "Swipe up and hold", .ar: "اسحب من الأسفل واترك إصبعك", .de: "Nach oben wischen und halten", .ckb: "بەرەو سەرەوە ڕابکێشە و ڕایبگرە", .kmr: "Ber bi jor ve bikişîne û bigire"],
        .openMethodsFooter: [.en: "Pick one or more ways to open the app switcher. The glass handle stays on by default.",
                            .ar: "اختار طريقة أو أكتر لفتح مبدّل التطبيقات. الشريط الزجاجي يضل شغّال افتراضياً.",
                            .de: "Wähle eine oder mehrere Arten, den App-Umschalter zu öffnen. Der Glasgriff bleibt standardmäßig aktiv.",
                            .ckb: "یەک یان زیاتر ڕێگا هەڵبژێرە بۆ کردنەوەی گۆڕەری ئەپەکان. دەسگری شووشەیی بە شێوەی بنەڕەتی چالاکە.",
                            .kmr: "Yek an çend rêbaz hilbijêre ji bo vekirina guhêrbara sepanan. Destikê camî bi awayê standard çalak dimîne."],
        .bubbleLabel: [.en: "App switcher", .ar: "مبدّل التطبيقات", .de: "App-Umschalter", .ckb: "گۆڕەری ئەپەکان", .kmr: "Guhêrbara sepanan"],
        .bubbleHint: [.en: "Tap to open the app switcher. Drag to move it; it sticks to the nearest side.",
                      .ar: "اضغط لفتح مبدّل التطبيقات. اسحبها لتحريكها وبتلتصق بأقرب طرف.",
                      .de: "Tippen öffnet den App-Umschalter. Ziehen verschiebt sie; sie haftet an der nächsten Seite.",
                      .ckb: "بۆ کردنەوەی گۆڕەری ئەپەکان دابگرە. ڕایبکێشە بۆ گواستنەوەی؛ بە نزیکترین لاوە دەلکێت.",
                      .kmr: "Ji bo vekirina guhêrbara sepanan bitikîne. Bikişîne da ku biguhêzî; li teniştê nêzîktir dizeliqe."],
        .topPillLabel: [.en: "Open app switcher", .ar: "افتح مبدّل التطبيقات", .de: "App-Umschalter öffnen", .ckb: "گۆڕەری ئەپەکان بکەرەوە", .kmr: "Guhêrbara sepanan veke"],
        .topPillHint: [.en: "Tap to open the app switcher.", .ar: "اضغط لفتح مبدّل التطبيقات.", .de: "Tippen öffnet den App-Umschalter.", .ckb: "بۆ کردنەوەی گۆڕەری ئەپەکان دابگرە.", .kmr: "Ji bo vekirina guhêrbara sepanan bitikîne."],
    ]

    /// The text for `key` in `lang`, English when a language is missing.
    static func t(_ key: MTStringKey, _ lang: MTLanguage) -> String {
        table[key]?[lang] ?? table[key]?[.en] ?? key.rawValue
    }

    static func f(_ key: MTStringKey, _ lang: MTLanguage, _ arg: String) -> String {
        t(key, lang).replacingOccurrences(of: "%@", with: arg)
    }

    static func has(_ key: MTStringKey, _ lang: MTLanguage) -> Bool {
        guard let s = table[key]?[lang] else { return false }
        return !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

// MARK: Open method labels

extension MTOpenMethods {
    var stringKey: MTStringKey {
        if self == .glassHandle { return .openMethodHandle }
        if self == .floatingBubble { return .openMethodBubble }
        if self == .topStatusPill { return .openMethodTopPill }
        if self == .bottomHold { return .openMethodBottomHold }
        return .openMethodHandle
    }

    var symbol: String {
        if self == .glassHandle { return "capsule.portrait" }
        if self == .floatingBubble { return "circle.circle" }
        if self == .topStatusPill { return "capsule" }
        if self == .bottomHold { return "hand.draw" }
        return "square.stack.3d.up"
    }
}

// MARK: Theme tokens (mirrors MirsaPalette for the five Hark themes and Classic)

struct MTThemeStyle: Equatable {
    var themeRaw: String
    var isLight: Bool
    var accentHex: UInt32
    var inkHex: UInt32
    var secondaryInkHex: UInt32
    /// Tint laid over the glass, and its strength.
    var glassTintHex: UInt32
    var glassTintAlpha: Double
    /// Liquid Glass on iOS 26 (else a material blur). Classic keeps a solid look.
    var usesNativeGlass: Bool
    /// Backdrop dimming behind the switcher.
    var dimAlpha: Double

    /// Every value of `MirsaTheme` (MirsaStyle.swift). Unknown → Liquid Glass, like MirsaTheme.from.
    static let knownThemes = ["liquid", "classic", "skyGlass", "pearl", "onyx", "vibrant", "porcelainGold", "arcticGlass", "obsidianInk", "sagePaper", "warmCopper"]

    static func forTheme(_ raw: String?) -> MTThemeStyle {
        let key = raw.flatMap { knownThemes.contains($0) ? $0 : nil } ?? "liquid"
        switch key {
        case "classic":
            return MTThemeStyle(themeRaw: key, isLight: false, accentHex: 0x7D61FF, inkHex: 0xFFFFFF, secondaryInkHex: 0xB8B8C8,
                                glassTintHex: 0x15162B, glassTintAlpha: 0.55, usesNativeGlass: false, dimAlpha: 0.55)
        case "skyGlass":
            return MTThemeStyle(themeRaw: key, isLight: false, accentHex: 0x38BDF8, inkHex: 0xFFFFFF, secondaryInkHex: 0xCFE8F7,
                                glassTintHex: 0x38BDF8, glassTintAlpha: 0.14, usesNativeGlass: true, dimAlpha: 0.40)
        case "pearl":
            return MTThemeStyle(themeRaw: key, isLight: true, accentHex: 0x7F77CF, inkHex: 0x29263D, secondaryInkHex: 0x6B6785,
                                glassTintHex: 0xFFFFFF, glassTintAlpha: 0.30, usesNativeGlass: true, dimAlpha: 0.25)
        case "onyx":
            return MTThemeStyle(themeRaw: key, isLight: false, accentHex: 0xD8BD8A, inkHex: 0xF5F5F7, secondaryInkHex: 0xA1A1A6,
                                glassTintHex: 0x0A0A0B, glassTintAlpha: 0.35, usesNativeGlass: true, dimAlpha: 0.60)
        case "vibrant":
            return MTThemeStyle(themeRaw: key, isLight: true, accentHex: 0xFF5E7A, inkHex: 0x191438, secondaryInkHex: 0x5A5478,
                                glassTintHex: 0xFF5E7A, glassTintAlpha: 0.12, usesNativeGlass: true, dimAlpha: 0.25)
        case "porcelainGold":
            return MTThemeStyle(themeRaw: key, isLight: true, accentHex: 0xA6831B, inkHex: 0x2A2320, secondaryInkHex: 0x6B5E55,
                                glassTintHex: 0xC9A227, glassTintAlpha: 0.10, usesNativeGlass: true, dimAlpha: 0.25)
        case "arcticGlass":
            return MTThemeStyle(themeRaw: key, isLight: true, accentHex: 0x0E7AA6, inkHex: 0x0E2433, secondaryInkHex: 0x3F5B6E,
                                glassTintHex: 0x7FC8EC, glassTintAlpha: 0.12, usesNativeGlass: true, dimAlpha: 0.25)
        case "obsidianInk":
            return MTThemeStyle(themeRaw: key, isLight: false, accentHex: 0x2DD4BF, inkHex: 0xF2F7F9, secondaryInkHex: 0xB3C4CC,
                                glassTintHex: 0x2DD4BF, glassTintAlpha: 0.14, usesNativeGlass: true, dimAlpha: 0.55)
        case "sagePaper":
            return MTThemeStyle(themeRaw: key, isLight: true, accentHex: 0x2F6B4F, inkHex: 0x1F2A22, secondaryInkHex: 0x4E5D51,
                                glassTintHex: 0x9DB59B, glassTintAlpha: 0.12, usesNativeGlass: true, dimAlpha: 0.25)
        case "warmCopper":
            return MTThemeStyle(themeRaw: key, isLight: false, accentHex: 0xD98E4A, inkHex: 0xFBF3EA, secondaryInkHex: 0xD8C4B4,
                                glassTintHex: 0xD98E4A, glassTintAlpha: 0.14, usesNativeGlass: true, dimAlpha: 0.55)
        default:
            return MTThemeStyle(themeRaw: "liquid", isLight: false, accentHex: 0x7D61FF, inkHex: 0xFFFFFF, secondaryInkHex: 0xC9C3E8,
                                glassTintHex: 0x7D61FF, glassTintAlpha: 0.10, usesNativeGlass: true, dimAlpha: 0.45)
        }
    }
}
