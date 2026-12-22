#!/usr/bin/env python3
"""Check literal source plists, project settings and final build workflow agree."""
from pathlib import Path
import plistlib
import re

root = Path(__file__).resolve().parents[1]
expected = ("2.9.16", "8.544.68")
for relative in ["ios-app/Info.plist", "MirsaLiveActivity/Info.plist"]:
    meta = plistlib.loads((root / relative).read_bytes())
    assert (meta["CFBundleShortVersionString"], meta["CFBundleVersion"]) == expected, relative
project = (root / "project.yml").read_text()
for key, value in zip(["MARKETING_VERSION", "CURRENT_PROJECT_VERSION"], expected):
    assert re.findall(r'^\s*' + key + r':\s*"([^"]+)"', project, re.M) == [value], key
workflow = (root / ".github/workflows/final-bundle25.yml").read_text()
assert re.findall(r'^\s*MIRSA_RELEASE_BUILD:\s*"([^"]+)"', workflow, re.M) == [expected[1]]
print("PASS release66 literal main/extension plists, project and CI build alignment", *expected)
