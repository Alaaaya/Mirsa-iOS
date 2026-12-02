import XCTest

/// Arabic, real ContentView with the real Apps + button. One continuous glass bar:
/// tap/hold the ACTIVE tab to grow a contextual card out of it, no overlap with the
/// + button, crisp hittable tabs in both states, physical tab order unchanged.
/// Mirsa AI is its own circular button beside the bar on the right, with the
/// unread badge (patch #11) — not inside the tab row.
final class ExpandableDock27UITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }
    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = "dock30-" + name + "-ar"; a.lifetime = .keepAlways; add(a)
    }
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-MirsaUITestHarness", "-MirsaStylePage", "dock-apps-30",
                               "-mirsa.appLanguage", "ar", "-AppleLanguages", "(ar)", "-AppleLocale", "ar"]
        app.launch()
        return app
    }
    private let tabs = ["Apps", "Sources", "Pairing", "Encrypted", "Personal Apps Hub", "Mirsa AI"]
    private func assertTabsCrisp(_ app: XCUIApplication) {
        for t in tabs {
            let b = app.buttons["main-tab-" + t]
            XCTAssertTrue(b.exists, t)
            XCTAssertTrue(b.isHittable, t + " must stay hittable")
            XCTAssertGreaterThanOrEqual(b.frame.width, 40, t)
        }
        for (l, r) in zip(tabs, tabs.dropFirst()) {
            XCTAssertLessThan(app.buttons["main-tab-" + l].frame.midX, app.buttons["main-tab-" + r].frame.midX)
        }
    }

    /// Mirsa AI is a separate circular button beside the bar on the right
    /// (not inside the tab row), bottom-aligned with the capsule, and it
    /// navigates to the AI tab. The unread badge itself (chat-unread-badge)
    /// only renders when there are unread threads.
    private func assertMirsaAISeparateCircle(_ app: XCUIApplication, dock: XCUIElement) {
        let ai = app.buttons["main-tab-Mirsa AI"]
        XCTAssertTrue(ai.exists, "Mirsa AI circle must exist")
        XCTAssertTrue(ai.isHittable, "Mirsa AI circle must stay hittable")
        XCTAssertEqual(ai.frame.width, ai.frame.height, accuracy: 1, "AI button must be circular")
        XCTAssertGreaterThan(ai.frame.minX, dock.frame.maxX, "AI circle must sit to the right of the bar capsule")
        XCTAssertEqual(ai.frame.maxY, dock.frame.maxY, accuracy: 1, "AI circle must sit on the bar's bottom line")
    }

    func testTapActiveTabGrowsCardFromBarWithoutFabCollision() throws {
        // #60: the expandable card only exists with the hand-drawn dock
        // (iOS 18–25). On iOS 26 the native tab bar replaces it — see
        // NativeTabBar60UITests in this file.
        if #available(iOS 26.0, *) { throw XCTSkip("Expandable dock is the iOS 18–25 fallback; iOS 26 uses the native tab bar") }
        let app = launch()
        let dock = app.otherElements["mirsa-tab-dock"]
        XCTAssertTrue(dock.waitForExistence(timeout: 20))
        let fab = app.descendants(matching: .any)["apps-fab"].firstMatch
        XCTAssertTrue(fab.waitForExistence(timeout: 10), "real Apps + button must be on screen")
        XCTAssertLessThanOrEqual(fab.frame.maxY, dock.frame.minY, "FAB clear of compact bar")
        // No handle, no separate capsule, no card yet.
        XCTAssertFalse(app.buttons["dock-expand-handle"].exists)
        XCTAssertFalse(app.otherElements["dock-context-pill"].exists)
        let card = app.otherElements["dock-expanded-card"]
        XCTAssertFalse(card.exists)
        assertTabsCrisp(app)
        assertMirsaAISeparateCircle(app, dock: dock)
        shot("compact")

        app.buttons["main-tab-Apps"].tap()
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["main-tab-Apps"].isSelected)
        XCTAssertLessThanOrEqual(card.frame.maxY, dock.frame.minY + 1, "card sits directly on the same bar")
        XCTAssertGreaterThanOrEqual(card.frame.minX, app.frame.minX)
        XCTAssertLessThanOrEqual(card.frame.maxX, app.frame.maxX)
        XCTAssertTrue(app.buttons["dock-action-apps-files"].isHittable)
        XCTAssertLessThan(app.buttons["dock-action-apps-files"].frame.midX, app.buttons["dock-action-apps-link"].frame.midX)
        // FAB rides above the card with real geometry.
        let moved = NSPredicate { _, _ in fab.frame.maxY <= card.frame.minY }
        wait(for: [XCTNSPredicateExpectation(predicate: moved, object: nil)], timeout: 5)
        XCTAssertLessThanOrEqual(fab.frame.maxY, card.frame.minY, "FAB must not overlap the expanded card")
        assertTabsCrisp(app)
        shot("expanded")

        // Tapping the active tab again closes it; the FAB returns.
        app.buttons["main-tab-Apps"].tap()
        XCTAssertTrue(card.waitForNonExistence(timeout: 5))
        // Hold on the active tab opens it again.
        app.buttons["main-tab-Apps"].press(forDuration: 0.8)
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["main-tab-Apps"].isSelected)
        // Outside tap closes without selecting anything underneath.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
        XCTAssertTrue(card.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["main-tab-Apps"].isSelected)
        // Swipe up on the bar expands without activating a different tab.
        let start = dock.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -90)))
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["main-tab-Apps"].isSelected)
        // Another tab closes the card and navigates.
        app.buttons["main-tab-Sources"].tap()
        XCTAssertTrue(card.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["main-tab-Sources"].isSelected)
        // Sources owns real actions of its own.
        app.buttons["main-tab-Sources"].tap()
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["dock-action-sources-add"].isHittable)
        shot("sources-expanded")
        app.buttons["main-tab-Sources"].tap()
        XCTAssertTrue(card.waitForNonExistence(timeout: 5))
        // A tab without real quick actions simply does not expand.
        app.buttons["main-tab-Pairing"].tap()
        app.buttons["main-tab-Pairing"].tap()
        XCTAssertFalse(card.waitForExistence(timeout: 1.5))
        // The separate AI circle navigates to the AI tab and never expands a card.
        app.buttons["main-tab-Mirsa AI"].tap()
        XCTAssertTrue(app.buttons["main-tab-Mirsa AI"].isSelected)
        XCTAssertFalse(card.exists)
        assertMirsaAISeparateCircle(app, dock: dock)
    }
}

