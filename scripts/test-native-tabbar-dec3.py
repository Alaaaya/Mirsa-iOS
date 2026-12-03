"""Source regression checks. Full SwiftUI type-check/build runs in device CI."""
from pathlib import Path
root = Path(__file__).resolve().parents[1]
app = root / "ios-app"
content = (app / "ContentView.swift").read_text()
apps = (app / "Apps/AppsView.swift").read_text()
config = (app / "Apps/MirsaTabBarSettings.swift").read_text()
classic = (app / "Apps/ClassicEncryptedAppsTab.swift").read_text()
gallery = (app / "Apps/EncryptedAppsTab.swift").read_text()

assert "TabView(selection: nativeSelection)" in content
assert "ForEach(vm.tabBarConfig.barTabs())" in content
assert "Tab(item.title, systemImage: item.icon, value: item.tab)" in content
assert "role: .search" not in content
assert "Tab(value: AppTab.mirsaAI" not in content
assert 'accessibilityIdentifier("mirsa-ai-floating-action")' in content
assert ".fullScreenCover(item: $auxiliaryPage)" in content
assert ".accessibilityLabel(ForgeChatText.title)" in content
assert ".tint(MirsaPalette.accent)" in content
assert ".environment(\\.layoutDirection, .leftToRight)" in content
assert "LiquidTabChrome" not in content
assert "MirsaDockOverlay" not in content
assert "ExpandableGlassDock(" not in content
assert ".toolbar(.hidden, for: .tabBar)" not in content
assert "loadedTabs" not in content and "chatComposerFocused" not in content
assert "case .personalHub:" in content and "PersonalAppsHub()" in content
assert "case .pairing, .walletCards, .passcodeThemes, .wallpapers:" in content

standard = apps.split("// One header and segment control", 1)[1].split("if let busy", 1)[0]
assert standard.count("topSection") == 1
assert standard.count("DownloadsList(store: store)") == 1
assert "appSegment(.container)" in standard and "appSegment(.real)" in standard
assert "if segment ==" not in standard
assert ".mirsaAppear" not in standard
assert "private func grid(for kind: AppsSegment)" in apps
assert "ForEach(apps)" in apps
assert ".allowsHitTesting(active)" in apps and ".accessibilityHidden(!active)" in apps
assert "withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) { segment" not in apps
assert "dockState.expansionHeight" not in apps

for store in (classic, gallery):
    assert ".safeAreaInset(edge: .top, spacing: 0)" in store
    assert ".safeAreaInset(edge: .bottom" not in store
    assert ".pickerStyle(.segmented)" in store
    assert "bottomSafeArea" not in store
    assert "mirsaDockClearance" not in store
assert "ClassicStoreFoldedRow(" not in classic
assert "foldForClassicStore" not in classic
assert "StoreGalleryCapsuleBar(" not in gallery
assert "ClassicAppStoreSectionBar(" not in classic.split("struct ClassicStoreFoldedRow", 1)[0]
assert 'accessibilityIdentifier("settings-certificate-hub")' in apps
assert ".filter { !hidden.contains($0.tab.rawValue) }" in config
assert "var seen = Set<AppTab>()" in config
assert "icons[item.tab.rawValue]" in config and "func resolvedLaunchTab()" in config
assert "LiquidTabItem.mainTabs.filter { $0.tab != .mirsaAI && $0.tab != .personalHub }" in config
print("PASS four native tabs, floating AI action, configurable identity, retained app segments, accessible isolation and store safe areas")
