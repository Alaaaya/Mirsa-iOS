"""Static/contract guards for Mirsa upgrades (no Swift compiler on Linux; macOS CI compiles Swift)."""
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]
APPS = ROOT / "ios-app/Apps"

preflight = (APPS / "MirsaPreflightCompat.swift").read_text()
presets = (APPS / "MirsaAppPresets.swift").read_text()
diag = (APPS / "MirsaOfflineDiagnostics.swift").read_text()
renewal = (APPS / "MirsaLocalDevVPNHealth.swift").read_text()
style = (APPS / "MirsaStyle.swift").read_text()
dock = (APPS / "ExpandableGlassDock.swift").read_text()

for name, src in [
    ("MirsaPreflightCompat.swift", preflight),
    ("MirsaAppPresets.swift", presets),
    ("MirsaOfflineDiagnostics.swift", diag),
    ("MirsaLocalDevVPNHealth.swift", renewal),
]:
    assert src.count("{") == src.count("}"), f"Unbalanced braces in {name}"
    assert src.count("(") == src.count(")"), f"Unbalanced parens in {name}"
    assert "URLSession" not in src and "http://" not in src and "https://" not in src, f"Unexpected network reference in {name}"
    assert "tr5(" in src, f"Missing 5-language tr5() in {name}"
    assert "mirsaCard()" in src, f"Missing native mirsaCard() styling in {name}"
    assert re.search(r"MirsaFont\.section(?!Title)\b", src) is None, f"Invalid MirsaFont.section token in {name}"
    assert "MirsaFont.sectionTitle" in src, f"Expected MirsaFont.sectionTitle in {name}"

# Preflight covers essential read-only checks.
for token in ["Info.plist", "CFBundleIdentifier", "MinimumOSVersion", "CFBundleExecutable", "detectMachO", "PlugIns", "Watch", "ar.lproj", "builtInAddonMap"]:
    assert token in preflight, f"Missing preflight check: {token}"

# Presets SafeFlags stored properties must NEVER persist secrets, icons, or custom entitlements.
safe_flags_block = presets.split("struct SafeFlags:", 1)[1].split("init() {}", 1)[0]
for forbidden in ["iconPNG", "customEntitlements", "additionalProfileIDs", "password", "token", "secret", "p12", "mobileprovision"]:
    assert forbidden not in safe_flags_block, f"Forbidden field in SafeFlags: {forbidden}"
assert "maxRollbackPerProject = 10" in presets
assert "isExcludedFromBackup = true" in presets
assert "completeFileProtection" in presets

# Offline diagnostics reuses privacy scrubber and excludes identifiers/network.
assert "MirsaDiagnosticPrivacy.lines(" in diag
assert "MirsaOwnerDiagnostics" in diag  # doc distinction only
for bad in ["owner.email", "passwordToken", "directoryServicesIdentifier", "Bundle.main.bundleIdentifier", "NSHomeDirectory"]:
    assert bad not in diag, f"Unsafe field in offline diagnostics: {bad}"

# Dock/tab bar preserves physical LTR order and isolates chat unread badge.
assert "struct MirsaAIChatUnreadBadge: View" in style
assert "MirsaAIChatUnreadBadge()" in style and "MirsaAIChatUnreadBadge()" in dock
assert '.environment(\\.layoutDirection, .leftToRight)' in dock or '.environment(\\.layoutDirection, .leftToRight)' in style

# Check 5-language coverage on every tr5(...) call in the 3 new modules.
def iter_tr5_calls(src: str):
    idx = 0
    while True:
        start = src.find("tr5(", idx)
        if start == -1:
            break
        depth = 0
        pos = start + 3
        while pos < len(src):
            ch = src[pos]
            if ch == "(":
                depth += 1
            elif ch == ")":
                depth -= 1
                if depth == 0:
                    yield src[start + 4:pos]
                    break
            pos += 1
        idx = pos + 1

# Renewal health uses LocalDevVPN (never WireGuard) and classifies expiry cleanly.
assert "LocalDevVPN" in renewal and "WireGuard" not in renewal
for status in ["healthy", "expiringSoon", "critical", "expired", "unknown"]:
    assert f"case {status}" in renewal

