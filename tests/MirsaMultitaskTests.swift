import Foundation
import XCTest
#if canImport(Mirsa)
@testable import Mirsa
#endif

/// Pure-logic tests for Mirsa Multitask (ios-app/Apps/MirsaMultitaskCore.swift).
/// Runs hosted in MirsaTests and portably (Linux swiftc + XCTest) via scripts/test-multitask.py.
final class MirsaMultitaskTests: XCTestCase {
    private let screen = MTSize(width: 390, height: 844)
    private let safe = MTInsets(top: 47, left: 0, bottom: 34, right: 0)
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: 1/10 toggle gating

    func testToggleDefaultsOffAndGatesOverlay() {
        XCTAssertFalse(MirsaMultitaskKeys.enabledDefault)
        XCTAssertFalse(MTGate.enabled(from: nil))
        XCTAssertFalse(MTGate.enabled(from: "yes"))
        XCTAssertTrue(MTGate.enabled(from: true))
        XCTAssertTrue(MTGate.enabled(from: NSNumber(value: true)))
        XCTAssertFalse(MTGate.enabled(from: NSNumber(value: false)))
        XCTAssertFalse(MTGate.overlayAllowed(enabled: false, guestRunning: true))
        XCTAssertFalse(MTGate.overlayAllowed(enabled: true, guestRunning: false))
        XCTAssertTrue(MTGate.overlayAllowed(enabled: true, guestRunning: true))
        XCTAssertFalse(MTGate.hostBridgeAllowed(enabled: false))
        XCTAssertTrue(MTGate.hostBridgeAllowed(enabled: true))
    }

    // MARK: 2 handle snapping and persistence

    func testHandleSnapsToNearestEdge() {
        XCTAssertEqual(MTHandlePosition.snap(center: MTPoint(x: 10, y: 400), in: screen, safe: safe).edge, .left)
        XCTAssertEqual(MTHandlePosition.snap(center: MTPoint(x: 380, y: 400), in: screen, safe: safe).edge, .right)
        XCTAssertEqual(MTHandlePosition.snap(center: MTPoint(x: 200, y: 60), in: screen, safe: safe).edge, .top)
        XCTAssertEqual(MTHandlePosition.snap(center: MTPoint(x: 200, y: 800), in: screen, safe: safe).edge, .bottom)
        // Out-of-bounds drops are clamped onto the screen.
        XCTAssertEqual(MTHandlePosition.snap(center: MTPoint(x: -500, y: 400), in: screen, safe: safe).edge, .left)
        XCTAssertEqual(MTHandlePosition.snap(center: MTPoint(x: 9999, y: 400), in: screen, safe: safe).edge, .right)
    }

    func testHandleFractionIsClampedAndKeepsPositionAlongEdge() {
        let mid = MTHandlePosition.snap(center: MTPoint(x: 385, y: 47 + (844 - 47 - 34) / 2), in: screen, safe: safe)
        XCTAssertEqual(mid.edge, .right)
        XCTAssertEqual(mid.fraction, 0.5, accuracy: 0.001)
        let corner = MTHandlePosition.snap(center: MTPoint(x: 389, y: 50), in: screen, safe: safe)
        XCTAssertGreaterThanOrEqual(corner.fraction, MTHandlePosition.minFraction)
        XCTAssertEqual(MTHandlePosition(edge: .left, fraction: 5).fraction, MTHandlePosition.maxFraction)
        XCTAssertEqual(MTHandlePosition(edge: .left, fraction: -1).fraction, MTHandlePosition.minFraction)
        XCTAssertEqual(MTHandlePosition(edge: .left, fraction: .nan).fraction, 0.5)
    }

    func testHandleCenterStaysInsideSafeArea() {
        for edge in MTEdge.allCases {
            for f in [0.0, 0.5, 1.0] {
                let c = MTHandlePosition(edge: edge, fraction: f).center(in: screen, safe: safe, length: 64, thickness: 8)
                XCTAssertGreaterThanOrEqual(c.x, 0); XCTAssertLessThanOrEqual(c.x, screen.width)
                XCTAssertGreaterThanOrEqual(c.y, safe.top); XCTAssertLessThanOrEqual(c.y, screen.height - safe.bottom)
            }
        }
        let snapped = MTHandlePosition.snap(center: MTPoint(x: 5, y: 300), in: screen, safe: safe)
        let back = snapped.center(in: screen, safe: safe, length: 64, thickness: 8)
        XCTAssertLessThan(back.x, 20)
    }

    func testHandleEncodingRoundTripAndResolverPrecedence() {
        let p = MTHandlePosition(edge: .bottom, fraction: 0.25)
        XCTAssertEqual(MTHandlePosition(encoded: p.encoded), p)
        XCTAssertNil(MTHandlePosition(encoded: nil))
        XCTAssertNil(MTHandlePosition(encoded: "diagonal:0.5"))
        XCTAssertNil(MTHandlePosition(encoded: "left"))
        XCTAssertNil(MTHandlePosition(encoded: "left:abc"))
        // Journal (drag while a container ran) beats defaults; defaults beat the default.
        let journal = MTHandlePosition(edge: .top, fraction: 0.7)
        XCTAssertEqual(MTHandleResolver.resolve(defaultsRaw: p.encoded, journal: journal, rtl: false), journal)
        XCTAssertEqual(MTHandleResolver.resolve(defaultsRaw: p.encoded, journal: nil, rtl: false), p)
        XCTAssertEqual(MTHandleResolver.resolve(defaultsRaw: "junk", journal: nil, rtl: false), .defaultPosition(rtl: false))
    }

