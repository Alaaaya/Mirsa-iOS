import XCTest

/// Hark themes (.69): drives the REAL theme picker in Settings, then checks the real dock.
/// Not passed -mirsa.theme: a launch argument would override the persisted choice and hide persistence bugs.
final class MirsaTheme69UITests: XCTestCase {
    /// Must list every MirsaTheme case (raw values). The picker tile count assertion fails if one is added or removed.
    private let allThemes = ["liquid", "classic", "skyGlass", "pearl", "onyx"]
    private let newThemes = ["skyGlass", "pearl", "onyx"]

    override func setUpWithError() throws { continueAfterFailure = false }

    func testAllThemesSwitchThroughPickerEnglish() { cycleThemes(language: MirsaUILanguages.language("en")) }
    func testAllThemesSwitchThroughPickerArabic() { cycleThemes(language: "ar") }
    func testNewThemesPersistAcrossRelaunchEnglish() { persistThemes(language: MirsaUILanguages.language("en")) }
    func testNewThemesPersistAcrossRelaunchArabic() { persistThemes(language: "ar") }

    // MARK: - Flows

    private func cycleThemes(language: String) {
        let app = launch(language)
        for theme in allThemes {
            select(theme, in: app)
            dismissSettings(app)
            assertDock(app, theme: theme, language: language)
            capture(app, "\(language)-\(theme)-dock")
            openSettings(app)
            assertSelected(theme, in: app)
            capture(app, "\(language)-\(theme)-settings")
            dismissSettings(app)
        }
    }

    private func persistThemes(language: String) {
        for theme in newThemes {
            var app = launch(language)
            select(theme, in: app)
            dismissSettings(app)
            assertDock(app, theme: theme, language: language)
            app.terminate()
            // Relaunch with no theme argument: only UserDefaults can supply the choice.
            app = launch(language)
            assertDock(app, theme: theme, language: language)
            capture(app, "\(language)-\(theme)-after-relaunch-dock")
            openSettings(app)
            assertSelected(theme, in: app)
            capture(app, "\(language)-\(theme)-after-relaunch-settings")
            app.terminate()
        }
    }

    // MARK: - Steps

    private func launch(_ language: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-MirsaLiveStyle", "-MirsaStylePage", "dock-apps-30",
                               "-mirsa.appLanguage", language, "-AppleLanguages", "(\(language))", "-AppleLocale", language]
        app.launch()
        let alert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        if alert.waitForExistence(timeout: 2) { alert.buttons.firstMatch.tap() }
        XCTAssertTrue(app.buttons["apps-open-settings"].waitForExistence(timeout: 30), "Apps header settings button missing")
        return app
    }

    private func openSettings(_ app: XCUIApplication) {
        let gear = app.buttons["apps-open-settings"]
        XCTAssertTrue(gear.waitForExistence(timeout: 15))
        gear.tap()
        XCTAssertTrue(picker(app).waitForExistence(timeout: 15), "Settings sheet must open")
    }

    private func picker(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "mirsa-theme-picker").firstMatch
    }

    /// Opens Settings if needed, scrolls the picker into view, and returns the tile.
    private func tile(_ theme: String, in app: XCUIApplication) -> XCUIElement {
        if !picker(app).exists { openSettings(app) }
        let tile = app.buttons["mirsa-theme-" + theme]
        var tries = 0
        while !tile.isHittable && tries < 10 {
            tries += 1
            if picker(app).isHittable { picker(app).swipeLeft() } else { app.swipeUp() }
        }
        if !tile.isHittable {
            // Tiles can be off the edge of the horizontal strip (RTL starts at the other end).
            for _ in 0..<4 where !tile.isHittable { picker(app).swipeRight() }
        }
        XCTAssertTrue(tile.waitForExistence(timeout: 5) && tile.isHittable, "Theme tile \(theme) not reachable")
        return tile
    }

    private func select(_ theme: String, in app: XCUIApplication) {
        if !picker(app).exists { openSettings(app) }
        let tiles = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'mirsa-theme-' AND identifier != 'mirsa-theme-picker'"))
        XCTAssertEqual(tiles.count, allThemes.count, "Picker must offer exactly the five themes; update allThemes if a theme was added")
        tile(theme, in: app).tap()
        assertSelected(theme, in: app)
    }

    private func assertSelected(_ theme: String, in app: XCUIApplication) {
        let t = tile(theme, in: app)
        let deadline = Date().addingTimeInterval(5)
        while !t.isSelected && Date() < deadline { Thread.sleep(forTimeInterval: 0.25) }
        XCTAssertTrue(t.isSelected, "\(theme) tile must be selected")
        for other in allThemes where other != theme {
            XCTAssertFalse(app.buttons["mirsa-theme-" + other].isSelected, "\(other) must not also be selected")
        }
    }

    private func dismissSettings(_ app: XCUIApplication) {
        let gear = app.buttons["apps-open-settings"]
        for attempt in 0..<3 {
            if attempt == 0, app.navigationBars.firstMatch.exists { app.navigationBars.firstMatch.swipeDown() }
            else if attempt == 1 {
                let done = app.navigationBars.buttons.element(boundBy: 0)
                if done.exists { done.tap() }
            } else {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.04)).tap()
            }
            if !picker(app).waitForNonExistence(timeout: 3) { continue }
            if gear.waitForExistence(timeout: 5) { return }
        }
        XCTFail("Settings sheet did not dismiss")
    }

    /// Dock and its buttons are real, visible and usable under this theme.
    private func assertDock(_ app: XCUIApplication, theme: String, language: String) {
        let dock = app.descendants(matching: .any).matching(identifier: "mirsa-expandable-dock").firstMatch
        XCTAssertTrue(dock.waitForExistence(timeout: 15), "\(theme)/\(language): dock missing")
        let tabs = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'main-tab-'"))
        XCTAssertGreaterThanOrEqual(tabs.count, 2, "\(theme)/\(language): dock needs its tab buttons")
        for i in 0..<tabs.count {
            let b = tabs.element(boundBy: i)
            XCTAssertTrue(b.isHittable, "\(theme)/\(language): \(b.identifier) not hittable")
            XCTAssertGreaterThan(b.frame.width, 30, "\(b.identifier) collapsed")
            XCTAssertTrue(app.frame.contains(b.frame), "\(b.identifier) outside the screen")
        }
        XCTAssertTrue(app.buttons["main-tab-Apps"].isSelected, "\(theme)/\(language): Apps tab must stay selected after a theme change")
        // Theme switch rebuilds the host with .id(theme): the screen must still hold its content, not a blank window.
        XCTAssertTrue(app.buttons["apps-open-settings"].exists, "\(theme)/\(language): page content vanished after the switch")
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
