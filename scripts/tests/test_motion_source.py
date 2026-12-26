#!/usr/bin/env python3
"""Linux-safe source gates for Mirsa Motion (Settings › Motion). Not a UIKit build.

Checks what the portable XCTest (scripts/test-motion.py) cannot: the feature imports
no networking or analytics, lives in the app target (not a dylib), is persisted in
Settings with Apple Soft + all add-on effects off by default, ships every style and
effect, wires the motion modifiers into Mirsa's real shared components and screens,
respects Reduce Motion / background / Low Power for the CoreMotion and ambient loops,
follows the Hark themes and has Arabic, English, German, Sorani and Kurmanji text for
every string.
"""
import pathlib
import re
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
APPS = ROOT / "ios-app/Apps"
SWIFT = ["MirsaMotionCore.swift", "MirsaMotion.swift", "MirsaMotionSettings.swift"]


def read(rel):
    return (ROOT / rel).read_text()


def feature(name):
    return (APPS / name).read_text()


def code_only(text):
    """Strip // comments so prose in design notes does not trip the gates."""
    return "\n".join(line.split("//", 1)[0] for line in text.splitlines())


class MotionSourceTests(unittest.TestCase):
    def test_files_live_in_the_app_target_not_a_dylib(self):
        project = read("project.yml")
        self.assertIn("      - path: ios-app\n", project)
        for name in SWIFT:
            self.assertTrue((APPS / name).is_file(), name)
            self.assertNotIn("- Apps/" + name, project)
            self.assertNotIn("dlopen", code_only(feature(name)))
        self.assertTrue((ROOT / "tests/MirsaMotionTests.swift").is_file())
        self.assertTrue((ROOT / "scripts/test-motion.py").is_file())
        self.assertTrue((ROOT / "scripts/tests/test_motion_spec_coverage.py").is_file())

    def test_written_from_scratch_marker(self):
        for name in SWIFT:
            self.assertIn("from scratch", feature(name), name)

    def test_no_networking_or_analytics(self):
        banned = [r"\bURLSession\b", r"\bURLRequest\b", r"^\s*import\s+Network\b", r"\bNWConnection\b",
                  r"\bCFNetwork\b", r"https?://", r"\bsocket\s*\(", r"\bWKWebView\b", r"\bForgeClient\b",
                  r"[Aa]nalytics", r"\bURLCache\b", r"\bopenURL\b", r"\bUIApplication\.shared\b"]
        for name in SWIFT:
            text = code_only(feature(name))
            for pattern in banned:
                self.assertIsNone(re.search(pattern, text, re.M), f"{name}: {pattern}")
        core_imports = set(re.findall(r"^import\s+(\w+)", feature("MirsaMotionCore.swift"), re.M))
        self.assertEqual(core_imports, {"Foundation"})
        ui_imports = set(re.findall(r"^import\s+(\w+)", feature("MirsaMotion.swift"), re.M))
        self.assertTrue(ui_imports <= {"Foundation", "UIKit", "SwiftUI", "CoreMotion"}, ui_imports)
        self.assertIn("CoreMotion", ui_imports)
        settings_imports = set(re.findall(r"^import\s+(\w+)", feature("MirsaMotionSettings.swift"), re.M))
        self.assertTrue(settings_imports <= {"Foundation", "SwiftUI"}, settings_imports)

    def test_style_and_effects_model(self):
        core = feature("MirsaMotionCore.swift")
        self.assertIn("enum MirsaMotionStyle: String, CaseIterable, Identifiable, Equatable, Codable {", core)
        self.assertIn("static let `default`: MirsaMotionStyle = .appleSoft", core)
        for style in ["appleSoft", "dynamic", "snappy", "liquidGlass", "physics", "deckPhysics", "off"]:
            self.assertIn("    case " + style + "\n", core)
        self.assertIn('static let style = "mirsa.motion.style"', core)
        self.assertIn('static let effects = "mirsa.motion.effects"', core)
        self.assertIn("struct MirsaMotionEffects: OptionSet, Equatable {", core)
        self.assertIn("static let defaultSet: MirsaMotionEffects = []", core)
        for token in ["static let heroTransitions", "static let gyroParallax", "static let livingTouch",
                      "static let pressReveal", "static let ambientHarbor"]:
            self.assertIn(token, core)
        self.assertIn("struct MirsaMotionStore {", core)
        self.assertIn("struct MirsaMotionConfig: Equatable, Codable {", core)

    def test_reduce_motion_override(self):
        core = feature("MirsaMotionCore.swift")
        self.assertIn("static let reducedDuration = 0.15", core)
        self.assertIn("if reduceMotion { return .ease(duration: reducedDuration) }", core)
        self.assertIn("if style.isOff { return .instant }", core)
        self.assertIn("static func effective(_ effects: MirsaMotionEffects, reduceMotion: Bool) -> MirsaMotionEffects {", core)
        self.assertIn("static let loopEffects: MirsaMotionEffects = [.gyroParallax, .ambientHarbor]", core)
        self.assertIn("static let transitionEffects: MirsaMotionEffects = [.heroTransitions]", core)
        ui = feature("MirsaMotion.swift")
        self.assertIn("reduceMotion ? MirsaMotionStyle.off.preset : style.preset", core)
        self.assertGreaterEqual(ui.count("@Environment(\\.accessibilityReduceMotion)"), 5)
        settings = feature("MirsaMotionSettings.swift")
        self.assertIn("@Environment(\\.accessibilityReduceMotion)", settings)
        self.assertIn("if reduceMotion || style.isOff {", settings)
        design = feature("MirsaDesign.swift")
        self.assertIn("let preset = MirsaMotionPlan.preset(style: style, reduceMotion: reduceMotion)", design)
        self.assertIn("if reduceMotion || preset.isInstant {", design)

    def test_defaults_keep_existing_behaviour(self):
        core = feature("MirsaMotionCore.swift")
        apple = core[core.index("case .appleSoft:\n            return MirsaMotionPreset("):core.index("case .dynamic:")]
        self.assertIn("response: 0.42", apple)
        self.assertIn("damping: 0.86", apple)
        self.assertIn("pressScale: 0.97", apple)
        self.assertIn("stagger: 0.015", apple)
        settings = feature("MirsaMotionSettings.swift")
        self.assertIn("@AppStorage(MirsaMotionKeys.style) private var styleRaw = MirsaMotionStyle.default.rawValue", settings)
        self.assertIn("@AppStorage(MirsaMotionKeys.effects) private var effectsRaw = MirsaMotionEffects.defaultSet.encoded", settings)
        # Off is the only instant style; snappy has zero bounce.
        self.assertIn("case .off:\n            return MirsaMotionPreset(response: 0.001, damping: 1.0", core)
        self.assertIn("case .snappy:\n            return MirsaMotionPreset(response: 0.18, damping: 1.0", core)

    def test_settings_section_is_in_apps_settings_after_multitask(self):
        view = read("ios-app/Apps/AppsView.swift")
        sheet = view[view.index("struct AppsSettingsSheet"):]
        self.assertEqual(sheet.count("MirsaMotionSettingsSection()"), 1)
        self.assertLess(sheet.index("MirsaMultitaskSettingsSection()"), sheet.index("MirsaMotionSettingsSection()"))
        self.assertLess(sheet.index("MirsaMotionSettingsSection()"), sheet.index("iconSection"))
        settings = feature("MirsaMotionSettings.swift")
        self.assertIn("struct MirsaMotionSettingsSection: View {", settings)
        self.assertIn("ForEach(MirsaMotionStyle.allCases) { option in", settings)
        self.assertIn("ForEach(MirsaMotionEffects.ordered, id: \\.rawValue) { option in", settings)
        self.assertIn("MirsaMotionEffects.updated(effects, option: option, on: on).encoded", settings)
        self.assertIn("MirsaMotionPreviewCard()", settings)
        self.assertIn(".accessibilityIdentifier(\"motion-style-\" + option.rawValue)", settings)
        self.assertIn(".accessibilityIdentifier(\"motion-effect-\" + option.token)", settings)
        self.assertIn(".accessibilityIdentifier(\"motion-preview-replay\")", settings)

    def test_live_preview_card(self):
        settings = feature("MirsaMotionSettings.swift")
        self.assertIn("struct MirsaMotionPreviewCard: View {", settings)
        self.assertIn("@Namespace private var heroNS", settings)
        self.assertIn("MirsaAmbientHarbor(active: !done)", settings)
        self.assertIn("MirsaProgressCheck(progress: progress, diameter: 44)", settings)
        self.assertIn("mirsaDeckCard(cornerRadius: 20)", settings)
        self.assertIn("mirsaParallax(depth: 5)", settings)
        self.assertIn("mirsaPressReveal(cornerRadius: 20)", settings)
        self.assertIn("mirsaHero(id: \"motion-preview-hero\", in: heroNS, enabled: enabled)", settings)
        self.assertIn(".mirsaAppear(delay: Double(i) * preset.stagger)", settings)
        self.assertIn(".onChange(of: styleRaw) { _, _ in replay() }", settings)
        self.assertIn(".onChange(of: effectsRaw) { _, _ in replay() }", settings)
        self.assertIn(".buttonStyle(.mirsaPress)", settings)

    def test_modifiers_are_wired_into_real_components_and_screens(self):
        ui = feature("MirsaMotion.swift")
        design = feature("MirsaDesign.swift")
        apps = read("ios-app/Apps/AppsView.swift")
        style = read("ios-app/Apps/MirsaStyle.swift")
        progress = read("ios-app/Apps/MirsaLiquidProgress.swift")
        # Shared MirsaMotion roles resolve from the chosen style (tab pill, dock, press, appear).
        self.assertIn("static var press: Animation? { animation(for: .press) }", design)
        self.assertIn("static var select: Animation? { animation(for: .select) }", design)
        self.assertIn("static func resolved(_ animation: Animation?, reduceMotion: Bool) -> Animation?", design)
        self.assertIn("static func resolve(_ animation: Animation?, reduceMotion: Bool) -> Animation?", design)
        self.assertIn("MirsaMotionStore.currentStyle.preset.usesZoom", design)
        # App card buttons: press body gets style press scale + tilt, tap ripple, glass sheen.
        self.assertIn("let factor = CGFloat(MirsaMotionPlan.pressScaleFactor(style: style, reduceMotion: reduceMotion))", design)
        self.assertIn("MirsaTapRipple(active: pressed)", design)
        self.assertIn("MirsaSheen(active: pressed)", design)
        self.assertIn(".rotation3DEffect(.degrees(pressed && !reduceMotion ? preset.tiltDegrees : 0)", design)
        # App cards grid: staggered entrance on the real AppsView grid.
        self.assertIn("ForEach(Array(currentApps.enumerated()), id: \\.element.id) { index, app in", apps)
        self.assertIn(".mirsaMotionStagger(index: index)", apps)
        # Main screen header card: parallax + deck + press reveal on HeroCard.
        self.assertIn(".mirsaDeckCard(cornerRadius: 26)", apps)
        self.assertIn(".mirsaParallax(depth: 5)", apps)
        self.assertIn(".mirsaPressReveal(cornerRadius: 26)", apps)
        # Loading / install states: ambient harbor in the tile overlay and the busy overlay.
        self.assertIn("MirsaAmbientHarbor(active: (e.fraction ?? 0) < 1)", apps)
        self.assertIn("MirsaAmbientHarbor(active: true)", apps)
        # Tab / navigation transitions: selected tab icon hero + dynamic symbol bounce in the dock.
        self.assertIn("matchedGeometryEffect(id: \"dock-hero-icon\", in: selectionGlass)", style)
        self.assertIn(".modifier(MirsaDynamicSymbol(trigger: selected ? 1 : 0))", style)
        self.assertIn("let heroMotion = MirsaMotionEffects.has(MirsaMotionEffects.resolve(raw: motionEffectsRaw), .heroTransitions, reduceMotion: reduceMotion)", style)
        # Progress → checkmark in the shared liquid progress orb when Living touch is on.
        self.assertIn("private var livingTouchComplete: Bool", progress)
        self.assertIn("if let fraction, fraction >= 0.999, livingTouchComplete {", progress)
        self.assertIn("Image(systemName: \"checkmark\")", progress)

    def test_gyro_parallax_safe_fallback_and_stop(self):
        ui = feature("MirsaMotion.swift")
        self.assertIn("import CoreMotion", ui)
        self.assertIn("final class MirsaParallaxObserver: ObservableObject {", ui)
        self.assertIn("private let manager = CMMotionManager()", ui)
        self.assertIn("guard manager.isDeviceMotionAvailable else { offset = .zero; return }", ui)
        self.assertIn("manager.startDeviceMotionUpdates(to: OperationQueue.main)", ui)
        self.assertIn("manager.stopDeviceMotionUpdates()", ui)
        self.assertIn("deinit { manager.stopDeviceMotionUpdates() }", ui)
        self.assertIn("&& scenePhase == .active && tabActive", ui)
        self.assertIn(".onDisappear { observer.setActive(false) }", ui)
        self.assertIn(".onChange(of: on) { _, active in observer.setActive(active) }", ui)
        self.assertIn("MirsaMotionEffects.has(MirsaMotionEffects.resolve(raw: effectsRaw), .gyroParallax, reduceMotion: reduceMotion)", ui)
        self.assertIn("CGFloat(observer.offset.x) * depth", ui)

    def test_ambient_harbor_pauses_when_idle_or_background(self):
        ui = feature("MirsaMotion.swift")
        self.assertIn("struct MirsaAmbientHarbor: View {", ui)
        self.assertIn("var active: Bool = true", ui)
        self.assertIn("enabled && active && !reduceMotion && scenePhase == .active && tabActive && !lowPower && !MirsaUITestHarness.active", ui)
        self.assertIn("TimelineView(.animation(minimumInterval: lowPower ? 1.0 / 15 : 1.0 / 30, paused: !running))", ui)
        self.assertIn(".NSProcessInfoPowerStateDidChange", ui)
        self.assertIn("if enabled {", ui)

    def test_press_reveal_and_deck_and_hero_and_touch(self):
        ui = feature("MirsaMotion.swift")
        # Press & reveal: long press lifts the card with a soft backdrop blur.
        self.assertIn("struct MirsaPressRevealModifier: ViewModifier {", ui)
        self.assertIn("LongPressGesture(minimumDuration: 0.35, maximumDistance: 80)", ui)
        self.assertIn(".fill(.ultraThinMaterial)", ui)
        self.assertIn(".scaleEffect(lifted ? CGFloat(preset.liftScale) : 1)", ui)
        self.assertIn("MirsaMotionEffects.has(MirsaMotionEffects.resolve(raw: effectsRaw), .pressReveal, reduceMotion: reduceMotion)", ui)
        # Deck physics: layered cards + dynamic shadow.
        self.assertIn("struct MirsaDeckCardModifier: ViewModifier {", ui)
        self.assertIn("let layered = style == .deckPhysics && !reduceMotion", ui)
        self.assertIn("ForEach(0..<max(0, preset.deckLayers - 1), id: \\.self)", ui)
        # Hero: connected matched geometry helper.
        self.assertIn("struct MirsaHeroMatchModifier: ViewModifier {", ui)
        self.assertIn("content.matchedGeometryEffect(id: id, in: namespace)", ui)
        # Living touch: ripple, sheen and the progress → checkmark morph.
        self.assertIn("struct MirsaTapRipple: View {", ui)
        self.assertIn("struct MirsaSheen: View {", ui)
        self.assertIn("struct MirsaProgressCheck: View {", ui)
        self.assertIn("let done = MirsaMotionProgress.isComplete(progress)", ui)
        self.assertIn("withAnimation(MirsaMotion.animation(for: .select, reduceMotion: reduceMotion)) { checked = true }", ui)

    def test_every_style_and_effect_has_preset_keys_and_symbol(self):
        core = feature("MirsaMotionCore.swift")
        preset_block = core[core.index("var preset: MirsaMotionPreset {"):core.index("var symbol: String {")]
        for style in ["appleSoft", "dynamic", "snappy", "liquidGlass", "physics", "deckPhysics", "off"]:
            self.assertIn("case ." + style + ":\n            return MirsaMotionPreset(", preset_block)
        for trait in ["sheen: true, symbolBounce: false", "symbolBounce: true", "tiltDegrees: 4", "deckLayers: 3",
                      "usesZoom: false, isInstant: false", "usesZoom: false, isInstant: true", "blur: 6"]:
            self.assertIn(trait, preset_block)

    def test_theme_tokens_and_no_hardcoded_screen_backdrops(self):
        for name in ["MirsaMotion.swift", "MirsaMotionSettings.swift"]:
            text = code_only(feature(name))
            self.assertIn("MirsaPalette.", text, name)
            # Theme colours come from MirsaPalette; no raw RGB literals and no theme switch.
            self.assertNotIn("Color(red:", text, name)
            self.assertNotIn("switch MirsaTheme", text, name)
            self.assertNotIn("MirsaTheme.from", text, name)
            self.assertNotIn("preferredColorScheme", text, name)

    def test_rtl_support(self):
        core = feature("MirsaMotionCore.swift")
        settings = feature("MirsaMotionSettings.swift")
        self.assertIn("var isRTL: Bool { self == .ar || self == .ckb }", core)
        self.assertIn("@ObservedObject private var languageStore = AppLanguageStore.shared", settings)
        self.assertIn("language.isRTL ? .rightToLeft : .leftToRight", settings)
        self.assertGreaterEqual(settings.count(".environment(\\.layoutDirection,"), 2)
        self.assertIn("mirsaHero(id: \"motion-preview-hero\", in: heroNS, enabled: enabled)", settings)

    def test_localization_five_languages_for_every_key(self):
        core = feature("MirsaMotionCore.swift")
        keys_block = core[core.index("enum MirsaMotionStringKey: String, CaseIterable {"):core.index("enum MirsaMotionStrings")]
        keys = []
        for line in re.findall(r"case ([^\n]+)", keys_block):
            keys += [k.strip() for k in line.split(",") if k.strip()]
        self.assertGreater(len(keys), 25)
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
        language_cases = set(x.strip() for x in re.search(
            r"enum MirsaMotionLanguage: String, CaseIterable \{\s*case ([^\n]+)",
            core).group(1).split(","))
        self.assertEqual(language_cases, {"ar", "en", "de", "ckb", "kmr"})

    def test_ci_runs_motion_tests_via_the_multitask_compile_check(self):
        # The branch-only Multitask compile check is the repo's simulator test gate for
        # feature branches (the workflow file itself is not editable without the App's
        # workflows permission), so its runner also compiles and runs the Motion model
        # XCTest inventory.
        runner = read("scripts/test-multitask.py")
        self.assertIn("MOTION_MODEL = ROOT / \"ios-app/Apps/MirsaMotionCore.swift\"", runner)
        self.assertIn("MOTION_TESTS = ROOT / \"tests/MirsaMotionTests.swift\"", runner)
        self.assertIn("def test_inventory():", runner)
        self.assertIn("def model_sources():", runner)
        workflow = read(".github/workflows/multitask-compile.yml")
        self.assertIn("python3 scripts/test-multitask.py", workflow)
        self.assertIn("python3 ios-app/localization-coverage-test.py", workflow)
        self.assertIn("python3 scripts/tests/test_theme_exhaustive69.py", workflow)


if __name__ == "__main__":
    unittest.main()