    func testHandleJournalPersistsInState() {
        var s = MTState()
        s.handleJournal = MTHandlePosition(edge: .left, fraction: 0.3)
        let back = MTState.decode(s.encoded())
        XCTAssertEqual(back.handleJournal, s.handleJournal)
    }

    // MARK: 6/7 gestures

    func testBottomSwipeUpOpensSwitcher() {
        let s = MTGestureSample(start: MTPoint(x: 195, y: 835), translation: MTPoint(x: 6, y: -140), bounds: screen)
        XCTAssertEqual(MTGestureClassifier.classify(s, rtl: false), .openSwitcher)
        XCTAssertEqual(MTGestureClassifier.classify(s, rtl: true), .openSwitcher)
        let flick = MTGestureSample(start: MTPoint(x: 195, y: 840), translation: MTPoint(x: 0, y: -35),
                                    velocity: MTPoint(x: 0, y: -1200), bounds: screen)
        XCTAssertEqual(MTGestureClassifier.classify(flick, rtl: false), .openSwitcher)
    }

    func testShortOrInteriorGesturesDoNothing() {
        XCTAssertEqual(MTGestureClassifier.classify(MTGestureSample(start: MTPoint(x: 195, y: 835), translation: MTPoint(x: 0, y: -20), bounds: screen), rtl: false), .none)
        XCTAssertEqual(MTGestureClassifier.classify(MTGestureSample(start: MTPoint(x: 195, y: 400), translation: MTPoint(x: 0, y: -300), bounds: screen), rtl: false), .none)
        // Left edge in the upper part of the screen is the guest's own back swipe: untouched.
        XCTAssertEqual(MTGestureClassifier.origin(of: MTPoint(x: 5, y: 300), in: screen), .interior)
        XCTAssertFalse(MTGestureClassifier.mayBegin(at: MTPoint(x: 5, y: 300), in: screen))
        XCTAssertTrue(MTGestureClassifier.mayBegin(at: MTPoint(x: 5, y: 700), in: screen))
        // Diagonal along the bottom is ambiguous.
        XCTAssertEqual(MTGestureClassifier.classify(MTGestureSample(start: MTPoint(x: 195, y: 835), translation: MTPoint(x: 70, y: -70), bounds: screen), rtl: false), .none)
        // From the left edge the finger has to travel right.
        XCTAssertEqual(MTGestureClassifier.classify(MTGestureSample(start: MTPoint(x: 4, y: 700), translation: MTPoint(x: -90, y: 0), bounds: screen), rtl: false), .none)
    }

    func testEdgeSwipesQuickSwitchWithRTLMirroring() {
        let bottomRight = MTGestureSample(start: MTPoint(x: 100, y: 830), translation: MTPoint(x: 120, y: -4), bounds: screen)
        XCTAssertEqual(MTGestureClassifier.classify(bottomRight, rtl: false), .quickSwitch(.previous))
        XCTAssertEqual(MTGestureClassifier.classify(bottomRight, rtl: true), .quickSwitch(.next))
        let fromLeft = MTGestureSample(start: MTPoint(x: 6, y: 720), translation: MTPoint(x: 110, y: 10), bounds: screen)
        XCTAssertEqual(MTGestureClassifier.origin(of: fromLeft.start, in: screen), .leftEdge)
        XCTAssertEqual(MTGestureClassifier.classify(fromLeft, rtl: false), .quickSwitch(.previous))
        XCTAssertEqual(MTGestureClassifier.classify(fromLeft, rtl: true), .quickSwitch(.next))
        let fromRight = MTGestureSample(start: MTPoint(x: 386, y: 720), translation: MTPoint(x: -110, y: 10), bounds: screen)
        XCTAssertEqual(MTGestureClassifier.origin(of: fromRight.start, in: screen), .rightEdge)
        XCTAssertEqual(MTGestureClassifier.classify(fromRight, rtl: false), .quickSwitch(.next))
        XCTAssertEqual(MTGestureClassifier.classify(fromRight, rtl: true), .quickSwitch(.previous))
    }

    // MARK: 7 last-two toggle

    func testLastTwoAppsToggle() {
        var r = MTRecents()
        XCTAssertNil(r.quickSwitchTarget(current: nil))
        r.activate(appID: "a", name: "A", at: t0)
        XCTAssertNil(r.quickSwitchTarget(current: "a"))
        r.activate(appID: "b", name: "B", at: t0 + 1)
        XCTAssertEqual(r.quickSwitchTarget(current: "b"), "a")
        // Switching makes "a" current: the toggle goes back to "b".
        r.activate(appID: "a", name: "A", at: t0 + 2)
        XCTAssertEqual(r.quickSwitchTarget(current: "a"), "b")
        r.activate(appID: "c", name: "C", at: t0 + 3)
        XCTAssertEqual(r.quickSwitchTarget(current: "c"), "a")
        XCTAssertEqual(r.quickSwitchTarget(current: nil), "c")
        XCTAssertEqual(r.ids, ["c", "a", "b"])
    }

    func testRecentsCapAndSceneSurvivesReactivation() {
        var r = MTRecents()
        for i in 0..<20 { r.activate(appID: "app\(i)", name: "\(i)", at: t0 + Double(i)) }
        XCTAssertEqual(r.apps.count, MTRecents.cap)
        XCTAssertEqual(r.apps.first?.appID, "app19")
        r.updateScene(appID: "app19", scene: MTSceneInfo(tabIndex: 2))
        r.activate(appID: "app19", name: "19", at: t0 + 100)
        XCTAssertEqual(r.app("app19")?.scene?.tabIndex, 2)
    }

