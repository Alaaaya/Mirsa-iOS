"""Verify all four compact alternate icons while preserving the official primary icon."""
import hashlib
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
        self.assertNotIn('ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES:', config)
        self.assertEqual({p.name for p in (ROOT / 'ios-app/Assets.xcassets').glob('*.appiconset')}, {'AppIcon.appiconset'})

    def test_official_primary_assets_unchanged(self):
        for folder, revision in [('AppIcon', BASELINE)]:
            for p in (ROOT / ('ios-app/Assets.xcassets/' + folder + '.appiconset')).iterdir():
                original = subprocess.check_output(['git', '-C', str(ROOT), 'show', revision + ':' + str(p.relative_to(ROOT))])
                self.assertEqual(hashlib.sha256(p.read_bytes()).digest(), hashlib.sha256(original).digest())

    def test_exact_source_registry(self):
        info = plistlib.loads((ROOT / 'ios-app/Info.plist').read_bytes())
        for scope, suffixes in [('CFBundleIcons', ['60x60']), ('CFBundleIcons~ipad', ['76x76', '83.5x83.5'])]:
            alternates = info[scope]['CFBundleAlternateIcons']
            self.assertEqual(set(alternates), set(NAMES))
            for name in NAMES:
                self.assertNotIn('CFBundleIconName', alternates[name])
                self.assertEqual(alternates[name]['CFBundleIconFiles'], [name + suffix for suffix in suffixes])
            self.assertNotIn('CFBundlePrimaryIcon', info[scope])

    def test_phone_ipad_renditions_no_redundant_preview(self):
        folder = ROOT / 'ios-app/AlternateAppIcons'
        expected = set()
        total = 0
        for name in NAMES:
            for suffix, pixels in [('60x60@2x', 120), ('60x60@3x', 180), ('76x76@2x~ipad', 152), ('83.5x83.5@2x~ipad', 167)]:
                file = folder / (name + suffix + '.png')
                raw = file.read_bytes()
                self.assertEqual(raw[:8], b'\x89PNG\r\n\x1a\n')
                self.assertEqual(struct.unpack('>II', raw[16:24]), (pixels, pixels))
                self.assertEqual(raw[25], 2, 'Opaque RGB PNG avoids palette gradient banding')
                self.assertNotIn(b'tRNS', raw, 'No transparency is required')
                self.assertLess(len(raw), 50_000)
                total += len(raw)
                expected.add(file.name)
        self.assertEqual({p.name for p in folder.iterdir()}, expected)
        self.assertLess(total, 500_000)

class PackagedIconGuardTests(unittest.TestCase):
    def package(self, mutation=None):
        import tempfile
        import zipfile
        import zlib
        info = {'CFBundleExecutable': 'Mirsa'}
        resources = {}
        def png(size):
            def chunk(name, data):
                return struct.pack('>I', len(data)) + name + data + struct.pack('>I', zlib.crc32(name + data))
            return b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', size, size, 8, 2, 0, 0, 0)) + chunk(b'IDAT', zlib.compress((b'\0' + b'\x80' * size * 3) * size)) + chunk(b'IEND', b'')
        for scope, slots in [('CFBundleIcons', [('60x60', '@2x', 120), ('60x60', '@3x', 180)]), ('CFBundleIcons~ipad', [('76x76', '@2x~ipad', 152), ('83.5x83.5', '@2x~ipad', 167)])]:
            info[scope] = {'CFBundleAlternateIcons': {}}
            for name in NAMES:
                info[scope]['CFBundleAlternateIcons'][name] = {'CFBundleIconFiles': list(dict.fromkeys(name + slot[0] for slot in slots))}
                for suffix, scale, pixels in slots:
                    resources[name + suffix + scale + '.png'] = png(pixels)
        if mutation:
            mutation(info, resources)
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        file = pathlib.Path(directory.name) / 'Mirsa.ipa'
        with zipfile.ZipFile(file, 'w') as archive:
            archive.writestr('Payload/Mirsa.app/Info.plist', plistlib.dumps(info))
            archive.writestr('Payload/Mirsa.app/Mirsa', b'\xcf\xfa\xed\xfe')
            for name, data in resources.items():
                archive.writestr('Payload/Mirsa.app/' + name, data)
        return file

    def verifier(self):
        import importlib.util
        spec = importlib.util.spec_from_file_location('verify_icon_package', ROOT / 'scripts/verify_mirsa_ipa.py')
        verifier = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(verifier)
        return verifier

    def test_packaged_guard_real_resources(self):
        self.verifier().inspect(self.package())

    def test_packaged_guard_missing_invalid_and_name_only(self):
        def no_alternates(info, resources):
            info.pop('CFBundleIcons'); info.pop('CFBundleIcons~ipad'); resources.clear()
        self.verifier().inspect(self.package(no_alternates))  # historic production comparison
        def name_only(info, resources):
            info['CFBundleIcons']['CFBundleAlternateIcons'][NAME] = {'CFBundleIconName': NAME}
        def wrong_files(info, resources):
            info['CFBundleIcons']['CFBundleAlternateIcons'][NAME]['CFBundleIconFiles'] = [NAME + 'Fake']
        def ipad_mismatch(info, resources):
            info['CFBundleIcons~ipad']['CFBundleAlternateIcons'].pop(NAME)
        def missing(info, resources): resources.pop(NAME + '60x60@3x.png')
        def corrupt(info, resources): resources[NAME + '60x60@3x.png'] = b'not PNG'
        def wrong_dimensions(info, resources): resources[NAME + '60x60@3x.png'] = resources[NAME + '60x60@2x.png']
        def extra(info, resources): resources[NAME + 'Preview.png'] = b'fake'
        def damaged_crc(info, resources):
            key = NAME + '60x60@3x.png'; resources[key] = resources[key][:-1] + b'x'
        def wrong_registry(info, resources):
            info['CFBundleIcons']['CFBundleAlternateIcons']['MirsaIconUnexpected'] = {}
        for mutation in [name_only, wrong_files, ipad_mismatch, missing, corrupt, wrong_dimensions, extra, damaged_crc, wrong_registry]:
            with self.subTest(mutation=mutation.__name__), self.assertRaises(AssertionError):
                self.verifier().inspect(self.package(mutation))

if __name__ == '__main__':
    unittest.main()
