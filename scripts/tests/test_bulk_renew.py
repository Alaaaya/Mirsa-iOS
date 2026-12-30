"""Source contract for bulk renew. Not a device or Swift compilation check."""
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
        self.assertIn("InstalledProvisionExpiry.verdict", body)
        self.assertNotIn("addingTimeInterval(7 * 86_400)", body)

    def test_success_requires_installed_provision_expiry(self):
        native = read("rust-core/src/sideload.rs")
        self.assertIn('"app_provision"', native)
        self.assertIn("embedded.mobileprovision", native)
        self.assertIn("ExpirationDate", native)
        swift = read("ios-app/Apps/SideloadService.swift")
        self.assertIn('devTool("app_provision"', swift)
        parser = read("ios-app/Apps/InstalledProvisionExpiry.swift")
        self.assertIn("ExpirationDate", parser)
        self.assertIn("embedded.mobileprovision", parser)

    def test_ui_exposes_bulk_renew_and_per_app_failure(self):
        view = read("ios-app/Apps/AppsView.swift")
        sheet = read("ios-app/Apps/BulkRefresh.swift")
        self.assertIn("apps-bulk-renew", view)
        self.assertIn("BulkRenewSheet", view)
        self.assertIn("التجديد الجماعي", sheet)
        self.assertIn("case failed(String)", sheet)
        self.assertIn("Failed apps were not marked as renewed.", sheet)

    def test_does_not_touch_decrypt_or_update_manifest(self):
        for path in (
            "ios-app/Apps/BulkRefresh.swift",
            "ios-app/Apps/InstalledProvisionExpiry.swift",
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
