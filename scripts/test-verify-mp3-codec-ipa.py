#!/usr/bin/env python3
"""Inert packaging fixtures. No encoder execution or device playback claims."""
import importlib.util
from pathlib import Path
import plistlib
import struct
import tempfile
import unittest
import zipfile

SCRIPT = Path(__file__).with_name("verify-mp3-codec-ipa.py")
spec = importlib.util.spec_from_file_location("mp3_package", SCRIPT)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


def string_command(kind, value, minimum):
    raw = value.encode() + b"\0"
    size = (minimum + len(raw) + 7) & ~7
    return struct.pack("<III", kind, size, minimum) + bytes(minimum - 12) + raw + bytes(size - minimum - len(raw))


def image(filetype, commands, signature=True, cpu=0x100000C):
    if filetype == 6 and signature:
        offset = 32 + sum(map(len, commands)) + 16
        commands = commands + [struct.pack("<4I", 0x1D, 16, offset, 16)]
    body = b"".join(commands)
    header = struct.pack("<8I", 0xFEEDFACF, cpu, 0, filetype, len(commands), len(body), 0, 0)
    return header + body + (bytes(16) if filetype == 6 and signature else b"")


class PackageTests(unittest.TestCase):
    def package(self, *, missing=False, platform=2, signature=True, cpu=0x100000C,
                install=None, load=True, rpath=True, license=True, notice=True, sources=False, header=False,
                archive=False):
        app = "Payload/Mirsa.app/"
        framework = app + "Frameworks/SigningMP3Codec.framework/"
        main_commands = []
        if load:
            main_commands.append(string_command(0xC, module.INSTALL_NAME, 24))
        if rpath:
            main_commands.append(string_command(0x8000001C, "@executable_path/Frameworks", 12))
        entries = {
            app + "Info.plist": plistlib.dumps({"CFBundleExecutable": "Mirsa"}),
            app + "Mirsa": image(2, main_commands),
        }
        if not missing:
            entries[framework + "Info.plist"] = plistlib.dumps({
                "CFBundleExecutable": "SigningMP3Codec", "CFBundlePackageType": "FMWK"})
            entries[framework + "SigningMP3Codec"] = image(6, [
                string_command(0xD, install or module.INSTALL_NAME, 24),
                struct.pack("<6I", 0x32, 24, platform, 0x120000, 0x120000, 0),
            ], signature, cpu)
        if license:
            entries[app + "LAME-COPYING.txt"] = b"license fixture"
        if notice:
            entries[app + "LAME-NOTICE.txt"] = b"source companion archive notice"
        if sources:
            entries[app + "SigningMP3Codec/Package.swift"] = b"manifest fixture"
        if header:
            entries[app + "SigningMP3Codec/Sources/SigningMP3Codec/include/lame.h"] = b"header fixture"
        if archive:
            entries[app + "SigningMP3Codec/lame-source.tar.gz"] = b"source archive fixture"
        return entries

    def check(self, valid=True, **kwargs):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "Mirsa.ipa"
            with zipfile.ZipFile(path, "w") as archive:
                for name, data in self.package(**kwargs).items():
                    archive.writestr(name, data)
            if valid:
                self.assertIn("verified", module.verify(path))
            else:
                with self.assertRaises((AssertionError, KeyError)):
                    module.verify(path)

    def test_embedded_device_framework(self): self.check()
    def test_missing_framework(self): self.check(False, missing=True)
    def test_wrong_platform(self): self.check(False, platform=7)
    def test_wrong_architecture(self): self.check(False, cpu=0x1000007)
    def test_unsigned_framework(self): self.check(False, signature=False)
    def test_wrong_install_name(self): self.check(False, install="@rpath/Other")
    def test_unlinked_encoder(self): self.check(False, load=False)
    def test_unresolvable_rpath(self): self.check(False, rpath=False)
    def test_missing_license(self): self.check(False, license=False)
    def test_missing_notice(self): self.check(False, notice=False)
    def test_reject_source_manifest(self): self.check(False, sources=True)
    def test_reject_source_header(self): self.check(False, header=True)
    def test_reject_upstream_archive(self): self.check(False, archive=True)

    def test_embed_and_sign_are_explicit(self):
        root = SCRIPT.parent.parent
        project = (root / "project.yml").read_text()
        dependency = project.split("      - package: SigningMP3Codec\n", 1)[1].split("      - package:", 1)[0]
        self.assertIn("embed: true", dependency)
        self.assertIn("codeSign: true", dependency)
        build = (root / "build-ipa.sh").read_text()
        self.assertLess(build.index('codesign --force --sign - "$MP3_FRAMEWORK"'),
                        build.index("codesign --force --sign - --entitlements"))
        self.assertIn("verify-mp3-codec-ipa.py", build)
        self.assertNotIn("      - path: vendor/SigningMP3Codec\n", project)
        self.assertIn("      - path: LICENSES/LAME-NOTICE.txt", project)
        self.assertEqual((root / "LICENSES/LAME-NOTICE.txt").read_bytes(),
                         (root / "vendor/SigningMP3Codec/NOTICE.txt").read_bytes())
        self.assertIn("SigningMP3Codec-source.zip", build)
        workflow = (root / ".github/workflows/final-bundle25.yml").read_text()
        self.assertIn("            build/SigningMP3Codec-source.zip", workflow)


if __name__ == "__main__":
    unittest.main()
