#!/usr/bin/env python3
"""Require the authorized immutable inspector sources and matching native proof."""
import hashlib,json,pathlib,subprocess,sys
ROOT=pathlib.Path(__file__).resolve().parents[1]
SOURCE='c980def4c6edde2858225ea2852250bcd9de93ee'
EXPECTED={'live-edit/LiveEdit.m': '1ea1c251ab68dc0794b03dbb50ff7f7290b83cbcdea24ab67ab48f8158d455ca', 'live-edit/Strings.inc': 'e32749b5fb1cc2853d5d27d5001f29ddf143c68dcf3c117a309ae137e5b99d64', 'live-edit/strings.json': '180d0ff07332cff6ff1b89ca276781b42b5c98c77626d0c748d192a1cf2c4dea', 'live-edit/build.sh': '4e478b9e498ea3b26e842507ae8f45452bc6dc046e28705398e687359d666b9a', 'live-edit/Tests.m': '5eebcef0bbc754213f16ef0eb6d3afe935d38e0c8a0ea813759dc30d12deabd5', 'live-edit/test_source.py': 'f89ab94799f2702781ea76955f51a4ae9d30ded0f43fc3ea8e7c856dfed26ef5', 'live-edit/simulator-tests.sh': '2b72c405ccd80261f0b7c6d9cd53bc511413bd45d0f9b7d91c05efdc14085df8'}
for name,digest in EXPECTED.items():
    assert hashlib.sha256((ROOT/name).read_bytes()).hexdigest()==digest,('authorized source mismatch',name)
if '--source-only' not in sys.argv:
    proof=json.loads((ROOT/'live-edit/build-proof.json').read_text())
    assert proof['sourceCommit']==SOURCE
    required=set(list(EXPECTED)[:4]+['ios-app/LiveEditAssets/MirsaLiveEdit.dylib'])
    assert set(proof['files'])==required, 'proof must cover all five original build inputs and output'
    for name,digest in proof['files'].items():
        assert hashlib.sha256((ROOT/name).read_bytes()).hexdigest()==digest,name
    for language in ('en','ar'):
        entry=proof['simulator'][language]
        log=(ROOT/entry['log']).read_bytes()
        assert hashlib.sha256(log).hexdigest()==entry['sha256'],language
        result=json.loads(log[log.index(b'{'):])
        assert result['language']==language and result['passed']==1 and result['checks']==250 and result['failures']==[],language
    subprocess.run([sys.executable,str(ROOT/'live-edit/test_source.py')],cwd=ROOT,check=True)
    out=ROOT/'build/authorized-inspector'
    out.mkdir(parents=True,exist_ok=True)
    (out/'build-proof.json').write_bytes((ROOT/'live-edit/build-proof.json').read_bytes())
print('Authorized inspector source identity verified',SOURCE)
