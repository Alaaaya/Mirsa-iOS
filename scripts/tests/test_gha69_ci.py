"""The branch artifact workflow must retain every canonical private69 build gate."""
import copy
from pathlib import Path
import unittest
import yaml

ROOT = Path(__file__).resolve().parents[2]


def validate(workflow, canonical):
    if workflow['permissions'] != {'contents': 'read'}:
        raise ValueError('Workflow token must be read-only')
    if set(workflow['on']) != {'workflow_dispatch'}:
        raise ValueError('Manual dispatch only')
    if workflow['env'] != {'MIRSA_RELEASE_BUILD': '8.544.69', 'MIRSA_SKIP_TESTS': '0'}:
        raise ValueError('Wrong version or skipped tests')
    for mode, job in workflow['jobs'].items():
        if job['runs-on'] != 'macos-26':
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
        self.workflow = yaml.safe_load((ROOT / '.github/workflows/precise-build.yml').read_text())
        self.canonical = yaml.safe_load((ROOT / 'codemagic.yaml').read_text())['workflows']['mirsa-69-private']

    def test_canonical_gate_parity(self):
        validate(self.workflow, self.canonical)

    def reject(self, mutate):
        workflow = copy.deepcopy(self.workflow)
        mutate(workflow)
        with self.assertRaises(ValueError):
            validate(workflow, self.canonical)

    def test_reject_paid_runner(self):
        self.reject(lambda w: w['jobs']['build'].update({'runs-on': 'macos-26-xlarge'}))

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