    // MARK: 3/4/5 switcher state machine

    private func machine(current: String? = "b") -> MTSwitcher {
        var r = MTRecents()
        r.activate(appID: "a", name: "A", at: t0)
        r.activate(appID: "b", name: "B", at: t0 + 1)
        return MTSwitcher(recents: r, currentAppID: current)
    }

    func testOpenAndDismiss() {
        var m = machine()
        XCTAssertEqual(m.handle(.open), [.present])
        XCTAssertEqual(m.phase, .presented)
        XCTAssertEqual(m.handle(.open), [])
        XCTAssertEqual(m.handle(.dismiss), [.dismiss])
        XCTAssertEqual(m.phase, .hidden)
    }

    func testTapCardSwitchesOrDismissesForCurrent() {
        var m = machine()
        _ = m.handle(.open)
        XCTAssertEqual(m.handle(.tapCard("b")), [.dismiss])
        _ = m.handle(.open)
        XCTAssertEqual(m.handle(.tapCard("zzz")), [])
        XCTAssertEqual(m.handle(.tapCard("a")), [.switchTo("a")])
        XCTAssertEqual(m.phase, .leaving)
        // Nothing else happens while the process is ending.
        XCTAssertEqual(m.handle(.tapCard("b")), [])
        XCTAssertEqual(m.handle(.backToMirsa), [])
    }

    func testSwipeUpClosesCardAndKeepsRestoreRecord() {
        var m = machine()
        _ = m.handle(.open)
        XCTAssertEqual(m.handle(.swipeUpCard("a"), now: t0 + 10), [.closeCard("a", returnsToHost: false)])
        XCTAssertEqual(m.phase, .presented)
        XCTAssertEqual(m.recents.ids, ["b"])
        XCTAssertEqual(m.shelf.records.first?.appID, "a")
        XCTAssertEqual(m.shelf.records.first?.reason, .swipedUp)
        XCTAssertEqual(m.handle(.swipeUpCard("b"), now: t0 + 11), [.closeCard("b", returnsToHost: true)])
        XCTAssertEqual(m.phase, .leaving)
    }

    func testCloseAllNeedsConfirmation() {
        var m = machine()
        _ = m.handle(.open)
        XCTAssertEqual(m.handle(.closeAllTapped), [.askCloseAllConfirmation])
        XCTAssertEqual(m.phase, .confirmingCloseAll)
        // Cards cannot be acted on while the confirmation is up.
        XCTAssertEqual(m.handle(.tapCard("a")), [])
        XCTAssertEqual(m.handle(.swipeUpCard("a")), [])
        XCTAssertEqual(m.handle(.closeAllCancelled), [])
        XCTAssertEqual(m.phase, .presented)
        XCTAssertEqual(m.recents.ids, ["b", "a"])
        // Confirmed: every card closes, each one restorable.
        XCTAssertEqual(m.handle(.closeAllTapped), [.askCloseAllConfirmation])
        XCTAssertEqual(m.handle(.closeAllConfirmed, now: t0 + 20), [.closeAll(["b", "a"])])
        XCTAssertTrue(m.recents.apps.isEmpty)
        XCTAssertEqual(Set(m.shelf.records.map(\.appID)), ["a", "b"])
        XCTAssertTrue(m.shelf.records.allSatisfy { $0.reason == .closeAll })
        XCTAssertEqual(m.phase, .leaving)
    }

    func testCloseAllConfirmationNeverFiresWithoutTapOrWhenEmpty() {
        var m = machine()
        _ = m.handle(.open)
        XCTAssertEqual(m.handle(.closeAllConfirmed), [])
        var empty = MTSwitcher(recents: MTRecents(), currentAppID: nil)
        _ = empty.handle(.open)
        XCTAssertEqual(empty.handle(.closeAllTapped), [])
    }

    func testMinimizeAllAndBackToMirsa() {
        var m = machine()
        _ = m.handle(.open)
        XCTAssertEqual(m.handle(.minimizeAll), [.returnToHost(.minimize)])
        XCTAssertEqual(m.recents.ids, ["b", "a"], "minimize keeps every card")
        var n = machine()
        XCTAssertEqual(n.handle(.backToMirsa), [.returnToHost(.back)])
        XCTAssertEqual(n.recents.ids, ["b", "a"])
    }

    func testQuickSwitchFromMachine() {
        var m = machine()
        XCTAssertEqual(m.handle(.quickSwitch(.previous)), [.switchTo("a")])
        var single = MTSwitcher(recents: MTRecents(apps: [MTRecentApp(appID: "a", name: "A", lastActive: t0)]), currentAppID: "a")
        XCTAssertEqual(single.handle(.quickSwitch(.next)), [])
        XCTAssertEqual(single.phase, .hidden)
    }

    func testSwitchCarriesSuspendedAppSceneToItsNextLaunch() {
        var m = machine()
        XCTAssertNil(m.resumeRecord(for: "a", now: t0), "no scene captured yet")
        m.updateScene(appID: "a", scene: MTSceneInfo(tabIndex: 3, route: ["Inbox"]))
        let record = m.resumeRecord(for: "a", now: t0)
        XCTAssertEqual(record?.reason, .resume)
        XCTAssertEqual(record?.scene?.tabIndex, 3)
        m.updateScene(appID: "a", scene: MTSceneInfo())
        XCTAssertNil(m.resumeRecord(for: "a", now: t0), "an empty scene restores nothing")
    }

