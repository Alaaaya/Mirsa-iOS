#!/usr/bin/env python3
import importlib.util
from pathlib import Path
import plistlib
import tempfile
import unittest
import zipfile

spec = importlib.util.spec_from_file_location("prepare_setup", Path(__file__).with_name("prepare-setup45.py"))
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)

class RouteTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.src, self.out = self.root / "Mirsa.ipa", self.root / "Setup.ipa"
    def fixture(self, build="8.544.45", extra=None):
        root = "Payload/Mirsa.app/"
        d = {"CFBundleIdentifier":"com.alaa.mirsa", "CFBundleVersion":build,
             "CFBundleShortVersionString":"2.9.7", "CFBundleExecutable":"Mirsa",
             "CFBundleURLTypes":[{"CFBundleURLSchemes":["mirsa-container","mirsa-setup"]}]}
        ext = {"CFBundleIdentifier":"com.alaa.mirsa.liveactivity", "CFBundleVersion":build,
               "NSExtensionContainingAppBundleIdentifier":"com.alaa.mirsa"}
        with zipfile.ZipFile(self.src, "w") as z:
            z.writestr(root+"Info.plist", plistlib.dumps(d))
            z.writestr(root+"Mirsa", b"fixture-not-production")
            z.writestr(root+"PlugIns/Activity.appex/Info.plist", plistlib.dumps(ext))
            z.writestr(root+"PlugIns/Activity.appex/Activity", b"extension-fixture")
            z.writestr(root+"embedded.mobileprovision", b"not-real")
            z.writestr(root+"_CodeSignature/CodeResources", b"not-real")
            z.writestr(root+"InspectorAssets/untouched", b"frozen")
            for n, data in (extra or {}).items():
                z.writestr(n, data)
    def run_route(self, digest=None):
        return m.prepare(self.src,self.out,digest or m.sha(self.src),"8.544.45","b"*40)
    def test_direct_embedded45_route(self):
        self.fixture()
        before = m.sha(self.src)
        r = self.run_route()
        self.assertEqual(m.sha(self.src),before)
        self.assertTrue(r["requiresExternalSigning"])
        self.assertFalse(r["published"])
        with zipfile.ZipFile(self.out) as z:
            root="Payload/Mirsa.app/"
            main=plistlib.loads(z.read(root+"Info.plist"))
            ext=plistlib.loads(z.read(root+"PlugIns/Activity.appex/Info.plist"))
            self.assertEqual(main["CFBundleIdentifier"],"com.alaa.mirsa.setup")
            self.assertTrue(main["MirsaSetupMode"])
            self.assertEqual(main["CFBundleVersion"],"8.544.45")
            self.assertEqual(ext["CFBundleIdentifier"],"com.alaa.mirsa.setup.liveactivity")
            self.assertEqual(ext["NSExtensionContainingAppBundleIdentifier"],"com.alaa.mirsa.setup")
            self.assertEqual(main["CFBundleURLTypes"][0]["CFBundleURLSchemes"],["mirsa-setup"])
            self.assertEqual(z.read(root+"Mirsa"),b"fixture-not-production")
            self.assertEqual(z.read(root+"InspectorAssets/untouched"),b"frozen")
            self.assertFalse(any("_CodeSignature" in n or "embedded.mobileprovision" in n for n in z.namelist()))
    def test_bad_digest(self):
        self.fixture()
        with self.assertRaises(ValueError): self.run_route("0"*64)
        self.assertFalse(self.out.exists())
    def test_old_embedded_build_not_promoted(self):
        self.fixture(build="6.1.1")
        with self.assertRaises(ValueError): self.run_route()
    def test_never_overwrites(self):
        self.fixture()
        self.out.write_bytes(b"keep")
        with self.assertRaises(ValueError): self.run_route()
        self.assertEqual(self.out.read_bytes(),b"keep")
    def test_traversal(self):
        self.fixture(extra={"Payload/../escape":b"no"})
        with self.assertRaises(ValueError): self.run_route()
    def test_symlink(self):
        self.fixture()
        with zipfile.ZipFile(self.src,"a") as z:
            i=zipfile.ZipInfo("Payload/Mirsa.app/bad")
            i.external_attr=0o120777 << 16
            z.writestr(i,b"/etc/passwd")
        with self.assertRaises(ValueError): self.run_route()
    def test_unrelated_extension(self):
        self.fixture(extra={"Payload/Mirsa.app/PlugIns/Other.appex/Info.plist":
            plistlib.dumps({"CFBundleIdentifier":"foreign.app","CFBundleVersion":"8.544.45"})})
        with self.assertRaises(ValueError): self.run_route()
    def test_mismatched_nested_build(self):
        self.fixture(extra={"Payload/Mirsa.app/PlugIns/Old.appex/Info.plist":
            plistlib.dumps({"CFBundleIdentifier":"com.alaa.mirsa.old","CFBundleVersion":"6.1.1"})})
        with self.assertRaises(ValueError): self.run_route()

if __name__ == "__main__": unittest.main()
