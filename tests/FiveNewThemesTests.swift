import XCTest
import SwiftUI
@testable import Mirsa

// MARK: - Wave 1: five new full-app themes (Porcelain Gold, Arctic Glass, Obsidian Ink, Sage Paper, Warm Copper)

final class FiveNewThemesTests: XCTestCase {
    private let legacyRawValues = ["liquid", "classic", "skyGlass", "pearl", "onyx", "vibrant"]
    private let newRawValues = ["porcelainGold", "arcticGlass", "obsidianInk", "sagePaper", "warmCopper"]

    func testRawValuesOrderAndBackCompatibility() {
        // New themes are appended after the six legacy themes; legacy raw values never change.
        XCTAssertEqual(MirsaTheme.allCases.map(\.rawValue), legacyRawValues + newRawValues)
        XCTAssertEqual(MirsaTheme.key, "mirsa.theme")
        for raw in legacyRawValues + newRawValues {
            XCTAssertEqual(MirsaTheme.from(raw).rawValue, raw)
        }
        // Unknown or missing stored values still fall back to Liquid Glass.
        XCTAssertEqual(MirsaTheme.from(nil), .liquid)
        XCTAssertEqual(MirsaTheme.from(""), .liquid)
        XCTAssertEqual(MirsaTheme.from("not-a-theme"), .liquid)
    }

    func testNewThemesAreSkinsWithExpectedLightness() {
        for raw in newRawValues {
            let theme = MirsaTheme.from(raw)
            XCTAssertTrue(theme.isSkin, raw)
            XCTAssertNotNil(MirsaNewSkin.of(theme), raw)
            XCTAssertEqual(theme.colorScheme == .light, theme.isLight, raw)
        }
        XCTAssertTrue(MirsaTheme.porcelainGold.isLight)
        XCTAssertTrue(MirsaTheme.arcticGlass.isLight)
        XCTAssertFalse(MirsaTheme.obsidianInk.isLight)
        XCTAssertTrue(MirsaTheme.sagePaper.isLight)
        XCTAssertFalse(MirsaTheme.warmCopper.isLight)
        // Legacy themes keep their previous classification and have no Wave 1 token row.
        XCTAssertFalse(MirsaTheme.liquid.isSkin)
        XCTAssertFalse(MirsaTheme.classic.isSkin)
        XCTAssertTrue(MirsaTheme.skyGlass.isSkin)
        XCTAssertTrue(MirsaTheme.pearl.isSkin)
        XCTAssertTrue(MirsaTheme.onyx.isSkin)
        XCTAssertTrue(MirsaTheme.vibrant.isSkin)
        XCTAssertTrue(MirsaTheme.pearl.isLight)
        XCTAssertTrue(MirsaTheme.vibrant.isLight)
        XCTAssertFalse(MirsaTheme.onyx.isLight)
        XCTAssertFalse(MirsaTheme.skyGlass.isLight)
        for raw in legacyRawValues {
            XCTAssertNil(MirsaNewSkin.of(MirsaTheme.from(raw)), raw)
        }
    }

    func testThemesAreVisuallyDistinct() {
        let skins = MirsaNewSkin.all
        XCTAssertEqual(skins.count, 5)
        XCTAssertEqual(skins.map(\.theme.rawValue), newRawValues)
        XCTAssertEqual(Set(skins.map(\.bgTop.hex)).count, 5)
        XCTAssertEqual(Set(skins.map(\.bgBottom.hex)).count, 5)
        XCTAssertEqual(Set(skins.map(\.card.hex)).count, 5)
        XCTAssertEqual(Set(skins.map(\.textPrimary.hex)).count, 5)
        XCTAssertEqual(Set(skins.map(\.accent.hex)).count, 5)
        XCTAssertEqual(Set(skins.map(\.button[0].hex)).count, 5)
        for skin in skins {
            let bg = skin.bgTop.relativeLuminance
            if skin.isLight {
                XCTAssertGreaterThan(bg, 0.7, skin.theme.rawValue)
            } else {
                XCTAssertLessThan(bg, 0.05, skin.theme.rawValue)
            }
        }
    }

