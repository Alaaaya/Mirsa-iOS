"""Source guards only. Physical-device safe-area rendering still needs verification."""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]
APPS = (ROOT / "ios-app/Apps/AppsView.swift").read_text()
CERT = (ROOT / "ios-app/Apps/CertificateInstall.swift").read_text()
MANAGER = (ROOT / "ios-app/Apps/PersonalCertificateManagerView.swift").read_text()
FILL = ".presentationBackground { AuroraBackground().ignoresSafeArea(edges: .bottom) }"
INSTALL = APPS.split("struct InstallChoiceSheet: View {", 1)[1].split("// MARK: - Login", 1)[0]


class InstallSheetBackgroundTests(unittest.TestCase):
    def test_install_background_reaches_bottom_without_moving_content(self):
        self.assertIn("ZStack {\n            AuroraBackground().ignoresSafeArea(edges: .bottom)\n            ScrollView {", INSTALL)
        self.assertIn(FILL, INSTALL)
        self.assertIn(".padding(.bottom, 30)", INSTALL)
        self.assertNotIn(".safeAreaInset", INSTALL)
        # No container, ScrollView or buttons are allowed to ignore their safe area.
        self.assertTrue(all("AuroraBackground()" in line for line in INSTALL.splitlines() if ".ignoresSafeArea" in line))

    def test_install_caller_does_not_override_themed_presentation(self):
        caller = APPS.split("InstallChoiceSheet(pending: p", 1)[1].split(".sheet(isPresented: $showLogin)", 1)[0]
        self.assertIn(".presentationDetents([.large])", caller)
        self.assertNotIn(".mirsaSheetBackground()", caller)

    def test_certificate_navigation_wrapper_fills_presentation(self):
        sheet = CERT.split("struct CertificateInstallSheet: View {", 1)[1]
        self.assertIn(".background(AuroraBackground().ignoresSafeArea())", sheet)
        self.assertIn(FILL, sheet)
        self.assertTrue(all("AuroraBackground()" in line for line in sheet.splitlines() if ".ignoresSafeArea" in line))

    def test_certificate_manager_and_add_form_fill_presentation(self):
        self.assertEqual(MANAGER.count(FILL), 2)
        self.assertIn(".background(AuroraBackground().ignoresSafeArea(edges: .bottom))", MANAGER)
        self.assertIn("ScrollView { PersonalCertificateView(onSaved: reload).padding(20) }", MANAGER)

    def test_existing_title_text_and_ltr_layout_are_untouched(self):
        self.assertIn('Text(L.f("choice.title", current.name))', INSTALL)
        for source in (INSTALL, CERT, MANAGER):
            self.assertIn(r".environment(\.layoutDirection, .leftToRight)", source)
        self.assertNotIn("ignoresSafeArea", re.sub(r"^.*AuroraBackground\(\).*$", "", INSTALL, flags=re.M))


if __name__ == "__main__":
    unittest.main()
