#!/usr/bin/env python3
"""One bounded real-keyboard investigation, no IPA build or release."""
import json, os, pathlib, plistlib, shutil, subprocess, time
ROOT=pathlib.Path(__file__).resolve().parents[1]
OUT=ROOT/'build/keyboard-edge-proof'
OUT.mkdir(parents=True,exist_ok=True)
def run(*args,seconds=30,check=True):
    with (OUT/'commands.log').open('a') as f: f.write('START '+repr(args)+'\n')
    try:
        p=subprocess.run(args,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,timeout=seconds)
    except subprocess.TimeoutExpired as exc:
        with (OUT/'commands.log').open('a') as f: f.write('TIMEOUT '+repr(args)+' '+repr(exc.stdout)+'\n')
        if check:raise
        return ''
    with (OUT/'commands.log').open('a') as f: f.write(repr(args)+'\n'+p.stdout+'\nexit='+str(p.returncode)+'\n')
    if check:p.check_returncode()
    return p.stdout.strip()
device=None
try:
    sdk=run('xcrun','--sdk','iphonesimulator','--show-sdk-path')
    arch=run('uname','-m')
    app=OUT/'EdgeProof.app';app.mkdir(exist_ok=True)
    run('xcrun','--sdk','iphonesimulator','clang','-target',arch+'-apple-ios15.0-simulator','-isysroot',sdk,'-fobjc-arc','-fblocks','-O1','-Wall','-Wextra','-Werror','-Wno-deprecated-declarations','-Wno-unused-function','keyboard-bar/EdgeProof.m','-framework','UIKit','-framework','CoreGraphics','-framework','QuartzCore','-framework','Foundation','-o',str(app/'EdgeProof'),seconds=120)
    (app/'Info.plist').write_bytes(plistlib.dumps(dict(CFBundleExecutable='EdgeProof',CFBundleIdentifier='com.alaa.mirsa.keyboard.edgeproof',CFBundleName='EdgeProof',CFBundlePackageType='APPL',CFBundleVersion='1',MinimumOSVersion='15.0',UIDeviceFamily=[1],UILaunchScreen={})))
    run('codesign','--force','--sign','-',str(app))
    devices=json.loads(run('xcrun','simctl','list','devices','available','-j'))
    selected=next(d for group in devices['devices'].values() for d in group if d['name'].startswith('iPhone'))
    device=selected['udid']
    run('defaults','write','com.apple.iphonesimulator','ConnectHardwareKeyboard','-bool','false')
    run('xcrun','simctl','boot',device,check=False)
    run('xcrun','simctl','bootstatus',device,'-b',seconds=180)
    for key,values in [('AppleLanguages',['-array','ar','en']),('AppleLocale',['-string','ar_DE']),('AppleKeyboards',['-array','ar@hw=Arabic;sw=Arabic','en_US@hw=US;sw=QWERTY'])]:
        run('xcrun','simctl','spawn',device,'defaults','write','NSGlobalDomain',key,*values)
    run('xcrun','simctl','spawn',device,'defaults','write','com.apple.keyboard','KeyboardPrediction','-bool','true')
    run('xcrun','simctl','install',device,str(app),seconds=120)
    # simctl container lookup hung before app launch in run 47730923058.
    # Resolve installed app metadata locally, avoiding the stalled service query.
    candidates=pathlib.Path(selected['dataPath']).glob('Containers/Data/Application/*/.com.apple.mobile_container_manager.metadata.plist')
    container=None
    for metadata in candidates:
        try:
            if plistlib.loads(metadata.read_bytes()).get('MCMMetadataIdentifier')=='com.alaa.mirsa.keyboard.edgeproof':
                container=metadata.parent;break
        except (OSError,plistlib.InvalidFileException):pass
    assert container is not None,'installed app data container absent'
    (OUT/'container.json').write_text(json.dumps({'path':str(container)}))
    docs=container/'Documents'
    run('xcrun','simctl','launch','--terminate-running-process','--stdout='+str(OUT/'stdout.log'),'--stderr='+str(OUT/'stderr.log'),device,'com.alaa.mirsa.keyboard.edgeproof',seconds=120)
    shots=set(); deadline=time.monotonic()+45
    while time.monotonic()<deadline:
        for name in ('single','double'):
            if name not in shots and (docs/('edge-'+name+'.ready')).exists():
                run('xcrun','simctl','io',device,'screenshot',str(OUT/('keyboard-'+name+'.png')),seconds=15)
                shots.add(name);(docs/('edge-'+name+'.done')).write_text('done')
        for p in docs.glob('edge-*.json'):
            if p.stat().st_size<262144:shutil.copyfile(p,OUT/p.name)
        if (OUT/'edge-result.json').exists():break
        time.sleep(.25)
    assert (OUT/'edge-result.json').exists(), 'bounded edge fixture failed to write result'
    assert shots=={'single','double'},shots
    result=json.loads((OUT/'edge-result.json').read_text())
    assert all(m['language'].startswith('ar') for m in result['measurements']), 'Arabic not active'
finally:
    if device:
        run('xcrun','simctl','terminate',device,'com.alaa.mirsa.keyboard.edgeproof',seconds=10,check=False)
        run('xcrun','simctl','shutdown',device,seconds=15,check=False)
