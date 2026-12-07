#!/usr/bin/env python3
"""Source guardrails only. Runtime regressions live in StoreClientTests.swift."""
from pathlib import Path
root = Path(__file__).resolve().parents[2]
source = (root / "ios-app/AppStore/StoreClient.swift").read_text()
assert source.count("try removeSession()") == 1
logout = source.split("    func signOut()", 1)[1].split("    private func removeSession()", 1)[0]
assert "try removeSession()" in logout
renew = source.split("    private func renewSignIn(", 1)[1].split("    private func flushCookies(", 1)[0]
assert 'vault.remove("account")' not in renew
assert 'vault.remove("reauth")' not in renew
assert 'throw safe(error)' in renew
assert 'try markAuthenticationRequired()' in renew
load = source.split("    private func loadAccount()", 1)[1].split("    private func requiredAccount()", 1)[0]
assert "try? JSONDecoder" not in load
assert "throw MirsaStoreError.invalidInput" in load
assert 'authenticationRequired = try vault.read("authenticationRequired") != nil' in source
assert 'guard !authenticationRequired else' in source
for name in ("AppStoreAccountView.swift", "ClassicAppStoreAccountView.swift"):
    ui = (root / "ios-app/Apps" / name).read_text()
    cancel = ui.split("    private func cancelVerification()", 1)[1].split("    private func signOut()", 1)[0]
    assert "client.cancelVerification()" in cancel
    assert "client.signOut()" not in cancel
wrapper = (root / "ios-app/AppStore/StoreOnDeviceClient.swift").read_text()
failure = wrapper.split("    private func handleDownloadFailure(", 1)[1].split("    func acquireFreeAppAndDownload(", 1)[0]
assert "saveRegistry" not in failure and "value.selected = nil" not in failure
print("PASS source-only session preservation guardrails")
