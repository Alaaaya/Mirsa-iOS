"""Source contracts only. Swift runtime cases live in StoreClientTests.swift."""
from pathlib import Path
r = Path(__file__).resolve().parents[2]
read = lambda f: (r / f).read_text()
for name in ('AppStoreAccountView', 'ClassicAppStoreAccountView'):
    s = read(f'ios-app/Apps/{name}.swift')
    assert '@State private var searchPlatform: EntityType = .iPhone' in s
    assert 'ForEach(EntityType.allCases)' in s and 'store-platform-picker' in s
    assert 'searchPlatform == platform ? "checkmark" : platform.storeIcon' in s
    assert 'platform == searchPlatform' in s and 'generation == operationGeneration' in s
    assert 'submittedTerm == term' in s and 'country == effectiveCountry' in s
    assert 'platform: platform' in s and 'knownResults = [:]; removedResults = []' in s
    assert 'if let present = try? await client.availableInStore(candidates' in s
    assert 'removed = candidates.filter { !present.contains($0.id) }' in s
    assert 'store-removed-badge' in s and '.foregroundStyle(Color.red)' in s
    for word in ('مُزال', 'Removed', 'Entfernt', 'لابراو', 'Rakirin'):
        assert word in s
    assert 'app.platform.rawValue + "|" + effectiveCountry + "|" + key' in s
engine = read('ios-app/AppStore/StoreEngine.swift')
assert 'entityType: platform' in engine
assert 'reply.resultCount == reply.results.count' in engine
assert 'ids.isSubset(of: requested)' in engine
assert '.prefix(200)' in engine and '.prefix(20)' in engine
assert 'numericID ? String($0.id) == q' in engine
client = read('ios-app/AppStore/StoreOnDeviceClient.swift')
# Swift imports are file-scoped. Every platform API user must import its native type.
for path in ('ios-app/AppStore/StoreOnDeviceClient.swift', 'ios-app/AppStore/StoreClient.swift', 'ios-app/AppStore/StoreEngine.swift'):
    assert '@preconcurrency import ApplePackage' in read(path), path
part = client.split('func availableInStore(', 1)[1].split('func purchaseHistory()', 1)[0]
assert 'statusCode == 200' in part and 'StoreCatalogPresence.decode' in part
install = read('ios-app/Apps/EncryptedApps.swift')
assert install.count('guard entry.canInstallOnPhone') == 2
assert install.count('EncryptedIPAInspector.inspect(') >= 4
assert 'supportedPlatforms.contains("iPhoneOS")' in install
assert 'supportedPlatforms: info["CFBundleSupportedPlatforms"] as? [String]' in install
assert '"software,tvSoftware"' in read('vendor/ApplePackage/Sources/ApplePackage/Models/EntityType.swift')
print('PASS platform menus, native search context, bounded known matches, successful lookup-only absence, stale guards, platform cache separation and shared install guards')
