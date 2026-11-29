import XCTest

/// The Tools tab opens a menu above the dock (rit3zh model): the bar itself
/// morphs into the Tools card, the five tools appear in a rounded menu above
/// the bar's right side, choosing one opens it in place, tapping outside
/// closes the menu, and the + button hides while the menu is open.
final class ToolsExpandableDock27UITests: XCTestCase {
    private func launch(_ lang: String = "ar") -> XCUIApplication {
        let app = XCUIApplication()
        let language = MirsaUILanguages.language(lang)
        app.launchArguments = ["-mirsa.appLanguage", language, "-AppleLanguages", "(\(language))", "-AppleLocale", language]
        app.launch()
        XCTAssertTrue(app.otherElements["mirsa-tab-dock"].waitForExistence(timeout: 20))
        return app
    }

    func testToolsTabOpensMenuWithFiveTools() {
        let app = launch()
        let tools = app.buttons["main-tab-Pairing"]
        XCTAssertTrue(tools.waitForExistence(timeout: 10))
        tools.tap()
        XCTAssertTrue(app.otherElements["tools-menu"].waitForExistence(timeout: 5))
        for id in ["store", "tweaks", "wallpapers", "device", "pairing"] {
            XCTAssertTrue(app.buttons["tools-menu-" + id].waitForExistence(timeout: 5), "missing tools menu row " + id)
        }
        app.terminate()
    }

    func testChoosingToolOpensItAndClosesMenu() {
        let app = launch()
        app.buttons["main-tab-Pairing"].tap()
        XCTAssertTrue(app.otherElements["tools-menu"].waitForExistence(timeout: 5))
        app.buttons["tools-menu-wallpapers"].tap()
        Thread.sleep(forTimeInterval: 1)
        XCTAssertFalse(app.otherElements["tools-menu"].exists, "menu must dissolve into the bar after choosing a tool")
        XCTAssertTrue(app.buttons["main-tab-Pairing"].isSelected, "Tools tab must be selected after choosing a tool")
        XCTAssertTrue(app.buttons["wallpaper-flash"].waitForExistence(timeout: 10), "Tendies must open in place on the Tools tab")
        app.terminate()
    }

    func testTapOutsideClosesMenu() {
        let app = launch()
        app.buttons["main-tab-Pairing"].tap()
        XCTAssertTrue(app.otherElements["tools-menu"].waitForExistence(timeout: 5))
        // Tap the page well above the dock.
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        Thread.sleep(forTimeInterval: 1)
        XCTAssertFalse(app.otherElements["tools-menu"].exists, "tapping outside must close the menu")
        app.terminate()
    }

    func testFabHidesWhileMenuIsOpen() {
        let app = launch()
        // Make sure we are on the Apps tab, where the + button lives.
        app.buttons["main-tab-Apps"].tap()
        let fab = app.buttons["apps-fab"]
        XCTAssertTrue(fab.waitForExistence(timeout: 10))
        XCTAssertTrue(fab.isHittable)
        app.buttons["main-tab-Pairing"].tap()
        XCTAssertTrue(app.otherElements["tools-menu"].waitForExistence(timeout: 5))
        XCTAssertFalse(fab.isHittable, "the + button must hide while the tools menu is open")
        // Close from the Tools card itself; the + button comes back.
        app.buttons["main-tab-Pairing"].tap()
        Thread.sleep(forTimeInterval: 1)
        XCTAssertFalse(app.otherElements["tools-menu"].exists)
        XCTAssertTrue(fab.isHittable)
        app.terminate()
    }
}
