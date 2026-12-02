"""Signing-only synthetic laboratory. Never authenticates or installs."""
import offline_guard  # Must precede every vendor import.
import hashlib
import json
import os
import plistlib
import shutil
import struct
import sys
import tempfile
from datetime import datetime, timedelta, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT / 'vendor'))
BASE_BUNDLE = 'com.alaa.mirsa.signcheck'
TEAM = 'OFFLINETST'
SIGNED_BUNDLE = BASE_BUNDLE + '.' + TEAM
PROTECTED = frozenset(('com.alaa.mirsa.S72V3W2Y49', 'app.mirsa.katvoice', 'com.alaa.mirsa.setup', 'com.alaa.mirsa'))
SOURCE_FILES = {'Info.plist', 'MirsaSigncheck', 'NOT-INSTALLABLE.txt'}
SIGNED_FILES = SOURCE_FILES | {'_CodeSignature/CodeResources'}


def verify_pins():
    pins = json.loads((ROOT / 'vendor-pins.json').read_text())
    for item in pins['files']:
        if hashlib.sha256((ROOT / item['path']).read_bytes()).hexdigest() != item['sha256']:
            raise ValueError('Upstream source pin mismatch')
    return len(pins['files'])


def future_auth():
    raise offline_guard.OfflineOnlyError('Apple authentication requires separate later approval and implementation')


def future_install():
    raise offline_guard.OfflineOnlyError('Device upload and installation require independent later approval and implementation')


def plan():
    verify_pins()
    return dict(mode='offline-only', bundle=BASE_BUNDLE, synthetic_bundle=SIGNED_BUNDLE,
                authentication_enabled=False, stale_session_allowed=False,
                certificate_api_enabled=False, device_writes_enabled=False,
                handoff_enabled=False, install_enabled=False,
                requires_separate_auth_gate=True, requires_separate_install_gate=True,
                device_valid=False)


def _files(app):
    if app.is_symlink() or any(p.is_symlink() for p in app.rglob('*')):
        raise ValueError('Symlinks are not allowed')
    return {str(p.relative_to(app)) for p in app.rglob('*') if p.is_file()}


def check_source(app):
    if _files(app) != SOURCE_FILES:
        raise ValueError('Only the three own test-app files are accepted')
    info = plistlib.loads((app / 'Info.plist').read_bytes())
    if info.get('CFBundleIdentifier') != BASE_BUNDLE or info.get('CFBundleExecutable') != 'MirsaSigncheck':
        raise ValueError('Only the independent test-app identity is accepted')
    permitted = set(plistlib.loads((ROOT / 'app/Info.plist').read_bytes()))
    if set(info) != permitted:
        raise ValueError('Unexpected Info.plist capabilities or metadata')
    if info != plistlib.loads((ROOT / 'app/Info.plist').read_bytes()):
        raise ValueError('Test-app metadata differs from pinned source')
    data = (app / 'MirsaSigncheck').read_bytes()
    if len(data) < 32 or struct.unpack_from('<IIII', data)[:1] != (0xfeedfacf,):
        raise ValueError('Expected thin arm64 Mach-O executable')
    if struct.unpack_from('<I', data, 4)[0] != 0x0100000c or struct.unpack_from('<I', data, 12)[0] != 2:
        raise ValueError('Expected thin arm64 Mach-O executable')
    return info


def synthetic_identity():
    from cryptography import x509
    from cryptography.hazmat.primitives import hashes, serialization
    from cryptography.hazmat.primitives.asymmetric import rsa
    from cryptography.x509.oid import NameOID
    key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, 'SYNTHETIC OFFLINE TEST, NOT APPLE VALID')])
    now = datetime.now(timezone.utc)
    cert = (x509.CertificateBuilder().subject_name(name).issuer_name(name)
            .public_key(key.public_key()).serial_number(x509.random_serial_number())
            .not_valid_before(now - timedelta(minutes=1)).not_valid_after(now + timedelta(hours=1))
            .add_extension(x509.BasicConstraints(ca=False, path_length=None), critical=True)
            .sign(key, hashes.SHA256()))
    # Ephemeral key stays in RAM. It is not written to artifacts or state.
    return (key.private_bytes(serialization.Encoding.DER, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()),
            cert.public_bytes(serialization.Encoding.DER))


