"""The branch artifact workflow must retain every canonical private69 build gate."""
import copy
from pathlib import Path
import unittest
import yaml

ROOT = Path(__file__).resolve().parents[2]

OTA_RUNTIME_SCRIPT = "# OTA candidates carry the byte-exact production generic and a Foundation-only\n# runtime regression harness. Existing UI candidates retain their original path.\nif grep -Fxq '// MIRSA_OTA_WATCHDOG_PRECOMMIT_V1' build/precommit/MirsaTheme69UITests.swift; then\n  xcrun --sdk macosx swiftc -swift-version 5 -parse-as-library -module-name Watchdog69Regression -target arm64-apple-macosx14.0 build/precommit/MirsaTheme69UITests.swift -o build/precommit/watchdog-runtime\n  nm build/precommit/Theme69Precommit.o > build/precommit/object-symbols.txt\n  grep 'OTAUploadWatchdog' build/precommit/object-symbols.txt\n  python3 - <<'PYRUNTIME'\nimport json, pathlib, subprocess\nresult = subprocess.run(['build/precommit/watchdog-runtime'], text=True, stdout=subprocess.PIPE,\n                        stderr=subprocess.STDOUT, timeout=30)\npathlib.Path('build/precommit/watchdog-runtime.log').write_text(result.stdout)\nprint(result.stdout, end='')\nresult.check_returncode()\nproof = json.loads(pathlib.Path('build/precommit/watchdog-runtime.json').read_text())\nif proof.get('status') != 'PASS' or proof.get('testCount') != 11 or proof.get('raceIterations') != 20:\n    raise SystemExit('Incomplete OTA watchdog runtime regressions')\nPYRUNTIME\n  shasum -a 256 build/precommit/watchdog-runtime >> build/precommit/SHA256SUMS\nfi\n"


def validate(workflow, canonical):
    if workflow['permissions'] != {'contents': 'read'}:
        raise ValueError('Workflow token must be read-only')
    if set(workflow['on']) != {'workflow_call'}:
        raise ValueError('Only exact-commit reusable workflow calls are permitted')
    if workflow['env'] != {'MIRSA_RELEASE_BUILD': '8.544.70', 'MIRSA_SKIP_TESTS': '0'}:
        raise ValueError('Wrong version or skipped tests')
    for mode, job in workflow['jobs'].items():
        if job['runs-on'] != 'macos-15':
            raise ValueError('Only the standard free macOS runner is permitted')
        if "github.ref == 'refs/heads/mirsa69-hark-themes'" not in job['if']:
            raise ValueError('Wrong branch')
        if f"inputs.mode == '{mode}'" not in job['if']:
            raise ValueError('Wrong dispatch mode')
    build_steps = workflow['jobs']['build']['steps']
    for original in canonical['scripts']:
        expected = original['script'].replace(
            "printf 'GITHUB_RUN_NUMBER=%s\\nGITHUB_RUN_ATTEMPT=1\\nMIRSA_SKIP_TESTS=0\\n' \"$BUILD_NUMBER\" >> \"$CM_ENV\"",
            'test "$MIRSA_SKIP_TESTS" = 0',
        ).replace('$CM_ENV', '$GITHUB_ENV')
        matches = [s for s in build_steps if s.get('name') == original['name']]
        if len(matches) != 1 or matches[0]['run'] != expected:
            raise ValueError('Missing or modified canonical gate: ' + original['name'])
    compile_step = next(s for s in workflow['jobs']['precommit']['steps'] if 'CANDIDATE_B64' in s.get('env', {}))
    for required in ('swiftc -c -whole-module-optimization', '0xfeedfacf, 0x100000c, 1', "hashlib.sha256(raw).hexdigest()", 'uitests/MirsaUILanguages.swift'):
        if required not in compile_step['run']:
            raise ValueError('Not an exact-source native object compile')
    if 'secrets.' in str(workflow):
        raise ValueError('No secrets may be passed to this artifact pipeline')
    for job in workflow['jobs'].values():
        for step in job['steps']:
            if step.get('uses') == 'actions/upload-artifact@v4' and step['with']['retention-days'] != 3:
                raise ValueError('Artifact retention changed')


