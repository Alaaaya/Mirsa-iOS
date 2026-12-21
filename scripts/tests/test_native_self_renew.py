"""Offline source guards for in-place self-renewal. NOT Swift compilation,
runtime behaviour, or a device result."""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]
NATIVE = (ROOT / "ios-app/Apps/MirsaNativeRefresh.swift").read_text()

def body(src, start, end="\n    }\n"):
    b = src.split(start, 1)[1].split(end, 1)[0]
    return "\n".join(l for l in b.splitlines() if not l.strip().startswith("//"))

class SelfRenewSourceTests(unittest.TestCase):
    def test_refresh_renews_running_bundle_only(self):
        b = body(NATIVE, "func refresh(store: AppsStore, vm: AppViewModel, returnWhenAccepted: Bool = false) async throws {")
        self.assertIn("await store.installSelf(vm: vm, from: nil, feedback: false, returnWhenAccepted: returnWhenAccepted)", b)
        self.assertIn("recordPending(", b)
        self.assertLess(b.index("recordPending("), b.index("installSelf("))
        for forbidden in ["URLSession", "download", "Keychain.", "SecItem", "MirsaNativeHandoff", "uninstall", "revoke"]:
            self.assertNotIn(forbidden, b)
        self.assertIn("throw MirsaNativeRefreshError.failed(message)", b)
        self.assertIn("guard store.installedSelfBundleID != nil", b)

    def test_installself_still_copies_bundle_main_and_keeps_bundle_id(self):
        store = (ROOT / "ios-app/Apps/AppsStore.swift").read_text()
        b = body(store, "func installSelf(vm: AppViewModel?, from source: URL? = nil, feedback: Bool = true,", "\n    /// Turn the raw")
        self.assertIn("try fm.copyItem(at: source ?? Bundle.main.bundleURL, to: copy)", b)
        self.assertIn("try SelfInstallIdentity44.prepare(copy: copy, running: Bundle.main.bundleURL,", b)
        self.assertIn("runningID: Bundle.main.bundleIdentifier, setup: Self.isSetupMode,", b)
        self.assertNotIn('info["CFBundleIdentifier"] = "com.alaa.mirsa"', b)
        self.assertIn("guard await ensureSession() else { return }", b)
        self.assertIn("realAppNetworkReady(vm, selfUpdate: true,", b)
        self.assertIn("profileOnlySelfRenewal: profileOnlySelfRenewal)", b)

    def test_mirsa_runs_last_and_only_when_due(self):
        run = NATIVE.split("static func run(", 1)[1].split("private static func containerLine", 1)[0]
        self.assertLess(run.index("refreshAllDetailed"), run.index("MirsaNativeRefresh.shared.refresh"))
        self.assertLess(run.index("store.resign(app, editBeforeSigning: false)"), run.index("MirsaNativeRefresh.shared.refresh"))
        self.assertIn("guard let w = withinDays, let own = store.ownExpiry else { return true }", run)
        self.assertIn("!pendingSelf && selfOK && report.failed.isEmpty && containersOK", run)

    def test_receipt_requires_new_profile_and_later_expiry(self):
        d = body(NATIVE, "static func decide(pending: [String: Any]?, currentUUID: String?, currentExpiry: Date?) -> Outcome {")
        self.assertIn("guard let pending else { return .none }", d)
        self.assertIn("old.caseInsensitiveCompare(uuid) != .orderedSame", d)
        self.assertIn("exp.timeIntervalSince1970 > oldExp else { return .notRenewed }", d)
        self.assertEqual(d.count(".renewed("), 1)
        self.assertIn("clearPending()", body(NATIVE, "static func consume(currentExpiry: Date?) -> Outcome {"))

    def test_launch_consumes_receipt_once(self):
        store = (ROOT / "ios-app/Apps/AppsStore.swift").read_text()
        load = body(store, "private func load() {", "\n    private func save()")
        self.assertEqual(load.count("MirsaSelfRenewReceipt.consume("), 1)

    def test_user_strings_have_five_languages(self):
        for src in [NATIVE, (ROOT / "ios-app/Apps/AppsStore.swift").read_text()]:
            for chunk in src.split("tr5(")[1:]:
                head = chunk[:1200]
                if "renew" in head.lower() or "تجد" in head:
                    for lang in ["de:", "ckb:", "kmr:"]:
                        self.assertIn(lang, head)

if __name__ == "__main__":
    unittest.main()
