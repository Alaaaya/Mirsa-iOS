#!/usr/bin/env python3
"""Linux source checks for the UI polish pass. Not a simulator screenshot."""
from __future__ import annotations

import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
fail: list[str] = []


def check(cond: bool, message: str) -> None:
    if not cond:
        fail.append(message)


design = (ROOT / "ios-app/Apps/MirsaDesign.swift").read_text()
check("enum MirsaBidi" in design, "MirsaBidi helper missing")
check("func mirsaLTRIdentifier" in design, "LTR identifier modifier missing")
check("struct MirsaStatusPlaceholder" in design, "shared empty/loading/error placeholder missing")
check("lineLimit(2)" in design and "MirsaPageHeader" in design, "page header should wrap titles")
check("Font.system(.largeTitle" in design, "page title should follow Dynamic Type")

tools = (ROOT / "ios-app/Apps/ToolsTab.swift").read_text()
check("MirsaPalette.onAccent" in tools, "Tools selected segment must use onAccent")
dock = (ROOT / "ios-app/ContentView.swift").read_text()
check("light: lightWindow" in dock, "dock overlay must follow the window light appearance")
ai = (ROOT / "ios-app/Apps/ExpandableGlassDock.swift").read_text()
check("light || MirsaTheme.current.isLight" in ai, "Mirsa AI circle must use dark ink on light themes")
check("dynamicTypeSize(...DynamicTypeSize.large)" in ai, "dock labels must cap Dynamic Type so they stay readable")

chip = (ROOT / "ios-app/Apps/StoreRedesign.swift").read_text()
check("selected ? MirsaPalette.onAccent" in chip, "store chip selected text must use onAccent")

card = (ROOT / "ios-app/Apps/ForgeCommunityCard.swift").read_text()
check("Color(red: 31/255, green: 34/255, blue: 44/255)" not in card, "community card still uses hardcoded dark fill")
check("MirsaBidi.isolateLTR(item.bundleID)" in card, "community bundle ID must be LTR-isolated")

detail = (ROOT / "ios-app/Apps/PersonalProjectDetailView.swift").read_text()
check("withPortableOwnership" in detail, "target scan must hop to MainActor for ownership leases")
check("defer { ownership.endMutation(rootLease) }" not in detail.split("startCancellable", 1)[-1].split("complete:", 1)[0],
      "detached target scan must not call MainActor endMutation directly")

palette = (ROOT / "ios-app/Apps/ProjectInstallLogView.swift").read_text()
check("MirsaPalette.sheet" in palette, "project palette must follow the active theme")
check("preferredColorScheme(MirsaPalette.scheme)" in palette, "install log must follow theme appearance")

hub = (ROOT / "ios-app/Apps/PersonalAppsHub.swift").read_text()
check("Color.white.opacity(0.75)" not in hub, "project chips still use white text")
check(".white.opacity(0.5)" not in hub, "selection circle still uses translucent white")
check("Signing certificates" in hub and "lineLimit(2)" in hub, "project card titles must wrap instead of truncating")
check("Nothing is installed automatically." in hub and "lineLimit(4)" in hub, "projects empty state must wrap the full footnote")

style = (ROOT / "ios-app/Apps/MirsaStyle.swift").read_text()
check("foregroundStyle(MirsaPalette.textPrimary)" in style, "mirsaScreen must keep Form text on the theme primary color")

certs = (ROOT / "ios-app/Apps/PersonalCertificateManagerView.swift").read_text()
check("foregroundStyle(.secondary)" not in certs, "certificate manager must not use system secondary text")
check("mirsaLTRIdentifier()" in certs, "certificate bundle IDs must stay LTR")

loopback = (ROOT / "ios-app/Apps/MirsaLoopbackSettings.swift").read_text()
check("Loopback.yaml" in loopback and "isolateTokens" in loopback, "Loopback filenames must stay LTR inside Arabic copy")

discovery = (ROOT / "ios-app/Discovery/DiscoveryView.swift").read_text()
check("prompt: Text(tr(\"App name\", \"اسم التطبيق\")).foregroundStyle(MirsaPalette.textSecondary)" in discovery,
      "discovery placeholder must use the theme secondary token")
check("canSearch ? MirsaPalette.tint : MirsaPalette.textSecondary" in discovery,
      "idle discovery Search must stay on the theme secondary token")

setup = (ROOT / "ios-app/Apps/SetupView.swift").read_text()
check("MirsaPalette.textSecondary" in setup and "setup.note" in setup, "setup footnote must use secondary text")
check("MirsaPalette.textTertiary" not in setup, "setup footnote must not use tertiary text")

visual = (ROOT / "uitests/MirsaUIPolishVisualUITests.swift").read_text()
check("testCaptureMainPagesArabicAndEnglish" in visual, "visual UI test missing Arabic/English capture")
check("porcelainGold" in visual and "warmCopper" in visual, "visual UI test must cover the five new themes")

compare = (ROOT / "scripts/ui-visual-check.py").read_text()
check("--before" in compare and "--after" in compare, "visual compare script must take before/after folders")

# Translation tables stay untouched by this pass.
# Missing translations are reported by the PR, not rewritten here.

if fail:
    print("FAIL")
    print("\n".join(fail))
    sys.exit(1)
print("PASS")
