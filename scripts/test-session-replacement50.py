#!/usr/bin/env python3
"""Actual signed simulator install-over-install gate. No Apple authentication claim.

Run from the generated Xcode project after simulator FFI/SDK fixture preparation.
Only a newly created disposable simulator is installed into. Never uninstalls.
"""
import argparse
import copy
import json
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import time
import tempfile
from unittest.mock import patch
import unittest
import uuid


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def validate_receipts(seed, restored, run, builds):
    for proof, phase, result, build, counters in (
        (seed, 'seed', 'SEEDED', builds[0], 'operations=0;validations=0;commits=0;discards=0'),
        (restored, 'restore', 'RESTORED_LOCAL_FIXTURE', builds[1], 'operations=1;validations=1;commits=1;discards=0'),
    ):
        require(proof.get('schema') == 1 and proof.get('scope') == 'synthetic-simulator-only', 'wrong proof scope')
        require(proof.get('run') == run and proof.get('phase') == phase, 'wrong run or phase')
        require(proof.get('result') == result and proof.get('build') == build, 'fixture did not pass on expected build')
        require(proof.get('counters') == counters, 'unexpected restore/seed operation counts')
        require(isinstance(proof.get('identity'), str) and len(proof['identity'].split('|')) == 4, 'missing runtime identity')
        parts = proof.get('process', '').split('|')
        require(len(parts) == 2 and parts[0].isdigit() and int(parts[0]) > 0, 'invalid OS PID')
        uuid.UUID(parts[1])
        uuid.UUID(proof.get('marker', ''))
        require(proof.get('seedBuild') == builds[0], 'original marker build lost')
        require(proof.get('seedPID') == int(seed['process'].split('|')[0]), 'original marker PID lost')
    require(builds[0] != builds[1], 'build identifier must change')
    for field in ('identity', 'marker', 'seedBuild', 'seedPID'):
        require(seed[field] == restored[field], 'preserved marker/identity mismatch')
    require(seed['process'].split('|')[0] != restored['process'].split('|')[0], 'PID did not change')
    require(seed['process'].split('|')[1] != restored['process'].split('|')[1], 'process nonce did not change')


def command(args, *, env=None, log=None, capture_prefix=None, timeout=180):
    require(log is None or capture_prefix is None, 'choose one command transcript format')
    if log is not None:
        with log.open('w') as stream:
            subprocess.run(args, env=env, stdout=stream, stderr=subprocess.STDOUT, check=True, timeout=timeout)
        return b''
    try:
        result = subprocess.run(args, env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                check=True, timeout=timeout)
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as error:
        # These commands run only against disposable synthetic fixtures. Preserve
        # the actual launch diagnostic instead of dropping it behind a traceback.
        if capture_prefix is not None:
            Path(str(capture_prefix) + '-stdout.log').write_bytes(error.stdout or b'')
            Path(str(capture_prefix) + '-stderr.log').write_bytes(error.stderr or b'')
        if error.stderr:
            print(error.stderr.decode(errors='replace'), file=sys.stderr)
        raise
    if capture_prefix is not None:
        Path(str(capture_prefix) + '-stdout.log').write_bytes(result.stdout)
        Path(str(capture_prefix) + '-stderr.log').write_bytes(result.stderr)
    return result.stdout


def signed_identity(app):
    command(['codesign', '--verify', '--deep', '--strict', str(app)])
    entitlements = plistlib.loads(command(['codesign', '-d', '--entitlements', ':-', str(app)]))
    info = plistlib.loads((app / 'Info.plist').read_bytes())
    bundle = info['CFBundleIdentifier']
    team = entitlements['com.apple.developer.team-identifier']
    app_id = entitlements['application-identifier']
    groups = entitlements['keychain-access-groups']
    require(team == 'QASESSION46' and app_id == team + '.' + bundle and groups == [app_id],
            'expected isolated simulator signing identity missing')
    require('UIApplicationSceneManifest' not in info, 'fixture must use its debug-only application delegate')
    return (bundle, team, app_id, tuple(groups)), info['CFBundleVersion']