    private func assertContrast(_ minRatio: Double, _ a: MirsaThemeRGB, _ b: MirsaThemeRGB, _ label: String,
                                file: StaticString = #filePath, line: UInt = #line) {
        let ratio = a.contrastRatio(with: b)
        XCTAssertGreaterThanOrEqual(ratio, minRatio, "\(label): \(ratio)", file: file, line: line)
    }

    func testWCAGContrastPrimaryTextAndButtonsForAllFiveThemes() {
        for skin in MirsaNewSkin.all {
            let name = skin.theme.rawValue
            // Primary text on the page and on cards: WCAG AAA (7:1) at least.
            assertContrast(7.0, skin.textPrimary, skin.bgTop, "\(name) primary/bgTop")
            assertContrast(7.0, skin.textPrimary, skin.bgBottom, "\(name) primary/bgBottom")
            assertContrast(7.0, skin.textPrimary, skin.card, "\(name) primary/card")
            assertContrast(7.0, skin.textPrimary, skin.cardTop, "\(name) primary/cardTop")
            assertContrast(7.0, skin.textPrimary, skin.cardRaised, "\(name) primary/cardRaised")
            // Secondary and tertiary text: WCAG AA (4.5:1) at least.
            assertContrast(4.5, skin.textSecondary, skin.bgTop, "\(name) secondary/bgTop")
            assertContrast(4.5, skin.textSecondary, skin.bgBottom, "\(name) secondary/bgBottom")
            assertContrast(4.5, skin.textSecondary, skin.card, "\(name) secondary/card")
            assertContrast(4.5, skin.textTertiary, skin.bgTop, "\(name) tertiary/bgTop")
            assertContrast(4.5, skin.textTertiary, skin.bgBottom, "\(name) tertiary/bgBottom")
            assertContrast(4.5, skin.textTertiary, skin.card, "\(name) tertiary/card")
            // Button text against both gradient stops: WCAG AA (4.5:1) at least.
            XCTAssertEqual(skin.button.count, 2, name)
            for (index, stop) in skin.button.enumerated() {
                assertContrast(4.5, skin.onAccent, stop, "\(name) button text/stop \(index)")
            }
            // Link and tint text over the page and cards.
            assertContrast(4.5, skin.accentSoft, skin.bgTop, "\(name) accentSoft/bgTop")
            assertContrast(4.5, skin.accentSoft, skin.bgBottom, "\(name) accentSoft/bgBottom")
            assertContrast(4.5, skin.accentSoft, skin.card, "\(name) accentSoft/card")
            // Accent and control tint (links, toggles, pickers) must also reach AA (4.5:1)
            // on the page, on cards, and under onAccent text.
            assertContrast(4.5, skin.accent, skin.card, "\(name) accent/card")
            assertContrast(4.5, skin.accent, skin.bgTop, "\(name) accent/bgTop")
            assertContrast(4.5, skin.accent, skin.bgBottom, "\(name) accent/bgBottom")
            assertContrast(4.5, skin.tint, skin.card, "\(name) tint/card")
            assertContrast(4.5, skin.tint, skin.bgTop, "\(name) tint/bgTop")
            assertContrast(4.5, skin.tint, skin.bgBottom, "\(name) tint/bgBottom")
            assertContrast(4.5, skin.onAccent, skin.accent, "\(name) onAccent/accent")
            assertContrast(4.5, skin.onAccent, skin.tint, "\(name) onAccent/tint")
            // Status colours read on the page.
            assertContrast(4.5, skin.success, skin.bgTop, "\(name) success/bgTop")
            assertContrast(4.5, skin.warning, skin.bgTop, "\(name) warning/bgTop")
            assertContrast(4.5, skin.danger, skin.bgTop, "\(name) danger/bgTop")
        }
    }

