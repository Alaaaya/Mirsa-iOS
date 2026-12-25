import Foundation

// MARK: - Mirsa Multitask: fast switch (pure model, Foundation only)
//
// Written from scratch for Mirsa. Stays inside the single-process design of
// GuestLoader.m: one container per process, no extension, no extra App ID.
//
// A switch from container A to container B is two cold starts of Mirsa:
//   A (guest) ends → Mirsa starts (host) → AppsStore.launch(B) with every check →
//   Mirsa relaunches → main() runs B before SwiftUI.
// The fast switch makes the host start lean, prewarms B, and covers both starts
// with B's last frame:
//   * A writes a single-use marker (MTFastSwitchMarker) next to the pending launch,
//     in Mirsa's own Library, only for a switch or a restore it started.
//   * The host start that finds a fresh marker whose app matches the pending launch
//     skips the home UI and the deferrable start-up work, and shows B's snapshot.
//     AppsStore.launch still runs unchanged.
//   * B's guest start shows the same snapshot over B until B drew its first frame.
//   * Bundle facts read while prewarming (MTWarmRecord) are reused only for the same
//     app with an identical executable and Info.plist (size, mtime, inode, device),
//     and only for a short time. Any change means a fresh read.

// MARK: Bundle fingerprint and warm cache

/// Identity of a container bundle's executable and Info.plist on disk. Any change
/// (re-sign, update, replace) changes at least one field.
struct MTBundleFingerprint: Codable, Equatable {
    var appID: String
    var executableSize: Int64
    var executableMTimeNs: Int64
    var executableInode: Int64
    var executableDevice: Int64
    var infoSize: Int64
    var infoMTimeNs: Int64

    /// Order of the integer facts MirsaMultitaskPrewarm.m returns.
    static let factCount = 12
    enum Fact: Int {
        case status = 0, executableSize, executableMTimeNs, executableInode, executableDevice
        case infoSize, infoMTimeNs, entryOffset, hasCodeSignature, warmedFiles, warmedBytes, signatureAttached
    }

    init(appID: String, executableSize: Int64, executableMTimeNs: Int64, executableInode: Int64,
         executableDevice: Int64, infoSize: Int64, infoMTimeNs: Int64) {
        self.appID = appID
        self.executableSize = executableSize
        self.executableMTimeNs = executableMTimeNs
        self.executableInode = executableInode
        self.executableDevice = executableDevice
        self.infoSize = infoSize
        self.infoMTimeNs = infoMTimeNs
    }

    /// From the prewarm facts; nil unless the bundle read cleanly.
    init?(appID: String, facts: [Int64]) {
        guard facts.count >= MTBundleFingerprint.factCount, facts[Fact.status.rawValue] == 0,
              facts[Fact.executableSize.rawValue] > 0, facts[Fact.executableInode.rawValue] != 0 else { return nil }
        self.init(appID: appID,
                  executableSize: facts[Fact.executableSize.rawValue],
                  executableMTimeNs: facts[Fact.executableMTimeNs.rawValue],
                  executableInode: facts[Fact.executableInode.rawValue],
                  executableDevice: facts[Fact.executableDevice.rawValue],
                  infoSize: facts[Fact.infoSize.rawValue],
                  infoMTimeNs: facts[Fact.infoMTimeNs.rawValue])
    }
}

/// What prewarming learned about a bundle. Only facts that are safe to reuse while the
/// bundle is byte-for-byte the same file; never data from the container's data folder.
struct MTWarmRecord: Codable, Equatable {
    var fingerprint: MTBundleFingerprint
    var validatedAt: Date
    var entryOffset: Int64
    var hasCodeSignature: Bool
    var name: String
    var userActivityTypes: [String]

    /// A cached record is reused within this window only.
    static let maxAge: TimeInterval = 90

    /// Structural checks the loader needs anyway: an entry point and a code signature.
    var looksLaunchable: Bool { entryOffset > 0 && hasCodeSignature }