/// #60: iOS 26 native tab bar — five tabs in the system's Liquid Glass bar,
/// Mirsa AI as a separate floating circle above it (not in the bar), and the
/// bar minimizing on scroll down. The expandable card does not exist here.
final class NativeTabBar60UITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }
    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-MirsaUITestHarness", "-MirsaStylePage", "dock-apps-30",
                               "-mirsa.appLanguage", "ar", "-AppleLanguages", "(ar)", "-AppleLocale", "ar"]
        app.launch()
        return app
    }

    func testNativeTabBarFiveTabsMinimizeAndSeparateAI() throws {
        // The native bar only exists on iOS 26; older simulators run the
        // legacy dock (covered by ExpandableDock27UITests).
        guard #available(iOS 26.0, *) else { throw XCTSkip("Native tab bar needs iOS 26") }
        let app = launch()
        let bar = app.tabBars.firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 20), "native tab bar must exist")
        XCTAssertEqual(bar.buttons.count, 5, "five tabs in the bar; AI is a separate button")
        // The bar minimizes when the page scrolls down, and comes back on scroll up.
        let expandedHeight = bar.frame.height
        app.swipeUp()
        app.swipeUp()
        XCTAssertLessThan(bar.frame.height, expandedHeight,
                          "bar must minimize on scroll down (expanded \(expandedHeight), now \(bar.frame.height))")
        app.swipeDown()
        app.swipeDown()
        XCTAssertGreaterThanOrEqual(bar.frame.height, expandedHeight - 1, "bar must expand again on scroll up")
        // Tapping a tab navigates (Sources is index 1).
        let sources = bar.buttons.element(boundBy: 1)
        XCTAssertTrue(sources.isHittable)
        sources.tap()
        XCTAssertTrue(sources.isSelected, "Sources tab must become selected")
        // Mirsa AI is a separate circular button above the bar (not in it),
        // trailing-aligned, and it opens the AI tab.
        let ai = app.buttons["main-tab-Mirsa AI"]
        XCTAssertTrue(ai.exists, "Mirsa AI circle must exist")
        XCTAssertTrue(ai.isHittable, "Mirsa AI circle must stay hittable")
        XCTAssertEqual(ai.frame.width, ai.frame.height, accuracy: 1, "AI button must be circular")
        XCTAssertLessThanOrEqual(ai.frame.maxY, bar.frame.minY + 1, "AI circle must sit above the bar, not in it")
        XCTAssertGreaterThan(ai.frame.maxX, app.frame.width * 0.7, "AI circle must sit at the trailing end")
        ai.tap()
        XCTAssertTrue(app.buttons["chat-new"].waitForExistence(timeout: 5), "AI button must open the AI tab")
    }
}
