import XCTest

/// Hark themes (.69): drives the REAL theme picker in Settings, then checks the real dock.
/// Not passed -mirsa.theme: a launch argument would override the persisted choice and hide persistence bugs.
final class MirsaTheme69UITests: XCTestCase {
    /// Must list every MirsaTheme case (raw values). The picker tile count assertion fails if one is added or removed.
    private let allThemes = ["liquid", "classic", "skyGlass", "pearl", "onyx", "vibrant", "porcelainGold", "arcticGlass", "obsidianInk", "sagePaper", "warmCopper"]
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

    /// The Settings sheet is a lazy Form: the Theme section sits ~12 sections down, so the picker is NOT in the
    /// accessibility tree until the form has been scrolled to it. Open = nav bar visible, then scroll to the picker.
    private func openSettings(_ app: XCUIApplication) {
        let gear = app.buttons["apps-open-settings"]
        XCTAssertTrue(gear.waitForExistence(timeout: 15))
        gear.tap()
        XCTAssertTrue(app.navigationBars.firstMatch.waitForExistence(timeout: 15), "Settings sheet must open")
        revealPicker(app)
    }

    private func settingsOpen(_ app: XCUIApplication) -> Bool { app.navigationBars.firstMatch.exists }

    private func picker(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "mirsa-theme-picker").firstMatch
    }

    /// AX isHittable is not a visibility guarantee for a nested SwiftUI ScrollView. In run
    /// 51582525427 the picker was clipped below the form, and tap() scrolled past it without
    /// selecting. Require the complete vertical strip inside the unobscured sheet viewport.
    private func settingsViewport(_ app: XCUIApplication) -> CGRect {
        let screen = app.frame
        let bar = app.navigationBars.firstMatch.frame
        let top = max(screen.minY, bar.maxY) + 12
        return CGRect(x: screen.minX + 12, y: top,
                      width: screen.width - 24, height: screen.maxY - 24 - top)
    }

    private func pickerIsVisible(_ app: XCUIApplication) -> Bool {
        let strip = picker(app)
        guard strip.exists && strip.isHittable else { return false }
        let rect = strip.frame
        let viewport = settingsViewport(app)
        return rect.height > 0 && rect.minY >= viewport.minY && rect.maxY <= viewport.maxY
    }

    /// Short, reversible vertical drags cannot silently run past the lazy Theme section.
    /// Keep the original 25-gesture bound, including correction when a strip is above us.
    private func revealPicker(_ app: XCUIApplication) {
        var tries = 0
        while !pickerIsVisible(app) && tries < 25 {
            tries += 1
            let viewport = settingsViewport(app)
            let strip = picker(app)
            let scrollDown = strip.exists && strip.frame.midY < viewport.midY
            let delta = viewport.height * 0.15
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let start = origin.withOffset(CGVector(dx: viewport.midX,
                                                  dy: viewport.midY + (scrollDown ? -delta : delta)))
            let end = origin.withOffset(CGVector(dx: viewport.midX,
                                                dy: viewport.midY + (scrollDown ? delta : -delta)))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
        XCTAssertTrue(picker(app).waitForExistence(timeout: 5) && pickerIsVisible(app), "Theme picker not reachable in Settings after scrolling")
    }

    /// Opens Settings if needed, scrolls the picker into view, and returns the tile.
    private func tile(_ theme: String, in app: XCUIApplication) -> XCUIElement {
        if !settingsOpen(app) { openSettings(app) } else if !pickerIsVisible(app) { revealPicker(app) }
        let tile = app.buttons["mirsa-theme-" + theme]
        // isHittable alone also accepts clipped tiles. Check the full tap target before
        // using tap(), which otherwise auto-scrolls a nested strip instead of activating it.
        func fullyVisible() -> Bool {
            tile.exists && tile.isHittable && settingsViewport(app).contains(tile.frame)
        }
        // Horizontal strip only: scroll sideways in both directions (RTL starts at the other end).
        var tries = 0
        while !fullyVisible() && tries < 4 { tries += 1; picker(app).swipeLeft() }
        tries = 0
        while !fullyVisible() && tries < 8 { tries += 1; picker(app).swipeRight() }
        XCTAssertTrue(tile.waitForExistence(timeout: 5) && fullyVisible(), "Theme tile \(theme) not reachable")
        return tile
    }

    private func select(_ theme: String, in app: XCUIApplication) {
        if !settingsOpen(app) { openSettings(app) } else if !picker(app).exists { revealPicker(app) }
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
            if !app.navigationBars.firstMatch.waitForNonExistence(timeout: 3) { continue }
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