for name, src in [
    ("MirsaPreflightCompat.swift", preflight),
    ("MirsaAppPresets.swift", presets),
    ("MirsaOfflineDiagnostics.swift", diag),
    ("MirsaLocalDevVPNHealth.swift", renewal),
]:
    calls = list(iter_tr5_calls(src))
    assert calls, f"No tr5 calls found in {name}"
    for c in calls:
        for kw in ["de:", "ckb:", "kmr:"]:
            assert kw in c, f"Incomplete 5-language tr5() in {name}: {c[:60]}"

# Vibrant («ملوّن حيوي») theme integration & performance guards (zero live blur, light scheme, dock LTR).
skins = (APPS / "MirsaSkins.swift").read_text()
design = (APPS / "MirsaDesign.swift").read_text()
sources_theme = (APPS / "SourcesTheme.swift").read_text()
apps_view = (APPS / "AppsView.swift").read_text()
store_redesign = (APPS / "StoreRedesign.swift").read_text()
store_gallery = (APPS / "StoreGallery.swift").read_text()

assert "case liquid, classic, skyGlass, pearl, onyx, vibrant" in style
assert "var isSkin: Bool { self == .skyGlass || self == .pearl || self == .onyx || self == .vibrant || MirsaNewSkin.of(self) != nil }" in skins
assert "var isLight: Bool { self == .pearl || self == .vibrant || self == .porcelainGold || self == .arcticGlass || self == .sagePaper }" in skins
assert "struct MirsaVibrantSurface" in skins
assert "struct VibrantBackdrop" in skins
assert "case .vibrant: VibrantBackdrop" in skins
assert "case .vibrant:" in design and "MirsaVibrantSurface" in design
assert "case .vibrant:" in apps_view
assert "case .vibrant:" in dock and "MirsaSkinTokens.Vibrant" in dock
assert "case aurora, sunset, ocean, light, vibrant" in sources_theme
assert "return self == .light || self == .vibrant" in sources_theme
assert "case .vibrant:" in store_redesign and "case .vibrant:" in store_gallery
# Vibrant backdrop & surface must stay blur-free and rasterized.
vib_surface = skins.split("struct MirsaVibrantSurface", 1)[1].split("// MARK: - Backdrops", 1)[0]
vib_backdrop = skins.split("struct VibrantBackdrop", 1)[1].split("// MARK: - Theme picker", 1)[0]
for label, block in [("MirsaVibrantSurface", vib_surface), ("VibrantBackdrop", vib_backdrop)]:
    assert ".drawingGroup()" in block, f"Missing .drawingGroup() in {label}"
    for forbidden in [".blur(", "ultraThinMaterial", "glassEffect", "TimelineView", "repeatForever"]:
        assert forbidden not in block, f"Forbidden live effect {forbidden} in {label}"

# Mirsa Setup & Pairing contrast/overdraw guards across light (Pearl/Vibrant) and Onyx skins.
setup_view = (APPS / "SetupView.swift").read_text()
setup_pair = (APPS / "SetupPairingSheet.swift").read_text()
assert "onBackdrop" in design and "onBackdropSecondary" in design
assert "MirsaPalette.onBackdrop" in setup_view
assert "badgeForeground" in setup_view
assert "if showsClose { AuroraBackground() }" in setup_pair
assert ".mirsaDockClearance()" in setup_pair
assert ".tint(.white)" not in setup_pair
assert ".white.opacity(0.7)" not in setup_pair
assert "foregroundStyle(.orange)" not in setup_pair

# iPhone Home Screen: single Liquid Glass dock (no double bar), AI circle, Mirsa return button, auto-seeded dock, glass folders.
iphone_home = (APPS / "MirsaIPhoneHome.swift").read_text()
content_view = (ROOT / "ios-app/ContentView.swift").read_text()
assert "iPhoneHomeActive" in dock
assert "!(dockState.iPhoneHomeActive && selection == .apps)" in content_view
assert "struct MirsaHomeGlass" in iphone_home and "GlassEffectContainer" in iphone_home
assert "mirsaReturnButton" in iphone_home and "aiCircleButton" in iphone_home
assert "MirsaAIChatUnreadBadge()" in iphone_home
assert "iphone-home-return-mirsa" in iphone_home and "iphone-home-ai" in iphone_home
assert "if dockRaw.isEmpty" in iphone_home
assert "MirsaIPhoneHomeActive" not in iphone_home  # uses MirsaDockState.shared.iPhoneHomeActive
assert "MirsaDockState.shared.iPhoneHomeActive" in iphone_home

