#!/usr/bin/env python3
import pathlib,zipfile,plistlib,hashlib,json,os
old=pathlib.Path('build/Mirsa.ipa')
new=pathlib.Path('build/Mirsa-Setup.ipa')
expected=hashlib.sha256(old.read_bytes()).hexdigest()
recorded=pathlib.Path('build/device.sha256').read_text().split()[0]
assert expected==recorded, 'Compiled IPA digest differs from build receipt'
revision=pathlib.Path('build/source-revision.txt').read_text().strip()
assert len(revision)==40
if os.environ.get('GITHUB_SHA'): assert revision==os.environ['GITHUB_SHA']
with zipfile.ZipFile(old) as a,zipfile.ZipFile(new) as b:
    assert a.testzip() is None and b.testzip() is None
    an={i.filename for i in a.infolist() if not i.is_dir()}
    bn={i.filename for i in b.infolist() if not i.is_dir()}
    resource='Payload/Mirsa.app/MirsaEmbedded46.ipa'
    assert resource not in an, 'Embedded resource leaked into ordinary Mirsa build'
    assert an | {resource} == bn, (an-bn,bn-an)
    embedded=b.read(resource)
    assert hashlib.sha256(embedded).hexdigest()=='f7c9dca7610e02940b4f8dc2773528df97e54e1db966a45c57276babbfcf3efe'
    import io
    from embedded46 import verify_payload
    embedded_proof=verify_payload(embedded)

    changed=[]
    allowed={'CFBundleIdentifier','CFBundleDisplayName','CFBundleName','MirsaSetupMode','CFBundleShortVersionString','CFBundleVersion','CFBundleURLTypes'}
    for n in sorted(an):
        x,y=a.read(n),b.read(n)
        if x==y: continue
        assert n=='Payload/Mirsa.app/Info.plist' or ('.appex/' in n and n.endswith('/Info.plist')),n
        p,q=plistlib.loads(x),plistlib.loads(y)
        delta={k for k in p.keys()|q.keys() if p.get(k)!=q.get(k)}
        assert delta<=allowed,(n,delta)
        assert q['CFBundleVersion']=='6.1.5' and q['CFBundleShortVersionString']=='6.1.5'
        if '.appex/' in n:
            assert q['CFBundleIdentifier']=='com.alaa.mirsa.setup'+p['CFBundleIdentifier'][len('com.alaa.mirsa'):]
            assert delta<={'CFBundleIdentifier','CFBundleVersion','CFBundleShortVersionString'}
        else:
            assert q['CFBundleIdentifier']=='com.alaa.mirsa.setup'
            assert q['MirsaSetupMode'] is True
            assert q['CFBundleDisplayName']==q['CFBundleName']=='Mirsa Setup'
            assert q['CFBundleURLTypes']==[t for t in p.get('CFBundleURLTypes',[]) if 'mirsa-container' not in t.get('CFBundleURLSchemes',[])]
        changed.append({'file':n,'fields':sorted(delta)})
    assert len(changed)==2,changed
    original=plistlib.loads(a.read('Payload/Mirsa.app/Info.plist'))
    converted=plistlib.loads(b.read('Payload/Mirsa.app/Info.plist'))
    launch_keys=[k for k in original if k.startswith(('UILaunch','UIRequired','UISupported')) or k in ('UIDeviceFamily','MinimumOSVersion','UIRequiresFullScreen')]
    assert all(original.get(k)==converted.get(k) for k in launch_keys)
    for key in ('UILaunchStoryboardName','UILaunchStoryboardName~ipad'):
        if converted.get(key):
            resource=converted[key]
            assert any(n.startswith('Payload/Mirsa.app/'+resource+'.storyboardc/') or ('/'+resource+'.storyboardc/') in n for n in bn)

    assert b.read('Payload/Mirsa.app/Mirsa')[:4]==bytes.fromhex('cffaedfe')
    proof={'sourceCommit':revision,'sourceRun':os.environ.get('GITHUB_RUN_ID'),'sourceSHA256':expected,'setupSHA256':hashlib.sha256(new.read_bytes()).hexdigest(),'setupSize':new.stat().st_size,'comparedFiles':len(an),'changedPlists':changed,'allOtherFilesByteIdentical':True,'run':os.environ.get('GITHUB_RUN_ID'),'embeddedMirsa':embedded_proof,'physicalDeviceTested':False}
pathlib.Path('build/setup615-proof.json').write_text(json.dumps(proof,indent=2)+'\n')
print(json.dumps(proof,indent=2))