def wait_receipt(device, bundle, run, phase):
    container = Path(command(['xcrun', 'simctl', 'get_app_container', device, bundle, 'data']).decode().strip())
    receipt = container / 'Library' / 'Application Support' / ('MirsaReplacement50-' + run) / (phase + '-receipt.json')
    deadline = time.monotonic() + 90
    while time.monotonic() < deadline:
        if receipt.exists():
            require(receipt.stat().st_size < 16384, 'oversized public receipt')
            proof = json.loads(receipt.read_text())
            require(not proof.get('result', '').startswith('FAIL:'), 'fixture failed at a bounded internal stage')
            return proof
        time.sleep(0.25)
    raise RuntimeError('timed out waiting for public fixture receipt; no session contents collected')


def actual_gate():
    require(sys.platform == 'darwin', 'actual gate requires Xcode and iOS Simulator on macOS')
    root = Path(__file__).resolve().parents[1]
    os.chdir(root)
    output = root / 'build' / 'SessionReplacement50'
    output.mkdir(parents=True, exist_ok=False)
    run = str(uuid.uuid4()).upper()
    builds = ('850001', '850002')
    devices = json.loads(command(['xcrun', 'simctl', 'list', 'devices', 'available', '-j']))['devices']
    runtime, template = next((runtime, d) for runtime, items in devices.items() for d in items
                             if d['name'].startswith('iPhone') and d.get('isAvailable'))
    apps = []
    identities = []
    for phase, build in zip(('seed', 'replacement'), builds):
        # Two actual xcodebuild invocations. Incremental compilation is fine, but
        # the installed signed products have independently processed versioned plists.
        command(['xcodebuild', '-project', 'Mirsa.xcodeproj', '-scheme', 'Mirsa', '-configuration', 'Debug',
                 '-destination', 'generic/platform=iOS Simulator', '-derivedDataPath', str(output / 'DerivedData'),
                 'build', 'CURRENT_PROJECT_VERSION=' + build, 'CODE_SIGNING_ALLOWED=YES', 'CODE_SIGN_IDENTITY=-',
                 'CODE_SIGN_ENTITLEMENTS=' + str(root / 'scripts/session-reset46-simulator-only.entitlements')],
                log=output / (phase + '-build.log'), timeout=1800)
        app = output / phase / 'Mirsa.app'
        app.parent.mkdir()
        command(['ditto', str(output / 'DerivedData/Build/Products/Debug-iphonesimulator/Mirsa.app'), str(app)])
        # Xcode puts simulator fixture entitlements in a separate simulated
        # section, but its ad-hoc code signature has an empty entitlement set.
        # Sign each copied disposable app explicitly so the signature check
        # below validates real signed entitlements, not an inferred identity.
        command(['codesign', '--force', '--sign', '-', '--entitlements',
                 str(root / 'scripts/session-reset46-simulator-only.entitlements'),
                 '--generate-entitlement-der', str(app)], log=output / (phase + '-sign.log'))
        identity, actual_build = signed_identity(app)
        require(actual_build == build, 'xcodebuild did not create the requested build identifier')
        apps.append(app)
        identities.append(identity)
    require(identities[0] == identities[1], 'signed identity changed between builds')
    bundle = identities[0][0]
    device = command(['xcrun', 'simctl', 'create', 'MirsaReplacement50-' + run,
                      template['deviceTypeIdentifier'], runtime]).decode().strip()
    try:
        command(['xcrun', 'simctl', 'boot', device])
        command(['xcrun', 'simctl', 'bootstatus', device, '-b'], timeout=300)
        proofs = []
        for app, phase in zip(apps, ('seed', 'restore')):
            # This is the operation under test, including the second install.
            # No uninstall, erase, test-runner reinstall, reseed or login occurs.
            command(['xcrun', 'simctl', 'install', device, str(app)])
            env = dict(os.environ, SIMCTL_CHILD_MIRSA_SESSION_RESET_RUN=run,
                       SIMCTL_CHILD_MIRSA_SESSION_RESET_PHASE=phase,
                       SIMCTL_CHILD_MIRSA_SESSION_REPLACEMENT50='1')
            launch = command(['xcrun', 'simctl', 'launch', device, bundle, '-MirsaSessionProcessReset46'],
                             env=env, capture_prefix=output / (phase + '-launch')).decode()
            proof = wait_receipt(device, bundle, run, phase)
            launch_pid = launch.strip().rsplit(':', 1)[-1].strip()
            require(proof['process'].split('|')[0] == launch_pid, 'receipt does not belong to the launched process')
            proofs.append(proof)
            (output / (phase + '-receipt.json')).write_text(json.dumps(proof, indent=2) + '\n')
            command(['xcrun', 'simctl', 'terminate', device, bundle])
        validate_receipts(*proofs, run, builds)
        signed = identities[0]
        require(proofs[0]['identity'] == '|'.join((*signed[:3], signed[3][0])),
                'runtime checked identity does not match signed app entitlements')
        (output / 'proof.json').write_text(json.dumps({
            'passed': True, 'scope': 'synthetic-simulator-only', 'installOverInstall': True,
            'uninstall': False, 'appleAuthenticationValidated': False,
            'source': command(['git', 'rev-parse', 'HEAD']).decode().strip(),
            'seed': proofs[0], 'restored': proofs[1],
        }, indent=2) + '\n')
        print('PASS actual simulator same-app replacement, preserved checked Keychain + container marker; no Apple auth claim')
    finally:
        # Only the disposable simulator created by this invocation is removed.
        subprocess.run(['xcrun', 'simctl', 'shutdown', device], capture_output=True, timeout=60)
        subprocess.run(['xcrun', 'simctl', 'delete', device], capture_output=True, timeout=60)


