"""Source contract for bulk renew. Not a device or Swift compilation check.

On-device rules encoded here:
- The installed app container's embedded.mobileprovision is never read with
  std::fs from Mirsa's sandbox (impossible on a stock iPhone). installation_proxy
  confirms the app; the expiry comes from a readable installed profile when the
  device allows it, otherwise from the profile Mirsa signed and installed
  (al_sl_install's `expires`). A missing signed expiry is an honest failure.
- Per-row failure reasons are never replaced by the summary alone.
"""
import pathlib
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]


def read(path):
    return (ROOT / path).read_text()


class BulkRenewSourceTests(unittest.TestCase):
    def test_reuses_single_app_renewal(self):
        store = read("ios-app/Apps/AppsStore.swift")
        body = store.split("func bulkRenewAll(", 1)[1].split("private func markBulkRenew", 1)[0]
        self.assertIn("await renewCurrent(app.id, vm: vm, feedback: false)", body)
        self.assertIn("installedProvisionReader", body)
        self.assertIn("BulkRenewVerification.verify", body)
        self.assertIn("BulkRenewRun(items: bulkRenewItems)", body)
        self.assertIn("alertText(summary:", body)
        self.assertIn("bulkRenewFailureDetails", body)
        # No guessed expiry inside the bulk run.
        self.assertNotIn("addingTimeInterval(7 * 86_400)", body)

    def test_success_requires_installed_app_check_and_expiry(self):
        native = read("rust-core/src/sideload.rs")
        self.assertIn('"app_provision"', native)
        self.assertIn("async fn installed_app_provision(", native)
        tool = native.split("async fn installed_app_provision(", 1)[1].split("/// Device tools", 1)[0]
        # installation_proxy confirms the installed app; no sandbox file read.
        self.assertIn("InstallationProxyClient", tool)
        self.assertIn("get_apps", tool)
        self.assertIn('"installed": true', tool)
        self.assertNotIn("std::fs", tool)
        self.assertNotIn("read_installed_provision_bytes", tool)
        production = native.split("#[cfg(test)]", 1)[0]
        self.assertNotIn("fn read_installed_provision_bytes", production)
        self.assertNotIn("fn provision_expiry_unix", production)
        # The device tool keeps the app-provision key and honest failures.
        self.assertIn("ExpirationDate", native)
        swift = read("ios-app/Apps/SideloadService.swift")
        self.assertIn('devTool("app_provision"', swift)
        self.assertIn("installedProvisionStatus", swift)
        self.assertIn("DeviceInstalledProvisionReader", swift)
        parser = read("ios-app/Apps/InstalledProvisionExpiry.swift")
        self.assertIn("ExpirationDate", parser)
        self.assertIn("embedded.mobileprovision", parser)
        verify = read("ios-app/Apps/ExpiryVerification.swift")
        self.assertIn("signedExpiry: Date?", verify)
        self.assertIn("case noSignedExpiry", verify)
        self.assertIn("usedSignedExpiry", verify)
        self.assertIn("InstalledProvisionExpiry.verdict", verify)
        self.assertIn("protocol InstalledProvisionReading", verify)
        # The device check must not turn an unreadable profile file into a failure
        # when the expiry from the signed profile is known.
        self.assertIn("guard let signedExpiry else", verify)

    def test_ui_exposes_bulk_renew_and_per_app_failure(self):
        view = read("ios-app/Apps/AppsView.swift")
        dashboard = read("ios-app/Apps/ExpiryDashboardView.swift")
        sheet = read("ios-app/Apps/BulkRefresh.swift")
        store = read("ios-app/Apps/AppsStore.swift")
        verify = read("ios-app/Apps/ExpiryVerification.swift")
        self.assertIn("apps-bulk-renew", dashboard)
        self.assertIn("onRenewAll: { showBulkRenew = true }", view)
        self.assertIn("BulkRenewSheet", view)
        self.assertIn("التجديد الجماعي", sheet)
        self.assertIn("case failed(String)", verify)
        self.assertIn("Failed apps were not marked as renewed.", sheet)
        # The sheet cannot be swiped away mid-run and keeps reasons visible.
        self.assertIn(".interactiveDismissDisabled(store.bulkRenewRunning)", sheet)
        self.assertIn("bulkRenewFailureDetails", sheet)
        # Copy log includes the failed rows' reasons, not only the summary.
        self.assertIn("missingFailureLines(alreadyIn: store.error)", view)
        self.assertIn("bulkRenewFailureDetails = run.failureReasons", store)

    def test_does_not_touch_decrypt_or_update_manifest(self):
        for path in (
            "ios-app/Apps/BulkRefresh.swift",
            "ios-app/Apps/InstalledProvisionExpiry.swift",
            "ios-app/Apps/ExpiryVerification.swift",
        ):
            text = read(path).lower()
            self.assertNotIn("fairplay", text)
            self.assertNotIn("decrypt", text)
        store = read("ios-app/Apps/AppsStore.swift")
        body = store.split("func bulkRenewAll(", 1)[1].split("private func markBulkRenew", 1)[0].lower()
        self.assertNotIn("fairplay", body)
        self.assertNotIn("decrypt", body)
        native = read("rust-core/src/sideload.rs")
        tool = native.split('"app_provision"', 1)[1].split("other =>", 1)[0].lower()
        self.assertNotIn("fairplay", tool)
        self.assertNotIn("decrypt", tool)
        self.assertFalse((ROOT / "mirsa-update.json").exists())


if __name__ == "__main__":
    unittest.main()
