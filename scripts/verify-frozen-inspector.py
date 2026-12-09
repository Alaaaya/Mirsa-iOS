#!/usr/bin/env python3
"""Verify the explicitly retained old binary, never claim a build of current sources."""
import hashlib,json,pathlib,subprocess,tempfile
ROOT=pathlib.Path(__file__).resolve().parents[1]
# Authorized Dec 10: pin the unchanged inspector shipped in delivered .44.
# .44 IPA SHA256 e0c5e2d20af60f436a777aa8662c3aa69371d91f31a61a8bb413be197848d9c9.
# Its bundled dylib matches this immutable source/proof snapshot and current asset.
SOURCE='942fc1c26c61d9f5a00678131d1f95fb0969c593'
ASSET='ios-app/LiveEditAssets/MirsaLiveEdit.dylib'
EXPECTED='d88039b80bc2ddd21c328c909f5e1a6e678902511cbc01e5048579d9334224eb'
def git(*args):return subprocess.check_output(['git',*args],cwd=ROOT)
# CI checkout is shallow. Fetch only the exact immutable historical commit when absent.
if subprocess.run(['git','cat-file','-e',SOURCE+':live-edit/build-proof.json'],cwd=ROOT,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL).returncode:
    subprocess.run(['git','fetch','--no-tags','--depth=1','origin',SOURCE],cwd=ROOT,check=True,timeout=120)
original=git('show',SOURCE+':live-edit/build-proof.json')
assert (ROOT/'live-edit/build-proof.json').read_bytes()==original,'Retained original proof was modified'
proof=json.loads(original)
for path,digest in proof['files'].items():
    assert hashlib.sha256(git('show',SOURCE+':'+path)).hexdigest()==digest,(SOURCE,path)
assert proof['files'][ASSET]==EXPECTED
assert hashlib.sha256((ROOT/ASSET).read_bytes()).hexdigest()==EXPECTED
# Execute the unchanged nine historical gates against their actual historical source/proof.
# This is old-source validation, NOT validation of the newer inspector source currently checked out.
with tempfile.TemporaryDirectory(prefix='mirsa-frozen-inspector-') as tmp:
    snapshot=pathlib.Path(tmp)
    paths=git('ls-tree','-r','--name-only',SOURCE,'--','live-edit','ios-app/Apps','.github/workflows').decode().splitlines()
    paths.append(ASSET)
    for path in paths:
        output=snapshot/path;output.parent.mkdir(parents=True,exist_ok=True)
        output.write_bytes(git('show',SOURCE+':'+path))
    subprocess.run(['python3',str(snapshot/'live-edit/test_source.py')],cwd=snapshot,check=True)
out=ROOT/'build/frozen-inspector';out.mkdir(parents=True,exist_ok=True)
(out/'original-build-proof.json').write_bytes(original)
(out/'retained-asset-proof.json').write_text(json.dumps({
    'authorization':'User explicitly retained previously built known inspector unchanged for this keyboard candidate; new-source build deferred to following candidate.',
    'binarySourceCommit':SOURCE,'binarySHA256':EXPECTED,'newInspectorBuilt':False,
    'currentInspectorSourceTree':git('rev-parse','HEAD:live-edit').decode().strip(),
    'oldInspectorSourceTree':git('rev-parse',SOURCE+':live-edit').decode().strip(),
    'scope':'Exact old binary and original matching proof verified, all nine historical source gates executed. No claim that this binary matches newer checked-out inspector sources. No new inspector simulator/device execution.'
},indent=2)+'\n')
print('Retained inspector SHA256',EXPECTED,'from',SOURCE,'unchanged. New source build explicitly skipped.')