class CommandDiagnosticsTests(unittest.TestCase):
    def test_success_keeps_launch_pid_and_transcripts(self):
        with tempfile.TemporaryDirectory() as directory:
            prefix = Path(directory) / 'seed-launch'
            result = subprocess.CompletedProcess(['fixture'], 0, b'fixture: 123\\n', b'')
            with patch(__name__ + '.subprocess.run', return_value=result):
                self.assertEqual(command(['fixture'], capture_prefix=prefix), result.stdout)
            self.assertEqual(Path(str(prefix) + '-stdout.log').read_bytes(), result.stdout)
            self.assertEqual(Path(str(prefix) + '-stderr.log').read_bytes(), b'')

    def test_failure_preserves_original_error_and_both_streams(self):
        for error in (
            subprocess.CalledProcessError(1, ['fixture'], output=b'launch output', stderr=b'launch denied'),
            subprocess.TimeoutExpired(['fixture'], 180, output=b'partial output', stderr=b'partial error'),
        ):
            with self.subTest(error=type(error).__name__), tempfile.TemporaryDirectory() as directory:
                prefix = Path(directory) / 'seed-launch'
                with patch(__name__ + '.subprocess.run', side_effect=error), patch(__name__ + '.sys.stderr'):
                    with self.assertRaises(type(error)) as caught:
                        command(['fixture'], capture_prefix=prefix)
                self.assertIs(caught.exception, error)
                self.assertEqual(Path(str(prefix) + '-stdout.log').read_bytes(), error.stdout)
                self.assertEqual(Path(str(prefix) + '-stderr.log').read_bytes(), error.stderr)

    def test_transcript_modes_are_exclusive(self):
        with self.assertRaisesRegex(RuntimeError, 'choose one command transcript format'):
            command(['fixture'], log=Path('unused'), capture_prefix=Path('unused'))


