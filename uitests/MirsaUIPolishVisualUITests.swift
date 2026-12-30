import XCTest

/// Reusable visual capture for UI polish. Hosts real style pages and writes
/// named screenshots for Arabic and English. Pair with scripts/ui-visual-check.py
/// to compare a before folder against an after folder.
final class MirsaUIPolishVisualUITests: XCTestCase {
    private let pages = ["apps", "sources", "tools", "encrypted", "more", "settings", "setup", "login", "discovery", "certificates"]
    private let themes = ["liquid", "porcelainGold", "arcticGlass", "obsidianInk", "sagePaper", "warmCopper"]
    private let languages = ["ar", "en"]

    override func setUpWithError() throws { continueAfterFailure = true }

    func testCaptureMainPagesArabicAndEnglish() {
        captureMatrix(pages: pages, themes: ["liquid"], languages: languages, suffix: "main")
    }

    func testCaptureFiveThemesSettingsAndApps() {
        captureMatrix(pages: ["apps", "settings"], themes: themes, languages: languages, suffix: "theme")
    }

    func testCaptureLargeDynamicTypeAppsAndSettings() {
        captureMatrix(pages: ["apps", "settings"], themes: ["porcelainGold", "obsidianInk"],
                      languages: languages, suffix: "xxxl",
                      extra: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
    }

    private func captureMatrix(pages: [String], themes: [String], languages: [String], suffix: String, extra: [String] = []) {
        for language in languages {
            for theme in themes {
                for page in pages {
                    let app = launch(page: page, language: language, theme: theme, extra: extra)
                    let name = "\(language)-\(theme)-\(page)-\(suffix)"
                    shot(app, name)
                    app.terminate()
                }
            }
        }
    }

    private func launch(page: String, language: String, theme: String, extra: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-MirsaUITestHarness", "-MirsaStylePage", page,
            "-mirsa.appLanguage", language,
            "-mirsa.theme", theme,
            "-AppleLanguages", language == "en" ? "(en)" : "(ar)",
            "-AppleLocale", language == "en" ? "en_US" : "ar",
        ] + extra
        app.launch()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let alert = springboard.alerts.firstMatch
        if alert.waitForExistence(timeout: 1) {
            alert.buttons.firstMatch.tap()
        }
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20), "\(page)/\(language)/\(theme) did not launch")
        Thread.sleep(forTimeInterval: 1.2)
        return app
    }

    private func shot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