    /// Reuse only for the identical bundle, recently validated. A clock that moved
    /// backwards never extends the window.
    func usable(for current: MTBundleFingerprint?, now: Date) -> Bool {
        guard let current, current == fingerprint, looksLaunchable else { return false }
        let age = now.timeIntervalSince(validatedAt)
        return age >= -2 && age <= MTWarmRecord.maxAge
    }
}

// MARK: Fast-switch marker

/// Written by the guest process for a switch or a restore it started, read once by the
/// next host start. Lives in MTState (Mirsa's own Application Support).
struct MTFastSwitchMarker: Codable, Equatable {
    var appID: String
    var nonce: String
    var createdAt: Date
    /// When the owner tapped (for the timing log).
    var tapAt: Date

    /// The host start has to begin within this window, or Mirsa opens normally.
    static let maxAge: TimeInterval = 15
}

enum MTFastSwitchRejection: String, Equatable {
    case disabled, noMarker, expired, futureDated, noPending, stalePending, appMismatch, unsafeID, alreadyUsed
}

enum MTFastSwitchDecision: Equatable {
    case fast(appID: String, nonce: String)
    case normal(MTFastSwitchRejection)

    var isFast: Bool { if case .fast = self { return true } else { return false } }
}

enum MTFastSwitchPolicy {
    /// Fast only when every condition holds: the feature is on, the marker is fresh and
    /// unused, and it names the same app as the pending launch. Otherwise Mirsa starts
    /// exactly as before.
    static func decide(enabled: Bool, marker: MTFastSwitchMarker?, pending: MTPendingLaunch?,
                       lastUsedNonce: String?, now: Date) -> MTFastSwitchDecision {
        guard enabled else { return .normal(.disabled) }
        guard let marker else { return .normal(.noMarker) }
        guard MTPathGuard.isSafeComponent(marker.appID), !marker.nonce.isEmpty else { return .normal(.unsafeID) }
        if let used = lastUsedNonce, used == marker.nonce { return .normal(.alreadyUsed) }
        let age = now.timeIntervalSince(marker.createdAt)
        if age < -2 { return .normal(.futureDated) }
        if age > MTFastSwitchMarker.maxAge { return .normal(.expired) }
        guard let pending else { return .normal(.noPending) }
        guard pending.isFresh(now: now) else { return .normal(.stalePending) }
        guard pending.appID == marker.appID else { return .normal(.appMismatch) }
        return .fast(appID: marker.appID, nonce: marker.nonce)
    }
}

// MARK: Launch cover (the last frame shown until the app's first frame)

/// Written by the host right before it hands the launch to the loader; read once by
/// the guest start of the same app.
struct MTLaunchCover: Codable, Equatable {
    var appID: String
    var requestedAt: Date
    var tapAt: Date?

    static let maxAge: TimeInterval = 20

    func applies(to appID: String, now: Date) -> Bool {
        guard self.appID == appID else { return false }
        let age = now.timeIntervalSince(requestedAt)
        return age >= -2 && age <= MTLaunchCover.maxAge
    }
}

enum MTCoverContent: Equatable {
    /// The app's last captured frame.
    case snapshot
    /// No frame yet: the app's name on the theme background.
    case placeholder
}

enum MTCoverPhase: Equatable { case hidden, covering, revealing, finished, failed }

enum MTCoverEffect: Equatable { case show(MTCoverContent), crossFade, remove, fallbackHome }

/// Cover lifecycle, the same for the host start and the guest start.
struct MTCoverMachine: Equatable {
    private(set) var phase: MTCoverPhase = .hidden

    /// Frames the app must have drawn before the cover fades (its first real frame).
    static let framesBeforeReveal = 2
    static let crossFadeSeconds = 0.22
    /// The guest start never keeps the cover longer than this, even if the app is slow.
    static let guestMaxCoverSeconds = 4.0
    /// The host start gives up waiting for the hand-off after this and shows Mirsa.
    static let hostMaxCoverSeconds = 8.0

    mutating func start(hasSnapshot: Bool) -> [MTCoverEffect] {
        guard phase == .hidden else { return [] }
        phase = .covering
        return [.show(hasSnapshot ? .snapshot : .placeholder)]
    }