    // MARK: 8 restore records

    func testRestoreShelfOfferExpiryCapAndTake() {
        var shelf = MTRestoreShelf()
        XCTAssertNil(shelf.offer(now: t0))
        shelf.add(MTRestoreRecord(appID: "a", name: "A", closedAt: t0, reason: .swipedUp, scene: MTSceneInfo(tabIndex: 1, route: ["Library"])))
        XCTAssertEqual(shelf.offer(now: t0 + 10)?.appID, "a")
        XCTAssertNil(shelf.offer(now: t0 + MTRestoreShelf.offerWindow + 1), "offer is only shown right after a close")
        // Same app again replaces the older record.
        shelf.add(MTRestoreRecord(appID: "a", name: "A", closedAt: t0 + 5, reason: .closeAll, scene: nil))
        XCTAssertEqual(shelf.records.count, 1)
        for i in 0..<20 { shelf.add(MTRestoreRecord(appID: "x\(i)", name: "X", closedAt: t0, reason: .swipedUp, scene: nil)) }
        XCTAssertEqual(shelf.records.count, MTRestoreShelf.cap)
        shelf.prune(now: t0 + MTRestoreShelf.lifetime + 10)
        XCTAssertTrue(shelf.records.isEmpty)
        shelf.add(MTRestoreRecord(appID: "b", name: "B", closedAt: t0, reason: .swipedUp, scene: nil))
        XCTAssertEqual(shelf.take("b")?.appID, "b")
        XCTAssertNil(shelf.take("b"))
    }

    func testRestoreEventNeedsRecord() {
        var m = machine()
        XCTAssertEqual(m.handle(.restore("a")), [])
        _ = m.handle(.open)
        _ = m.handle(.swipeUpCard("a"), now: t0)
        XCTAssertEqual(m.handle(.restore("a")), [.restore("a")])
    }

    func testSceneInfoIsBoundedAndPlainJSON() {
        let long = String(repeating: "x", count: 500)
        let info = MTSceneInfo(activityType: "", activityTitle: long, userInfoJSON: String(repeating: "y", count: MTSceneInfo.maxUserInfoBytes + 1),
                               tabIndex: -3, route: Array(repeating: long, count: 20))
        XCTAssertNil(info.activityType)
        XCTAssertEqual(info.activityTitle?.count, 256)
        XCTAssertNil(info.userInfoJSON)
        XCTAssertNil(info.tabIndex)
        XCTAssertEqual(info.route.count, MTSceneInfo.maxRouteItems)
        XCTAssertTrue(info.route.allSatisfy { $0.count == MTSceneInfo.maxRouteItemLength })
        XCTAssertEqual(MTSceneInfo.userInfoJSON(["id": 7, "q": "x"]), "{\"id\":7,\"q\":\"x\"}")
        XCTAssertNil(MTSceneInfo.userInfoJSON(["d": Date()]))
        XCTAssertNil(MTSceneInfo.userInfoJSON([:]))
        XCTAssertEqual(MTSceneInfo(route: ["Root", "Library", "Album"]).routeSummary, "Library › Album")
    }

    func testPendingLaunchFreshness() {
        let p = MTPendingLaunch(appID: "a", requestedAt: t0, restore: false)
        XCTAssertTrue(p.isFresh(now: t0 + 3))
        XCTAssertFalse(p.isFresh(now: t0 + MTPendingLaunch.maxAge + 1))
        XCTAssertFalse(p.isFresh(now: t0 - 60), "a clock jump back never replays a launch")
    }

    func testStateRoundTripAndCorruptionFallsBackToEmpty() {
        var s = MTState()
        s.recents.activate(appID: "a", name: "A", at: t0)
        s.shelf.add(MTRestoreRecord(appID: "b", name: "B", closedAt: t0, reason: .closeAll, scene: MTSceneInfo(activityType: "com.x.view", tabIndex: 1)))
        s.pending = MTPendingLaunch(appID: "b", requestedAt: t0, restore: true)
        XCTAssertEqual(MTState.decode(s.encoded()), s)
        XCTAssertEqual(MTState.decode(Data("not json".utf8)), MTState())
        XCTAssertEqual(MTState.decode(nil), MTState())
        XCTAssertEqual(MTState.decode(Data("{\"version\":99}".utf8)), MTState())
    }

    // MARK: no container data

    func testPathGuardOnlyAllowsMirsaOwnFolders() {
        let home = "/private/var/mobile/Containers/Data/Application/0F0F0F0F-0000-1111-2222-333333333333"
        let homeURL = URL(fileURLWithPath: home)
        XCTAssertTrue(MTPathGuard.isAllowedWrite(MTPathGuard.stateFile(hostHome: homeURL).path, hostHome: home))
        XCTAssertTrue(MTPathGuard.isAllowedWrite(MTPathGuard.snapshotFile(hostHome: homeURL, appID: "com.a.b")!.path, hostHome: home))
        XCTAssertFalse(MTPathGuard.isAllowedWrite(home + "/Library/Application Support/Mirsa/Container/Data/com.a.b/x", hostHome: home))
        XCTAssertFalse(MTPathGuard.isAllowedWrite(home + "/Library/Application Support/MirsaMultitask/../Container/x", hostHome: home))
        XCTAssertFalse(MTPathGuard.isAllowedWrite(home + "/Documents/x", hostHome: home))
        XCTAssertFalse(MTPathGuard.isAllowedWrite("/var/mobile/other/Library/Caches/MirsaMultitask/x", hostHome: home))
        XCTAssertFalse(MTPathGuard.isAllowedWrite(home + "/Library/Caches/MirsaMultitask/", hostHome: home))
        XCTAssertNil(MTPathGuard.snapshotFile(hostHome: homeURL, appID: "../evil"))
        XCTAssertNil(MTPathGuard.snapshotFile(hostHome: homeURL, appID: "a/b"))
        XCTAssertTrue(MTPathGuard.isSafeComponent("com.example.App-1_2"))
        XCTAssertFalse(MTPathGuard.isSafeComponent(".."))
    }

