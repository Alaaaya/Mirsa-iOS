import re, unittest, pathlib, subprocess
ROOT = pathlib.Path(__file__).resolve().parents[2]
SRC = (ROOT / "uitests/MirsaTheme69UITests.swift").read_text()
APP = (ROOT / "ios-app/Apps/AppsView.swift").read_text()

def body(name):
    m = re.search(r"func %s\(.*?\n    }\n" % name, SRC, re.S)
    assert m, name
    return m.group(0)

class ThemePickerNavigation69(unittest.TestCase):
    """Run 3newe2le: Settings opened but the picker was absent from the AX tree (lazy Form, ~12 sections above it)."""
    def test_settings_is_lazy_form_with_theme_after_many_sections(self):
        sheet = APP[APP.index("struct AppsSettingsSheet"):]
        self.assertIn("Form {", sheet)
        order = re.findall(r"^\s{16}(\w+Section|temporaryStorageRow)$", sheet[:sheet.index("licensesSection")+30], re.M)
        self.assertGreaterEqual(order.index("themeSection"), 8)

    def test_open_settings_checks_sheet_not_picker_then_scrolls(self):
        b = body("openSettings")
        self.assertIn("navigationBars", b)
        self.assertIn("revealPicker", b)
        self.assertNotRegex(b, r"picker\(app\)\.waitForExistence\(timeout: 15\), \"Settings sheet")

    def test_reveal_scrolls_vertically_and_still_requires_hittable_picker(self):
        b = body("revealPicker")
        self.assertIn("thenDragTo: end", b)
        self.assertIn("tries < 25", b)
        self.assertIn("strip.frame.midY < viewport.midY", b)
        self.assertIn("scrollDown ? -delta : delta", b)
        self.assertIn("scrollDown ? delta : -delta", b)
        self.assertIn("pickerIsVisible(app)", b)
        self.assertIn("XCTAssertTrue", b)
        visible = body("pickerIsVisible")
        self.assertIn("isHittable", visible)
        self.assertIn("rect.minY >= viewport.minY", visible)
        self.assertIn("rect.maxY <= viewport.maxY", visible)

    def test_tile_must_be_fully_inside_viewport_before_tap(self):
        b = body("tile")
        self.assertIn("settingsViewport(app).contains(tile.frame)", b)
        self.assertIn("tile.exists && tile.isHittable", b)
        self.assertIn("while !fullyVisible() && tries < 4", b)
        self.assertIn("while !fullyVisible() && tries < 8", b)
        self.assertIn("tile.waitForExistence(timeout: 5) && fullyVisible()", b)
        self.assertIn('tile(theme, in: app).tap()', body("select"))

    def test_all_behavioral_assertions_flows_and_deadlines_unchanged(self):
        original = subprocess.check_output(["git", "show", "e29ac2609da854f7a50f3ef7744a36724d33182a:uitests/MirsaTheme69UITests.swift"], cwd=ROOT, text=True)
        for name in ("cycleThemes", "persistThemes", "select", "assertSelected", "assertDock", "launch", "dismissSettings"):
            with self.subTest(name=name):
                previous = re.search(r"func %s\(.*?\n    }\n" % name, original, re.S).group(0)
                self.assertEqual(body(name), previous)

    def test_not_weakened(self):
        for t in ("liquid", "classic", "skyGlass", "pearl", "onyx"):
            self.assertIn('"%s"' % t, SRC)
        for n in ("testAllThemesSwitchThroughPickerEnglish", "testAllThemesSwitchThroughPickerArabic",
                  "testNewThemesPersistAcrossRelaunchEnglish", "testNewThemesPersistAcrossRelaunchArabic"):
            self.assertIn(n, SRC)
        self.assertNotIn("XCTSkip", SRC)
        self.assertNotIn("-mirsa.theme", SRC.replace("Not passed -mirsa.theme", ""))

if __name__ == "__main__":
    unittest.main()
