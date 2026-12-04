"""Source invariants only. NOT Swift compilation, behavior or security clearance."""
import pathlib, re, subprocess, unittest
ROOT = pathlib.Path(__file__).resolve().parents[2]
BASE = "0f583491ce1b0a5ba107eb5f2dab2ad72f7ff895"
def read(p): return (ROOT / p).read_text()
def old(p): return subprocess.check_output(["git", "show", BASE + ":" + p], cwd=ROOT, text=True)
def section(s, first, last): return s[s.index(first):s.index(last,s.index(first))]
class InstalledSourceChecks(unittest.TestCase):
    def test_certificate_card_exact(self):
        path="ios-app/Apps/CertificateInstall.swift"
        first="                    ForEach(identities) { id in"
        last="                    if working { ProgressView() }"
        self.assertEqual(section(old(path), first, last), section(read(path), first, last))
    def test_certificate_backend_exact(self):
        path="ios-app/Apps/CertificateOTA.swift"
        marker="import SwiftUI\nstruct OwnCertificateDeviceSetup"
        self.assertEqual(old(path).split(marker)[0], read(path).split("/// Ends a UIKit background task")[0])
    def test_no_setup_ui(self):
        for path in ["ios-app/Apps/CertificateInstall.swift", "ios-app/Apps/CertificateOTA.swift", "ios-app/Apps/AppsView.swift"]:
            self.assertNotIn("OwnCertificateDeviceSetup", read(path))
        self.assertNotIn("if let udid = storedUDID", read("ios-app/Apps/CertificateInstall.swift"))
    def test_same_intent_types(self):
        path="ios-app/Apps/AppsIntents.swift"
        pattern=r"struct (\w+): AppIntent"
        self.assertEqual(re.findall(pattern,old(path)),re.findall(pattern,read(path)))
        self.assertNotIn("RenewMirsaIntent",read(path))
    def test_single_app_unchanged(self):
        path="ios-app/Apps/AppsIntents.swift"
        self.assertEqual(section(old(path),"struct RefreshAppIntent:","struct RefreshAllAppsIntent:"),section(read(path),"struct RefreshAppIntent:","struct RefreshAllAppsIntent:"))
    def test_existing_entries_shared(self):
        self.assertEqual(read("ios-app/Apps/AppsIntents.swift").count("await MirsaRenewalCoordinator.run("),2)
        self.assertIn("await MirsaRenewalCoordinator.run(",read("ios-app/Apps/AppsView.swift"))
        self.assertIn("await MirsaRenewalCoordinator.run(",read("ios-app/Apps/DailyRefreshShortcutView.swift"))
    def test_foreground_intents(self):
        s=read("ios-app/Apps/AppsIntents.swift")
        self.assertIn("openAppWhenRun: Bool = true",section(s,"struct RefreshAppsIntent","struct MirsaAppShortcuts"))
        self.assertIn("openAppWhenRun = true",section(s,"struct RefreshAllAppsIntent","struct OpenAppInMirsaIntent"))
    def test_no_false_success_or_legacy_self(self):
        s=read("ios-app/Apps/MirsaNativeRefresh.swift")
        self.assertIn("static let isReady = false",s)
        self.assertIn("includeLegacySelf: false",s)
        self.assertNotIn("succeeded: true",s)
        self.assertNotIn("await installSelf",s)
        self.assertIn("throw MirsaNativeRefreshError.notConfigured",s)
        self.assertIn("if includeLegacySelf, withinDays != nil",read("ios-app/Apps/AppsStore.swift"))
    def test_detailed_app_and_container_results_preserved(self):
        s=read("ios-app/Apps/MirsaNativeRefresh.swift")
        for text in ["refreshAllDetailed", "report.renewed.count", "report.attempted", "report.failed", ".container", "await store.resign(app)", "app.name", "defer { running = false }"]:
            self.assertIn(text,s)
    def test_five_language_guide(self):
        s=read("ios-app/Apps/DailyRefreshShortcutView.swift")
        rows=[l for l in s.splitlines() if "static var " in l and "tr5(" in l]
        self.assertEqual(len(rows),16)
        for l in rows:
            for language in ["de:", "ckb:", "kmr:"]: self.assertIn(language,l)
    def test_copy_uses_same_steps(self):
        s=read("ios-app/Apps/DailyRefreshShortcutView.swift")
        self.assertIn("DailyRenewalCopy.steps.enumerated().map",s)
        self.assertIn("ForEach(Array(DailyRenewalCopy.steps.enumerated())",s)
        for false_promise in ["without opening Mirsa", "turn “Show When Run” off", "runs on its own"]: self.assertNotIn(false_promise,s)
    def test_installed_signing_implementation_preserved(self):
        p="rust-core/src/personal_sign.rs"
        s=read(p)
        insertion='#[path = "native_exact_refresh.rs"]\npub(crate) mod exact_refresh;\n#[path = "native_automatic_handoff.rs"]\npub(crate) mod automatic_handoff;\n'
        self.assertEqual(old(p),s.replace(insertion,""))
        p="rust-core/src/personal_nested.rs"
        self.assertEqual(old(p),read(p).replace("pub(super) fn authorized(", "fn authorized("))
if __name__=="__main__": unittest.main()