    func testWCAGNonTextControlBorderAndFocusRingForAllFiveThemes() {
        // WCAG 1.4.11: non-text UI controls (field borders, focus rings, secondary buttons)
        // need at least 3:1 against adjacent surfaces. Decorative stroke/strokeStrong stay
        // subtle on purpose and are not used for interactive borders.
        for skin in MirsaNewSkin.all {
            let name = skin.theme.rawValue
            assertContrast(3.0, skin.focusBorder, skin.card, "\(name) focusBorder/card")
            assertContrast(3.0, skin.focusBorder, skin.cardTop, "\(name) focusBorder/cardTop")
            assertContrast(3.0, skin.focusBorder, skin.cardRaised, "\(name) focusBorder/cardRaised")
            assertContrast(3.0, skin.focusBorder, skin.bgTop, "\(name) focusBorder/bgTop")
            assertContrast(3.0, skin.focusBorder, skin.bgBottom, "\(name) focusBorder/bgBottom")
            assertContrast(3.0, skin.focusBorder, skin.sheet, "\(name) focusBorder/sheet")
        }
    }

    func testNamesAndDescriptionsLocalizedInAllFiveLanguages() {
        let languages: [AppLanguage] = [.english, .arabic, .german, .sorani, .kurmanji]
        let expectedEnglish = ["Porcelain Gold", "Arctic Glass", "Obsidian Ink", "Sage Paper", "Warm Copper"]
        let expectedArabic = ["خزف وذهب", "زجاج قطبي", "حبر ليلي", "مريمية وورق", "نحاس دافئ"]
        // German uses one hyphenated style for every theme (no mixed & / -).
        let expectedGerman = ["Porzellan-Gold", "Arktis-Glas", "Obsidian-Tinte", "Salbei-Papier", "Warmes Kupfer"]
        XCTAssertEqual(newRawValues.map { MirsaTheme.from($0).localizedTitle(for: .english) }, expectedEnglish)
        XCTAssertEqual(newRawValues.map { MirsaTheme.from($0).localizedTitle(for: .arabic) }, expectedArabic)
        XCTAssertEqual(newRawValues.map { MirsaTheme.from($0).localizedTitle(for: .german) }, expectedGerman)
        XCTAssertTrue(expectedGerman.allSatisfy { !$0.contains("&") })
        // Sorani Kurdish: "مسی گەرم" (warm copper, adjective after noun), not "مس و گەرم".
        XCTAssertEqual(MirsaTheme.from("warmCopper").localizedTitle(for: .sorani), "مسی گەرم")
        XCTAssertFalse(newRawValues.map { MirsaTheme.from($0).localizedTitle(for: .sorani) }.contains("مس و گەرم"))
        for language in languages {
            let titles = newRawValues.map { MirsaTheme.from($0).localizedTitle(for: language) }
            XCTAssertEqual(Set(titles).count, 5, "\(language.rawValue) titles must be distinct")
            XCTAssertTrue(titles.allSatisfy { !$0.isEmpty }, language.rawValue)
            let details = newRawValues.map { MirsaTheme.from($0).localizedDetail(for: language) }
            XCTAssertEqual(Set(details).count, 5, "\(language.rawValue) descriptions must be distinct")
            XCTAssertTrue(details.allSatisfy { !$0.isEmpty }, language.rawValue)
        }
        for language in languages where language != .english {
            let titles = newRawValues.map { MirsaTheme.from($0).localizedTitle(for: language) }
            XCTAssertFalse(titles.contains("Porcelain Gold"), language.rawValue)
        }
        // Every theme (legacy included) has a non-empty, distinct title and a non-empty description.
        let allTitles = MirsaTheme.allCases.map(\.title)
        XCTAssertEqual(Set(allTitles).count, MirsaTheme.allCases.count)
        XCTAssertTrue(allTitles.allSatisfy { !$0.isEmpty })
        XCTAssertTrue(MirsaTheme.allCases.allSatisfy { !$0.detail.isEmpty })
        for raw in newRawValues { XCTAssertTrue(MirsaTheme.from(raw).isNewWaveTheme) }
        for raw in legacyRawValues { XCTAssertFalse(MirsaTheme.from(raw).isNewWaveTheme) }
    }
}