    /// The live app drew its first frame (guest) or the hand-off was accepted (host).
    mutating func firstFrame() -> [MTCoverEffect] {
        guard phase == .covering else { return [] }
        phase = .revealing
        return [.crossFade]
    }

    mutating func fadeFinished() -> [MTCoverEffect] {
        guard phase == .revealing else { return [] }
        phase = .finished
        return [.remove]
    }

    /// Guest: the time cap passed, reveal anyway. Host: the switch did not happen.
    mutating func timeout(isHost: Bool) -> [MTCoverEffect] {
        guard phase == .covering else { return [] }
        if isHost { phase = .failed; return [.remove, .fallbackHome] }
        phase = .revealing
        return [.crossFade]
    }

    /// The switch failed: drop the cover and show Mirsa with a message.
    mutating func fail() -> [MTCoverEffect] {
        guard phase == .covering || phase == .revealing else { return [] }
        phase = .failed
        return [.remove, .fallbackHome]
    }
}

// MARK: Deferred host start-up work

/// Work Mirsa's start does that opening the next container never needs. On the fast
/// path it waits; if the switch does not happen, it runs once, as on a normal start.
enum MTStartupWork: String, CaseIterable {
    case homeInterface, storeSectionRefresh, fixInboxSync, notificationsForeground, tmpRecovery, tmpSweep
    case crashNoticeAlert, localVPNResume, deviceIdentityRefresh, loopbackServer, installActivities
    case openInQueue, wishlistSchedule

    /// Must never wait: identity, signing and safety checks that AppsStore.launch uses.
    static let essential: [String] = [
        "PortableBackup43Startup", "AppsStore.shared (library, recovery journals, signing identity)",
        "AppsStore.launch (team/cert checks, re-sign, ownership lease, launch token)", "registerBackgroundTask",
    ]
}

// MARK: Timing (local log only)

enum MTSwitchStage: String, CaseIterable {
    case tap, hostStart, hostDecision, launchRequested, handedOff, guestPrepare, guestFirstFrame
}

/// Milliseconds between two stages; nil when either is missing or out of order.
enum MTSwitchTiming {
    static func milliseconds(from start: Date?, to end: Date?) -> Int? {
        guard let start, let end else { return nil }
        let ms = end.timeIntervalSince(start) * 1000
        guard ms.isFinite, ms >= 0, ms < 600_000 else { return nil }
        return Int(ms.rounded())
    }

    /// One log line, numbers only (no paths, no names).
    static func summary(_ marks: [MTSwitchStage: Date]) -> String {
        let tap = marks[.tap]
        return MTSwitchStage.allCases.dropFirst().compactMap { stage -> String? in
            milliseconds(from: tap, to: marks[stage]).map { "\(stage.rawValue)=\($0)ms" }
        }.joined(separator: " ")
    }
}

// MARK: Prewarm limits

enum MTPrewarmLimits {
    /// Files read ahead in a bundle (executable plus embedded frameworks/dylibs).
    static let maxFiles = 24
    /// Total bytes hinted for read-ahead.
    static let maxBytes: Int64 = 768 * 1024 * 1024

    /// The target bundle is a sibling of the running bundle in the same folder, by its
    /// own id. Nothing outside that folder is ever touched.
    static func siblingBundlePath(runningBundlePath: String, targetAppID: String) -> String? {
        guard MTPathGuard.isSafeComponent(targetAppID), runningBundlePath.hasPrefix("/") else { return nil }
        var running = runningBundlePath
        while running.count > 1 && running.hasSuffix("/") { running.removeLast() }
        let comps = running.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard let last = comps.last, last.hasSuffix(".app"), last.count > 4,
              !comps.contains(".."), !comps.contains(".") else { return nil }
        // Plain string work on purpose: no symlink or /private resolution that could make
        // the target and its folder disagree.
        return "/" + (comps.dropLast() + [targetAppID + ".app"]).joined(separator: "/")
    }
}
