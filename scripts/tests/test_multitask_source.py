#!/usr/bin/env python3
"""Linux-safe source gates for Mirsa Multitask (containers). Not a UIKit build.

Checks what the portable XCTest (scripts/test-multitask.py) cannot: the feature imports
no networking or analytics, never names or writes container data paths, is gated by an
off-by-default Settings toggle, is wired into Mirsa's own container loader in the right
order, follows the Hark themes, and ships Arabic and English text for every string.
"""
import pathlib
import re
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
APPS = ROOT / "ios-app/Apps"
SWIFT = ["MirsaMultitaskCore.swift", "MirsaMultitaskRuntime.swift", "MirsaMultitaskOverlay.swift", "MirsaMultitaskSettings.swift"]
OBJC = ["MirsaMultitaskRelaunch.m"]


def read(rel):
    return (ROOT / rel).read_text()


def feature(name):
    return (APPS / name).read_text()


def code_only(text):
    """Strip // comments so prose in design notes does not trip the gates."""
    return "\n".join(line.split("//", 1)[0] for line in text.splitlines())


class MultitaskSourceTests(unittest.TestCase):
    def test_files_live_in_the_app_target_not_a_dylib(self):
        project = read("project.yml")
        self.assertIn("      - path: ios-app\n", project)
        for name in SWIFT + OBJC:
            self.assertTrue((APPS / name).is_file(), name)
            self.assertNotIn("- Apps/" + name, project)
            self.assertNotIn("dlopen", code_only(feature(name)))
        self.assertTrue((ROOT / "tests/MirsaMultitaskTests.swift").is_file())

    def test_written_from_scratch_marker(self):
        for name in SWIFT + OBJC:
            self.assertIn("from scratch", feature(name), name)

    def test_no_networking_or_analytics(self):
        banned = [r"\bURLSession\b", r"\bURLRequest\b", r"^\s*import\s+Network\b", r"\bNWConnection\b",
                  r"\bNWPathMonitor\b", r"\bCFNetwork\b", r"\bCFStream", r"https?://", r"\bsocket\s*\(",
                  r"\bWKWebView\b", r"\bForgeClient\b", r"\bMirsaTelemetry", r"[Aa]nalytics", r"\bURLCache\b",
                  r"UIApplication\.shared\.open\(", r"openURL", r"#import\s+<Network", r"#import\s+<CFNetwork"]
        for name in SWIFT + OBJC:
            text = code_only(feature(name))
            for pattern in banned:
                self.assertIsNone(re.search(pattern, text, re.M), f"{name}: {pattern}")
        for name in SWIFT:
            imports = set(re.findall(r"^import\s+(\w+)", feature(name), re.M))
            self.assertTrue(imports <= {"Foundation", "UIKit", "SwiftUI"}, f"{name}: {imports}")
        objc_imports = set(re.findall(r"^#(?:import|include)\s+<([^>]+)>", feature("MirsaMultitaskRelaunch.m"), re.M))
        self.assertTrue(objc_imports <= {"Foundation/Foundation.h", "objc/runtime.h", "objc/message.h", "signal.h", "unistd.h"}, objc_imports)

    def test_never_touches_container_data(self):
        banned = [r"\bcontainerData\b", r"\bdataDir\s*\(", r"Container/Data", r"\bcontainerApps\b", r"\bappDir\s*\(",
                  r"\bgetenv\s*\(", r"\bsetenv\s*\(", r"CFFIXED_USER_HOME", r"\bNSTemporaryDirectory\b",
                  r"\bNSUserDefaults\b", r"aircard\.guest\.", r"Documents"]
        for name in SWIFT + OBJC:
            text = code_only(feature(name))
            for pattern in banned:
                self.assertIsNone(re.search(pattern, text), f"{name}: {pattern}")
        # Only the store writes or deletes files, and each sink is behind MTPathGuard.
        for name in ["MirsaMultitaskCore.swift", "MirsaMultitaskOverlay.swift", "MirsaMultitaskSettings.swift"]:
            text = code_only(feature(name))
            for sink in [r"removeItem", r"write\(to:", r"createDirectory", r"\bFileHandle", r"\bfopen", r"\bmoveItem", r"\bcopyItem"]:
                self.assertIsNone(re.search(sink, text), f"{name}: {sink}")
        runtime = code_only(feature("MirsaMultitaskRuntime.swift"))
        self.assertEqual(runtime.count("removeItem"), 1)
        self.assertEqual(runtime.count(".write(to:"), 1)
        for sink in ["try? FileManager.default.removeItem", "try data.write(to:"]:
            before = runtime[:runtime.index(sink)]
            self.assertIn("guard MTPathGuard.isAllowedWrite(url.path, hostHome: homePath)", before[-400:], sink)
        for sink in [r"\bmoveItem", r"\bcopyItem", r"\bFileHandle", r"\bfopen"]:
            self.assertIsNone(re.search(sink, runtime), sink)
        core = code_only(feature("MirsaMultitaskCore.swift"))
        self.assertIn('if comps.contains("Container") { return false }', core)
        self.assertIn('home + "/Library/Application Support/" + folder + "/"', core)
        self.assertIn('home + "/Library/Caches/" + folder + "/"', core)

    def test_defaults_written_only_by_mirsa_itself(self):
        runtime = code_only(feature("MirsaMultitaskRuntime.swift"))
        host = runtime[runtime.index("enum MirsaMultitaskHostBridge"):]
        guest = runtime[runtime.index("enum MirsaMultitaskGuest"):runtime.index("enum MirsaMultitaskHostBridge")]
        self.assertNotIn("UserDefaults.standard.set", guest)
        self.assertNotIn("UserDefaults.standard.set", code_only(feature("MirsaMultitaskOverlay.swift")))
        self.assertEqual(host.count("UserDefaults.standard.set("), 2)
        self.assertIn("UserDefaults.standard.set(journal.encoded, forKey: MirsaMultitaskKeys.handle)", host)
        self.assertIn("UserDefaults.standard.set(bubble.encoded, forKey: MirsaMultitaskKeys.bubblePosition)", host)
        # A handle drag inside a container goes to the journal in Mirsa's own folder.
        self.assertIn("store.update { $0.handleJournal = position }", feature("MirsaMultitaskOverlay.swift"))
        # A bubble drag is journaled the same way and merged into defaults by Mirsa.
        self.assertIn("store.update { $0.bubbleJournal = position }", feature("MirsaMultitaskOverlay.swift"))

    def test_toggle_defaults_off_and_gates_everything(self):
        core = feature("MirsaMultitaskCore.swift")
        self.assertIn('static let enabled = "mirsa.multitask.enabled"', core)
        self.assertIn("static let enabledDefault = false", core)
        settings = feature("MirsaMultitaskSettings.swift")
        self.assertIn("@AppStorage(MirsaMultitaskKeys.enabled) private var enabled = MirsaMultitaskKeys.enabledDefault", settings)
        runtime = feature("MirsaMultitaskRuntime.swift")
        prepare = runtime[runtime.index("static func prepare(bundlePath"):runtime.index("static func arm()")]
        self.assertIn("guard MTGate.enabled(from: defaults.object(forKey: MirsaMultitaskKeys.enabled)) else { return }", prepare)
        self.assertLess(prepare.index("context = nil"), prepare.index("guard MTGate.enabled"))
        arm = runtime[runtime.index("static func arm()"):runtime.index('@_cdecl("mirsa_multitask_guest_prepare")')]
        self.assertIn("guard let context, let store, MTGate.overlayAllowed(enabled: true, guestRunning: true) else { return }", arm)
        self.assertIn("guard isEnabled else { return }", runtime[runtime.index("static func hostBecameActive"):])
        overlay = feature("MirsaMultitaskOverlay.swift")
        self.assertIn("guard shared == nil, let context = MirsaMultitaskGuest.context", overlay)

    def test_settings_toggle_is_in_apps_settings(self):
        view = read("ios-app/Apps/AppsView.swift")
        sheet = view[view.index("struct AppsSettingsSheet"):]
        self.assertEqual(sheet.count("MirsaMultitaskSettingsSection()"), 1)
        self.assertLess(sheet.index("navigationSection\n"), sheet.index("MirsaMultitaskSettingsSection()"))

    def test_loader_integration_order(self):
        loader = read("ios-app/Apps/GuestLoader.m")
        self.assertIn("extern void mirsa_multitask_guest_prepare(const char *bundlePath);", loader)
        self.assertIn("extern void mirsa_multitask_guest_arm(void);", loader)
        run = loader[loader.index("static int MirsaLoadAndRunGuest"):loader.index("/// Direct one-tap in-process launch")]
        self.assertEqual(run.count("mirsa_multitask_guest_prepare("), 1)
        self.assertEqual(run.count("mirsa_multitask_guest_arm()"), 1)
        prepare = run.index("mirsa_multitask_guest_prepare(bundlePath.fileSystemRepresentation)")
        # Before HOME moves to the guest and before +[NSBundle mainBundle] is swapped.
        self.assertLess(prepare, run.index("if (dataPath.length) MirsaPrepareDataDir(dataPath);"))
        self.assertLess(prepare, run.index("method_setImplementation(m, (IMP)MirsaGuestMainBundle)"))
        arm = run.index("mirsa_multitask_guest_arm();")
        # Only after the guest loaded and has an entry point, right before it runs.
        self.assertGreater(arm, run.index("if (!h || off == 0)"))
        self.assertLess(arm, run.index("int rc = entry(1, gargv, *_NSGetEnviron(), apple);"))
        runtime = feature("MirsaMultitaskRuntime.swift")
        self.assertIn('@_cdecl("mirsa_multitask_guest_prepare")', runtime)
        self.assertIn('@_cdecl("mirsa_multitask_guest_arm")', runtime)
        # Switches go through AppsStore.launch with all its checks, never a hand-written launch record.
        self.assertIn("store.launch(app)", runtime)
        self.assertIn("$0.location == .container", runtime)
        # A deliberate switch clears the loader's crash marker before the process ends.
        self.assertIn("gClearCrashMarker = clearMarker;", loader)
        self.assertLess(run.index("gClearCrashMarker = clearMarker;"), arm)
        overlay = feature("MirsaMultitaskOverlay.swift")
        leave = overlay[overlay.index("private func leave()"):]
        self.assertLess(leave.index("MirsaGuestEndedDeliberately()"), leave.index("MirsaMultitaskRelaunchHost($0)"))

    def test_host_hooks(self):
        app = read("ios-app/MirsaApp.swift")
        self.assertEqual(app.count("MirsaMultitaskHostBridge.hostBecameActive()"), 2)
        self.assertEqual(app.count("reconcileActivities(foreground: true)"), 2)

    def test_full_screen_overlay_adds_no_chrome_and_never_takes_key(self):
        overlay = code_only(feature("MirsaMultitaskOverlay.swift"))
        for chrome in ["UINavigationBar", "UIToolbar", "UINavigationController(", "UITabBar(", "makeKeyAndVisible", "makeKey()"]:
            self.assertNotIn(chrome, overlay)
        self.assertIn("window.isHidden = false", overlay)
        self.assertIn("if hit === self || hit === rootViewController?.view { return nil }", overlay)

    def test_liquid_glass_handle_and_switcher(self):
        overlay = feature("MirsaMultitaskOverlay.swift")
        self.assertIn("if #available(iOS 26.0, *)", overlay)
        self.assertIn("UIGlassEffect(style: clear ? .clear : .regular)", overlay)
        self.assertIn("MTGlass.makeView(style: style, clear: true, interactive: true)", overlay)
        self.assertIn("UIAccessibility.isReduceTransparencyEnabled", overlay)
        self.assertIn("MTHandlePosition.snap(center:", overlay)
        # Cards: tap switches, swipe up closes; buttons for minimize, close all, back.
        self.assertIn("v.onTap = { [weak self] id in self?.onEvent?(.tapCard(id)) }", overlay)
        self.assertIn("v.onClose = { [weak self] id in self?.onEvent?(.swipeUpCard(id)) }", overlay)
        self.assertIn("for event in MTLayout.buttonOrder", overlay)
        self.assertIn("preferredStyle: .alert", overlay)
        self.assertIn("override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .bottom }", overlay)
        self.assertIn("MTBottomSwipeClassifier.classify(sample, rtl: language.isRTL, holdEnabled: holdEnabled)", overlay)

    def test_spatial_coverflow_styles_and_open_methods(self):
        core = feature("MirsaMultitaskCore.swift")
        overlay = feature("MirsaMultitaskOverlay.swift")
        settings = feature("MirsaMultitaskSettings.swift")
        # Switcher styles: classic stays the default, two opt-in glass decks.
        self.assertIn("enum MTSwitcherStyle: String, CaseIterable, Equatable {", core)
        self.assertIn("static let `default`: MTSwitcherStyle = .classic", core)
        for style in ["classic", "spatialGlass", "coverFlow"]:
            self.assertIn("    case " + style, core)
        self.assertIn('static let switcherStyle = "mirsa.multitask.switcherStyle"', core)
        self.assertIn("@AppStorage(MirsaMultitaskKeys.switcherStyle) private var switcherStyle = MTSwitcherStyle.default.rawValue", settings)
        self.assertIn("MTSwitcherStyle.spatialGlass.rawValue", settings)
        self.assertIn("MTSwitcherStyle.coverFlow.rawValue", settings)
        # Multi-select open methods, handle default on.
        self.assertIn("struct MTOpenMethods: OptionSet, Equatable {", core)
        self.assertIn("static let defaultSet: MTOpenMethods = [.glassHandle]", core)
        for token in ["static let glassHandle", "static let floatingBubble", "static let topStatusPill", "static let bottomHold"]:
            self.assertIn(token, core)
        self.assertIn('static let openMethods = "mirsa.multitask.openMethods"', core)
        self.assertIn("@AppStorage(MirsaMultitaskKeys.openMethods) private var openMethodsRaw = MTOpenMethods.defaultSet.encoded", settings)
        self.assertIn("ForEach(MTOpenMethods.ordered, id: \\.rawValue)", settings)
        self.assertIn("MTOpenMethods.updated(openMethods, option: option, on: on)", settings)
        # Triggers: handle, floating bubble (drag + snap + journal), top pill, swipe-and-hold.
        self.assertIn("handle.isHidden = !context.openMethods.contains(.glassHandle)", overlay)
        self.assertIn("bubble.isHidden = !context.openMethods.contains(.floatingBubble)", overlay)
        self.assertIn("topPill.isHidden = !context.openMethods.contains(.topStatusPill)", overlay)
        self.assertIn("final class MTFloatingBubbleView: UIView", overlay)
        self.assertIn("final class MTTopPillView: UIView", overlay)
        self.assertIn("MTBubbleLayout.snap(center: center.mt, in: view.bounds.size.mt, safe: view.safeAreaInsets.mt)", overlay)
        self.assertIn("MTBottomSwipeClassifier.heldLongEnough(translation: t.mt, velocity: velocity.mt, elapsed: elapsed, bounds: v.bounds.size.mt)", overlay)
        self.assertIn("context.openMethods.contains(.bottomHold)", overlay)
        self.assertIn("UIImpactFeedbackGenerator(style: .light)", overlay)
        # Glass decks: Spatial capsule labels + Cover Flow reflection both live in the switcher.
        self.assertIn("case spatialCapsule", overlay)
        self.assertIn("case coverFlow", overlay)
        self.assertIn("MTLayout.deckDockOrder", overlay)
        self.assertIn("reflectionView.transform = CGAffineTransform(scaleX: 1, y: -1)", overlay)
        # Card drags only claim vertical drags: horizontal swipes scroll on top of cards.
        self.assertIn("if let pan = gestureRecognizer as? UIPanGestureRecognizer, pan === panGesture {", overlay)
        self.assertIn("return abs(v.y) > abs(v.x) * 1.2", overlay)
        self.assertIn("panGesture.delegate = self", overlay)
        # Graceful guest flush inside leave(): ordered lifecycle posts, settle, idempotent.
        self.assertIn("guard !isLeaving else { return }", overlay)
        self.assertIn("var plan = MTGuestFlushPlan()", overlay)
        self.assertIn("UIApplication.willResignActiveNotification", overlay)
        self.assertIn("UIScene.willDeactivateNotification", overlay)
        self.assertIn("UIApplication.didEnterBackgroundNotification", overlay)
        self.assertIn("UIScene.didEnterBackgroundNotification", overlay)
        self.assertIn("UIApplication.willTerminateNotification", overlay)
        self.assertIn("UserDefaults.standard.synchronize()", overlay)
        self.assertIn("DispatchQueue.main.asyncAfter(deadline: .now() + MTGuestFlushPlan.settleDelay)", overlay)

    def test_every_theme_has_tokens(self):
        style = read("ios-app/Apps/MirsaStyle.swift")
        cases = re.search(r"enum MirsaTheme: String[^{]*\{\s*case ([^\n]+)", style).group(1)
        themes = [c.strip() for c in cases.split(",")]
        core = feature("MirsaMultitaskCore.swift")
        known = re.search(r"static let knownThemes = \[([^\]]+)\]", core).group(1)
        self.assertEqual(sorted(themes), sorted(re.findall(r'"(\w+)"', known)))
        for theme in themes:
            if theme != "liquid":
                self.assertIn(f'case "{theme}":', core)
        self.assertIn('static let theme = "mirsa.theme"', core)
        self.assertIn("MirsaTheme.key", style)
        self.assertIn('static let key = "mirsa.theme"', style)

    def test_localization_ar_en_for_every_key(self):
        core = feature("MirsaMultitaskCore.swift")
        keys_block = core[core.index("enum MTStringKey"):core.index("enum MTStrings")]
        keys = []
        for line in re.findall(r"case ([^\n]+)", keys_block):
            keys += [k.strip() for k in line.split(",")]
        table = core[core.index("private static let table"):core.index("/// The text for `key`")]
        for key in keys:
            m = re.search(r"\." + key + r": \[(.*?)\],\n", table, re.S)
            self.assertIsNotNone(m, key)
            entry = m.group(1)
            for lang in ["en", "ar", "de", "ckb", "kmr"]:
                hit = re.search(r"\." + lang + r': "((?:[^"\\]|\\.)+)"', entry)
                self.assertIsNotNone(hit, f"{key} {lang}")
                self.assertTrue(hit.group(1).strip(), f"{key} {lang}")
            ar = re.search(r'\.ar: "((?:[^"\\]|\\.)+)"', entry).group(1)
            self.assertTrue(re.search(r"[\u0600-\u06FF]", ar), f"{key} ar is not Arabic")
        self.assertEqual(language_cases(core), {"ar", "en", "de", "ckb", "kmr"})
        lang = read("ios-app/Apps/AppLanguage.swift")
        self.assertIn('static let key = "mirsa.appLanguage"', lang)
        self.assertIn('static let language = "mirsa.appLanguage"', core)

    def test_rtl_support(self):
        overlay = feature("MirsaMultitaskOverlay.swift")
        core = feature("MirsaMultitaskCore.swift")
        self.assertIn("var isRTL: Bool { self == .ar || self == .ckb }", core)
        self.assertIn("language.isRTL ? .forceRightToLeft : .forceLeftToRight", overlay)
        self.assertIn("MTLayout.initialScrollFraction(rtl: language.isRTL)", overlay)
        self.assertIn(".environment(\\.layoutDirection, direction)", feature("MirsaMultitaskSettings.swift"))
        self.assertGreaterEqual(overlay.count("semanticContentAttribute = direction"), 4)


def language_cases(core):
    block = core[core.index("enum MTLanguage"):core.index("enum MTStringKey")]
    return set(x.strip() for x in re.search(r"case ([^\n]+)", block).group(1).split(","))


if __name__ == "__main__":
    unittest.main()
