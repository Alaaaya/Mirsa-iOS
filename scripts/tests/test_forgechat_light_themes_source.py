#!/usr/bin/env python3
"""Linux source gate for the three vibrant light-gradient chat themes.

Verifies the palette menu wiring, persistence key, floating glass header,
frosted composer tint, five-language names, balanced sources and that the
regular-user rule (only message + reply + palette menu) is unchanged.

Run:  python3 scripts/tests/test_forgechat_light_themes_source.py
"""

import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
APPS = ROOT / "ios-app/Apps"
FORGE = APPS / "ForgeChat.swift"
THEMES = APPS / "ForgeChatLightThemes.swift"
TESTS = ROOT / "tests/ForgeChatLightThemeTests.swift"

fail = []


def check(condition, message):
    if not condition:
        fail.append(message)


def read(path):
    check(path.is_file(), "missing file: %s" % path.relative_to(ROOT))
    return path.read_text() if path.is_file() else ""


def balanced(name, text):
    for a, b in (("{", "}"), ("(", ")"), ("[", "]")):
        check(text.count(a) == text.count(b), "unbalanced %s%s in %s (%d/%d)" % (a, b, name, text.count(a), text.count(b)))


def main():
    forge = read(FORGE)
    themes = read(THEMES)
    tests = read(TESTS)

    for name, text in (("ForgeChat.swift", forge), ("ForgeChatLightThemes.swift", themes),
                       ("tests/ForgeChatLightThemeTests.swift", tests)):
        check(len(text) > 0, "empty file %s" % name)
        balanced(name, text)

    # The three themes and their raw values.
    for needle in ('case sunrise', 'case seafoam', 'case lavender',
                   'static let key = "mirsa.chat.appearance"',
                   'static let defaultRaw = "system"',
                   'static let baseChoices: [String] = ["light", "dark", "classic"]',
                   'static var menuChoices: [String] { baseChoices + gradientChoices }',
                   'struct ForgeChatGradientBackdrop', 'struct ForgeChatHeaderGlass',
                   'var isLight: Bool { true }',
                   'var relativeLuminance: Double', 'func contrastRatio(with other: ForgeChatRGB) -> Double'):
        check(needle in themes, "ForgeChatLightThemes.swift missing %r" % needle)
    check("case gradient(ForgeChatLightTheme)" in themes, "ForgeChatAppearance must carry a gradient case")
    # All five languages for the three names: 3 tr5 calls, each with de/ckb/kmr.
    n = len(re.findall(r"\btr5\(", themes))
    for label in ("de:", "ckb:", "kmr:"):
        m = len(re.findall(r"\b" + re.escape(label), themes))
        check(n == 3 and m == n, "ForgeChatLightThemes.swift: %d tr5() vs %d %s" % (n, m, label))
    for localized in ("سماوي وخوخي", "نعناعي وبحري", "بنفسجي ومرجاني",
                      "Sunrise Sky & Peach", "Seafoam Mint & Azure", "Pearl Lavender & Coral"):
        check(localized in themes, "missing localized theme name %r" % localized)

    # Menu wiring: palette menu iterates the shared choices, keeping checkmarks/ids.
    check("ForEach(ForgeChatAppearanceStore.menuChoices, id: \\.self)" in forge,
          "palette menu must iterate ForgeChatAppearanceStore.menuChoices")
    check('accessibilityIdentifier("chat-theme-" + choice)' in forge, "menu row identifiers must remain")
    check("ForgeChatAppearanceStore.effectiveChoice(stored: chatAppearance, systemDark: systemDark) == choice" in forge,
          "menu checkmark must use the shared effectiveChoice")
    check("ForgeChatAppearanceStore.isDark(stored: chatAppearance, systemDark: systemDark)" in forge,
          "darkChat must use the shared light/dark resolution")
    check("if let theme = ForgeChatLightTheme(rawValue: choice) { return theme.name }" in forge,
          "ForgeChatAppearanceText.name must resolve the new theme names")

    # Visual requirements: mesh backdrop, floating glass header, tinted frosted composer.
    check("ForgeChatGradientBackdrop(theme: theme).ignoresSafeArea()" in forge,
          "gradient backdrop must be used for the light themes")
    check("ForgeChatHeaderGlass(theme: theme)" in forge,
          "floating Liquid Glass header must be attached to the top safe-area inset")
    check("theme.composerTint.color(opacity: 0.26)" in forge, "composer bar must be tinted by the theme")
    check(".fill(.ultraThinMaterial)" in forge and ".fill(.ultraThinMaterial)" in themes,
          "frosted glass blur must be kept for header/composer")
    check("theme.assistantFill.color(opacity: theme.palette.assistantFillOpacity)" in forge,
          "assistant bubble must use the frosted white glass fill")
    check("LinearGradient(colors: [theme.userBubbleStart.color, theme.userBubbleEnd.color]" in forge,
          "user bubble must use the theme gradient")
    check("theme.userBubbleText.color" in forge, "user bubble text must use the theme white text colour")
    # Reduce Motion pause for the animated mesh.
    check("reduceMotion || MirsaUITestHarness.active || scenePhase != .active" in themes,
          "gradient mesh must pause under Reduce Motion / UI harness / inactive scene")
    check("paused: paused" in themes, "TimelineView must pause when Reduce Motion is on")

    # Regular-user rule unchanged: no admin controls added to the chat screen.
    check("if mirsaAI.canShowAdminUI {" in forge, "owner button must stay gated by server-verified owner")
    for forbidden in ("Disconnect this device", "فصل هذا الجهاز", "relayURL", "Ping / Echo"):
        check(forbidden not in forge, "regular-user chat must not expose %r" % forbidden)

    # XCTest coverage for raw values, persistence, contrast/lightness.
    for scenario in ("testThreeNewThemeRawValuesAndMenuOrder", "testResolveKeepsExistingChoicesAndMapsNewThemes",
                     "testPersistenceThroughExistingStorageKey", "testLightnessFlagsAndContrast",
                     "testThemeNamesAreDistinctAndWiredIntoTheMenu"):
        check("func %s(" % scenario in tests, "XCTest missing %s" % scenario)
    for raw in ('"sunrise"', '"seafoam"', '"lavender"', '"mirsa.chat.appearance"'):
        check(raw in tests, "XCTest missing raw value/key %s" % raw)

    if fail:
        print("FAIL")
        for item in fail:
            print(" -", item)
        return 1
    print("PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