class SignedIdentityTests(unittest.TestCase):
    def identity(self, entitlements):
        with tempfile.TemporaryDirectory() as directory:
            app = Path(directory)
            (app / 'Info.plist').write_bytes(plistlib.dumps({
                'CFBundleIdentifier': 'com.alaa.mirsa', 'CFBundleVersion': '850001'}))
            with patch(__name__ + '.command', side_effect=[b'', plistlib.dumps(entitlements)]):
                return signed_identity(app)

    def test_exact_signed_identity(self):
        result, build = self.identity({
            'com.apple.developer.team-identifier': 'QASESSION46',
            'application-identifier': 'QASESSION46.com.alaa.mirsa',
            'keychain-access-groups': ['QASESSION46.com.alaa.mirsa']})
        self.assertEqual(result, ('com.alaa.mirsa', 'QASESSION46',
                                  'QASESSION46.com.alaa.mirsa', ('QASESSION46.com.alaa.mirsa',)))
        self.assertEqual(build, '850001')

    def test_missing_signed_entitlements_rejected(self):
        expected = {'com.apple.developer.team-identifier': 'QASESSION46',
                    'application-identifier': 'QASESSION46.com.alaa.mirsa',
                    'keychain-access-groups': ['QASESSION46.com.alaa.mirsa']}
        for key in expected:
            with self.subTest(key=key), self.assertRaises(KeyError):
                self.identity({k: v for k, v in expected.items() if k != key})
        with self.assertRaises(KeyError):
            self.identity({})

    def test_mismatched_signed_identity_rejected(self):
        expected = {'com.apple.developer.team-identifier': 'QASESSION46',
                    'application-identifier': 'QASESSION46.com.alaa.mirsa',
                    'keychain-access-groups': ['QASESSION46.com.alaa.mirsa']}
        for key, value in (('com.apple.developer.team-identifier', 'OTHERTEAM'),
                           ('application-identifier', 'QASESSION46.other.bundle'),
                           ('keychain-access-groups', ['OTHERTEAM.com.alaa.mirsa'])):
            with self.subTest(key=key), self.assertRaisesRegex(RuntimeError, 'expected isolated simulator signing identity missing'):
                self.identity(dict(expected, **{key: value}))


class ReceiptTests(unittest.TestCase):
    def setUp(self):
        self.run = str(uuid.uuid4()).upper()
        self.builds = ('850001', '850002')
        self.seed = dict(schema=1, scope='synthetic-simulator-only', run=self.run, phase='seed', result='SEEDED',
                         build=self.builds[0], seedBuild=self.builds[0], seedPID=123, identity='bundle|team|app|group',
                         marker=str(uuid.uuid4()), process='123|' + str(uuid.uuid4()),
                         counters='operations=0;validations=0;commits=0;discards=0')
        self.restored = dict(self.seed, phase='restore', result='RESTORED_LOCAL_FIXTURE', build=self.builds[1],
                             process='456|' + str(uuid.uuid4()), counters='operations=1;validations=1;commits=1;discards=0')

    def test_valid(self):
        validate_receipts(self.seed, self.restored, self.run, self.builds)

    def test_reject_corrupt_or_reseeded_proof(self):
        changes = dict(schema=2, scope='physical', run=str(uuid.uuid4()), phase='seed', result='SEEDED',
                       build=self.builds[0], seedBuild=self.builds[1], seedPID=456, identity='changed',
                       marker=str(uuid.uuid4()), process=self.seed['process'],
                       counters='operations=0;validations=0;commits=0;discards=0')
        for field, value in changes.items():
            with self.subTest(field=field), self.assertRaises((RuntimeError, ValueError)):
                modified = copy.deepcopy(self.restored)
                modified[field] = value
                validate_receipts(self.seed, modified, self.run, self.builds)

    def test_reject_same_build_pair(self):
        with self.assertRaises(RuntimeError):
            validate_receipts(self.seed, self.restored, self.run, (self.builds[0], self.builds[0]))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--self-test', action='store_true', help='portable public-proof validation regression only')
    args = parser.parse_args()
    if args.self_test:
        unittest.main(argv=[sys.argv[0]])
    else:
        actual_gate()
