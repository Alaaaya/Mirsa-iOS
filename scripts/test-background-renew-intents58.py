#!/usr/bin/env python3
"""Verify renew/update App Intents run in background without foreground launch or locked-device file barriers."""
import pathlib
import re
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]


def read(rel: str) -> str:
    return (ROOT / rel).read_text(encoding="utf-8")


def section(src: str, start: str, end: str) -> str:
    i = src.index(start)
    j = src.index(end, i)
    return src[i:j]


class BackgroundRenewIntents58Tests(unittest.TestCase):
    def test_renew_intents_do_not_request_foreground(self):
        src = read("ios-app/Apps/AppsIntents.swift")
        renew_sections = {
            "RefreshAppsIntent": section(src, "struct RefreshAppsIntent:", "struct MirsaAppShortcuts:"),
            "RefreshAppIntent": section(src, "struct RefreshAppIntent:", "struct RefreshAllAppsIntent:"),
            "RefreshAllAppsIntent": section(src, "struct RefreshAllAppsIntent:", "struct OpenAppInMirsaIntent:"),
        }
        for name, body in renew_sections.items():
            self.assertRegex(
                body,
                r"static\s+var\s+openAppWhenRun\s*(?::\s*Bool\s*)?=\s*false\b",
                f"{name} must set openAppWhenRun = false",
            )
            for forbidden in (
                "ForegroundContinuableIntent",
                "requestToContinueInForeground",
                "needsToContinueInForegroundError",
            ):
                self.assertNotIn(forbidden, body, f"{name} must not use {forbidden}")
            self.assertNotRegex(
                body,
                r"openAppWhenRun\s*(?::\s*Bool\s*)?=\s*true\b",
                f"{name} must not request foreground openAppWhenRun = true",
            )

        open_app = src[src.index("struct OpenAppInMirsaIntent:") :]
        self.assertIn("openAppWhenRun = true", open_app)

    def test_renew_intents_prepare_background_vm_and_token_restore(self):
        src = read("ios-app/Apps/AppsIntents.swift")
        for start, end in (
            ("struct RefreshAppsIntent:", "struct MirsaAppShortcuts:"),
            ("struct RefreshAppIntent:", "struct RefreshAllAppsIntent:"),
            ("struct RefreshAllAppsIntent:", "struct OpenAppInMirsaIntent:"),
        ):
            body = section(src, start, end)
            self.assertIn("AppViewModel.shared ?? AppViewModel()", body)
            self.assertIn("MirsaTokenHandoff.shared.restoreForBackgroundRenewal()", body)

        refresh_all = section(src, "struct RefreshAllAppsIntent:", "struct OpenAppInMirsaIntent:")
        self.assertIn("notificationSettings()", refresh_all)
        self.assertNotIn("requestAuthorization(", refresh_all)

    def test_renewal_state_uses_after_first_unlock_protection(self):
        file_checks = [
            ("ios-app/PairingController.swift", ".completeFileProtectionUntilFirstUserAuthentication"),
            ("ios-app/Apps/AppsStore.swift", ".completeFileProtectionUntilFirstUserAuthentication"),
            ("ios-app/Apps/AutoUpdate.swift", ".completeFileProtectionUntilFirstUserAuthentication"),
            ("ios-app/MirsaWallpaperJournal.swift", ".completeFileProtectionUntilFirstUserAuthentication"),
            ("ios-app/Apps/SigningCrashRecord.swift", ".completeUntilFirstUserAuthentication"),
        ]
        for rel, token in file_checks:
            text = read(rel)
            self.assertIn(token, text, f"{rel} must use {token}")
            self.assertNotIn("completeFileProtection]", text, f"{rel} must not use completeFileProtection")
            self.assertNotIn("FileProtectionType.complete,", text, f"{rel} must not use FileProtectionType.complete")
            self.assertNotIn("FileProtectionType.complete]", text, f"{rel} must not use FileProtectionType.complete")

        for rel in (
            "ios-app/Apps/SideloadService.swift",
            "ios-app/Apps/MirsaTokenHandoffStorage.swift",
            "ios-app/Apps/MirsaDeviceIdentity.swift",
        ):
            self.assertIn("kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly", read(rel))


if __name__ == "__main__":
    unittest.main()
