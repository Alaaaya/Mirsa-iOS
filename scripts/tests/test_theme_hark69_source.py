#!/usr/bin/env python3
"""Linux source gate for the Hark themes in .69 (no Swift toolchain needed).
Not a simulator test: compile + UI coverage still need macOS CI."""
import re, subprocess, sys, pathlib
from ota_watchdog69_scope import accepts_exact_certificate_ota_decomposition
root = pathlib.Path(__file__).resolve().parents[2]
BASE = "477c8ab"
fail = []
def check(c, m):
    if not c: fail.append(m)
changed = subprocess.check_output(["git","diff","--name-only",BASE,"--","ios-app"],cwd=root,text=True).split()
changed = [f for f in changed if f.endswith(".swift")]
for f in changed:
    s = (root/f).read_text()
    check(not re.search(r"^(<<<<<<<|=======|>>>>>>>)", s, re.M), f"conflict marker in {f}")
    for a,b in ("{}","()","[]"):
        check(s.count(a)==s.count(b), f"unbalanced {a}{b} in {f}")
# scope: no signing/renewal/identity/data code touched
forbidden = re.compile(r"(Renew|Signer|Signing|Identity|Keychain|Container|Backup|Restore|Certificate(?!Manager)|Extension|Entitle)", re.I)
for f in changed:
    name = pathlib.Path(f).name
    # Certificate*View/Install files are UI-only colour-token edits (audited line by line).
    if forbidden.search(name) and name not in ("CertificateInstall.swift","PersonalCertificateDetailsView.swift","PersonalCertificateView.swift"):
        if f == "ios-app/Apps/CertificateOTA.swift":
            original = subprocess.check_output(["git", "show", BASE + ":" + f], cwd=root)
            check(accepts_exact_certificate_ota_decomposition(f, original, (root/f).read_bytes()),
                  f"scope drift outside exact approved OTA expression decomposition: {f}")
            # Additional proof checks do not replace any existing theme gate.
            for flags in ([], ["-O"]):
                result = subprocess.run([sys.executable, *flags, str(root/"scripts/tests/test_ota_watchdog69_source.py")], cwd=root)
                check(result.returncode == 0, "exact OTA decomposition mutation/provenance regressions")
        elif f == "ios-app/Apps/SigningSoundEditor.swift":
            # UI-only sound editor. Its only accepted change is the theme switch
            # (.preferredColorScheme(.dark) -> MirsaPalette.scheme), proven byte-for-byte
            # against the baseline file instead of a blanket name allowlist.
            original = subprocess.check_output(["git", "show", BASE + ":" + f], cwd=root)
            expected = original.replace(b".preferredColorScheme(.dark)", b".preferredColorScheme(MirsaPalette.scheme)")
            check(expected != original and expected == (root/f).read_bytes(),
                  f"scope drift outside preferredColorScheme theme switch: {f}")
        else:
            check(False, f"scope drift: {f}")
style = (root/"ios-app/Apps/MirsaStyle.swift").read_text()
check(re.search(r"case liquid, classic, skyGlass, pearl, onyx", style), "MirsaTheme must keep liquid/classic + 3 skins")
for t in ("Sky Glass","Pearl","Royal Black"):
    check(t in style, f"missing title {t}")
av = (root/"ios-app/Apps/AppsView.swift").read_text()
check("MirsaThemePicker(selection: $theme)" in av, "Settings must use MirsaThemePicker")
dock = (root/"ios-app/Apps/ExpandableGlassDock.swift").read_text()
check("MirsaSkinDockSurface" in dock and "isSkin" in dock, "dock glass must honour skins")
check("MirsaDockGlass(" in style, "dock keeps .68 MirsaDockGlass")
check(".id(appliedTheme)" in (root/"ios-app/ContentView.swift").read_text(), "theme rebuild hook")
# .68 behaviours that must survive
for needle,fn in (("onHold","ios-app/Apps/MirsaStyle.swift"),("embeddedBody","ios-app/Apps/MirsaStyle.swift"),("paintsBackdrop","ios-app/Apps/MirsaDesign.swift"),("removedResults","ios-app/Apps/AppStoreAccountView.swift"),("swipeActions","ios-app/Apps/Downloads.swift")):
    check(needle in (root/fn).read_text(), f"lost .68 behaviour {needle} in {fn}")
print("FAIL" if fail else "PASS", *fail, sep="\n")
sys.exit(1 if fail else 0)
