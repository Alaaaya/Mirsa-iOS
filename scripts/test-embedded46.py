#!/usr/bin/env python3
import hashlib, io, plistlib, unittest, zipfile
from pathlib import Path
from embedded46 import verify_payload, SHA256, VERSION, BUILD, RESOURCE

class PayloadTests(unittest.TestCase):
    def fixture(self, change=None, extra=None):
        files = {
            "Payload/Mirsa.app/Info.plist": plistlib.dumps(dict(CFBundleIdentifier="com.alaa.mirsa", CFBundleShortVersionString=VERSION, CFBundleVersion=BUILD, CFBundleExecutable="Mirsa")),
            "Payload/Mirsa.app/PlugIns/Activity.appex/Info.plist": plistlib.dumps(dict(CFBundleIdentifier="com.alaa.mirsa.activity", CFBundleShortVersionString=VERSION, CFBundleVersion=BUILD)),
            "Payload/Mirsa.app/Mirsa": b"fixture",
        }
        if change: change(files)
        data = io.BytesIO()
        with zipfile.ZipFile(data,"w") as z:
            for n,b in files.items(): z.writestr(n,b)
            if extra: z.writestr(*extra)
        return data.getvalue()
    def validate_fixture(self, **kwargs):
        data = self.fixture(**kwargs)
        return verify_payload(data, hashlib.sha256(data).hexdigest())
    def mutate(self, files, key, value, extension=False):
        path = "Payload/Mirsa.app/" + ("PlugIns/Activity.appex/" if extension else "") + "Info.plist"
        info=plistlib.loads(files[path]);info[key]=value;files[path]=plistlib.dumps(info)
    def test_valid_metadata(self): self.assertEqual(self.validate_fixture()["nestedBundles"],2)
    def test_fixture_cannot_pass_real_pin(self):
        with self.assertRaises(ValueError): verify_payload(self.fixture())
    def test_reject_old_main(self):
        with self.assertRaises(ValueError): self.validate_fixture(change=lambda f:self.mutate(f,"CFBundleVersion","8.544.44"))
    def test_reject_old_extension(self):
        with self.assertRaises(ValueError): self.validate_fixture(change=lambda f:self.mutate(f,"CFBundleVersion","8.544.45",True))
    def test_reject_wrong_version(self):
        with self.assertRaises(ValueError): self.validate_fixture(change=lambda f:self.mutate(f,"CFBundleShortVersionString","2.9.7"))
    def test_reject_setup(self):
        with self.assertRaises(ValueError): self.validate_fixture(change=lambda f:self.mutate(f,"MirsaSetupMode",True))
    def test_reject_wrong_identity(self):
        with self.assertRaises(ValueError): self.validate_fixture(change=lambda f:self.mutate(f,"CFBundleIdentifier","com.alaa.mirsa.setup"))
    def test_reject_traversal(self):
        with self.assertRaises(ValueError): self.validate_fixture(extra=("../escape",b"x"))
    def test_reject_duplicate(self):
        with self.assertRaises(ValueError): self.validate_fixture(extra=("Payload/Mirsa.app/Mirsa",b"x"))
    def test_reject_recursive(self):
        with self.assertRaises(ValueError): self.validate_fixture(extra=("Payload/Mirsa.app/"+RESOURCE,b"x"))
    def test_reject_missing_executable(self):
        with self.assertRaises(ValueError): self.validate_fixture(change=lambda f:f.pop("Payload/Mirsa.app/Mirsa"))
    def test_reject_multiple_apps(self):
        with self.assertRaises(ValueError): self.validate_fixture(extra=("Payload/Other.app/Info.plist",b"x"))
    def test_runtime_pin_and_route(self):
        root=Path(__file__).resolve().parents[1]
        helper=(root/"ios-app/Apps/SetupEmbedded46.swift").read_text()
        for token in [SHA256, VERSION, BUILD, RESOURCE, 'IPAEditorService.run("extract"', "SelfInstallIdentity44.inventory"]:
            self.assertIn(token,helper)
        install=(root/"ios-app/Apps/AppsStore.swift").read_text().split("    func installSelf(")[1].split("    /// Turn the raw")[0]
        self.assertLess(install.index("SetupEmbedded46.prepare"),install.index("ensureSession"))
        self.assertIn("fm.copyItem(at: installSource, to: copy)",install)
        self.assertIn('Self.isSetupMode ? "setupInstall45" : "updateInstall"', install)
        self.assertIn("guard !Self.isSetupMode", install)
        self.assertNotIn("uninstall(",install)
        self.assertNotIn("fm.removeItem(at: Bundle.main",install)
        self.assertNotIn("S72V3W2Y49",helper+install)
        workflow=(root/".github/workflows/final-bundle25.yml").read_text()
        self.assertIn("runs-on: macos-15-intel", workflow)
        self.assertIn("python3 scripts/verify-setup615.py",workflow)
        package=(root/"scripts/package-setup615.sh").read_text()
        self.assertIn('cp ../build/MirsaEmbedded46.ipa', package)
        self.assertNotIn("source.json",package)

if __name__ == "__main__": unittest.main()
