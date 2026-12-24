"""Static/contract guards for Mirsa upgrades (no Swift compiler on Linux; macOS CI compiles Swift)."""
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[1]
APPS = ROOT / "ios-app/Apps"

preflight = (APPS / "MirsaPreflightCompat.swift").read_text()
presets = (APPS / "MirsaAppPresets.swift").read_text()
diag = (APPS / "MirsaOfflineDiagnostics.swift").read_text()
renewal = (APPS / "MirsaRenewalHealth.swift").read_text()
style = (APPS / "MirsaStyle.swift").read_text()
dock = (APPS / "ExpandableGlassDock.swift").read_text()

for name, src in [
    ("MirsaPreflightCompat.swift", preflight),
    ("MirsaAppPresets.swift", presets),
    ("MirsaOfflineDiagnostics.swift", diag),
    ("MirsaRenewalHealth.swift", renewal),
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
    ("MirsaRenewalHealth.swift", renewal),
]:
    calls = list(iter_tr5_calls(src))
    assert calls, f"No tr5 calls found in {name}"
    for c in calls:
        for kw in ["de:", "ckb:", "kmr:"]:
            assert kw in c, f"Incomplete 5-language tr5() in {name}: {c[:60]}"

print("PASS Mirsa upgrades static guards: preflight, secret-free presets/rollbacks, offline diagnostics, badge isolation, 5-language tr5")
