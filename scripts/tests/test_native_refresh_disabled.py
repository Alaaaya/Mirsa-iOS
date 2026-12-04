"""Offline source guards only, not Swift runtime or device/security verification."""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]

class NativeRefreshScaffoldTests(unittest.TestCase):
    def test_controller_never_authorizes_or_falls_back(self):
        source = (ROOT / "ios-app/Apps/MirsaNativeRefresh.swift").read_text()
        self.assertIn("static let isReady = false", source)
        body = source.split("func refresh() async throws {", 1)[1].split("\n    }", 1)[0]
        executable = "\n".join(l for l in body.splitlines() if not l.strip().startswith("//"))
        self.assertIn("throw MirsaNativeRefreshError.notConfigured", executable)
        for call in ["ensureSession(", "installSelf(", "refreshAll(", "SideloadService.", "Keychain.", "al_"]:
            self.assertNotIn(call, executable)

    def test_existing_ui_preserves_apps_and_reports_unavailable_self(self):
        source = (ROOT / "ios-app/Apps/AppsView.swift").read_text()
        self.assertIn("await MirsaRenewalCoordinator.run(store: store, vm: vm)", source)
        self.assertIn("if !result.succeeded { store.error = result.message }", source)
        coordinator = (ROOT / "ios-app/Apps/MirsaNativeRefresh.swift").read_text()
        self.assertIn("includeLegacySelf: false", coordinator)
        self.assertIn("succeeded: false", coordinator)
        self.assertNotIn("succeeded: true", coordinator)

    def test_existing_shortcuts_open_foreground_and_report_real_result(self):
        source = (ROOT / "ios-app/Apps/AppsIntents.swift").read_text()
        self.assertNotIn("struct RenewMirsaIntent", source)
        for name, end in [("RefreshAppsIntent", "MirsaAppShortcuts"), ("RefreshAllAppsIntent", "OpenAppInMirsaIntent")]:
            action = source.split("struct " + name + ":", 1)[1].split("struct " + end, 1)[0]
            self.assertIn("= true", action)
            self.assertIn("MirsaRenewalCoordinator.run", action)
            self.assertIn("ReturnsValue<Bool>", action)
            self.assertNotIn("installSelf(", action)

    def test_candidate_cannot_claim_install_verification(self):
        source = (ROOT / "rust-core/src/native_exact_refresh.rs").read_text()
        self.assertIn("installation_allowed: false", source)
        self.assertIn("output-code-cms-resource-verification", source)
        self.assertIn("trusted-running-installed-baseline", source)
        self.assertIn("foreground-approved-native-credentials", source)
        self.assertNotIn('extern "C"', source)
        self.assertNotIn("pub(crate) struct VerifiedArtifact", source)

if __name__ == "__main__":
    unittest.main()