# Mirsa Live Recipes (.mirsa v1): secret-free, zero-network, size-capped, Time-Machine rollback on apply.
recipes = (APPS / "MirsaLiveRecipes.swift").read_text()
assert recipes.count("{") == recipes.count("}"), "Unbalanced braces in MirsaLiveRecipes.swift"
assert recipes.count("(") == recipes.count(")"), "Unbalanced parens in MirsaLiveRecipes.swift"
assert "URLSession" not in recipes and "http://" not in recipes and "https://" not in recipes
assert "maxImportBytes = 64 * 1024" in recipes
assert "recordRollback(projectID: projectID, label: label, draft: draft)" in recipes
assert "isExcludedFromBackup = true" in recipes and "completeFileProtection" in recipes
assert "MirsaFont.sectionTitle" in recipes and re.search(r"MirsaFont\.section(?!Title)\b", recipes) is None
for c in iter_tr5_calls(recipes):
    for kw in ["de:", "ckb:", "kmr:"]:
        assert kw in c, f"Incomplete 5-language tr5() in MirsaLiveRecipes.swift: {c[:60]}"
for kw in ["password", "token", "secret", "p12", "mobileprovision", "customentitlements", "iconpng"]:
    assert kw in recipes, f"Missing forbidden-key guard {kw}"
# Also guard against accidental double-optional or sync disk read in init.
assert "Self.load(" not in recipes

# Mirsa MCP Server foundation (3.2): disabled by default, Keychain token, constant-time compare, scoped tools, owner approval gate.
mcp = (APPS / "MirsaMCPBridge.swift").read_text()
assert mcp.count("{") == mcp.count("}"), "Unbalanced braces in MirsaMCPBridge.swift"
assert mcp.count("(") == mcp.count(")"), "Unbalanced parens in MirsaMCPBridge.swift"
assert "var enabled: Bool = false" in mcp
assert "MirsaMCPKeychain" in mcp and "kSecAttrAccessibleWhenUnlockedThisDeviceOnly" in mcp
assert "tokensMatch(" in mcp and "diff |= lhs[i] ^ rhs[i]" in mcp
assert "requiresOwnerConfirmation: true" in mcp
assert "pending_owner_approval" in mcp
assert "MirsaFont.sectionTitle" in mcp and re.search(r"MirsaFont\.section(?!Title)\b", mcp) is None
assert "http://" not in mcp and "https://" not in mcp
for c in iter_tr5_calls(mcp):
    for kw in ["de:", "ckb:", "kmr:"]:
        assert kw in c, f"Incomplete 5-language tr5() in MirsaMCPBridge.swift: {c[:60]}"
# Never store the Bearer token in UserDefaults.
assert 'UserDefaults.standard.set(token' not in mcp and 'UserDefaults.standard.set(next' not in mcp

# Local IPA X-Ray & duplicate space-saver (offline SHA-256 streaming, no cloud uploads, 5-language cards).
xray = (APPS / "MirsaIPAXRay.swift").read_text()
assert xray.count("{") == xray.count("}"), "Unbalanced braces in MirsaIPAXRay.swift"
assert xray.count("(") == xray.count(")"), "Unbalanced parens in MirsaIPAXRay.swift"
assert "URLSession" not in xray and "http://" not in xray and "https://" not in xray
assert "SHA256()" in xray and "chunkSize = 256 * 1024" in xray
assert "NSAllowsArbitraryLoads" in xray and "MirsaXRayDiff" in xray
assert "MirsaFont.sectionTitle" in xray and re.search(r"MirsaFont\.section(?!Title)\b", xray) is None
for c in iter_tr5_calls(xray):
    for kw in ["de:", "ckb:", "kmr:"]:
        assert kw in c, f"Incomplete 5-language tr5() in MirsaIPAXRay.swift: {c[:60]}"

print("PASS Mirsa upgrades static guards: preflight, secret-free presets/rollbacks, offline diagnostics, badge isolation, 5-language tr5, vibrant theme, setup polish, iPhone home, live recipes, MCP bridge, IPA X-Ray")
