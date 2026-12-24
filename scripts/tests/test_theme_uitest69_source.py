#!/usr/bin/env python3
"""Linux-safe consistency gate for MirsaTheme69UITests (NOT a compile or simulator run)."""
import pathlib, re, sys, subprocess
R = pathlib.Path(__file__).resolve().parents[2]
t = (R / "uitests/MirsaTheme69UITests.swift").read_text()
app = "\n".join(p.read_text(errors="replace") for p in (R / "ios-app").rglob("*.swift"))
errs = []
enum = re.search(r"enum MirsaTheme: String[^{]*\{\s*case ([^\n]+)", app)
cases = [c.strip() for c in enum.group(1).split(",")]
listed = re.search(r"allThemes = \[([^\]]+)\]", t).group(1)
if cases != re.findall(r'"(\w+)"', listed): errs.append("allThemes %s != enum %s" % (listed, cases))
new = re.findall(r'"(\w+)"', re.search(r"newThemes = \[([^\]]+)\]", t).group(1))
if new != ["skyGlass", "pearl", "onyx"]: errs.append("newThemes wrong %s" % new)
for ident in ["apps-open-settings", "mirsa-theme-picker", "mirsa-expandable-dock", "main-tab-", "mirsa-theme-"]:
    if 'accessibilityIdentifier("%s' % ident not in app: errs.append("app lacks identifier " + ident)
if "main-tab-Apps" in t and 'case apps = "Apps"' not in app: errs.append("AppTab.apps raw value changed")
if '"dock-apps-30"' not in app or "-MirsaLiveStyle" not in app: errs.append("launch page/flag missing in app")
if ".isSelected" not in app.split("struct MirsaThemePicker")[1][:3500]: errs.append("picker tile lacks isSelected trait")
if "-mirsa.theme" in t.replace("-mirsa.theme: a launch", ""): errs.append("test must not pass -mirsa.theme (hides persistence)")
if "mirsa.theme" in re.sub(r"///.*", "", t): errs.append("theme arg present")
if t.count("{") != t.count("}") or t.count("(") != t.count(")"): errs.append("unbalanced delimiters")
names = re.findall(r"^    func (test\w+)\(", t, re.M)
if len(names) != 4: errs.append("expected 4 tests, found %r" % names)
if "MirsaUITests" not in (R / "project.yml").read_text() or "path: uitests" not in (R / "project.yml").read_text(): errs.append("project.yml no longer includes uitests dir")
subprocess.run([sys.executable, "-m", "py_compile", str(R / "scripts/run-theme-uitests69.py")], check=True)
print("\n".join(errs) or "PASS"); sys.exit(1 if errs else 0)
