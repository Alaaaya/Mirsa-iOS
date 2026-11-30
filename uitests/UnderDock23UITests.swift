import XCTest

/// Real retained ContentView, real scroll surfaces. Fixture only supplies source data.
final class UnderDock23UITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = "underdock23-" + name; a.lifetime = .keepAlways; add(a)
    }
    private func inspect(_ app: XCUIApplication, _ name: String) {
        let dock = app.otherElements["mirsa-tab-dock"]
        XCTAssertTrue(dock.waitForExistence(timeout: 10))
        assertDockAtWindowBottom(app, name)
        let containers = app.descendants(matching: .any).matching(NSPredicate(
            format: "elementType IN %@", [XCUIElement.ElementType.scrollView.rawValue,
                XCUIElement.ElementType.table.rawValue, XCUIElement.ElementType.collectionView.rawValue]))
        let viewport = containers.allElementsBoundByIndex.filter {
            $0.exists && $0.frame.width > app.frame.width * 0.7 && $0.frame.height > 100
        }.max { $0.frame.height < $1.frame.height }
        guard let viewport else { XCTFail("Missing real scroll surface for " + name); return }
        XCTAssertGreaterThanOrEqual(viewport.frame.maxY, dock.frame.maxY - 1,
                                    name + " must not clip scrolling above the dock")
        let start = app.coordinate(withNormalizedOffset: .zero).withOffset(
            CGVector(dx: app.frame.midX, dy: dock.frame.minY - 30))
        let end = app.coordinate(withNormalizedOffset: .zero).withOffset(
            CGVector(dx: app.frame.midX, dy: dock.frame.minY - 170))
        start.press(forDuration: 0.05, thenDragTo: end)
        shot(name + "-mid-scroll")
        let ax = XCTAttachment(string: app.debugDescription)
        ax.name = "underdock23-" + name + "-geometry"; ax.lifetime = .keepAlways; add(ax)
    }
    func testRealScreensUnderTranslucentDock() {
        for lang in MirsaUILanguages.selected(["en", "ar"]) {
            let app = XCUIApplication()
            app.launchArguments = ["-MirsaUITestHarness", "-MirsaStylePage", "dock-clearance-29",
                                   "-mirsa.appLanguage", lang, "-AppleLanguages", "(\(lang))", "-AppleLocale", lang]
            app.launch()
            inspect(app, lang + "-sources-list")
            // Last source is populated. Open it, then capture both real layouts.
            let last = app.staticTexts["Dock Source Last"]
            for _ in 0..<30 { if last.exists && last.isHittable { break }; app.swipeUp() }
            app.swipeUp(); app.swipeUp()
            XCTAssertTrue(last.exists && last.isHittable); last.tap()
            XCTAssertTrue(app.staticTexts["Dock App 1"].waitForExistence(timeout: 10))
            // The 35-app fixture defaults to list; explicitly switch to grid.
            let gridToggle = app.buttons["source-layout-toggle"]
            XCTAssertTrue(gridToggle.waitForExistence(timeout: 5)); gridToggle.tap()
            inspect(app, lang + "-source-detail-grid")
            app.swipeDown(); app.swipeDown()
            let toggle = app.buttons["source-layout-toggle"]
            for _ in 0..<10 { if toggle.isHittable { break }; app.swipeDown() }
            XCTAssertTrue(toggle.isHittable); toggle.tap()
            inspect(app, lang + "-source-detail-list")
            for (tab, name) in [("Apps", "apps"), ("Pairing", "tools"),
                                ("Encrypted", "apple-store"), ("Personal Apps Hub", "certificate")] {
                let button = app.buttons["main-tab-" + tab]
                XCTAssertTrue(button.isHittable); button.tap()
                inspect(app, lang + "-" + name)
                if tab == "Pairing" {
                    let store = app.buttons["tools-section-store"]
                    XCTAssertTrue(store.waitForExistence(timeout: 10)); store.tap()
                    inspect(app, lang + "-tools-store")
                }
            }
            app.terminate()
        }
    }
    /// Real UIWindow geometry from the DEBUG probe (height + bottom safe area).
    private func dockWindowGeometry(_ app: XCUIApplication) -> (height: CGFloat, safe: CGFloat)? {
        let probe = app.otherElements["mirsa-dock-window-geometry"]
        XCTAssertTrue(probe.waitForExistence(timeout: 10))
        let values = (probe.value as? String ?? "").split(separator: ";").reduce(into: [String: Double]()) { result, item in
            let pair = item.split(separator: "=")
            if pair.count == 2 { result[String(pair[0])] = Double(pair[1]) }
        }
        guard let heightValue = values["height"], let safeValue = values["safeBottom"] else {
            XCTFail("Missing actual UIWindow safe-area geometry"); return nil
        }
        let height = CGFloat(heightValue), safe = CGFloat(safeValue)
        XCTAssertGreaterThan(height, 100)
        return (height, safe)
    }

    private func assertDockAtWindowBottom(_ app: XCUIApplication, _ name: String) {
        guard let (height, safe) = dockWindowGeometry(app) else { return }
        let dock = app.otherElements["mirsa-tab-dock"]
        let expectedBottom = height - max(8, safe / 2)
        XCTAssertEqual(dock.frame.maxY, expectedBottom, accuracy: 1, name + " dock must sit near the actual home indicator")
        if safe > 20 {
            XCTAssertGreaterThan(dock.frame.maxY, height - safe - 8 + 10,
                                 name + " must lower the old safe-area-anchored dock, not only raise the store bar")
        }
        let pill = app.otherElements["mirsa-main-tab-pill"]
        let ai = app.buttons["main-tab-Mirsa AI"]
        XCTAssertEqual(pill.frame.minY, dock.frame.minY, accuracy: 1)
        XCTAssertEqual(ai.frame.midY, pill.frame.midY, accuracy: 1)
        XCTAssertLessThanOrEqual(dock.frame.maxY, app.frame.maxY - 8)
        print("DOCK24 \(name) windowHeight=\(height) safeBottom=\(safe) dock=\(dock.frame)")
    }

    /// Classic store tab: the folded row (restore circle, store bar, Mirsa AI)
    /// sits in the dock's own band, so the AI circle's bottom is the dock's
    /// old bottom and the 56pt store bar is centred 5pt above it.
    private func assertClassicFoldedRowAtWindowBottom(_ app: XCUIApplication, _ name: String) {
        guard let (height, safe) = dockWindowGeometry(app) else { return }
        let expectedBottom = height - max(8, safe / 2)
        let ai = app.buttons["main-tab-Mirsa AI"]
        XCTAssertTrue(ai.waitForExistence(timeout: 10))
        XCTAssertEqual(ai.frame.maxY, expectedBottom, accuracy: 1, name + " folded row must sit near the actual home indicator")
        let bar = app.otherElements["store-classic-capsule"]
        XCTAssertEqual(bar.frame.maxY, expectedBottom - 5, accuracy: 2, name + " store bar is centred in the 66pt folded row")
        if safe > 20 {
            XCTAssertGreaterThan(ai.frame.maxY, height - safe - 8 + 10,
                                name + " must lower the old safe-area-anchored dock, not only raise the store bar")
        }
        XCTAssertLessThanOrEqual(ai.frame.maxY, app.frame.maxY - 8)
        print("DOCK24 \(name) windowHeight=\(height) safeBottom=\(safe) foldedRowAI=\(ai.frame) bar=\(bar.frame)")
    }

    func testBothStoreStylesKeepEveryInnerPageAboveLoweredMainDock() {
        for lang in MirsaUILanguages.selected(["en", "ar"]) {
            for style in ["new", "classic"] {
                let app = XCUIApplication()
                app.launchArguments = ["-MirsaUITestHarness", "-MirsaStylePage", "dock-clearance-29",
                                       "-mirsa.store.style", style, "-mirsa.appLanguage", lang,
                                       "-AppleLanguages", "(\(lang))", "-AppleLocale", lang]
                app.launch()
                let tab = app.buttons["main-tab-Encrypted"]
                XCTAssertTrue(tab.waitForExistence(timeout: 15)); tab.tap()
                // Let the Classic fold animation finish before asserting the dock is gone.
                if style == "classic" { Thread.sleep(forTimeInterval: 0.8) }
                let pages = style == "new" ? ["discover", "search", "downloads", "packages", "account"] : ["search", "downloads", "packages", "account"]
                for page in pages {
                    let button = app.buttons["store-tab-" + page]
                    XCTAssertTrue(button.waitForExistence(timeout: 10)); XCTAssertTrue(button.isHittable); button.tap()
                    let bar = app.otherElements[style == "new" ? "store-gallery-capsule" : "store-classic-capsule"]
                    XCTAssertTrue(bar.waitForExistence(timeout: 10))
                    let name = lang + "-" + style + "-" + page
                    if style == "classic" {
                        // Classic folds the main dock into one unified row: the store bar
                        // sits in the dock's own band between the restore circle and Mirsa AI.
                        let dock = app.otherElements["mirsa-tab-dock"]
                        XCTAssertFalse(dock.exists, name + " main dock must be folded away on the Classic store tab")
                        assertClassicFoldedRowAtWindowBottom(app, name)
                        let restore = app.buttons["store-classic-dock-restore"]
                        XCTAssertTrue(restore.waitForExistence(timeout: 10))
                        XCTAssertTrue(restore.isHittable, name + " restore circle must be tappable")
                        let ai = app.buttons["main-tab-Mirsa AI"]
                        XCTAssertTrue(ai.exists, name + " Mirsa AI must stay visible in the folded row")
                        XCTAssertEqual(ai.frame.midY, bar.frame.midY, accuracy: 1, name + " AI circle and store bar share the folded row")
                        XCTAssertGreaterThanOrEqual(bar.frame.minX, app.frame.minX)
                        XCTAssertLessThanOrEqual(bar.frame.maxX, app.frame.maxX)
                        for item in pages {
                            let control = app.buttons["store-tab-" + item]
                            XCTAssertTrue(control.isHittable, name + " inner control must not be covered")
                        }
                    } else {
                        let dock = app.otherElements["mirsa-tab-dock"]
                        assertDockAtWindowBottom(app, name)
                        XCTAssertLessThanOrEqual(bar.frame.maxY, dock.frame.minY - 8,
                                                 name + " inner bar must be fully above the main dock")
                        XCTAssertGreaterThanOrEqual(bar.frame.minX, app.frame.minX)
                        XCTAssertLessThanOrEqual(bar.frame.maxX, app.frame.maxX)
                        for item in pages {
                            let control = app.buttons["store-tab-" + item]
                            XCTAssertTrue(control.isHittable, name + " inner control must not be covered")
                            XCTAssertLessThanOrEqual(control.frame.maxY, dock.frame.minY - 8)
                        }
                    }
                    shot("dock24-" + name)
                    let ax = XCTAttachment(string: app.debugDescription)
                    ax.name = "dock24-" + name + "-geometry"; ax.lifetime = .keepAlways; add(ax)
                }
                if style == "classic" {
                    // Restore circle brings the main dock back; re-tapping the store tab folds again.
                    let restore = app.buttons["store-classic-dock-restore"]
                    XCTAssertTrue(restore.waitForExistence(timeout: 10)); restore.tap()
                    let dock = app.otherElements["mirsa-tab-dock"]
                    XCTAssertTrue(dock.waitForExistence(timeout: 10), "main dock must return after restore")
                    Thread.sleep(forTimeInterval: 0.8)
                    XCTAssertFalse(app.otherElements["store-classic-capsule"].exists, "store bar must hide while the main dock is back")
                    let tabAgain = app.buttons["main-tab-Encrypted"]
                    XCTAssertTrue(tabAgain.isHittable); tabAgain.tap()
                    XCTAssertTrue(app.otherElements["store-classic-capsule"].waitForExistence(timeout: 10), "store bar must fold back on re-tap")
                    Thread.sleep(forTimeInterval: 0.8)
                    XCTAssertFalse(app.otherElements["mirsa-tab-dock"].exists, "main dock must fold away again")
                }
                app.terminate()
            }
        }
    }

    func testMainDockNearHomeIndicatorOnAllSixTabs() {
        for lang in MirsaUILanguages.selected(["en", "ar"]) {
            let app = XCUIApplication()
            app.launchArguments = ["-MirsaUITestHarness", "-MirsaStylePage", "dock-clearance-29",
                                   "-mirsa.appLanguage", lang, "-AppleLanguages", "(\(lang))", "-AppleLocale", lang]
            app.launch()
            for tab in ["Apps", "Sources", "Mirsa AI", "Pairing", "Encrypted", "Personal Apps Hub"] {
                let button = app.buttons["main-tab-" + tab]
                XCTAssertTrue(button.waitForExistence(timeout: 10)); XCTAssertTrue(button.isHittable); button.tap()
                assertDockAtWindowBottom(app, lang + "-" + tab)
                shot("dock24-main-" + lang + "-" + tab)
            }
            app.terminate()
        }
    }

}
