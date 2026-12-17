#!/usr/bin/env python3
"""Contract checks supplement native .59 runtime tests; not device-launch proof."""
from pathlib import Path
import subprocess
import tempfile
import unittest
ROOT = Path(__file__).resolve().parents[1]
def read(name): return (ROOT / name).read_text()
class Contracts(unittest.TestCase):
    def test_relaunch_does_not_deliver_own_url_to_dying_process(self):
        loader = read("ios-app/Apps/GuestLoader.m")
        code = loader[loader.index("int MirsaRelaunchSelf"):loader.index("// Targeted, read-only local query")]
        self.assertIn("openApplicationWithBundleIdentifier:configuration:completionHandler:", code)
        self.assertNotIn("openURL:", code)
        self.assertNotIn("UIApplicationStateActive", code)
        self.assertIn("request < 2", code)
        self.assertIn("if (!accepted || error) return", code)
        self.assertIn("kill(getpid(), SIGKILL)", code)
        store = read("ios-app/Apps/AppsStore.swift")
        confirm = store[store.index("private func confirmLaunch"):store.index("private func relaunchViaNotification")]
        self.assertNotIn("unsafeURLRelaunch", confirm)
        self.assertIn("if MirsaRelaunchSelf(token) != 0", confirm)
        self.assertIn("d.synchronize()", confirm)
    def test_shortcuts_submit_self_last_at_both_entry_points(self):
        intents = read("ios-app/Apps/AppsIntents.swift")
        for start, end in [("struct RefreshAppsIntent:", "struct MirsaAppShortcuts:"),
                           ("struct RefreshAllAppsIntent:", "struct OpenAppInMirsaIntent:")]:
            body = intents[intents.index(start):intents.index(end)]
            self.assertEqual(body.count("includeSelf: false"), 1)
            self.assertIn("includeSelf: true, returnWhenSelfAccepted: true", body)
            self.assertIn("openAppWhenRun", body)
            self.assertNotIn("openAppWhenRun = true", body)
        updater = read("ios-app/Apps/AutoUpdateNative.swift")
        self.assertIn("$0.bundleID != hostID && $0.installedBundleID != hostID", updater)
    def test_replace_does_not_require_old_ipa_and_cancel_is_explicit(self):
        view = read("ios-app/Apps/AppsView.swift")
        dialog = view[view.index("private var conflictPresentation"):view.index("private var loginPresentation")]
        self.assertIn(".alert(", dialog)
        self.assertNotIn(".confirmationDialog(", dialog)
        self.assertIn("resolveContainerConflict(.replaceKeepingData)", dialog)
        self.assertIn("resolveContainerConflict(.cancel)", dialog)
        store = read("ios-app/Apps/AppsStore.swift")
        conflict = store[store.index("let baseline = try? Self.containerDataIdentity"):store.index("// Reject a mismatched caller")]
        self.assertNotIn("Self.originalIPA(p.bundleID).path", conflict)
        replace = store[store.index("private func commitContainerReplacement"):store.index("private func upsert")]
        self.assertIn("journal.oldIPA == nil ? RENAME_EXCL : RENAME_SWAP", replace)
        self.assertIn("fm.fileExists(atPath: liveIPA.path) ? try Self.publicationIdentity(liveIPA) : nil", replace)
        self.assertIn("replacementDataIdentity", replace)
    def test_c_generation_invariants(self):
        with tempfile.TemporaryDirectory(prefix="mirsa59-c-") as d:
            binary = str(Path(d) / "regression")
            subprocess.run(["cc", "-std=c11", "-Wall", "-Wextra", "-Werror", "-fsanitize=undefined",
                            str(ROOT / "tests/MirsaLaunchGenerationRegression.c"), "-o", binary], check=True)
            subprocess.run([binary], check=True)
if __name__ == "__main__": unittest.main()
