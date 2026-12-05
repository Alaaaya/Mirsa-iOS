"""Inspect packaged identity and structural PNG/resource availability, not decoded pixels.

The mandatory macOS report_packaged_icons.py gate performs genuine ImageIO/CoreGraphics
pixel decoding and opacity checks, including Apple's compiled CgBI variant. Structural
success here alone is NEVER pixel validity, icon verification, or device clearance.
"""
import os
import pathlib
import plistlib
import struct
import zlib
import sys
import zipfile

ALTERNATE_ICONS = {"MirsaIconCrescent", "MirsaIconDark", "MirsaIconYellow", "MirsaIconOrange"}

def inspect(path):
    with zipfile.ZipFile(path) as z:
        plists = [n for n in z.namelist() if n.startswith("Payload/") and n.count("/") == 2 and n.endswith(".app/Info.plist")]
        assert len(plists) == 1, plists
        name = plists[0]
        assert z.testzip() is None, "IPA ZIP CRC failure"
        info = plistlib.loads(z.read(name))
        # Loose alternate icons intentionally avoid multi-megabyte catalog renditions.
        # Validate the exact scope and every real resource, never fabricate icon files.
        base = name.rsplit("/", 1)[0] + "/"
        expected_files = {}
        for scope, slots in {
            "CFBundleIcons": (("60x60", "@2x", 120), ("60x60", "@3x", 180)),
            "CFBundleIcons~ipad": (("76x76", "@2x~ipad", 152), ("83.5x83.5", "@2x~ipad", 167)),
        }.items():
            alternates = info.get(scope, {}).get("CFBundleAlternateIcons", {})
            assert isinstance(alternates, dict), "Invalid alternate icon registry"
            assert set(alternates) <= ALTERNATE_ICONS, alternates
            for icon_name, entry in alternates.items():
                assert isinstance(entry, dict), entry
                # A catalog name would falsely claim these loose PNGs are in Assets.car.
                assert "CFBundleIconName" not in entry, entry
                expected = list(dict.fromkeys(icon_name + slot[0] for slot in slots))
                assert entry.get("CFBundleIconFiles") == expected, entry
                for size_name, suffix, pixels in slots:
                    member = base + icon_name + size_name + suffix + ".png"
                    assert z.namelist().count(member) == 1, member
                    raw = z.read(member)
                    assert len(raw) <= 256_000, (member, len(raw))
                    assert raw[:8] == b"\x89PNG\r\n\x1a\n", member
                    # Validate the complete PNG chunk structure/CRC, not just an IHDR stub.
                    offset, image_data, ended, header = 8, False, False, False
                    while offset < len(raw):
                        assert offset + 12 <= len(raw), member
                        length = int.from_bytes(raw[offset:offset + 4], "big")
                        kind = raw[offset + 4:offset + 8]
                        end = offset + 8 + length
                        assert end + 4 <= len(raw), member
                        assert zlib.crc32(raw[offset + 4:end]) & 0xffffffff == int.from_bytes(raw[end:end + 4], "big"), member
                        if kind == b"IHDR":
                            assert not header and length == 13, member
                            assert struct.unpack(">II", raw[offset + 8:offset + 16]) == (pixels, pixels), member
                            header = True
                        image_data |= kind == b"IDAT" and length > 0
                        offset = end + 4
                        if kind == b"IEND":
                            assert length == 0 and offset == len(raw), member
                            ended = True
                    assert header and image_data and ended, member
                    expected_files[member] = pixels
        phone = info.get("CFBundleIcons", {}).get("CFBundleAlternateIcons", {})
        ipad = info.get("CFBundleIcons~ipad", {}).get("CFBundleAlternateIcons", {})
        assert set(phone) == set(ipad), "iPhone/iPad alternate registry mismatch"
        for member in z.namelist():
            filename = member.rsplit("/", 1)[-1]
            if filename.startswith("MirsaIcon"):
                assert member in expected_files, member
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
