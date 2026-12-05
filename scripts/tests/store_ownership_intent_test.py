#!/usr/bin/env python3
"""Offline source invariants supplement Swift request/evidence tests. No Apple traffic."""
import pathlib
import re
import subprocess
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
VIEW = (ROOT / "ios-app/Apps/AppStoreAccountView.swift").read_text()
FETCH = "vendor/ApplePackage/Sources/ApplePackage/Commands/StoreDownloadEndpoint+Fetch.swift"

def action(name):
    match = re.search(r"    private func " + name + r"\(", VIEW)
    assert match, name
    rest = VIEW[match.start():]
    return rest.split("\n    private func ", 1)[0]

BASE_REF = "2f15e577d949a539a1b3a60ed350a2d42e31e027"
CLIENT = (ROOT / "ios-app/AppStore/StoreClient.swift").read_text()
ONDEVICE = (ROOT / "ios-app/AppStore/StoreOnDeviceClient.swift").read_text()
GET_CALL = "client.acquireFreeAppAndDownload(app, externalVersionID: version, expectedAccountID: selectedID)"
DL_CALL = "client.downloadOwnedApp(app, externalVersionID: version, expectedAccountID: selectedID)"

def base_file(path):
    """Reference file from the device-working base. CI checkouts may not contain an
    unreachable commit even with fetch-depth 0, so fetch it explicitly; never skip."""
    if subprocess.run(["git", "cat-file", "-e", BASE_REF + "^{commit}"], cwd=ROOT).returncode != 0:
        subprocess.run(["git", "fetch", "--no-tags", "--depth=1", "origin", BASE_REF], cwd=ROOT, check=True)
    return subprocess.check_output(["git", "show", BASE_REF + ":" + path], cwd=ROOT, text=True)

def method(src, signature):
    start = src.index(signature)
    rest = src[start:]
    end = rest.find("\n    func ", 1)
    nxt = rest.find("\n    /// ", 1)
    cut = min(x for x in (end, nxt) if x > 0)
    return rest[:cut]

