#!/usr/bin/env python3
"""Verify one-tap cold-start guest relaunch via system bundle activation, with notification only as fallback."""
import pathlib
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]


def read(rel: str) -> str:
    return (ROOT / rel).read_text(encoding="utf-8")


class DirectGuestLaunch58Tests(unittest.TestCase):
    def test_confirm_launch_defaults_to_cold_start_relaunch(self):
        store = read("ios-app/Apps/AppsStore.swift")
        launch = store[store.index("    // MARK: Launch") : store.index("    /// Last loader error")]
        confirm = launch[launch.index("private func confirmLaunch") : launch.index("private func relaunchViaNotification")]

        # In-process launch is gated behind a hidden debug flag, not the default path.
        self.assertIn('d.bool(forKey: "mirsa.debug.inProcessGuestLaunch")', confirm)
        self.assertLess(confirm.index("mirsa.debug.inProcessGuestLaunch"), confirm.index("MirsaGuestLaunchNow("))

        # Default path writes pending launch state, calls MirsaRelaunchSelf(token), and keeps notification as fallback.
        for key in (
            "aircard.guest.launchOwner",
            "aircard.guest.bundlePath",
            "aircard.guest.dataPath",
            "aircard.guest.launchRequestedAt",
        ):
            self.assertIn(key, confirm)
        self.assertIn("if MirsaRelaunchSelf(token) != 0", confirm)
        self.assertLess(confirm.index("MirsaRelaunchSelf(token)"), confirm.index("relaunchViaNotification("))

    def test_guest_loader_queues_bundle_activation_without_own_url(self):
        loader = read("ios-app/Apps/GuestLoader.m")
        relaunch = loader[loader.index("int MirsaRelaunchSelf") : loader.index("// Targeted, read-only local query")]
        self.assertIn("openApplicationWithBundleIdentifier:configuration:completionHandler:", relaunch)
        self.assertNotIn("openURL:", relaunch)
        self.assertNotIn("UIApplicationStateActive", relaunch)
        self.assertIn("request < 2", relaunch)
        self.assertIn("kill(getpid(), SIGKILL)", relaunch)
        main_m = read("ios-app/Apps/main.m")
        self.assertLess(main_m.index("MirsaGuestLaunchIfRequested(argc, argv)"), main_m.index("mirsa_swift_main()"))

    def test_launch_generation_c_invariants(self):
        with tempfile.TemporaryDirectory(prefix="mirsa-launch58-") as d:
            exe = str(pathlib.Path(d) / "launch-tests")
            subprocess.run(
                [
                    "cc",
                    "-std=c11",
                    "-Wall",
                    "-Wextra",
                    "-Werror",
                    "-fsanitize=undefined",
                    str(ROOT / "tests/MirsaLaunchGenerationRegression.c"),
                    "-o",
                    exe,
                ],
                check=True,
            )
            subprocess.run([exe], check=True)


if __name__ == "__main__":
    unittest.main()
