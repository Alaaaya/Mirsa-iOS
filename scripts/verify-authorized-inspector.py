#!/usr/bin/env python3
"""Require the authorized immutable inspector sources and matching native proof."""
import hashlib,json,pathlib,subprocess,sys
ROOT=pathlib.Path(__file__).resolve().parents[1]
SOURCE='11fc2d1fcea66c554c84e4fd76aa0560c154e8c6'
EXPECTED={'live-edit/LiveEdit.m': '0fbcf2ff49ccad0c8597951061a8bc23ad3252ad77187f59f89d31a98468c102', 'live-edit/Strings.inc': 'ed0d64423d29e26c0bd5ac777d365f72d2dbde8dc768b9cd3968f76d509ac40a', 'live-edit/strings.json': 'b472cc4390f00095a5c99733709c67e3372e40589dbb66fd7572452b265c79c3', 'live-edit/build.sh': '4e478b9e498ea3b26e842507ae8f45452bc6dc046e28705398e687359d666b9a', 'live-edit/Tests.m': 'fac87946b661f371d49e1907955f1f87e5aa3e4bc30cc641615ad0314513dba3', 'live-edit/test_source.py': 'f89ab94799f2702781ea76955f51a4ae9d30ded0f43fc3ea8e7c856dfed26ef5'}
for name,digest in EXPECTED.items():
    assert hashlib.sha256((ROOT/name).read_bytes()).hexdigest()==digest,('authorized source mismatch',name)
if '--source-only' not in sys.argv:
    proof=json.loads((ROOT/'live-edit/build-proof.json').read_text())
    assert proof['sourceCommit']==SOURCE
    required=set(list(EXPECTED)[:4]+['ios-app/LiveEditAssets/MirsaLiveEdit.dylib'])
    assert set(proof['files'])==required, 'proof must cover all five original build inputs and output'
    for name,digest in proof['files'].items():
        assert hashlib.sha256((ROOT/name).read_bytes()).hexdigest()==digest,name
    subprocess.run([sys.executable,str(ROOT/'live-edit/test_source.py')],cwd=ROOT,check=True)
    out=ROOT/'build/authorized-inspector'
    out.mkdir(parents=True,exist_ok=True)
    (out/'build-proof.json').write_bytes((ROOT/'live-edit/build-proof.json').read_bytes())
print('Authorized inspector source identity verified',SOURCE)