    // MARK: 9 RTL, localization, themes

    func testRTLMirroring() {
        XCTAssertTrue(MTLanguage.ar.isRTL); XCTAssertTrue(MTLanguage.ckb.isRTL)
        XCTAssertFalse(MTLanguage.en.isRTL); XCTAssertFalse(MTLanguage.de.isRTL); XCTAssertFalse(MTLanguage.kmr.isRTL)
        XCTAssertEqual(MTLanguage.from(nil), .ar)
        XCTAssertEqual(MTHandlePosition.defaultPosition(rtl: false).edge, .right)
        XCTAssertEqual(MTHandlePosition.defaultPosition(rtl: true).edge, .left)
        XCTAssertEqual(MTLayout.visualOrder(["1", "2", "3"], rtl: false), ["1", "2", "3"])
        XCTAssertEqual(MTLayout.visualOrder(["1", "2", "3"], rtl: true), ["3", "2", "1"])
        XCTAssertEqual(MTLayout.initialScrollFraction(rtl: false), 0)
        XCTAssertEqual(MTLayout.initialScrollFraction(rtl: true), 1)
        XCTAssertEqual(MTGestureClassifier.direction(dx: 50, rtl: false), .previous)
        XCTAssertEqual(MTGestureClassifier.direction(dx: 50, rtl: true), .next)
        XCTAssertEqual(MTGestureClassifier.direction(dx: -50, rtl: true), .previous)
        // A handle the owner placed is physical: a language change never moves it.
        let placed = MTHandlePosition(edge: .right, fraction: 0.6)
        XCTAssertEqual(MTHandleResolver.resolve(defaultsRaw: placed.encoded, journal: nil, rtl: true), placed)
    }

    func testCardsPutRunningAppFirst() {
        var r = MTRecents()
        r.activate(appID: "a", name: "A", at: t0)
        r.activate(appID: "b", name: "B", at: t0 + 1)
        let cards = MTLayout.cards(recents: r, current: "a", snapshotExists: { $0 == "b" })
        XCTAssertEqual(cards.map(\.appID), ["a", "b"])
        XCTAssertEqual(cards.map(\.isLive), [true, false])
        XCTAssertEqual(cards.map(\.hasSnapshot), [false, true])
    }

    func testLocalizationKeysPresentInArabicAndEnglish() {
        for key in MTStringKey.allCases {
            XCTAssertTrue(MTStrings.has(key, .en), "en missing \(key)")
            XCTAssertTrue(MTStrings.has(key, .ar), "ar missing \(key)")
            for lang in MTLanguage.allCases { XCTAssertTrue(MTStrings.has(key, lang), "\(lang) missing \(key)") }
        }
        XCTAssertNotEqual(MTStrings.t(.closeAll, .ar), MTStrings.t(.closeAll, .en))
        XCTAssertEqual(MTStrings.f(.restoreOffer, .en, "Notes"), "Notes was closed")
        XCTAssertTrue(MTStrings.f(.restoreOffer, .ar, "Notes").contains("Notes"))
    }

    // MARK: spec point 3 end to end: a drop on any side survives the process ending

    func testHandleDroppedOnEverySideIsRememberedAcrossRelaunch() {
        let drops: [(MTPoint, MTEdge)] = [(MTPoint(x: 3, y: 500), .left), (MTPoint(x: 388, y: 300), .right),
                                         (MTPoint(x: 120, y: 50), .top), (MTPoint(x: 260, y: 806), .bottom)]
        for (point, edge) in drops {
            let dropped = MTHandlePosition.snap(center: point, in: screen, safe: safe)
            XCTAssertEqual(dropped.edge, edge)
            // Guest process: journaled in Mirsa's own state file.
            var guestState = MTState()
            guestState.handleJournal = dropped
            let onDisk = guestState.encoded()
            // Mirsa: merges the journal into its defaults ("edge:fraction") and clears it.
            var hostState = MTState.decode(onDisk)
            let defaultsValue = hostState.handleJournal?.encoded
            hostState.handleJournal = nil
            // Next container launch, either language: the same physical spot.
            for rtl in [false, true] {
                let resolved = MTHandleResolver.resolve(defaultsRaw: defaultsValue, journal: hostState.handleJournal, rtl: rtl)
                XCTAssertEqual(resolved.edge, edge)
                XCTAssertEqual(resolved.fraction, dropped.fraction, accuracy: 0.0001)
            }
        }
    }

    // MARK: spec point 9 end to end: the running app closed by mistake comes back

