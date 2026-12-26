#!/usr/bin/env python3
"""Owner spec traceability for Mirsa Motion (Settings › Motion).

Every point of the owner's brief (the seven primary motion styles, the five add-on
effects, Reduce Motion, real wiring + Settings preview, five-language localization,
RTL/themes and tests) must keep at least one model XCTest
(tests/MirsaMotionTests.swift) or source gate (scripts/tests/test_motion_source.py)
that names it here. A test renamed or deleted fails this gate, so "tests for each
point" cannot silently erode.
"""
import pathlib
import re
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
XCTEST = (ROOT / "tests/MirsaMotionTests.swift").read_text()
GATES = (ROOT / "scripts/tests/test_motion_source.py").read_text()

SPEC = {
    "1 primary motion style: 7 options, Apple Soft default, persisted via UserDefaults": {
        "xctest": ["testStyleDefaultsToAppleSoftAndResolvesStoredValues", "testStorePersistsStyleAndEffectsInUserDefaults",
                   "testPresetsStayInRangeAndDistinguishStyles"],
        "gates": ["test_style_and_effects_model", "test_defaults_keep_existing_behaviour",
                  "test_every_style_and_effect_has_preset_keys_and_symbol",
                  "test_settings_section_is_in_apps_settings_after_multitask"],
    },
    "2 add-on effects: 5 multi-select toggles, all off by default, persisted": {
        "xctest": ["testEffectsDefaultOffAndMultiSelectEncodeDecode", "testStorePersistsStyleAndEffectsInUserDefaults",
                   "testConfigCodableRoundTripAndUnknownFallback"],
        "gates": ["test_style_and_effects_model", "test_settings_section_is_in_apps_settings_after_multitask"],
    },
    "3 heroTransitions: connected matched geometry on key app/tab transitions": {
        "xctest": ["testEffectsDefaultOffAndMultiSelectEncodeDecode"],
        "gates": ["test_press_reveal_and_deck_and_hero_and_touch", "test_live_preview_card",
                  "test_modifiers_are_wired_into_real_components_and_screens"],
    },
    "4 gyroParallax: CoreMotion observer with safe fallback, stops in background / Reduce Motion": {
        "xctest": ["testParallaxNormalisationClampsAndFallsBackToZero", "testReduceMotionCollapsesCurveEffectsAndPresets"],
        "gates": ["test_gyro_parallax_safe_fallback_and_stop"],
    },
    "5 livingTouch: tap ripple/glow + progress-to-checkmark morph": {
        "xctest": ["testProgressToCheckThresholdsAndRingTrim"],
        "gates": ["test_press_reveal_and_deck_and_hero_and_touch",
                  "test_modifiers_are_wired_into_real_components_and_screens"],
    },
    "6 pressReveal: long-press lift + soft backdrop blur": {
        "xctest": ["testPresetsStayInRangeAndDistinguishStyles"],
        "gates": ["test_press_reveal_and_deck_and_hero_and_touch", "test_live_preview_card"],
    },
    "7 ambientHarbor: animated loading/install glow, auto-paused when idle or Reduce Motion": {
        "xctest": ["testReduceMotionCollapsesCurveEffectsAndPresets"],
        "gates": ["test_ambient_harbor_pauses_when_idle_or_background", "test_modifiers_are_wired_into_real_components_and_screens"],
    },
    "8 Reduce Motion respected everywhere (short fade, loops pause, no gyro/ambient)": {
        "xctest": ["testReduceMotionCollapsesCurveEffectsAndPresets"],
        "gates": ["test_reduce_motion_override", "test_gyro_parallax_safe_fallback_and_stop",
                  "test_ambient_harbor_pauses_when_idle_or_background"],
    },
    "9 wired into real shared components and main screens + live preview card in Settings": {
        "xctest": ["testCurveMappingForEveryStyleAndRole"],
        "gates": ["test_live_preview_card", "test_modifiers_are_wired_into_real_components_and_screens",
                  "test_files_live_in_the_app_target_not_a_dylib"],
    },
    "10 localization: complete keys in ar, en, de, ckb, kmr": {
        "xctest": ["testLocalizationAllFiveLanguagesForEveryKey"],
        "gates": ["test_localization_five_languages_for_every_key"],
    },
    "11 RTL (Arabic/Sorani) and Mirsa themes: no hardcoded invisible colours": {
        "xctest": ["testLocalizationAllFiveLanguagesForEveryKey"],
        "gates": ["test_rtl_support", "test_theme_tokens_and_no_hardcoded_screen_backdrops"],
    },
    "12 tests & gates: persistence, encoding/decoding, Reduce Motion override, curve/duration mapping": {
        "xctest": ["testStorePersistsStyleAndEffectsInUserDefaults", "testConfigCodableRoundTripAndUnknownFallback",
                   "testCurveMappingForEveryStyleAndRole", "testReduceMotionCollapsesCurveEffectsAndPresets"],
        "gates": ["test_ci_runs_motion_tests_via_the_multitask_compile_check", "test_no_networking_or_analytics",
                  "test_written_from_scratch_marker"],
    },
}


class MotionSpecCoverage(unittest.TestCase):
    def test_every_spec_point_has_tests_that_exist(self):
        xctests = set(re.findall(r"^    func (test\w+)\(", XCTEST, re.MULTILINE))
        gates = set(re.findall(r"^    def (test_\w+)\(", GATES, re.MULTILINE))
        self.assertEqual(len(SPEC), 12)
        for point, tests in SPEC.items():
            self.assertTrue(tests["xctest"] or tests["gates"], point)
            for name in tests["xctest"]:
                self.assertIn(name, xctests, f"{point}: XCTest {name} missing")
            for name in tests["gates"]:
                self.assertIn(name, gates, f"{point}: source gate {name} missing")

    def test_every_xctest_is_traced_to_a_point(self):
        xctests = set(re.findall(r"^    func (test\w+)\(", XCTEST, re.MULTILINE))
        traced = {n for t in SPEC.values() for n in t["xctest"]}
        self.assertEqual(xctests - traced, set(), "untraced XCTest: add it to SPEC")

    def test_every_gate_is_traced_to_a_point(self):
        gates = set(re.findall(r"^    def (test_\w+)\(", GATES, re.MULTILINE))
        traced = {n for t in SPEC.values() for n in t["gates"]}
        self.assertEqual(gates - traced, set(), "untraced source gate: add it to SPEC")


if __name__ == "__main__":
    unittest.main()
