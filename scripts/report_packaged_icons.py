"""Read-only compile evidence. Never launches the app, signs in, or accesses a device."""
import hashlib
import json
import pathlib
import plistlib
import subprocess
import sys
import zipfile

from verify_mirsa_ipa import ALTERNATE_ICONS, inspect


def report(ipa, destination):
    destination.mkdir(parents=True, exist_ok=True)
    result = {'ipa_bytes': ipa.stat().st_size, 'ipa_sha256': hashlib.sha256(ipa.read_bytes()).hexdigest(),
              'measurement': 'ZIP entry compressed/uncompressed bytes for actual loose PNGs. Shared Assets.car is reported separately, never attributed per alternate.',
              'icons': {}, 'previews': {}, 'resources': []}
    (destination / 'report.json').write_text(json.dumps(result, indent=2) + '\n')
    with zipfile.ZipFile(ipa) as archive:
        assert archive.testzip() is None, 'ZIP CRC failure'
        app = 'Payload/Mirsa.app/'
        info = plistlib.loads(archive.read(app + 'Info.plist'))
        (destination / 'compiled-Info.plist').write_bytes(plistlib.dumps(info))
        for member in archive.infolist():
            filename = member.filename.removeprefix(app)
            if '/' in filename or not member.filename.startswith(app):
                continue
            if filename == 'Assets.car' or filename.startswith(('AppIcon', 'MirsaIcon')):
                raw = archive.read(member)
                (destination / filename).write_bytes(raw)
                record = {'file': filename, 'compressed': member.compress_size, 'uncompressed': member.file_size,
                          'sha256': hashlib.sha256(raw).hexdigest()}
                result['resources'].append(record)
                for name in sorted(ALTERNATE_ICONS):
                    if filename.startswith(name):
                        result['icons'].setdefault(name, {'compressed': 0, 'uncompressed': 0, 'files': []})
                        bucket = result['icons'][name]
                        bucket['compressed'] += member.compress_size
                        bucket['uncompressed'] += member.file_size
                        bucket['files'].append(filename)
        # Save raw metadata/files and byte accounting BEFORE any semantic validation.
        (destination / 'report.json').write_text(json.dumps(result, indent=2) + '\n')
        car = destination / 'Assets.car'
        if sys.platform == 'darwin' and car.exists():
            with (destination / 'assetutil.json').open('w') as output:
                subprocess.run(['xcrun', 'assetutil', '--info', str(car)], stdout=output, check=True)
        assert sys.platform == 'darwin', 'Authoritative native PNG decoding requires macOS; structural-only report is not verification'
        inspect(ipa)
        assert set(result['icons']) == ALTERNATE_ICONS
        for name, bucket in result['icons'].items():
            assert len(bucket['files']) == 4, name
        # Mirror the existing Swift picker lookup, which uses the phone registry on
        # either idiom. @2x/@3x actual resources are reused, not separate previews.
        phone = info['CFBundleIcons']
        entries = {'Default': phone['CFBundlePrimaryIcon'], **phone['CFBundleAlternateIcons']}
        for name, entry in entries.items():
            candidates = [record['file'] for record in result['resources']
                          if any(record['file'].startswith(base + '@') and record['file'].endswith('.png')
                                 for base in entry.get('CFBundleIconFiles', []))]
            assert candidates, ('No real preview rendition', name, entry)
            result['previews'][name] = candidates
        if sys.platform == 'darwin':
            logs = []
            for record in result['resources']:
                if not record['file'].endswith('.png'):
                    continue
                file = destination / record['file']
                # sips performs a genuine native image decode/re-encode without
                # running UIKit, the app, simulator, or any device/auth operation.
                decoded = destination / ('decoded-' + record['file'])
                try:
                    proc = subprocess.run(['sips', '-s', 'format', 'png', str(file), '--out', str(decoded)],
                                          text=True, capture_output=True, check=True)
                    assert decoded.is_file() and decoded.stat().st_size > 32, file
                    props = subprocess.run(['sips', '-g', 'pixelWidth', '-g', 'pixelHeight', '-g', 'hasAlpha', str(decoded)],
                                           text=True, capture_output=True, check=True)
                    logs.append(proc.stdout + props.stdout)
                finally:
                    decoded.unlink(missing_ok=True)
            (destination / 'native-image-decode.txt').write_text('\n'.join(logs))
            native = subprocess.run(['swift', str(pathlib.Path(__file__).with_name('verify_icon_pngs.swift'))] +
                                    [str(destination / r['file']) for r in result['resources'] if r['file'].endswith('.png')],
                                    text=True, capture_output=True, check=True)
            (destination / 'native-image-pixels.txt').write_text(native.stdout + native.stderr)
        result['native_pixel_verified'] = True
        result['static_verified'] = True
        (destination / 'report.json').write_text(json.dumps(result, indent=2) + '\n')
        print(json.dumps(result, indent=2))


if __name__ == '__main__':
    report(pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]))
