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

    def test_ui_is_disabled_and_does_not_hide_errors(self):
        source = (ROOT / "ios-app/Apps/AppsView.swift").read_text()
        section = source.split("try await MirsaNativeRefresh.shared.refresh()", 1)[1].split("MirsaNotificationSettings()", 1)[0]
        self.assertIn("catch { store.error = error.localizedDescription }", section)
        self.assertIn(".disabled(!MirsaNativeRefresh.isReady || store.busy != nil)", section)
        self.assertIn("MirsaNativeRefresh.statusMessage", section)

    def test_shortcut_opens_foreground_and_never_reports_success(self):
        source = (ROOT / "ios-app/Apps/AppsIntents.swift").read_text().split("struct RenewMirsaIntent: AppIntent {", 1)[1]
        self.assertIn("static var openAppWhenRun = true", source)
        self.assertIn('static var title: LocalizedStringResource = "جدّد مرسى"', source)
        self.assertIn("value: false", source)
        self.assertNotIn("value: true", source)
        for call in ["ensureSession(", "installSelf(", "refreshAll(", "refreshAccount("]:
            self.assertNotIn(call, source)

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
