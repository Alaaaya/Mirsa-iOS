#!/usr/bin/env python3
"""Verify one-tap in-process guest launch with no suspend/notification/exit(0) hop."""
import pathlib
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]


def read(rel: str) -> str:
    return (ROOT / rel).read_text(encoding="utf-8")


class DirectGuestLaunch58Tests(unittest.TestCase):
    def test_confirm_launch_uses_direct_in_process_loader(self):
        store = read("ios-app/Apps/AppsStore.swift")
        launch = store[store.index("    // MARK: Launch") : store.index("    /// Last loader error")]

        self.assertIn("MirsaGuestLaunchNow(", launch)
        for forbidden in (
            "relaunchViaNotification",
            "MirsaRelaunchSelf(",
            'NSSelectorFromString("suspend")',
            "exit(0)",
            "notif.tap",
            "aircard.guest.relaunch.",
        ):
            self.assertNotIn(forbidden, launch, f"confirmLaunch must not use {forbidden}")

    def test_guest_loader_implements_in_process_launch_without_exit(self):
        loader = read("ios-app/Apps/GuestLoader.m")
        self.assertIn("int MirsaGuestLaunchNow(const char *bundlePathC, const char *dataPathC)", loader)
        self.assertIn("MirsaLoadAndRunGuest(bundlePath, dataPath, YES)", loader)
        self.assertIn("MirsaRebindUIApplicationMainForBundle(bundlePath)", loader)
        self.assertIn("MirsaGuestUIApplicationMain", loader)

        run_fn = loader[loader.index("static int MirsaLoadAndRunGuest") : loader.index("int MirsaGuestLaunchNow")]
        self.assertIn("if (!inProcess) {\n        exit(rc);\n    }", run_fn)
        self.assertIn("return 0;", run_fn)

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
