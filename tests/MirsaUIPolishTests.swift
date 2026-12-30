import XCTest
@testable import Mirsa

final class MirsaUIPolishTests: XCTestCase {
    func testLTRIsolateWrapsIdentifiersOnce() {
        XCTAssertEqual(MirsaBidi.isolateLTR("com.alaa.mirsa"), "\u{2066}com.alaa.mirsa\u{2069}")
        XCTAssertEqual(MirsaBidi.isolateLTR("3.6.1"), "\u{2066}3.6.1\u{2069}")
        XCTAssertEqual(MirsaBidi.isolateLTR("https://example.invalid/app.ipa"),
                       "\u{2066}https://example.invalid/app.ipa\u{2069}")
        let already = MirsaBidi.isolateLTR("TEAMID123")
        XCTAssertEqual(MirsaBidi.isolateLTR(already), already)
        XCTAssertEqual(MirsaBidi.isolateLTR(""), "")
        XCTAssertEqual(
            MirsaBidi.isolateTokens("خلّي ملف Loopback.yaml الموجود عندك.", ["Loopback.yaml"]),
            "خلّي ملف \u{2066}Loopback.yaml\u{2069} الموجود عندك."
        )
    }

    func testArabicTextDirectionStaysRTLWhileIdentifiersStayLTR() {
        XCTAssertEqual(MirsaTextDirection.of("الإصدار"), .rightToLeft)
        XCTAssertEqual(MirsaTextDirection.of("Version"), .leftToRight)
        XCTAssertEqual(MirsaTextDirection.of("3.6.1"), .leftToRight)
        XCTAssertEqual(MirsaTextDirection.of("https://mirsa.app"), .leftToRight)
    }

    func testWave1OnAccentMeetsButtonContrast() {
        for skin in MirsaNewSkin.all {
            for (index, stop) in skin.button.enumerated() {
                XCTAssertGreaterThanOrEqual(
                    skin.onAccent.contrastRatio(with: stop), 4.5,
                    "\(skin.theme.rawValue) onAccent/button \(index)"
                )
            }
            XCTAssertGreaterThanOrEqual(skin.textSecondary.contrastRatio(with: skin.bgTop), 4.5)
            XCTAssertGreaterThanOrEqual(skin.textSecondary.contrastRatio(with: skin.card), 4.5)
            XCTAssertGreaterThanOrEqual(skin.textPrimary.contrastRatio(with: skin.sheet), 4.5)
        }
    }

    func testLightWave1ThemesUseDarkInk() {
        XCTAssertTrue(MirsaTheme.porcelainGold.isLight)
        XCTAssertTrue(MirsaTheme.arcticGlass.isLight)
        XCTAssertTrue(MirsaTheme.sagePaper.isLight)
        XCTAssertFalse(MirsaTheme.obsidianInk.isLight)
        XCTAssertFalse(MirsaTheme.warmCopper.isLight)
        XCTAssertEqual(MirsaTheme.porcelainGold.colorScheme, .light)
        XCTAssertEqual(MirsaTheme.obsidianInk.colorScheme, .dark)
    }
}
