import re, unittest, pathlib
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
        self.assertIn("swipeUp", b)
        self.assertIn("isHittable", b)
        self.assertIn("XCTAssertTrue", b)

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
