import XCTest
import SwiftUI
@testable import Mirsa

// MARK: - Vibrant light-gradient chat themes (palette menu additions)

final class ForgeChatLightThemeTests: XCTestCase {
    func testThreeNewThemeRawValuesAndMenuOrder() {
        XCTAssertEqual(ForgeChatLightTheme.allCases.count, 3)
        XCTAssertEqual(ForgeChatLightTheme.sunrise.rawValue, "sunrise")
        XCTAssertEqual(ForgeChatLightTheme.seafoam.rawValue, "seafoam")
        XCTAssertEqual(ForgeChatLightTheme.lavender.rawValue, "lavender")
        // The 3 new themes are added alongside the 3 existing choices in the palette menu.
        XCTAssertEqual(ForgeChatAppearanceStore.menuChoices, ["light", "dark", "classic", "sunrise", "seafoam", "lavender"])
        // Existing storage key and default are unchanged.
        XCTAssertEqual(ForgeChatAppearanceStore.key, "mirsa.chat.appearance")
        XCTAssertEqual(ForgeChatAppearanceStore.defaultRaw, "system")
    }

    func testResolveKeepsExistingChoicesAndMapsNewThemes() {
        XCTAssertEqual(ForgeChatAppearance.resolve("light"), .light)
        XCTAssertEqual(ForgeChatAppearance.resolve("dark"), .dark)
        XCTAssertEqual(ForgeChatAppearance.resolve("classic"), .classic)
        XCTAssertEqual(ForgeChatAppearance.resolve("system"), .system)
        XCTAssertEqual(ForgeChatAppearance.resolve("legacy-unknown"), .system)
        for theme in ForgeChatLightTheme.allCases {
            XCTAssertEqual(ForgeChatAppearance.resolve(theme.rawValue), .gradient(theme))
        }
    }

    func testPersistenceThroughExistingStorageKey() {
        let suiteName = "mirsa.chat.lighttheme.tests." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suiteName) else { return XCTFail("suite") }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Default unchanged when nothing is stored.
        XCTAssertEqual(ForgeChatAppearanceStore.storedRaw(defaults), "system")
        XCTAssertEqual(ForgeChatAppearanceStore.effectiveChoice(stored: "system", systemDark: false), "light")
        XCTAssertEqual(ForgeChatAppearanceStore.effectiveChoice(stored: "system", systemDark: true), "dark")

        for theme in ForgeChatLightTheme.allCases {
            ForgeChatAppearanceStore.save(theme.rawValue, to: defaults)
            let stored = ForgeChatAppearanceStore.storedRaw(defaults)
            XCTAssertEqual(stored, theme.rawValue)
            XCTAssertEqual(ForgeChatAppearance.resolve(stored), .gradient(theme))
            // The checkmark lands on the chosen row even when the system is dark.
            XCTAssertEqual(ForgeChatAppearanceStore.effectiveChoice(stored: stored, systemDark: true), theme.rawValue)
            // All three themes are light themes regardless of the system appearance.
            XCTAssertFalse(ForgeChatAppearanceStore.isDark(stored: stored, systemDark: true))
            XCTAssertFalse(ForgeChatAppearanceStore.isDark(stored: stored, systemDark: false))
        }

        // Existing choices keep their previous behaviour.
        ForgeChatAppearanceStore.save("dark", to: defaults)
        XCTAssertEqual(ForgeChatAppearanceStore.storedRaw(defaults), "dark")
        XCTAssertTrue(ForgeChatAppearanceStore.isDark(stored: "dark", systemDark: false))
        ForgeChatAppearanceStore.save("light", to: defaults)
        XCTAssertFalse(ForgeChatAppearanceStore.isDark(stored: "light", systemDark: true))
        ForgeChatAppearanceStore.save("classic", to: defaults)
        XCTAssertTrue(ForgeChatAppearanceStore.isDark(stored: "classic", systemDark: false))
    }

    func testLightnessFlagsAndContrast() {
        for theme in ForgeChatLightTheme.allCases {
            XCTAssertTrue(theme.isLight, theme.rawValue)
            XCTAssertEqual(theme.meshColors.count, 9, theme.rawValue)

            // White text on both ends of the user bubble gradient stays readable.
            XCTAssertGreaterThanOrEqual(theme.userTextStartContrast, 3.0, theme.rawValue)
            XCTAssertGreaterThanOrEqual(theme.userTextEndContrast, 3.0, theme.rawValue)
            XCTAssertEqual(theme.userBubbleText, ForgeChatRGB(r: 1, g: 1, b: 1), theme.rawValue)
            XCTAssertLessThan(theme.userBubbleStart.relativeLuminance, 0.4, theme.rawValue)
            XCTAssertLessThan(theme.userBubbleEnd.relativeLuminance, 0.4, theme.rawValue)

            // Crisp dark text on the frosted white assistant card.
            XCTAssertGreaterThanOrEqual(theme.assistantTextContrast, 7.0, theme.rawValue)
            XCTAssertLessThan(theme.assistantText.relativeLuminance, 0.2, theme.rawValue)
            XCTAssertGreaterThan(theme.palette.assistantFillOpacity, 0.5, theme.rawValue)
            XCTAssertGreaterThanOrEqual(theme.palette.rimOpacity, 0.6, theme.rawValue)
            XCTAssertGreaterThanOrEqual(theme.mutedText.contrastRatio(with: theme.palette.assistantFill), 4.5, theme.rawValue)

            // The mesh backdrop is light (luminous) on average.
            let average = theme.palette.mesh.map(\.relativeLuminance).reduce(0, +) / Double(theme.palette.mesh.count)
            XCTAssertGreaterThan(average, 0.5, theme.rawValue)
        }
    }

    func testThemeNamesAreDistinctAndWiredIntoTheMenu() {
        let names = ForgeChatLightTheme.allCases.map(\.name)
        XCTAssertEqual(Set(names).count, 3)
        XCTAssertTrue(names.allSatisfy { !$0.isEmpty })
        for theme in ForgeChatLightTheme.allCases {
            XCTAssertEqual(ForgeChatAppearanceText.name(theme.rawValue), theme.name)
            XCTAssertFalse(theme.id.isEmpty)
        }
        // Existing three choices still have their names.
        for choice in ForgeChatAppearanceStore.baseChoices {
            XCTAssertFalse(ForgeChatAppearanceText.name(choice).isEmpty, choice)
        }
    }
}
