#!/usr/bin/env python3
"""Keep standalone executables out of hosted XCTest without removing any XCTest source."""
import argparse
import json
from pathlib import Path
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[1]
STANDALONE = {
    "PortableBackup43OwnershipTests.swift",
    "MirsaGuestFileInventory55Tests.swift",
    "MirsaIGQuarantineCoordinator55Tests.swift",
    "MirsaIGQuarantineDurableTests.swift",
    "MirsaIGQuarantineTests.swift",
    "MirsaStorageNativeMemory55.swift",
    "MirsaTrustedHelpersAnchor55.swift",
    "MirsaInstallOwnership56Tests.c",
    "MirsaLaunchGenerationRegression.c",
    "MirsaNotesReadProbeCoreTests.c",
    "MirsaTrustedHelpersAnchor55.c",
}


def hosted_sources(project):
    objects = project["objects"]
    targets = [obj for obj in objects.values()
               if obj.get("isa") == "PBXNativeTarget" and obj.get("name") == "MirsaTests"]
    if len(targets) != 1:
        raise ValueError("Expected exactly one hosted MirsaTests target")
    result = set()
    for phase_id in targets[0]["buildPhases"]:
        phase = objects[phase_id]
        if phase["isa"] != "PBXSourcesBuildPhase":
            continue
        for build_id in phase["files"]:
            ref = objects[objects[build_id]["fileRef"]]
            result.add(Path(ref["path"]).name)
    return result


def validate(sources, xctests):
    forbidden = sources & STANDALONE
    missing = xctests - sources
    if forbidden or missing:
        raise ValueError(f"Standalone sources in hosted tests {sorted(forbidden)}; "
                         f"missing XCTest sources {sorted(missing)}")


class MembershipTests(unittest.TestCase):
    def test_hosted_sources_reads_only_correct_target_and_phase(self):
        project = {"objects": {
            "t": {"isa": "PBXNativeTarget", "name": "MirsaTests",
                  "buildPhases": ["src", "res"]},
            "other": {"isa": "PBXNativeTarget", "name": "MirsaUITests",
                      "buildPhases": []},
            "src": {"isa": "PBXSourcesBuildPhase", "files": ["build"]},
            "res": {"isa": "PBXResourcesBuildPhase", "files": ["fixture"]},
            "build": {"fileRef": "file"},
            "file": {"path": "tests/RealTests.swift"},
        }}
        self.assertEqual(hosted_sources(project), {"RealTests.swift"})

    def test_actual_xctest_retained(self):
        validate({"RealTests.swift"}, {"RealTests.swift"})

    def test_every_standalone_rejected(self):
        for name in STANDALONE:
            with self.subTest(name=name), self.assertRaises(ValueError):
                validate({"RealTests.swift", name}, {"RealTests.swift"})

    def test_removed_xctest_rejected(self):
        with self.assertRaises(ValueError):
            validate(set(), {"RealTests.swift"})

    def test_target_absence_rejected(self):
        with self.assertRaises(ValueError):
            hosted_sources({"objects": {}})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--project", type=Path,
                        help="Native xcodegen-generated project.pbxproj to inspect")
    args = parser.parse_args()
    suite = unittest.defaultTestLoader.loadTestsFromTestCase(MembershipTests)
    if not unittest.TextTestRunner(verbosity=2).run(suite).wasSuccessful():
        raise SystemExit(1)
    if args.project:
        project = json.loads(subprocess.check_output(
            ["plutil", "-convert", "json", "-o", "-", str(args.project)], text=True))
        xctests = {p.name for p in (ROOT / "tests").glob("*.swift")
                   if "import XCTest" in p.read_text()}
        if not xctests:
            raise ValueError("No actual XCTest sources found")
        sources = hosted_sources(project)
        validate(sources, xctests)
        print(f"PASS generated hosted target retains all {len(xctests)} XCTest "
              f"sources and excludes all {len(STANDALONE)} standalone fixtures")
    else:
        print("LIMIT membership negative controls only; generated native project requires --project")


if __name__ == "__main__":
    main()
