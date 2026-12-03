"""Source lifetime/layout regression guards, not device timing measurements."""
from pathlib import Path
import hashlib

root = Path(__file__).resolve().parents[1]
def read(name):
    return (root / name).read_text()

apps = read("ios-app/Apps/AppsView.swift")
body = apps[apps.index("    var body: some View {", apps.index("struct AppsTab")):apps.index("    private func segButton")]
assert "appsPage(.container)" in body and "appsPage(.real)" in body
assert "if segment == .downloads {" not in body
assert ".animation(nil, value: segment)" in body
assert "private func grid(for page: AppsSegment)" in apps
assert ".mirsaAppear(delay: 0.1)" not in body
page = apps[apps.index("    private func appsPage"):apps.index("    private func menu")]
assert ".opacity(segment == page ? 1 : 0)" in page
assert ".allowsHitTesting(segment == page)" in page
assert ".accessibilityHidden(segment != page)" in page
assert ".id(" not in page and ".onAppear" not in page

host = read("ios-app/ContentView.swift")
retained = host[host.index("    private func sixTab"):host.index("    // MARK: - Tab bar")]
assert "loadedTabs.contains(tab) || vm.selectedTab == tab" in retained
assert ".frame(width: on ? nil : 0" not in retained
assert ".opacity(on ? 1 : 0)" in retained
assert ".allowsHitTesting(on)" in retained
assert ".accessibilityHidden(!on)" in retained
assert ".animation(nil, value: vm.selectedTab)" in host
assert "MirsaDockOverlay(selection:" in host

for name in ("EncryptedAppsTab", "ClassicEncryptedAppsTab"):
    text = read(f"ios-app/Apps/{name}.swift")
    start = text.index("    private func page<")
    page = text[start:text.index("\n    ///", start)]
    assert "content()" in page and ".opacity(" in page
    assert ".animation(nil, value:" in page
    assert ".allowsHitTesting(" in page and ".accessibilityHidden(" in page
    assert "if " not in page and ".id(" not in page and ".onAppear" not in page
    assert ".storePageTransition(" not in page

gallery = read("ios-app/Apps/EncryptedAppsTab.swift")
switch = gallery[gallery.index(".onChange(of: section)"):gallery.index(".onChange(of: appliedLibraryQuery)")]
assert "storeAccount.refresh" not in switch
# The bar implementation must remain byte-identical to the approved base.
bar = "ios-app/Apps/MirsaStyle.swift"
assert hashlib.sha256((root / bar).read_bytes()).hexdigest() == "574541179f070e86c24efcf5ced2fbc988cad875ab404b3c51303f7bc0ae6bda"
print("PASS retained app segments, stable full-size tab roots, instant store pages, unchanged custom dock")