    func testAccidentalCloseOfRunningAppIsOfferedThenRestored() {
        var m = machine(current: "b")
        _ = m.handle(.open, now: t0)
        m.updateScene(appID: "b", scene: MTSceneInfo(activityType: "com.b.thread", tabIndex: 2, route: ["Chats", "Sara"]))
        XCTAssertEqual(m.handle(.swipeUpCard("b"), now: t0 + 1), [.closeCard("b", returnsToHost: true)])
        // Guest persists recents and shelf, then the process ends.
        var state = MTState()
        state.recents = m.recents
        state.shelf = m.shelf
        var host = MTState.decode(state.encoded())
        // Mirsa starts a few seconds later: the close is offered, with the scene that was open.
        let offer = host.shelf.offer(now: t0 + 6)
        XCTAssertEqual(offer?.appID, "b")
        XCTAssertEqual(offer?.reason, .swipedUp)
        XCTAssertEqual(offer?.scene?.tabIndex, 2)
        XCTAssertEqual(offer?.scene?.routeSummary, "Chats › Sara")
        // Tapping Restore hands the record to the next launch of that app, exactly once.
        host.pendingRestore = host.shelf.take("b")
        XCTAssertEqual(host.pendingRestore?.scene?.activityType, "com.b.thread")
        XCTAssertNil(host.shelf.offer(now: t0 + 7))
        XCTAssertNil(host.shelf.take("b"))
        // Still restorable from Settings later (within the lifetime), not after it.
        var later = MTRestoreShelf()
        later.add(MTRestoreRecord(appID: "b", name: "B", closedAt: t0, reason: .swipedUp, scene: nil))
        later.prune(now: t0 + 3600)
        XCTAssertEqual(later.records.count, 1)
        later.prune(now: t0 + MTRestoreShelf.lifetime + 1)
        XCTAssertTrue(later.records.isEmpty)
    }

    func testEveryHarkThemeHasTokens() {
        for raw in MTThemeStyle.knownThemes {
            XCTAssertEqual(MTThemeStyle.forTheme(raw).themeRaw, raw)
        }
        XCTAssertEqual(MTThemeStyle.forTheme(nil).themeRaw, "liquid")
        XCTAssertEqual(MTThemeStyle.forTheme("unknown").themeRaw, "liquid")
        XCTAssertTrue(MTThemeStyle.forTheme("pearl").isLight)
        XCTAssertTrue(MTThemeStyle.forTheme("vibrant").isLight)
        XCTAssertFalse(MTThemeStyle.forTheme("onyx").isLight)
        XCTAssertFalse(MTThemeStyle.forTheme("classic").usesNativeGlass)
        XCTAssertTrue(MTThemeStyle.forTheme("liquid").usesNativeGlass)
        XCTAssertEqual(Set(MTThemeStyle.knownThemes.map { MTThemeStyle.forTheme($0).accentHex }).count, 5) // classic shares Mirsa violet
    }

    // MARK: fast switch (ios-app/Apps/MirsaMultitaskFastSwitch.swift)

    private func marker(_ id: String = "b", at t: Date? = nil, nonce: String = "n1") -> MTFastSwitchMarker {
        MTFastSwitchMarker(appID: id, nonce: nonce, createdAt: t ?? t0, tapAt: t ?? t0)
    }

    private func fingerprint(_ id: String = "b") -> MTBundleFingerprint {
        MTBundleFingerprint(appID: id, executableSize: 4_096_000, executableMTimeNs: 1_700_000_000_000_000_000,
                            executableInode: 42, executableDevice: 16_777_220, infoSize: 2_048, infoMTimeNs: 1_700_000_000_000_000_001)
    }

    func testFastSwitchMarkerGatingOnlyForAFreshSwitchToThePendingApp() {
        let pending = MTPendingLaunch(appID: "b", requestedAt: t0, restore: false)
        let ok = MTFastSwitchPolicy.decide(enabled: true, marker: marker(), pending: pending, lastUsedNonce: nil, now: t0 + 1)
        XCTAssertEqual(ok, .fast(appID: "b", nonce: "n1"))
        XCTAssertEqual(MTFastSwitchPolicy.decide(enabled: false, marker: marker(), pending: pending, lastUsedNonce: nil, now: t0 + 1), .normal(.disabled))
        XCTAssertEqual(MTFastSwitchPolicy.decide(enabled: true, marker: nil, pending: pending, lastUsedNonce: nil, now: t0 + 1), .normal(.noMarker))
        XCTAssertEqual(MTFastSwitchPolicy.decide(enabled: true, marker: marker(), pending: nil, lastUsedNonce: nil, now: t0 + 1), .normal(.noPending),
                       "only a switch or restore (which always writes a pending launch) takes the fast path")
        XCTAssertEqual(MTFastSwitchPolicy.decide(enabled: true, marker: marker("c"), pending: pending, lastUsedNonce: nil, now: t0 + 1), .normal(.appMismatch))
        XCTAssertEqual(MTFastSwitchPolicy.decide(enabled: true, marker: marker("../x"), pending: pending, lastUsedNonce: nil, now: t0 + 1), .normal(.unsafeID))
        XCTAssertEqual(MTFastSwitchPolicy.decide(enabled: true, marker: marker(nonce: ""), pending: pending, lastUsedNonce: nil, now: t0 + 1), .normal(.unsafeID))
    }

