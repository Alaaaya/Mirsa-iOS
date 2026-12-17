#!/usr/bin/env python3
"""Compile the real entry-point path predicate for device and simulator layouts."""
from pathlib import Path
import os
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
APP = "8BD8DB52-A5DE-477B-B0BF-6C944571CDE8"
DEVICE = "A697B9C3-3CC8-4939-A437-E57AAF0BA3D6"
PHONE = "/private/var/mobile/Containers/Data/Application/" + APP
SIM = "/Users/runner/Library/Developer/CoreSimulator/Devices/" + DEVICE + "/data/Containers/Data/Application/" + APP

class EntryTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.work = tempfile.TemporaryDirectory(prefix="mirsa-entry62-")
        work = Path(cls.work.name)
        source = work / "entry.c"
        source.write_text('#include "ios-app/Apps/MirsaHostRoots.h"\n'
                          'int main(int argc, char **argv) {\n'
                          ' return argc == 2 && MirsaHostContainerPathAllowed(argv[1]) ? 0 : 1;\n}\n')
        cls.binaries = []
        for simulator in (0, 1):
            binary = work / ("entry-" + str(simulator))
            subprocess.run([os.environ.get("CC", "clang"), "-std=gnu11", "-Wall", "-Wextra",
                            "-Werror", "-DTARGET_OS_SIMULATOR=" + str(simulator), "-I", str(ROOT),
                            str(source), "-o", str(binary)], check=True)
            cls.binaries.append(binary)

    @classmethod
    def tearDownClass(cls):
        cls.work.cleanup()

    def check_path(self, path, allowed):
        for mode, binary in enumerate(self.binaries):
            with self.subTest(simulator=mode, path=path):
                self.assertEqual(subprocess.run([str(binary), path]).returncode, 0 if mode in allowed else 1)

    def test_valid_platform_containers_and_cross_platform_denial(self):
        self.check_path(PHONE, {0})
        self.check_path(SIM, {1})
        self.check_path(SIM.replace(DEVICE, DEVICE.lower()).replace(APP, APP.lower()), {1})
        self.check_path(PHONE.lower().replace("/private/var/mobile/containers/data/application/",
                                              "/private/var/mobile/Containers/Data/Application/"), {0})

    def test_malformed_guest_descendant_and_traversal_denied(self):
        for path in ("", "/", PHONE + "/", SIM + "/", PHONE + "/tmp", SIM + "/tmp",
                     PHONE + "/Library/Application Support/AirCardApps/Container/Data/" + APP,
                     SIM + "/Library/Application Support/AirCardApps/Container/Data/" + APP,
                     PHONE[:-1], SIM[:-1], PHONE[:-1] + "Z", SIM.replace(DEVICE, "not-a-uuid"),
                     SIM.replace("/data/Containers/", "/other/Containers/"),
                     SIM.replace("/CoreSimulator/Devices/", "/OtherSimulator/Devices/"),
                     SIM.replace("/Users/runner/", "/Users/runner/../"),
                     SIM.replace("/Users/runner/", "/Users/./runner/"),
                     SIM.replace("/Users/runner/", "/Users//runner/"),
                     PHONE.replace(APP, APP.replace("-", "")),
                     "/tmp/" + APP, "/var/mobile/Containers/Data/Application/" + APP):
            self.check_path(path, set())

    def test_main_keeps_capture_and_fixed_home_guards(self):
        source = (ROOT / "ios-app/Apps/main.m").read_text()
        self.assertIn("MirsaHostContainerPathAllowed(home.fileSystemRepresentation) && fixedMatches", source)
        self.assertIn('MirsaHostRootsCapture(home.fileSystemRepresentation, getenv("HOME"))', source)
        self.assertIn("MirsaHostRootsCapture(NULL, NULL)", source)
        self.assertLess(source.index("MirsaHostRootsCapture("), source.index("MirsaGuestLaunchIfRequested(argc"))

if __name__ == "__main__":
    unittest.main()
