"""Allow exactly the requested alternate while preserving the official primary icon."""
import hashlib
import json
import pathlib
import plistlib
import struct
import subprocess
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
NAME = "MirsaIconCrescent"
NAMES = (NAME, "MirsaIconDark", "MirsaIconYellow", "MirsaIconOrange")
BASELINE = "eabde498aed6c30da2c74e413cc155a955880d0a"

class ScopedAlternateIconTests(unittest.TestCase):
    def test_only_requested_picker_and_asset(self):
        source = (ROOT / 'ios-app/Apps/AppsView.swift').read_text()
        self.assertEqual(source.count('MirsaAppIconPickerSection()'), 1)
        picker = (ROOT / 'ios-app/Apps/MirsaAppIconPickerSection.swift').read_text()
        self.assertIn('setAlternateIconName(name)', picker)
        self.assertIn('choice(nil,', picker)
        for name in NAMES:
            self.assertIn('choice("' + name + '",', picker)
        self.assertIn('UIApplication.shared.alternateIconName', picker)
        self.assertIn('CFBundleIconFiles', picker)
        self.assertNotIn('UserDefaults', picker)
        german = (ROOT / 'ios-app/Apps/MirsaTr.swift').read_text()
        for en, ar, ckb, kmr, de in [
            ('Crescent', 'الهلال', 'مانگی نوێ', 'Heyva nû', 'Mondsichel'),
            ('Midnight', 'الليل', 'نیوەشەو', 'Nîvê şevê', 'Mitternacht'),
            ('Sunshine', 'الشمس', 'تیشکی خۆر', 'Tîrêjên rojê', 'Sonnenschein'),
            ('Sunset', 'الغروب', 'خۆرئاوابوون', 'Rojava', 'Sonnenuntergang'),
        ]:
            self.assertIn(f'tr("{en}", "{ar}", ckb: "{ckb}", kmr: "{kmr}")', picker)
            self.assertIn(f'"{en}": "{de}"', german)

        config = (ROOT / 'project.yml').read_text()
        self.assertIn('ASSETCATALOG_COMPILER_APPICON_NAME: AppIcon', config)
        self.assertIn('ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES: "' + ' '.join(NAMES) + '"\n', config)
        self.assertEqual({p.name for p in (ROOT / 'ios-app/Assets.xcassets').glob('*.appiconset')}, {'AppIcon.appiconset'} | {n + '.appiconset' for n in NAMES})

    def test_official_primary_assets_unchanged(self):
        for folder, revision in [('AppIcon', BASELINE), (NAME, '92e870e1cacd1cb82d2099e71a01f8b858e638a7')]:
            for p in (ROOT / ('ios-app/Assets.xcassets/' + folder + '.appiconset')).iterdir():
                original = subprocess.check_output(['git', '-C', str(ROOT), 'show', revision + ':' + str(p.relative_to(ROOT))])
                self.assertEqual(hashlib.sha256(p.read_bytes()).digest(), hashlib.sha256(original).digest())

    def test_exact_source_registry(self):
        info = plistlib.loads((ROOT / 'ios-app/Info.plist').read_bytes())
        alternates = info['CFBundleIcons']['CFBundleAlternateIcons']
        self.assertEqual(set(alternates), set(NAMES))
        for name in NAMES:
            self.assertEqual(alternates[name]['CFBundleIconName'], name)
            self.assertEqual(alternates[name]['CFBundleIconFiles'], [name + '60x60'])
        self.assertNotIn('CFBundlePrimaryIcon', info['CFBundleIcons'])

    def test_phone_renditions_no_redundant_preview(self):
        for name in NAMES:
            folder = ROOT / ('ios-app/Assets.xcassets/' + name + '.appiconset')
            manifest = json.loads((folder / 'Contents.json').read_text())
            references = set()
            slots = set()
            for entry in manifest['images']:
                file = folder / entry['filename']
                raw = file.read_bytes()
                self.assertEqual(raw[:8], b'\x89PNG\r\n\x1a\n')
                width, height = struct.unpack('>II', raw[16:24])
                expected = round(float(entry['size'].split('x')[0]) * float(entry['scale'][:-1]))
                self.assertEqual((width, height), (expected, expected))
                self.assertEqual(raw[25], 2, 'RGB opaque PNG required')
                references.add(file.name)
                slots.add((entry['idiom'], entry['size'], entry['scale']))
            for size in (20, 29, 40, 60):
                for scale in (2, 3):
                    self.assertIn(('iphone', f'{size}x{size}', f'{scale}x'), slots)
            self.assertIn(('ios-marketing', '1024x1024', '1x'), slots)
            self.assertEqual({p.name for p in folder.glob('*.png')}, references)
            self.assertFalse(list((ROOT / 'ios-app/Assets.xcassets').glob('*' + name + '*.imageset')))

class PackagedIconGuardTests(unittest.TestCase):
    def package(self, alternate=NAME, resource=None, icon_file=NAME + '60x60'):
        import tempfile
        import zipfile
        info = {'CFBundleExecutable': 'Mirsa'}
        if alternate:
            info['CFBundleIcons'] = {'CFBundleAlternateIcons': {alternate: {
                'CFBundleIconName': alternate, 'CFBundleIconFiles': [icon_file]}}}
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        file = pathlib.Path(directory.name) / 'Mirsa.ipa'
        with zipfile.ZipFile(file, 'w') as archive:
            archive.writestr('Payload/Mirsa.app/Info.plist', plistlib.dumps(info))
            archive.writestr('Payload/Mirsa.app/Mirsa', b'\xcf\xfa\xed\xfe')
            if resource:
                archive.writestr('Payload/Mirsa.app/' + resource, b'png')
        return file

    def test_packaged_guard_exact_allowlist(self):
        import importlib.util
        spec = importlib.util.spec_from_file_location('verify_icon_package', ROOT / 'scripts/verify_mirsa_ipa.py')
        verifier = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(verifier)
        for name in NAMES:
            verifier.inspect(self.package(alternate=name, resource=name + '60x60@3x.png', icon_file=name + '60x60'))
        verifier.inspect(self.package(alternate=None))  # production comparison remains supported
        for package in [
            self.package(alternate='MirsaIconUnexpected'),
            self.package(resource='MirsaIconUnexpected60x60@3x.png'),
            self.package(resource=NAME + 'Preview.png'),
            self.package(icon_file=NAME + 'Unexpected'),
            self.package(alternate='MirsaIconDark', icon_file=NAME + '60x60'),
        ]:
            with self.assertRaises(AssertionError):
                verifier.inspect(package)

if __name__ == '__main__':
    unittest.main()
