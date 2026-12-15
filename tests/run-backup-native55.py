#!/usr/bin/env python3
"""Darwin-only production backup and C anchor gate, no Linux substitutes."""
import argparse, hashlib, json, os, pathlib, platform, re, resource, subprocess, tempfile, time
p=argparse.ArgumentParser()
p.add_argument('--zip-root', required=True, type=pathlib.Path)
p.add_argument('--report', required=True, type=pathlib.Path)
p.add_argument('--production-ref', required=True, help='Externally pinned full application commit SHA')
a=p.parse_args()
root=pathlib.Path(__file__).resolve().parents[1]
def out(cmd, **kw): return subprocess.check_output(cmd,text=True,**kw).strip()
assert platform.system()=='Darwin', 'Native Darwin required'
source=a.production_ref
assert len(source)==40 and all(c in '0123456789abcdef' for c in source), 'Full lowercase production commit SHA required'
assert out(['git','rev-parse',source+'^{commit}'],cwd=root)==source, 'Production reference must be exact commit'
subprocess.run(['git','merge-base','--is-ancestor',source,'HEAD'],cwd=root,check=True)
paths=['ios-app/Apps/GuestBackup55.swift','ios-app/Apps/MirsaHostRoots.h']
provenance={}
for path in paths:
    b=(root/path).read_bytes()
    expected=subprocess.check_output(['git','show',source+':'+path],cwd=root)
    assert b==expected, 'Production changed: '+path
    provenance[path]={'gitBlob':out(['git','rev-parse',source+':'+path],cwd=root),'sha256':hashlib.sha256(b).hexdigest()}
fixturePath='tests/native-backup55-fixtures.swift'
fixture=(root/fixturePath).read_bytes()
assert fixture==subprocess.check_output(['git','show',source+':'+fixturePath],cwd=root), 'Fixtures differ from pinned application source'
provenance[fixturePath]={'gitBlob':out(['git','rev-parse',source+':'+fixturePath],cwd=root),'sha256':hashlib.sha256(fixture).hexdigest()}
requiredSignals=re.findall(r'print\("(PASS [^"\n]+)"\)',fixture.decode())
assert len(requiredSignals)>=13 and len(set(requiredSignals))==len(requiredSignals), 'Missing expected native fixture signals'
z=a.zip_root.resolve()
assert out(['git','describe','--tags','--exact-match','HEAD'],cwd=z)=='0.9.21'
assert not out(['git','status','--porcelain','--untracked-files=no'],cwd=z)
swift=out(['xcrun','--sdk','macosx','--find','swift'])
swiftc=out(['xcrun','--sdk','macosx','--find','swiftc'])
sdk=out(['xcrun','--sdk','macosx','--show-sdk-path'])
target='x86_64-apple-macosx13.0'
flags=['-sdk',sdk,'-target',target]
env=dict(os.environ, SDKROOT=sdk, MACOSX_DEPLOYMENT_TARGET='13.0')
report={'sourceCommit':source,'testCommit':out(['git','rev-parse','HEAD'],cwd=root),'production':provenance,
        'zipTag':'0.9.21','zipCommit':out(['git','rev-parse','HEAD'],cwd=z),'platform':platform.platform(),
        'swift':out([swiftc,'--version']),'rssLimitBytes':268435456,'runtimeLimitSeconds':180,'status':'started','sdk':sdk,'target':target,'compilerFlags':flags}
a.report.parent.mkdir(parents=True,exist_ok=True)
try:
    with tempfile.TemporaryDirectory(prefix='backup55-sdk-preflight-') as pd:
        pre=pathlib.Path(pd)
        (pre/'main.swift').write_text('import Foundation\nprint(ProcessInfo.processInfo.operatingSystemVersionString)\n')
        subprocess.run([swiftc,*flags,'-O',str(pre/'main.swift'),'-o',str(pre/'foundation-preflight')],check=True,timeout=120,env=env)
        report['foundationPreflight']=out([str(pre/'foundation-preflight')])
    subprocess.run([swift,'build','--package-path',str(z),'-c','release','--triple',target,'-Xswiftc','-sdk','-Xswiftc',sdk],check=True,timeout=600,env=env)
    build=pathlib.Path(out([swift,'build','--package-path',str(z),'-c','release','--triple',target,'--show-bin-path']))
    with tempfile.TemporaryDirectory(prefix='native-backup55-') as td:
        t=pathlib.Path(td)
        c=t/'anchor.c'
        c.write_text('#include "'+str(root/paths[1])+'"\n')
        subprocess.run(['xcrun','--sdk','macosx','clang','-isysroot',sdk,'-target',target,'-Wall','-Wextra','-Werror','-c',str(c),'-o',str(t/'anchor.o')],check=True)
        cmd=[swiftc,*flags,'-O','-D','MIRSA_BACKUP55_FIXTURE','-I',str(build/'Modules'),'-I',str(z/'Sources/CZLib'),
             str(root/paths[0]),str(root/'tests/native-backup55-fixtures.swift'),str(t/'anchor.o')]
        objects=sorted((build/'ZIPFoundation.build').glob('*.swift.o'))
        assert objects, 'ZIPFoundation object files missing'
        cmd+=list(map(str,objects))+['-lz','-o',str(t/'native-backup55')]
        subprocess.run(cmd,check=True,timeout=180)
        start=time.monotonic()
        # time measures only fixture process, not the compiler or SwiftPM.
        result=subprocess.run(['/usr/bin/time','-l',str(t/'native-backup55')],text=True,capture_output=True,timeout=180)
        report['runtimeSeconds']=time.monotonic()-start
        report['stdout']=result.stdout; report['stderr']=result.stderr
        print(result.stdout,flush=True); print(result.stderr,flush=True)
        rss=[int(line.split()[0]) for line in result.stderr.splitlines() if 'maximum resident set size' in line]
        assert len(rss)==1, 'Missing native RSS'
        report['peakRSSBytes']=rss[0]
        assert result.returncode==0, 'Native fixture failure'
        report['requiredFixtureSignals']=requiredSignals
        missing=[signal for signal in requiredSignals if signal not in result.stdout.splitlines()]
        report['missingFixtureSignals']=missing
        assert not missing, 'Missing native fixture PASS signals: '+repr(missing)
        assert rss[0]<=report['rssLimitBytes'], 'Native RSS limit exceeded'
        assert report['runtimeSeconds']<=report['runtimeLimitSeconds']
        report['status']='passed'
except BaseException as e:
    report['status']='failed'; report['error']=str(e)
    raise
finally:
    a.report.write_text(json.dumps(report,indent=2)+'\n')
