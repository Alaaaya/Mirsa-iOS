#!/usr/bin/env python3
"""Build only the explicitly authorized inspector source tree, retaining proof."""
import hashlib
import json
import os
from pathlib import Path
import subprocess


def run(*command):
    return subprocess.check_output(command, text=True).strip()


expected = '5a36de51a1d097b801e669773eea145bedd92c3e'
actual = run('git', 'rev-parse', 'HEAD:live-edit')
assert actual == expected, ('unauthorized inspector source tree', actual)
proof_path = Path('live-edit/build-proof.json')
old = json.loads(proof_path.read_text())
asset = 'ios-app/LiveEditAssets/MirsaLiveEdit.dylib'
sources = [name for name in old['files'] if name != asset]
before = {name: hashlib.sha256(Path(name).read_bytes()).hexdigest() for name in sources}
subprocess.run(['bash', 'live-edit/build.sh'], check=True)
subprocess.run(['codesign', '--force', '--sign', '-', '--timestamp=none', asset], check=True)
subprocess.run(['codesign', '--verify', '--strict', asset], check=True)
after = {name: hashlib.sha256(Path(name).read_bytes()).hexdigest() for name in sources}
assert before == after, 'inspector sources changed during build'
subprocess.run(['git', 'diff', '--exit-code', '--', 'live-edit', 'ios-app/Apps/LiveEditText.swift'], check=True)
old['files'] = dict(before, **{asset: hashlib.sha256(Path(asset).read_bytes()).hexdigest()})
proof_path.write_text(json.dumps(old, indent=2)+'\n')
subprocess.run(['python3', 'live-edit/test_source.py'], check=True)
subprocess.run(['git', 'add', '--', asset, str(proof_path)], check=True)
staged = set(run('git', 'diff', '--cached', '--name-only').splitlines())
assert staged == {asset, str(proof_path)}, staged
env = dict(os.environ, GIT_AUTHOR_NAME='Mirsa', GIT_AUTHOR_EMAIL='mirsa@users.noreply.github.com', GIT_COMMITTER_NAME='Mirsa', GIT_COMMITTER_EMAIL='mirsa@users.noreply.github.com')
subprocess.run(['git', 'commit', '-m', 'Build authorized inspector asset from unchanged reviewed source'], check=True, env=env)
out = Path('build/authorized-inspector');out.mkdir(parents=True, exist_ok=True)
(out/'input-proof.json').write_text(json.dumps({'authorizedHandoff':'439d5616c743ff9aae8212796b7b28ca5afd7625','inputTree':expected,'before':before,'after':after,'assetSHA256':old['files'][asset],'assetCommit':run('git','rev-parse','HEAD')},indent=2)+'\n')
with (out/'inspector-asset.patch').open('w') as stream:
    subprocess.run(['git','format-patch','-1','--stdout','--binary'],stdout=stream,check=True)
