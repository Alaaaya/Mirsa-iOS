#!/usr/bin/env python3
"""Require the new identity helper in the generated app Sources phase."""
import re
import sys
from pathlib import Path
text = Path(sys.argv[1]).read_text()
name = "SelfInstallIdentity44.swift"
refs = re.findall(r"([A-Fa-f0-9]{24}) /\* " + re.escape(name) + r" in Sources \*/ = \{isa = PBXBuildFile;", text)
assert len(refs) == 1, "Expected exactly one identity helper build file"
phases = re.findall(r"isa = PBXSourcesBuildPhase;(.*?)\n\s*\};", text, re.S)
assert any(refs[0] in phase for phase in phases), "Identity helper absent from Sources phase"
print("PASS identity helper automatically included in generated Sources phase")
