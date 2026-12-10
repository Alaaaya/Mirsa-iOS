#!/usr/bin/env python3
"""Source integration checks for first-render cache versus validated authorization."""
from pathlib import Path
import re
root = Path(__file__).resolve().parents[1]
store = (root / 'ios-app/Apps/AppsStore.swift').read_text()
view = (root / 'ios-app/Apps/SetupView.swift').read_text()
service = (root / 'ios-app/Apps/SideloadService.swift').read_text()
errors = (root / 'ios-app/Apps/InstallErrorText.swift').read_text()
init = store.split('    private init() {', 1)[1].split('    private func load()', 1)[0]
assert init.index('restoreSavedDeveloperIdentity()') < init.index('SideloadService.configure()')
restore = store.split('    private func restoreSavedDeveloperIdentity()', 1)[1].split('    private func ownsAccountRequest', 1)[0]
assert 'Keychain.readLogin(noninteractive: true)' in restore
assert 'account =' not in restore and 'Task' not in restore and 'UserDefaults' not in restore
assert 'status: accountStatus' in view
status = view.split('private var accountStatus: String', 1)[1].split('var body:', 1)[0]
assert 'store.savedDeveloperEmail' in status and 'session not yet verified' in status
assert 'private var accountOK: Bool { store.account != nil }' in view
assert 'private var ready: Bool { networkOK && pairingOK && accountOK }' in view
assert 'if store.account == nil && store.hasSavedLogin { await store.refreshAccount() }' in view
login = service.split('    static func login(email:', 1)[1].split('    /// PairingController', 1)[0]
assert 'InstallErrorText.appleSignInUnavailable(reason' in login
assert 'throw RenewalOperation.nativeError(reason)' in login
assert 'Keychain.wipe' not in login
assert 'if InstallErrorText.isAppleSignInUnavailableMessage(message) { return message }' in store
# Exercise the exact production pattern, not a separately maintained matcher.
pattern = re.search(r'raw.range\(of: #"(.*?)"#', errors).group(1)
raw = 'Received error response from grandslam: HTTP status server error (503 Service Unavailable) for url (https://gsa.apple.com/grandslam/GsService2)'
assert re.search(pattern, raw)
for a, b in [('503 Service Unavailable', '500 Internal Server Error'),
             ('gsa.apple.com', 'gsa.apple.com.attacker.test'),
             ('gsa.apple.com', 'anisette.example.com'),
             ('GsService2', 'GsService2/lookup')]:
    assert not re.search(pattern, raw.replace(a, b))
assert 'خوادم Apple واقفة هلأ، جرّب بعد شوي' in errors
print('PASS first-render noninteractive Keychain identity, pending validation display, unchanged auth gate, background validation, strict GrandSlam 503 boundary, no wipe, exact friendly text')