class GitHubArtifact69Tests(unittest.TestCase):
    def setUp(self):
        self.workflow = yaml.safe_load((ROOT / '.github/workflows/mirsa69-artifact.yml').read_text())
        self.canonical = yaml.safe_load((ROOT / 'codemagic.yaml').read_text())['workflows']['mirsa-69-private']


    def test_registered_dispatcher_preserves_legacy_and_routes_exact_commit(self):
        import subprocess
        original = yaml.safe_load(subprocess.check_output([
            'git', 'show', 'c3ca860142605c7a2b45adbb9f34e624a94e6f16:.github/workflows/precise-build.yml'
        ], cwd=ROOT, text=True))
        dispatcher = yaml.safe_load((ROOT / '.github/workflows/precise-build.yml').read_text())
        expected = copy.deepcopy(original['jobs']['build'])
        expected['if'] = "${{ github.ref != 'refs/heads/mirsa69-hark-themes' && (github.event_name == 'push' || inputs.mode == 'legacy') }}"
        self.assertEqual(dispatcher['jobs']['build'], expected)
        # PyYAML 1.1 parses legacy unquoted `on` as True; retain those bytes verbatim.
        self.assertEqual(dispatcher[True]['push'], original[True]['push'])
        self.assertEqual(dispatcher[True]['workflow_dispatch']['inputs']['compile_only'],
                         original[True]['workflow_dispatch']['inputs']['compile_only'])
        self.assertEqual(dispatcher['permissions'], original['permissions'])
        self.assertEqual(dispatcher['jobs']['mirsa69'], {
            'if': "${{ github.ref == 'refs/heads/mirsa69-hark-themes' && inputs.compile_only != true && (inputs.mode == 'build' || inputs.mode == 'precommit') }}",
            'uses': './.github/workflows/mirsa69-artifact.yml',
            'with': {k: '${{ inputs.' + k + ' }}' for k in ('mode', 'candidate_b64', 'candidate_sha256')},
        })
        self.assertEqual(set(self.workflow['on']['workflow_call']['inputs']),
                         {'mode', 'candidate_b64', 'candidate_sha256'})
        self.assertEqual(self.workflow['on']['workflow_call']['inputs']['mode']['type'], 'string')

    def test_workflow_shell_and_embedded_python_compile(self):
        import ast
        import subprocess
        for job in self.workflow['jobs'].values():
            for step in job['steps']:
                script = step.get('run')
                if not script:
                    continue
                result = subprocess.run(['bash', '-n'], input=script, text=True, capture_output=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                lines = script.splitlines()
                for i, line in enumerate(lines):
                    if "<<'PY" in line:
                        marker = line.split("<<'", 1)[1].split("'", 1)[0]
                        end = lines.index(marker, i + 1)
                        ast.parse('\n'.join(lines[i + 1:end]), filename=step['name'] + '/' + marker)


    def test_fallback_changes_only_label_and_strict_compatibility_gate(self):
        import subprocess
        previous = yaml.safe_load(subprocess.check_output([
            'git', 'show', '32d1543d990f7578044ea2ce3c641fe8bd582055:.github/workflows/mirsa69-artifact.yml'
        ], cwd=ROOT, text=True))
        current = copy.deepcopy(self.workflow)
        # This authorized extension is precommit-only. Remove only the exact
        # pinned new step before retaining the historical comparison.
        runtime_step = current['jobs']['precommit']['steps'].pop(4)
        self.assertEqual(runtime_step, {'name': 'Run exact OTA watchdog native runtime regressions when supplied',
                                        'run': OTA_RUNTIME_SCRIPT})
        for name, job in current['jobs'].items():
            self.assertEqual(job['runs-on'], 'macos-15')
            job['runs-on'] = 'macos-26'
            step = job['steps'].pop(2)
            self.assertEqual(step['name'], 'Verify native ARM64 Xcode 26 and complete simulator compatibility')
            self.assertIn('runner-compatibility.json', step['run'])
        # Build number bump only (8.544.69 published): the historical baseline
        # differs from the current workflow solely in MIRSA_RELEASE_BUILD.
        self.assertEqual(current['env']['MIRSA_RELEASE_BUILD'], '8.544.70')
        current['env']['MIRSA_RELEASE_BUILD'] = previous['env']['MIRSA_RELEASE_BUILD']
        self.assertEqual(current, previous)
        for path in ('.github/workflows/precise-build.yml', 'codemagic.yaml',
                     'live-edit/build-proof.json', 'live-edit/test_source.py', 'scripts/run-theme-uitests69.py'):
            raw = (ROOT / path).read_bytes()
            if path == '.github/workflows/precise-build.yml':
                extension = b"  mirsa69-private-device:\n    if: ${{ github.ref == 'refs/heads/mirsa69-hark-themes' && inputs.compile_only != true && inputs.mode == 'private-device' }}\n    uses: ./.github/workflows/mirsa69-private-device.yml\n    with:\n      mode: ${{ inputs.mode }}\n"
                self.assertTrue(raw.endswith(extension))
                self.assertEqual(raw.count(b'options: [legacy, precommit, build, private-device]'), 1)
                raw = raw[:-len(extension)].replace(b'options: [legacy, precommit, build, private-device]', b'options: [legacy, precommit, build]')
            if path == 'codemagic.yaml':
                # Only the private69 build number moved from 8.544.69 to 8.544.70.
                self.assertEqual(raw.count(b'MIRSA_RELEASE_BUILD: 8.544.70\n'), 1)
                raw = raw.replace(b'MIRSA_RELEASE_BUILD: 8.544.70\n', b'MIRSA_RELEASE_BUILD: 8.544.69\n')
            self.assertEqual(raw, subprocess.check_output([
                'git', 'show', '32d1543d990f7578044ea2ce3c641fe8bd582055:' + path], cwd=ROOT))

    def test_fallback_compatibility_fails_closed_on_host_sdk_or_runtime_mismatch(self):
        import json
        import os
        import tempfile
        from unittest.mock import patch
        script = self.workflow['jobs']['build']['steps'][2]['run']
        code = compile(script.split("<<'PYCOMPAT'\n", 1)[1].split('\nPYCOMPAT', 1)[0], '<compatibility>', 'exec')
        runtime = 'com.apple.CoreSimulator.SimRuntime.iOS-26-2'
        inventory = {'runtimes': [{'identifier': runtime, 'version': '26.2', 'isAvailable': True}],
                     'devices': {runtime: [{'name': 'iPhone 17', 'isAvailable': True}]}}
        cases = [('Darwin', 'arm64', 'Xcode 26.3\nBuild version 17C529', '26.2', inventory, True),
                 ('Darwin', 'x86_64', 'Xcode 26.3', '26.2', inventory, False),
                 ('Linux', 'arm64', 'Xcode 26.3', '26.2', inventory, False),
                 ('Darwin', 'arm64', 'Xcode 16.4', '26.2', inventory, False),
                 ('Darwin', 'arm64', 'Xcode 26.3', '18.5', inventory, False),
                 ('Darwin', 'arm64', 'Xcode 26.3', 'invalid', inventory, False),
                 ('Darwin', 'arm64', 'Xcode 26.3', '26.2', {'runtimes': [], 'devices': {}}, False)]
        old_cwd = Path.cwd()
        for system, arch, xcode, sdk, inv, accepted in cases:
            with self.subTest(system=system, arch=arch, xcode=xcode, sdk=sdk, accepted=accepted):
                def output(args, text):
                    if args == ('xcodebuild', '-version'):
                        return xcode
                    if args[0:2] == ('xcrun', '--sdk'):
                        return sdk
                    if args == ('xcrun', 'simctl', 'list', '--json'):
                        return json.dumps(inv)
                    raise AssertionError(args)
                with tempfile.TemporaryDirectory() as folder, patch('platform.system', return_value=system), \
                     patch('platform.machine', return_value=arch), patch('subprocess.check_output', side_effect=output), \
                     patch('builtins.print'):
                    try:
                        os.chdir(folder)
                        if accepted:
                            exec(code, {})
                            self.assertTrue(Path('build/ffi69/runner-compatibility.json').is_file())
                        else:
                            with self.assertRaises(ValueError):
                                exec(code, {})
                            self.assertFalse(Path('build/ffi69/runner-compatibility.json').exists())
                    finally:
                        os.chdir(old_cwd)


    def test_ota_precommit_extension_preserves_full_build_and_ui_compile(self):
        import subprocess
        baseline = yaml.safe_load(subprocess.check_output([
            'git', 'show', 'bc50dd5b7a27ff58e2d4b7b2fad27836e00572ae:.github/workflows/mirsa69-artifact.yml'
        ], cwd=ROOT, text=True))
        self.assertEqual(self.workflow['jobs']['build'], baseline['jobs']['build'])
        current = copy.deepcopy(self.workflow)
        step = current['jobs']['precommit']['steps'].pop(4)
        self.assertEqual(step, {'name': 'Run exact OTA watchdog native runtime regressions when supplied',
                                'run': OTA_RUNTIME_SCRIPT})
        # Build number bump only (8.544.69 published): the historical baseline
        # differs from the current workflow solely in MIRSA_RELEASE_BUILD.
        self.assertEqual(current['env']['MIRSA_RELEASE_BUILD'], '8.544.70')
        current['env']['MIRSA_RELEASE_BUILD'] = baseline['env']['MIRSA_RELEASE_BUILD']
        self.assertEqual(current, baseline)
        self.assertIn('swiftc -swift-version 5 -parse-as-library', OTA_RUNTIME_SCRIPT)
        self.assertIn("result.check_returncode()", OTA_RUNTIME_SCRIPT)
        self.assertIn("timeout=30", OTA_RUNTIME_SCRIPT)
        self.assertIn("proof.get('testCount') != 11", OTA_RUNTIME_SCRIPT)

    def test_private_device_exception_preserves_all_other_gates(self):
        private = yaml.safe_load((ROOT / '.github/workflows/mirsa69-private-device.yml').read_text())
        self.assertEqual(private['permissions'], self.workflow['permissions'])
        self.assertEqual(private['env'], self.workflow['env'])
        self.assertEqual(private['on'], {'workflow_call': {'inputs': {'mode': {'type': 'string', 'required': True}}}})
        self.assertEqual(private['concurrency'], self.workflow['concurrency'])
        self.assertEqual(set(private['jobs']), {'build'})
        current = copy.deepcopy(private['jobs']['build'])
        self.assertEqual(current['if'], "${{ github.ref == 'refs/heads/mirsa69-hark-themes' && inputs.mode == 'private-device' }}")
        current['if'] = self.workflow['jobs']['build']['if']
        report = current['steps'].pop(0)
        self.assertEqual(report['name'], 'Explicit owner private .69 simulator and UI exception, NOT VERIFIED')
        self.assertIn('NOT RUN, UNVERIFIED', report['run'])
        self.assertIn('ownerDeviceAcceptance', report['run'])
        for step in current['steps']:
            if step.get('uses') == 'actions/upload-artifact@v4':
                suffix = '\nbuild/private69-ui-acceptance.json'
                self.assertTrue(step['with']['path'].endswith(suffix))
                step['with']['path'] = step['with']['path'][:-len(suffix)]
        expected = copy.deepcopy(self.workflow['jobs']['build'])
        name = 'Full app simulator Rust and four theme UI tests, exact device FFI restoration'
        self.assertEqual(sum(s.get('name') == name for s in expected['steps']), 1)
        expected['steps'] = [s for s in expected['steps'] if s.get('name') != name]
        self.assertEqual(current, expected)

    def test_canonical_gate_parity(self):
        validate(self.workflow, self.canonical)

    def reject(self, mutate):
        workflow = copy.deepcopy(self.workflow)
        mutate(workflow)
        with self.assertRaises(ValueError):
            validate(workflow, self.canonical)

    def test_reject_paid_runner(self):
        self.reject(lambda w: w['jobs']['build'].update({'runs-on': 'macos-15-xlarge'}))

    def test_reject_write_token(self):
        self.reject(lambda w: w['permissions'].update({'contents': 'write'}))

    def test_reject_skips(self):
        self.reject(lambda w: w['env'].update({'MIRSA_SKIP_TESTS': '1'}))

    def test_reject_missing_identity_or_runtime_gate(self):
        for name in ('Verify exact private .69 parent, required extension and source identity',
                     'Build application',
                     'Full app simulator Rust and four theme UI tests, exact device FFI restoration'):
            with self.subTest(name=name):
                self.reject(lambda w: w['jobs']['build'].update({'steps': [s for s in w['jobs']['build']['steps'] if s.get('name') != name]}))

    def test_reject_parse_instead_of_compile(self):
        def mutate(w):
            step = next(s for s in w['jobs']['precommit']['steps'] if 'CANDIDATE_B64' in s.get('env', {}))
            step['run'] = step['run'].replace('swiftc -c -whole-module-optimization', 'swiftc -frontend -parse')
        self.reject(mutate)


if __name__ == '__main__':
    unittest.main()
