"""Source regression checks, not a device performance measurement."""
from pathlib import Path
r = Path(__file__).resolve().parents[1]
for name in ("AppStoreAccountView", "ClassicAppStoreAccountView"):
    s = (r / f"ios-app/Apps/{name}.swift").read_text()
    assert "if let cached = chartCache[key]" in s
    assert "chartCache[key] = apps" in s
    assert "chartDetailCache[key] = match" in s
    assert "availableInStore([app], country: accountCountry)" in s
    assert "chartDetailCache = [:]" in s
    assert "ForEach(results)" in s
for name in ("EncryptedAppsTab", "ClassicEncryptedAppsTab"):
    s = (r / f"ios-app/Apps/{name}.swift").read_text()
    assert ".onChange(of: section) { _, _ in Task { await storeAccount.refresh() } }" not in s
    assert "await storeAccount.refresh()" in s
for name in ("StoreGallery", "StoreLibraryViews"):
    s = (r / f"ios-app/Apps/{name}.swift").read_text()
    assert "StoreCatalog.display(appID: app.id, country: country)" in s
    assert "LazyHStack" in s
s = (r / "ios-app/AppStore/StoreLibraryPolicy.swift").read_text()
assert "private actor StoreCatalogDisplayCache" in s
assert "if let running = inflight[key]" in s
assert "timeIntervalSince(hit.date) < 300" in s and "entries.count >= 100" in s
assert "wait + 3.2" in s
assert "return try await StoreCatalogTransport.shared.fetch" not in s  # original fresh fetch is retained verbatim
assert "try await StoreCatalogTransport.shared.fetch" in s
s = (r / "ios-app/Apps/AppStoreSection.swift").read_text()
assert "if changed { account = value }" in s
assert "self.historyDate == nil" in s
print("PASS chart/back caches, fresh commerce boundary, actor-isolated bounded display cache, lazy screenshots, session guards")
