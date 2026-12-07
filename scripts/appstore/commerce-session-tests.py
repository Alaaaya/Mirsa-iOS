#!/usr/bin/env python3
"""Offline source invariants for explicit-free atomic acquisition and native dispatch."""
from pathlib import Path
import hashlib
r = Path(__file__).resolve().parents[2]
client = (r/'ios-app/AppStore/StoreClient.swift').read_text()
a = client.split('    func acquireFreeAppAndDownload(', 1)[1].split('    /// Returns a local encrypted IPA', 1)[0]
assert a.count('try await beginQueued()') == 1 and a.count('requiredAccount()') == 1
assert 'fresh.id == app.id, fresh.bundleID == app.bundleID' in a
assert a.index('requireFree(fresh.price)') < a.index('recoveredManifest(account: &owner')
assert 'allowLicenseAcquisition: true' in a
recovery = client.split('    private func recoveredManifest(', 1)[1].split('    private func renewSignIn(', 1)[0]
assert recovery.index('engine.manifest(account: &account') < recovery.index('engine.acquire(account: &account')
assert 'try MirsaStorePolicy.requireFree(app.price)' in recovery
assert 'purchased = true' in recovery and 'propagation < delays.count' in recovery
assert 'version: version' in a and 'validate(output: output, app: app, version: version)' in a
assert 'vault.remove' not in a and 'try check(run)' in a
ui=(r/'ios-app/Apps/AppStoreAccountView.swift').read_text()
get=ui.split('    private func acquire(_ app:',1)[1].split('    private func loadVersions',1)[0]
assert 'guard app.price == 0' in get
# Selected version: explicit choice first, then saved pin (effectiveVersion), never dropped.
assert 'let version = effectiveVersion(app)' in get and 'try await getOperation(app, version: version)' in get
assert 'chosen[app.bundleID] ?? (app.platform == .iPhone ? StoreLibraryModel.shared.pin(' in ui
assert get.count('client.acquireFreeAppAndDownload(app, externalVersionID: version, expectedAccountID: selectedID)') == 1
# Same owner/session: the selected account is captured and the engine refuses a switch.
assert 'let selectedID = try await client.selectedAccountID()' in get
assert 'onDownloaded(url)' in get and 'operationGeneration' in get and 'Task.checkCancellation()' in get
reauth=ui.split('if diagnostic.requiresReauthentication {',1)[1].split('let explanation',1)[0]
# The client retains the rejected session records; the view shows the sign-in
# card with a five-language "sign in again" message. View never touches the vault itself.
for text in ['Sign in again', 'سجّل دخول من جديد', 'Melde dich erneut an', 'دووبارە بچۆ ژوورەوە', 'Dîsa têkeve']:
    assert text in reauth, text
assert 'account = nil; needsCode = false' in reauth
assert 'vault.remove' not in reauth and 'signOut()' not in reauth
safe = client.split('    private func safe(', 1)[1]
# A licence-stage password prompt preserves the session; expiry marks a rejected token.
assert safe.index('if Self.purchaseNeedsPassword(diagnostic) { return MirsaStorePurchaseAuthorization() }') < safe.index('if diagnostic.requiresReauthentication {')
assert 'do { try markAuthenticationRequired() } catch { return MirsaStoreError.serviceUnavailable }' in safe
assert 'removeSession()' not in safe
logout = client.split('    private func removeSession()', 1)[1].split('\n    }\n', 1)[0]
assert 'vault.remove("account")' in logout and 'vault.remove("machine")' not in logout
assert 'try removeSession()' in client.split('    func signOut()', 1)[1].split('\n    }\n', 1)[0]
up=r/'vendor/ApplePackage/Sources/CStoreAMD/Upstream'
for line in (up/'PROVENANCE.txt').read_text().splitlines():
    if '  ' in line and len(line.split('  ')[0])==64:
        sha,path=line.split('  ',1)
        assert hashlib.sha256((up/path).read_bytes()).hexdigest()==sha, path
fetch=(r/'vendor/ApplePackage/Sources/ApplePackage/Commands/StoreDownloadEndpoint+Fetch.swift').read_text()
assert 'StoreDownloadEndpoint.entitlement.fetchProduct' in fetch
fallback = fetch.split('    static func fetchProductWithFallback(',1)[1].split('    static func validateRecoveryResponse(',1)[0]
assert 'let response = try await StoreDownloadEndpoint.entitlement.fetchProduct(' in fallback
assert 'guard requiresRedownload(response) else { return response }' in fallback
assert 'catch' not in fallback
redownload = fetch.split('    static func requiresRedownload(',1)[1].split('    /// Runs the product request',1)[0]
assert 'guard failure.isEmpty' in redownload and 'else { return false }' in redownload
print('PASS explicit free atomic Get+download, same owner/session, selected version, four-language recoverable reauth, pinned unmodified MIT headers')
