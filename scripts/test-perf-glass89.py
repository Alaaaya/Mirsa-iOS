"""Source guards only (no Swift compiler here). Swift compilation is verified by the private IPA CI."""
from pathlib import Path
root = Path(__file__).resolve().parents[1]
app = root / "ios-app"
r = app / "Apps"
dock = (r / "ExpandableGlassDock.swift").read_text()
tabs = (r / "MirsaStyle.swift").read_text()
content = (app / "ContentView.swift").read_text()
plist = (app / "Info.plist").read_text()
shots = (r / "AppScreenshots.swift").read_text()
account = (r / "AppStoreAccountView.swift").read_text()
section = (r / "AppStoreSection.swift").read_text()
vm = (app / "AppViewModel.swift").read_text()

# One glass dock, real Liquid Glass, morphing selection.
assert '.matchedGeometryEffect(id: "dock-selection", in: selectionGlass)' in tabs
assert '.glassEffectID("dock-selection", in: selectionGlass)' in tabs
assert "Color.clear.modifier(MirsaDockGlass" not in tabs
assert 'glassID: "mirsa-dock-bar", glassNamespace: dockGlass' in dock
assert ".glassEffectID(glassID, in: glassNamespace)" in dock
assert "ultraThinMaterial" not in dock.split("} else {", 1)[0]
assert content.count("ExpandableGlassDock(") == 1
# Root does not observe dock state; the overlay does.
assert "struct MirsaDockOverlay: View" in content
head = content.split("struct ContentView: View {", 1)[1].split("var sourcesStore", 1)[0]
assert "MirsaDockState" not in head
# 120 Hz on ProMotion iPhones.
assert "<key>CADisableMinimumFrameDurationOnPhone</key>\n\t<true/>" in plist
# Off-main screenshot / store work.
assert "Task.detached(priority: .userInitiated, operation: { cache.image(for: url, maxPixel: maxPixel) })" in shots
assert "static let thumbnailDecodePixel = 800" in shots
assert "enum StorePurchaseLookup" in section and "JSONDecoder().decode(Reply.self, from: data)" not in section.split("enum StorePurchaseLookup", 1)[0]
assert "if !loaded { loaded = true }" in section
assert "@ObservedObject private var tints" not in account.split("struct StoreDetailBackdrop", 1)[0]
assert "private func enqueueLog(_ line: String)" in vm
print("PASS one glass dock with matched selection, root isolation, 120Hz, off-main store/screenshot work")