    func testFastSwitchMarkerExpiresQuickly() {
        let pending = MTPendingLaunch(appID: "b", requestedAt: t0, restore: false)
        XCTAssertTrue(MTFastSwitchPolicy.decide(enabled: true, marker: marker(), pending: pending, lastUsedNonce: nil,
                                                now: t0 + MTFastSwitchMarker.maxAge).isFast)
        XCTAssertEqual(MTFastSwitchPolicy.decide(enabled: true, marker: marker(), pending: pending, lastUsedNonce: nil,
                                                 now: t0 + MTFastSwitchMarker.maxAge + 0.5), .normal(.expired))
        XCTAssertEqual(MTFastSwitchPolicy.decide(enabled: true, marker: marker(), pending: pending, lastUsedNonce: nil, now: t0 - 10), .normal(.futureDated))
        XCTAssertLessThanOrEqual(MTFastSwitchMarker.maxAge, 15, "a marker never outlives a normal relaunch by much")
        XCTAssertLessThan(MTFastSwitchMarker.maxAge, MTPendingLaunch.maxAge)
        let stalePending = MTPendingLaunch(appID: "b", requestedAt: t0 - MTPendingLaunch.maxAge - 5, restore: false)
        XCTAssertEqual(MTFastSwitchPolicy.decide(enabled: true, marker: marker(), pending: stalePending, lastUsedNonce: nil, now: t0 + 1), .normal(.stalePending))
    }

    func testFastSwitchMarkerIsSingleUse() {
        var state = MTState()
        state.pending = MTPendingLaunch(appID: "b", requestedAt: t0, restore: false)
        state.fastSwitch = marker()
        // What MTFastSwitchHost.begin does: decide, remember the nonce, always drop the marker.
        func consume(_ s: inout MTState) -> MTFastSwitchDecision {
            let d = MTFastSwitchPolicy.decide(enabled: true, marker: s.fastSwitch, pending: s.pending, lastUsedNonce: s.fastSwitchUsedNonce, now: t0 + 1)
            if let m = s.fastSwitch { s.fastSwitchUsedNonce = m.nonce }
            s.fastSwitch = nil
            return d
        }
        XCTAssertTrue(consume(&state).isFast)
        XCTAssertNil(state.fastSwitch)
        XCTAssertEqual(consume(&state), .normal(.noMarker))
        state.fastSwitch = marker() // the same marker written back (e.g. an old file restored)
        XCTAssertEqual(consume(&state), .normal(.alreadyUsed))
        state.fastSwitch = marker(nonce: "n2")
        XCTAssertTrue(consume(&state).isFast, "a new switch has a new nonce")
    }

    func testWarmCacheIsInvalidatedByAnyBundleChange() {
        let record = MTWarmRecord(fingerprint: fingerprint(), validatedAt: t0, entryOffset: 0x4000, hasCodeSignature: true,
                                  name: "B", userActivityTypes: [])
        XCTAssertTrue(record.usable(for: fingerprint(), now: t0 + 5))
        var changed = fingerprint(); changed.executableSize += 1
        XCTAssertFalse(record.usable(for: changed, now: t0 + 5))
        changed = fingerprint(); changed.executableMTimeNs += 1
        XCTAssertFalse(record.usable(for: changed, now: t0 + 5), "re-signed in place: new mtime")
        changed = fingerprint(); changed.executableInode += 1
        XCTAssertFalse(record.usable(for: changed, now: t0 + 5), "replaced file: new inode")
        changed = fingerprint(); changed.executableDevice += 1
        XCTAssertFalse(record.usable(for: changed, now: t0 + 5))
        changed = fingerprint(); changed.infoSize += 1
        XCTAssertFalse(record.usable(for: changed, now: t0 + 5))
        changed = fingerprint(); changed.infoMTimeNs += 1
        XCTAssertFalse(record.usable(for: changed, now: t0 + 5))
        XCTAssertFalse(record.usable(for: fingerprint("c"), now: t0 + 5), "keyed by app id")
        XCTAssertFalse(record.usable(for: nil, now: t0 + 5), "bundle unreadable now")
        XCTAssertFalse(record.usable(for: fingerprint(), now: t0 + MTWarmRecord.maxAge + 1), "short window only")
        XCTAssertFalse(record.usable(for: fingerprint(), now: t0 - 30), "a clock jump back never extends it")
        var broken = record; broken.entryOffset = 0
        XCTAssertFalse(broken.usable(for: fingerprint(), now: t0 + 5))
        broken = record; broken.hasCodeSignature = false
        XCTAssertFalse(broken.usable(for: fingerprint(), now: t0 + 5))
    }

    func testFingerprintComesOnlyFromACleanPrewarm() {
        var facts = [Int64](repeating: 0, count: MTBundleFingerprint.factCount)
        facts[MTBundleFingerprint.Fact.executableSize.rawValue] = 10
        facts[MTBundleFingerprint.Fact.executableInode.rawValue] = 7
        facts[MTBundleFingerprint.Fact.infoMTimeNs.rawValue] = 99
        XCTAssertEqual(MTBundleFingerprint(appID: "b", facts: facts)?.infoMTimeNs, 99)
        facts[MTBundleFingerprint.Fact.status.rawValue] = 4
        XCTAssertNil(MTBundleFingerprint(appID: "b", facts: facts), "a bundle that failed to read is never cached")
        XCTAssertNil(MTBundleFingerprint(appID: "b", facts: [0, 1]))
    }

    func testLaunchCoverOnlyForTheSameAppAndExpires() {
        let cover = MTLaunchCover(appID: "b", requestedAt: t0, tapAt: t0 - 1)
        XCTAssertTrue(cover.applies(to: "b", now: t0 + 2))
        XCTAssertFalse(cover.applies(to: "c", now: t0 + 2))
        XCTAssertFalse(cover.applies(to: "b", now: t0 + MTLaunchCover.maxAge + 1))
        XCTAssertFalse(cover.applies(to: "b", now: t0 - 10))
    }

