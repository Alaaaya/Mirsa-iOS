"""Inspect actual packaged identity and compare it with a production IPA."""
import os
import pathlib
import plistlib
import sys
import zipfile

ALTERNATE_ICONS = {"MirsaIconCrescent", "MirsaIconDark", "MirsaIconYellow", "MirsaIconOrange"}

def inspect(path):
    with zipfile.ZipFile(path) as z:
        plists = [n for n in z.namelist() if n.startswith("Payload/") and n.count("/") == 2 and n.endswith(".app/Info.plist")]
        assert len(plists) == 1, plists
        name = plists[0]
        info = plistlib.loads(z.read(name))
        def scoped_icons(value):
            if isinstance(value, dict):
                if "CFBundleAlternateIcons" in value:
                    alternates = value["CFBundleAlternateIcons"]
                    assert isinstance(alternates, dict), "Invalid alternate icon registry"
                    assert set(alternates) <= ALTERNATE_ICONS, alternates
                    for icon_name, entry in alternates.items():
                        assert isinstance(entry, dict), entry
                        assert entry.get("CFBundleIconName") == icon_name, entry
                        files = entry.get("CFBundleIconFiles", [])
                        assert files and all(f in {icon_name + size for size in ("20x20", "29x29", "40x40", "60x60")} for f in files), entry
                for child in value.values():
                    scoped_icons(child)
            elif isinstance(value, list):
                for child in value:
                    scoped_icons(child)
        scoped_icons(info)
        import re
        allowed_icon_file = re.compile(r"MirsaIcon(?:Crescent|Dark|Yellow|Orange)(?:20x20|29x29|40x40|60x60)(?:@[23]x)?(?:~iphone)?\.png")
        for member in z.namelist():
            filename = member.rsplit("/", 1)[-1]
            if filename.startswith("MirsaIcon"):
                assert member.startswith(name.rsplit("/", 1)[0] + "/"), member
                assert allowed_icon_file.fullmatch(filename), member
        executable = name.rsplit("/", 1)[0] + "/" + info["CFBundleExecutable"]
        magic = z.read(executable)[:4]
        assert magic in (b"\xcf\xfa\xed\xfe", b"\xfe\xed\xfa\xcf", b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca"), magic
        return info, executable

if __name__ == "__main__":
    current, executable = inspect(sys.argv[1])
    assert set(current.get("CFBundleIcons", {}).get("CFBundleAlternateIcons", {})) == ALTERNATE_ICONS, "Requested alternate icon missing"
    assert current["CFBundleExecutable"] == "Mirsa", current["CFBundleExecutable"]
    assert executable == "Payload/Mirsa.app/Mirsa", executable
    assert current["CFBundleIdentifier"] == "com.alaa.mirsa"
    assert current["CFBundleDisplayName"] == "Mirsa"
    if os.environ.get("GITHUB_RUN_NUMBER"):
        from stamp_ci_build import ci_build
        expected = os.environ.get('MIRSA_RELEASE_BUILD') or ci_build(os.environ["GITHUB_RUN_NUMBER"], os.environ.get("GITHUB_RUN_ATTEMPT", "1"))
        assert current["CFBundleVersion"] == expected, (current["CFBundleVersion"], expected)
        with zipfile.ZipFile(sys.argv[1]) as archive:
            for name in archive.namelist():
                if ".appex/Info.plist" in name:
                    assert plistlib.loads(archive.read(name))["CFBundleVersion"] == expected, name
    if len(sys.argv) > 2:
        production, _ = inspect(sys.argv[2])
        assert production["CFBundleIdentifier"] == current["CFBundleIdentifier"]
    print({"executable": executable, "bundle": current["CFBundleIdentifier"], "name": current["CFBundleName"]})