class OwnershipIntent(unittest.TestCase):
    def test_acquisition_has_one_explicit_entry_point(self):
        # Shape changed: acquire() -> getOperation(app, version:), which is also the
        # resume path after Apple asks to confirm the password. Still ONE engine call.
        self.assertEqual(VIEW.count(GET_CALL), 1)
        self.assertIn(GET_CALL, action("getOperation"))
        self.assertIn("guard app.price == 0", action("acquire"))
        self.assertIn("try await getOperation(app, version: version)", action("acquire"))
        # The Get button now goes through the min-iOS preflight, then acquire(app).
        self.assertIn("guardedStart(app, acquire: showGet)", VIEW)
        self.assertIn("let showGet = app.price == 0 && ownership[app.id] != .owned", VIEW)
        self.assertIn("else if isAcquire { acquire(app) } else { download(app) }", action("guardedStart"))
        self.assertIn("if p.acquire { acquire(p.app) } else { download(p.app) }", VIEW)
        self.assertEqual(len(re.findall(r"(?<![A-Za-z])acquire\((p\.)?app\)", VIEW)), 2)
        # Only acquire and the two password/code confirmation resumes reach getOperation.
        self.assertEqual(VIEW.count("getOperation(app, version: version)"), 1)
        self.assertEqual(VIEW.count("getOperation(app, version: effectiveVersion(app))"), 2)
        self.assertEqual(VIEW.count("getOperation("), 4)  # 3 calls + definition
        for name in ["search", "loadVersions", "download", "openChartApp"]:
            self.assertNotIn("acquireFreeApp", action(name))
            self.assertNotIn("acquire(app)", action(name))
            self.assertNotIn("getOperation(", action(name))

    def test_explicit_get_downloads_atomically_and_updates_ownership(self):
        body = action("acquire") + action("getOperation")
        self.assertNotIn("downloadOwnedApp", body)
        self.assertNotIn("loadVersions", body)
        get = action("getOperation")
        # Ownership is marked only after the Get call returned a downloaded file.
        self.assertLess(get.index(GET_CALL), get.index("ownership[app.id] = .owned"))
        self.assertLess(get.index("ownership[app.id] = .owned"), get.index("try await onDownloaded(url)"))
        self.assertIn("catch is MirsaStorePurchaseAuthorization", get)
        self.assertIn('t("Get", "احصل عليه"', VIEW)
        # Engine side: licence + manifest + package in one serial reservation, temp file
        # removed on any failure (atomic from the caller's view).
        acq = method(CLIENT, "    func acquireFreeAppAndDownload(")
        for text in ["let run = try await beginQueued()", "defer { finishOperation() }",
                     "try MirsaStorePolicy.requireFree(fresh.price)", "try await engine.acquire(account: &owner, app: fresh)",
                     "engine.manifest(account: &owner, app: fresh, version: version)",
                     "if let completed { MirsaManagedTmp.end(completed.deletingLastPathComponent()) }"]:
            self.assertIn(text, acq)
        self.assertLess(acq.index("engine.acquire("), acq.index("engine.manifest("))
        dev = method(ONDEVICE, "    func acquireFreeAppAndDownload(")
        self.assertIn("return try await local.acquireFreeAppAndDownload(app, externalVersionID: externalVersionID)", dev)

    def test_known_missing_blocks_actions_until_explicit_get(self):
        self.assertIn("guard ownership[app.id] != .licenseRequired", action("loadVersions"))
        self.assertIn("guard canDownload(app)", action("download"))
        self.assertIn("(ownership[app.id] != .licenseRequired)", VIEW)
        self.assertIn("diagnostic.requiresLicense", action("recordOwnershipFailure"))
        self.assertNotIn("httpStatus == 403", action("recordOwnershipFailure"))
        self.assertIn("ownership = [:]", VIEW)

    def test_selected_version_preserved_by_separate_download(self):
        # Shape changed: chosen[...] now goes through effectiveVersion(app); an explicit
        # user choice still wins over a saved pin, so the picked version is never lost.
        ev = action("effectiveVersion")
        self.assertIn("chosen[app.bundleID] ?? StoreLibraryModel.shared.pin(", ev)
        body = action("download")
        self.assertIn("let version = effectiveVersion(app)", body)
        self.assertIn(DL_CALL, body)
        self.assertIn("let version = effectiveVersion(app)", action("acquire"))
        self.assertIn("externalVersionID: version", action("getOperation"))

    def test_engine_and_ui_argument_parity(self):
        # Byte parity with 2f15e577 (2026-11-12) became stale after reviewed store commits
        # (account isolation, resume, 9610 retry). Keep the argument contract instead.
        for name, sig in [("acquireFreeAppAndDownload", "(_ app: MirsaStoreApp, externalVersionID: String? = nil, expectedAccountID: String? = nil) async throws -> URL"),
                          ("downloadOwnedApp", "(_ app: MirsaStoreApp, externalVersionID: String? = nil, expectedAccountID: String? = nil) async throws -> URL"),
                          ("availableVersions", "(_ app: MirsaStoreApp, expectedAccountID: String? = nil) async throws -> [String]")]:
            self.assertIn("    func " + name + sig, ONDEVICE)
        self.assertIn("    func downloadOwnedApp(_ app: MirsaStoreApp, externalVersionID: String? = nil) async throws -> URL", CLIENT)
        self.assertIn("return try await local.downloadOwnedApp(app, externalVersionID: externalVersionID)", ONDEVICE)
        for path in ["vendor/ApplePackage/Sources/ApplePackage/Commands/Download.swift"]:
            self.assertTrue((ROOT / path).exists(), path)
            base_file(path)  # reference must be reachable in CI, never silently absent
        self.assertIn("client.availableVersions(app", action("loadVersions"))
        self.assertIn(DL_CALL, action("download"))
        self.assertIn("found.first(where: { $0.id == chart.id })", action("openChartApp"))
        self.assertIn("selected = app", action("openChartApp"))
        # Public catalogue storefront is not passed into authenticated commerce calls.
        for name in ["loadVersions", "download"]:
            self.assertNotIn("country:", action(name))
            self.assertNotIn("searchCountry", action(name))

    def test_request_parity_with_device_working_base(self):
        current = (ROOT / FETCH).read_text()
        base = base_file(FETCH)
        # Credential headers, guid, dsid, cookie handling, AMD and payload unchanged.
        def request(text):
            return text.split("    func makeRequest(", 1)[1].split("\n}\n", 1)[0]
        # Owner explicitly approved native ent/download. Legacy wire payload is unchanged.
        body = request(current).replace('        kbSync: String? = nil,\n', '')
        a = body.index('        if self == .entitlement {')
        b = body.index('        if !externalVersionID.isEmpty {', a)
        body = body[:a] + body[b:]
        body = body.replace('self == .entitlement ? "application/x-www-form-urlencoded; charset=utf-8" : "application/x-apple-plist"', '"application/x-apple-plist"')
        self.assertEqual(body, request(base))

if __name__ == "__main__":
    unittest.main()
