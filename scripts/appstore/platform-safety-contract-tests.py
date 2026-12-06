"""Source regression gates, not device or Swift compiler validation."""
from pathlib import Path
r = Path(__file__).resolve().parents[2]
read = lambda f: (r / f).read_text()
install = read('ios-app/Apps/EncryptedApps.swift')
detached = install.split('let platformNotice = Self.platformInstallNotice', 1)[1].split('try SideloadService.installStoreIPA', 1)[0]
assert 'throw SideloadError.message(platformNotice)' in detached
assert 'error =' not in detached and '; return' not in detached
assert install.index('let platformNotice = Self.platformInstallNotice') < install.index('throw SideloadError.message(platformNotice)')
for name in ('EncryptedAppsTab', 'ClassicEncryptedAppsTab'):
    s = read(f'ios-app/Apps/{name}.swift')
    assert '.disabled(installing || !entry.canInstallOnPhone)' not in s
    assert '.disabled(store.installingID == entry.id || !entry.canInstallOnPhone)' not in s
    assert '.disabled(store.busy != nil || !entry.canInstallOnPhone)' in s
    # Delete must stay usable for a non-phone package. Inspect each delete action
    # through its next disabled modifier or the next button.
    import re
    for match in re.finditer(r'Button[^\n]*(?:pendingDelete = entry|onDelete)', s):
        tail = s[match.end():]
        segment = re.split(r'\n\s*Button|\n\s*\.contextMenu', tail, maxsplit=1)[0]
        disabled = re.search(r'\.disabled\(([^\n]+)', segment)
        if disabled:
            assert 'canInstallOnPhone' not in disabled.group(1)
engine = read('ios-app/AppStore/StoreEngine.swift')
assert 'results.filter { platform != .mac || $0.isValidatedMacApp }.map' in engine
assert 'guard platform != .mac || app.isValidatedMacApp else { throw' in engine
assert 'guard app.storeEntityType != .mac else { throw MirsaStoreError.macDownloadUnsupported }' in engine
software = read('vendor/ApplePackage/Sources/ApplePackage/Models/Software.swift')
assert 'public var kind: String?' in software and 'public var supportedDevices: [String]?' in software
assert 'kind == "mac-software" || supportedDevices?.contains("Mac") == true' in software
assert 'case storeEntityType, kind, supportedDevices' in software
client = read('ios-app/AppStore/StoreClient.swift')
for name in ('acquireFreeApp(', 'acquireFreeAppAndDownload(', 'downloadOwnedApp('):
    part = client.split('func ' + name, 1)[1].split('let run = try await beginQueued()', 1)[0]
    assert 'guard app.platform != .mac else { throw MirsaStoreError.macDownloadUnsupported }' in part
for name in ('AppStoreAccountView', 'ClassicAppStoreAccountView'):
    s = read(f'ios-app/Apps/{name}.swift')
    assert '-> Bool { app.platform != .mac &&' in s
    assert '|| app.platform == .mac || (showGet ?' in s
    assert 'case .macDownloadUnsupported: return e.localizedDescription' in s
    assert 'if searchPlatform == .mac {' in s
    assert 'Text(MirsaStoreError.macDownloadUnsupported.localizedDescription)' in s
print('PASS detached rejection throws, non-phone delete/share remain usable, validated Mac catalogue only, Mac browse-only at UI and actor boundaries')