    func testCoverShowsSnapshotOrPlaceholderAndFallsBackHome() {
        var guest = MTCoverMachine()
        XCTAssertEqual(guest.start(hasSnapshot: true), [.show(.snapshot)])
        XCTAssertEqual(guest.start(hasSnapshot: true), [], "one cover per start")
        XCTAssertEqual(guest.firstFrame(), [.crossFade])
        XCTAssertEqual(guest.firstFrame(), [])
        XCTAssertEqual(guest.fadeFinished(), [.remove])
        XCTAssertEqual(guest.phase, .finished)

        var noSnapshot = MTCoverMachine()
        XCTAssertEqual(noSnapshot.start(hasSnapshot: false), [.show(.placeholder)], "no frame yet: name on the theme background")
        XCTAssertEqual(noSnapshot.timeout(isHost: false), [.crossFade], "a slow app is revealed anyway")

        var host = MTCoverMachine()
        _ = host.start(hasSnapshot: true)
        XCTAssertEqual(host.timeout(isHost: true), [.remove, .fallbackHome], "no hand-off: Mirsa home with a message")
        XCTAssertEqual(host.phase, .failed)

        var failing = MTCoverMachine()
        _ = failing.start(hasSnapshot: false)
        XCTAssertEqual(failing.fail(), [.remove, .fallbackHome])
        XCTAssertEqual(failing.fail(), [])
        var idle = MTCoverMachine()
        XCTAssertEqual(idle.fail(), [], "nothing to fall back from")
        XCTAssertLessThanOrEqual(MTCoverMachine.guestMaxCoverSeconds, 5)
    }

    func testSwitchTimingIsNumbersOnly() {
        let marks: [MTSwitchStage: Date] = [.tap: t0, .hostStart: t0 + 0.4, .handedOff: t0 + 0.9, .guestFirstFrame: t0 + 1.6]
        XCTAssertEqual(MTSwitchTiming.summary(marks), "hostStart=400ms handedOff=900ms guestFirstFrame=1600ms")
        XCTAssertNil(MTSwitchTiming.milliseconds(from: t0, to: t0 - 1))
        XCTAssertNil(MTSwitchTiming.milliseconds(from: nil, to: t0))
        XCTAssertEqual(MTSwitchTiming.summary([:]), "")
    }

    func testPrewarmTargetIsASiblingBundleOnly() {
        let running = "/private/var/mobile/Containers/Data/Application/X/Library/Application Support/AirCardApps/Container/Applications/a.app"
        XCTAssertEqual(MTPrewarmLimits.siblingBundlePath(runningBundlePath: running, targetAppID: "b"),
                       "/private/var/mobile/Containers/Data/Application/X/Library/Application Support/AirCardApps/Container/Applications/b.app")
        XCTAssertNil(MTPrewarmLimits.siblingBundlePath(runningBundlePath: running, targetAppID: ".."))
        XCTAssertNil(MTPrewarmLimits.siblingBundlePath(runningBundlePath: running, targetAppID: "../b"))
        XCTAssertNil(MTPrewarmLimits.siblingBundlePath(runningBundlePath: running, targetAppID: "b/../../Data"))
        XCTAssertNil(MTPrewarmLimits.siblingBundlePath(runningBundlePath: "/tmp/a", targetAppID: "b"), "running path must be a bundle")
        XCTAssertNil(MTPrewarmLimits.siblingBundlePath(runningBundlePath: "relative/a.app", targetAppID: "b"))
        XCTAssertLessThanOrEqual(MTPrewarmLimits.maxFiles, 24)
    }

    func testFastSwitchStateRoundTripAndOldFilesStillDecode() {
        var s = MTState()
        s.fastSwitch = marker()
        s.fastSwitchUsedNonce = "n0"
        s.launchCover = MTLaunchCover(appID: "b", requestedAt: t0, tapAt: nil)
        s.warm = MTWarmRecord(fingerprint: fingerprint(), validatedAt: t0, entryOffset: 1, hasCodeSignature: true, name: "B", userActivityTypes: ["x"])
        s.timeline = ["tap": t0]
        XCTAssertEqual(MTState.decode(s.encoded()), s)
        // A 3.4 state file has none of the new keys: it still decodes with its recents.
        var old = MTState()
        old.recents.activate(appID: "a", name: "A", at: t0)
        let oldJSON = String(decoding: old.encoded(), as: UTF8.self)
        XCTAssertFalse(oldJSON.contains("fastSwitch"))
        let decoded = MTState.decode(old.encoded())
        XCTAssertEqual(decoded.recents.ids, ["a"])
        XCTAssertNil(decoded.fastSwitch)
        XCTAssertNil(decoded.warm)
    }

    func testFastSwitchStringsInEveryLanguage() {
        for key in [MTStringKey.openingApp, .switchFailed] {
            for lang in MTLanguage.allCases {
                XCTAssertTrue(MTStrings.has(key, lang), "\(lang) missing \(key)")
                XCTAssertTrue(MTStrings.f(key, lang, "Notes").contains("Notes"), "\(lang) \(key) names the app")
            }
        }
        XCTAssertNotEqual(MTStrings.t(.switchFailed, .ar), MTStrings.t(.switchFailed, .en))
    }

    func testStartupWorkNeverDefersLaunchChecks() {
        let deferred = MTStartupWork.allCases.map(\.rawValue).joined(separator: " ").lowercased()
        for word in ["launch", "sign", "team", "cert", "backup", "journal", "lease"] {
            XCTAssertFalse(deferred.contains(word), word)
        }
        XCTAssertTrue(MTStartupWork.essential.contains { $0.hasPrefix("AppsStore.launch") })
    }
}
