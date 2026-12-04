import hashlib,json,pathlib,plistlib,sys,zipfile
root=pathlib.Path(sys.argv[1])
before=root/'original/Mirsa-Setup.ipa'
after=root/'Mirsa-Setup.ipa'
with zipfile.ZipFile(before) as a, zipfile.ZipFile(after) as b:
    assert a.testzip() is None and b.testzip() is None
    ai=next(n for n in a.namelist() if n.count('/')==2 and n.endswith('/Info.plist'))
    info=plistlib.loads(a.read(ai))
    assert info['CFBundleIdentifier']=='com.alaa.mirsa.setup'
    prefix=ai[:-len('Info.plist')]
    executable=prefix+info['CFBundleExecutable']
    unchanged=0
    names={n for n in a.namelist() if not n.endswith('/')}
    assert names=={n for n in b.namelist() if not n.endswith('/')}
    for n in names:
        if n==executable or n.startswith(prefix+'_CodeSignature/'):
            continue
        assert a.read(n)==b.read(n), 'unexpected modified resource '+n
        unchanged+=1
    stats=dict(ipa_before_bytes=before.stat().st_size,ipa_after_bytes=after.stat().st_size,
               binary_before_bytes=len(a.read(executable)),binary_after_bytes=len(b.read(executable)),
               version=info['CFBundleShortVersionString'],build=info['CFBundleVersion'],
               unchanged_resources=unchanged,sha256=hashlib.sha256(after.read_bytes()).hexdigest())
    assert stats['binary_after_bytes']<stats['binary_before_bytes']
    assert stats['ipa_after_bytes']<stats['ipa_before_bytes']
    (root/'comparison.json').write_text(json.dumps(stats,indent=2))
    print(json.dumps(stats,indent=2))
