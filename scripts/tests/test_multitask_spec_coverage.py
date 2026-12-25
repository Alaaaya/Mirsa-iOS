#!/usr/bin/env python3
"""Owner spec traceability for Mirsa Multitask.

Every point of the owner's spec (10 points, the three constraints and the three fast-switch points) must keep at
least one model XCTest (tests/MirsaMultitaskTests.swift) or source gate
(scripts/tests/test_multitask_source.py) that names it here. A test renamed or deleted
fails this gate, so "tests for each point" cannot silently erode. Also checks the
edge-pan gating fix: our edge pans never begin while the switcher is open.
"""
import pathlib
import re
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
XCTEST = (ROOT / "tests/MirsaMultitaskTests.swift").read_text()
GATES = (ROOT / "scripts/tests/test_multitask_source.py").read_text()
OVERLAY = (ROOT / "ios-app/Apps/MirsaMultitaskOverlay.swift").read_text()

SPEC = {
    "1 built into Mirsa (not a dylib) + Settings on/off toggle": {
        "xctest": ["testToggleDefaultsOffAndGatesOverlay"],
        "gates": ["test_files_live_in_the_app_target_not_a_dylib", "test_toggle_defaults_off_and_gates_everything",
                  "test_settings_toggle_is_in_apps_settings", "test_loader_integration_order"],
    },
    "2 container full screen, no dock or title bar": {
        "xctest": [],
        "gates": ["test_full_screen_overlay_adds_no_chrome_and_never_takes_key"],
    },
    "3 transparent Liquid Glass handle, any side, remembered": {
        "xctest": ["testHandleSnapsToNearestEdge", "testHandleFractionIsClampedAndKeepsPositionAlongEdge",
                   "testHandleCenterStaysInsideSafeArea", "testHandleEncodingRoundTripAndResolverPrecedence",
                   "testHandleJournalPersistsInState", "testHandleDroppedOnEverySideIsRememberedAcrossRelaunch"],
        "gates": ["test_liquid_glass_handle_and_switcher"],
    },
    "4 tap handle -> switcher with live snapshot cards": {
        "xctest": ["testOpenAndDismiss", "testCardsPutRunningAppFirst"],
        "gates": ["test_liquid_glass_handle_and_switcher"],
    },
    "5 tap card switches, swipe up closes": {
        "xctest": ["testTapCardSwitchesOrDismissesForCurrent", "testSwipeUpClosesCardAndKeepsRestoreRecord",
                   "testSwitchCarriesSuspendedAppSceneToItsNextLaunch"],
        "gates": ["test_liquid_glass_handle_and_switcher"],
    },
    "6 minimize all, close all (confirm), back to Mirsa": {
        "xctest": ["testCloseAllNeedsConfirmation", "testCloseAllConfirmationNeverFiresWithoutTapOrWhenEmpty",
                   "testMinimizeAllAndBackToMirsa"],
        "gates": ["test_liquid_glass_handle_and_switcher"],
    },
    "7 bottom-edge swipe opens switcher": {
        "xctest": ["testBottomSwipeUpOpensSwitcher", "testShortOrInteriorGesturesDoNothing"],
        "gates": [],
    },
    "8 left/right edge swipe toggles last two apps": {
        "xctest": ["testEdgeSwipesQuickSwitchWithRTLMirroring", "testLastTwoAppsToggle",
                   "testQuickSwitchFromMachine", "testRecentsCapAndSceneSurvivesReactivation"],
        "gates": [],
    },
    "9 restore a container closed by mistake": {
        "xctest": ["testRestoreShelfOfferExpiryCapAndTake", "testRestoreEventNeedsRecord",
                   "testSceneInfoIsBoundedAndPlainJSON", "testPendingLaunchFreshness",
                   "testStateRoundTripAndCorruptionFallsBackToEmpty",
                   "testAccidentalCloseOfRunningAppIsOfferedThenRestored"],
        "gates": [],
    },
    "10 Hark themes, Arabic + English, RTL": {
        "xctest": ["testEveryHarkThemeHasTokens", "testLocalizationKeysPresentInArabicAndEnglish", "testRTLMirroring"],
        "gates": ["test_every_theme_has_tokens", "test_localization_ar_en_for_every_key", "test_rtl_support"],
    },
    "constraint: no networking": {"xctest": [], "gates": ["test_no_networking_or_analytics"]},
    "constraint: no data collection": {"xctest": [], "gates": ["test_no_networking_or_analytics"]},
    "constraint: never touch container data": {
        "xctest": ["testPathGuardOnlyAllowsMirsaOwnFolders"],
        "gates": ["test_never_touches_container_data", "test_defaults_written_only_by_mirsa_itself"],
    },
    "fast switch: single-use, short-lived marker only for a switch/restore; every launch check kept": {
        "xctest": ["testFastSwitchMarkerGatingOnlyForAFreshSwitchToThePendingApp", "testFastSwitchMarkerExpiresQuickly",
                   "testFastSwitchMarkerIsSingleUse", "testFastSwitchStateRoundTripAndOldFilesStillDecode",
                   "testStartupWorkNeverDefersLaunchChecks"],
        "gates": ["test_fast_switch_marker_written_only_for_switch_and_restore", "test_fast_switch_keeps_every_launch_check"],
    },
    "fast switch: prewarm the next app (read-only) and cache only an unchanged bundle": {
        "xctest": ["testWarmCacheIsInvalidatedByAnyBundleChange", "testFingerprintComesOnlyFromACleanPrewarm",
                   "testPrewarmTargetIsASiblingBundleOnly"],
        "gates": ["test_fast_switch_prewarm_is_read_only_and_never_runs_app_code"],
    },
    "fast switch: last frame until the first frame, Mirsa home with a message on failure, local timing": {
        "xctest": ["testLaunchCoverOnlyForTheSameAppAndExpires", "testCoverShowsSnapshotOrPlaceholderAndFallsBackHome",
                   "testSwitchTimingIsNumbersOnly", "testFastSwitchStringsInEveryLanguage"],
        "gates": ["test_fast_switch_cover_and_fallback_home", "test_fast_switch_timing_is_local_only"],
    },
}


class MultitaskSpecCoverage(unittest.TestCase):
    def test_every_spec_point_has_tests_that_exist(self):
        xctests = set(re.findall(r"^    func (test\w+)\(", XCTEST, re.MULTILINE))
        gates = set(re.findall(r"^    def (test_\w+)\(", GATES, re.MULTILINE))
        self.assertEqual(len(SPEC), 16)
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

    def test_edge_pans_never_begin_while_switcher_is_open(self):
        body = OVERLAY[OVERLAY.index("func gestureRecognizerShouldBegin"):OVERLAY.index("@objc private func edgePan")]
        self.assertIn("guard gestureRecognizer is MTEdgePanRecognizer else { return true }", body)
        self.assertIn("guard switcher == nil, let v = gestureRecognizer.view else { return false }", body)


if __name__ == "__main__":
    unittest.main()
