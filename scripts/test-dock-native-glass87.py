"""Source guards only. Actual Swift compilation is verified by the private IPA CI."""
from pathlib import Path
r = Path(__file__).resolve().parents[1] / "ios-app/Apps"
dock = (r / "ExpandableGlassDock.swift").read_text()
tabs = (r / "MirsaStyle.swift").read_text()
assert "GlassEffectContainer(spacing: 0) { content }" in dock
assert ".modifier(MirsaDockGlassContainer())" in dock
assert "content.glassEffect(.regular.interactive(), in: shape)" in dock
assert "if #available(iOS 26.0, *), !solid" not in dock
assert ".glassEffectID(\"dock-selection\", in: selectionGlass)" in tabs
assert "@Namespace private var selectionGlass" in tabs
assert "setExpanded(!expanded)" in dock
assert "selection = item.tab" in tabs
assert "item.tab.rawValue" in dock and "item.tab.rawValue" in tabs
assert "lastHold" in dock and "onReselect?()" in tabs
print("PASS native container, interactive glass, stable selection identity and existing tap actions")
