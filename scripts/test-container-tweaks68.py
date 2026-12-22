#!/usr/bin/env python3
"""Run the production folder model and XCTest cases without an iOS host."""
import os
from pathlib import Path
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
TESTS = ROOT / "tests/MirsaContainerTweaks68Tests.swift"
MODEL = ROOT / "ios-app/Apps/MirsaContainerTweaks.swift"

with tempfile.TemporaryDirectory(prefix="mirsa-tweaks68-") as temp:
    directory = Path(temp)
    names = re.findall(r"    func (test\w+)\(", TESTS.read_text())
    if not names:
        raise SystemExit("No tweak tests found")
    registrations = ",\n".join(f'("{name}", MirsaContainerTweaks68Tests.{name})' for name in names)
    main = directory / "main.swift"
    main.write_text("import XCTest\nXCTMain([testCase([\n" + registrations + "\n])])\n")
    executable = directory / "tests"
    subprocess.run([os.environ.get("SWIFTC", "swiftc"), str(MODEL), str(TESTS), str(main), "-o", str(executable)], cwd=ROOT, check=True)
    subprocess.run([str(executable)], cwd=ROOT, check=True)