def verify_synthetic(app, expected_cert=None):
    from cryptography import x509
    from cryptography.x509.oid import NameOID
    from mirsa_ashell import coderesources, codesign, sign
    if _files(app) != SIGNED_FILES:
        raise ValueError('Synthetic app has missing or extra files')
    info_bytes = (app / 'Info.plist').read_bytes()
    info = plistlib.loads(info_bytes)
    if info.get('CFBundleIdentifier') != SIGNED_BUNDLE or info.get('CFBundleExecutable') != 'MirsaSigncheck':
        raise ValueError('Unexpected signed test-app identity')
    resources_bytes = (app / '_CodeSignature/CodeResources').read_bytes()
    data = (app / 'MirsaSigncheck').read_bytes()
    nodes = sign.inventory(app)
    if len(nodes) != 1:
        raise ValueError('Nested signing targets are forbidden')
    signer = sign._verify_macho_signature(data, nodes[0], info_bytes, resources_bytes, TEAM)
    if expected_cert is not None and signer != expected_cert:
        raise ValueError('Signer differs from ephemeral test identity')
    cert = x509.load_der_x509_certificate(signer)
    names = cert.subject.get_attributes_for_oid(NameOID.COMMON_NAME)
    if cert.subject != cert.issuer or len(names) != 1 or names[0].value != 'SYNTHETIC OFFLINE TEST, NOT APPLE VALID':
        raise ValueError('Only self-signed synthetic test identities are accepted')
    expected_entitlements = {'application-identifier': TEAM + '.' + SIGNED_BUNDLE,
                             'com.apple.developer.team-identifier': TEAM}
    if codesign.read_entitlements(data) != expected_entitlements:
        raise ValueError('Unexpected test entitlements')
    for section in ('files', 'files2'):
        for rel, entry in plistlib.loads(resources_bytes).get(section, {}).items():
            target = app / rel
            if target.resolve().parent != app.resolve() or not target.is_file():
                raise ValueError('Unexpected resource path')
            actual = coderesources.hash_bundle_file(app, target)
            if isinstance(entry, dict):
                if entry.get('hash') != actual.sha1 or section == 'files2' and entry.get('hash2') != actual.sha256:
                    raise ValueError('Resource seal mismatch')
            elif entry != actual.sha1:
                raise ValueError('Resource seal mismatch')
    return dict(cryptographic_self_check=True, apple_trust=False,
                device_valid=False, installable=False,
                signer_sha256=hashlib.sha256(signer).hexdigest())


def build_synthetic(source, output):
    verify_pins()
    source, output = Path(source), Path(output)
    info = check_source(source)
    output.mkdir(mode=0o700, parents=False, exist_ok=False)
    from mirsa_ashell import archive, cms, sign
    with tempfile.TemporaryDirectory(prefix='synthetic-', dir=output) as temp:
        root = Path(temp)
        app = root / 'Payload/MirsaSigncheck.app'
        shutil.copytree(source, app)
        info['CFBundleIdentifier'] = SIGNED_BUNDLE
        (app / 'Info.plist').write_bytes(plistlib.dumps(info))
        key, cert = synthetic_identity()
        sign.validate_key_certificate(key, cert)
        settings = sign.BundleSigningSettings(
            TEAM, {'application-identifier': TEAM + '.' + SIGNED_BUNDLE,
                   'com.apple.developer.team-identifier': TEAM},
            lambda cds: cms.build_apple_cms(cds, key, cert, []),
            omit_embedded_mobileprovision=True)
        sign.sign_bundle(app, settings)
        result = verify_synthetic(app, cert)
        artifact = output / 'MirsaSigncheck-SYNTHETIC-NOT-INSTALLABLE.zip'
        archive.repack_ipa(root, artifact)
        archive.inspect_ipa(artifact, SIGNED_BUNDLE)
        # Read-back and self-verify exactly the packaged bytes.
        with tempfile.TemporaryDirectory(prefix='readback-', dir=output) as extracted:
            archive.extract_ipa(artifact, extracted, SIGNED_BUNDLE)
            verify_synthetic(Path(extracted) / 'Payload/MirsaSigncheck.app', cert)
        result.update(mode='synthetic-offline-only', artifact=artifact.name,
                      sha256=hashlib.sha256(artifact.read_bytes()).hexdigest(),
                      bundle=SIGNED_BUNDLE, apple_requests=0, device_writes=0,
                      private_key_saved=False, profile_embedded=False)
        (output / 'synthetic-result.json').write_text(json.dumps(result, indent=2) + '\n')
        return result


def main():
    import argparse
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest='command', required=True)
    sub.add_parser('plan')
    sub.add_parser('future-auth')
    sub.add_parser('future-install')
    s = sub.add_parser('synthetic')
    s.add_argument('--app', required=True)
    s.add_argument('--out', required=True)
    args = parser.parse_args()
    if args.command == 'plan':
        result = plan()
    elif args.command == 'future-auth':
        future_auth()
    elif args.command == 'future-install':
        future_install()
    else:
        result = build_synthetic(args.app, args.out)
    print(json.dumps(result, indent=2))


if __name__ == '__main__':
    try:
        main()
    except (ValueError, offline_guard.OfflineOnlyError) as exc:
        # Do not print arbitrary exception payloads or upstream responses.
        print('Offline boundary or input validation refused the operation.', file=sys.stderr)
        sys.exit(2)
