#!/usr/bin/env python3
"""Keep private UI probes bound to the actual production entry point and copy."""
import pathlib
import re
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent


def source(path, revision=None):
    text = (ROOT / path).read_text()
    if revision == "old-entry" and path.endswith("SignedAppsFolder24UITests.swift"):
        text = text.replace("projects-signed-apps-card", "projects-signed-folder")
    if revision == "old-notice" and path.endswith("RuntimeTranslate25UITests.swift"):
        text = text.replace("الترجمة عم تنزل على دفعات. ارجع بعد كم دقيقة وبتلاقي التطبيق معرّب، والباقي بيكمل لحالو.",
                            "في كم كلمة لسا مو معرّبة. سكّر التطبيق وارجع بعدين، بتتعرّب لحالها")
    return text


def assert_contract(revision=None):
    hub = source("ios-app/Apps/PersonalAppsHub.swift", revision)
    banner = source("runtime-translation/Banner.h", revision)
    folder_test = source("uitests/SignedAppsFolder24UITests.swift", revision)
    notice_test = source("uitests/RuntimeTranslate25UITests.swift", revision)
    identifiers = set(re.findall(r'\.accessibilityIdentifier\("([^"]+)"\)', hub))
    entry_points = re.findall(r'app\.buttons\["(projects-[^"]+)"\]', folder_test)
    assert entry_points and all(key in identifiers for key in entry_points), entry_points
    text = re.search(r'BannerText=@"([^"]+)"', banner).group(1)
    expected = re.search(r'let message = "([^"]+)"', notice_test).group(1)
    assert text == expected, (text, expected)
    assert "certificates.frame.midX, folder.frame.midX" in folder_test
    assert "certificates.frame.midY, folder.frame.midY" in folder_test
    # Keep the genuine native modal persistence, duration and non-interruption gates.
    for token in ['premature.isInverted = true', 'disappearing.isInverted = true',
                  'timeout: 6.2', 'XCTAssertFalse(show.isHittable)',
                  'afterRelaunch.isInverted = true', 'XCTAssertEqual(app.alerts.count, 1)']:
        assert token in notice_test, token
    for token in ['signed-file-share', 'signed-file-icon-real', 'signed-file-icon-generic',
                  'signed-folder-delete-selected', 'signed-folder-delete-all',
                  'ActivityListView']:
        assert token in folder_test, token


class UIContract(unittest.TestCase):
    def test_exact_current_production_contract(self):
        assert_contract()

    def test_old_native_failure_is_detected(self):
        for case in ("old-entry", "old-notice"):
            with self.subTest(case=case), self.assertRaises(AssertionError):
                assert_contract(case)


if __name__ == "__main__":
    unittest.main()
