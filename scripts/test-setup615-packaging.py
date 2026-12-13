#!/usr/bin/env python3
"""Exercise the production archive parity verifier with positive and tamper fixtures."""
import hashlib
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest
import zipfile

VERIFY = Path(__file__).with_name('verify-setup615.py').resolve()
MAIN = 'Payload/Mirsa.app/'
EXT = MAIN + 'PlugIns/Activity.appex/'

class ArchiveParity(unittest.TestCase):
    def fixture(self, root, mutate=None, launch=None):
        build=root/'build'; build.mkdir()
        main={'CFBundleIdentifier':'com.alaa.mirsa','CFBundleName':'Mirsa','CFBundleDisplayName':'Mirsa',
              'CFBundleVersion':'8.544.45','CFBundleShortVersionString':'2.9.7','MinimumOSVersion':'18.0',
              'UIDeviceFamily':[1,2],'UILaunchScreen':{},'CFBundleURLTypes':[{'CFBundleURLSchemes':['mirsa-container']},{'CFBundleURLSchemes':['mirsa']}],
              'UISupportedInterfaceOrientations':['UIInterfaceOrientationPortrait']}
        main.update(launch or {})
        ext={'CFBundleIdentifier':'com.alaa.mirsa.activity','CFBundleVersion':'8.544.45','CFBundleShortVersionString':'2.9.7'}
        files={MAIN+'Info.plist':plistlib.dumps(main), EXT+'Info.plist':plistlib.dumps(ext),
               MAIN+'Mirsa':bytes.fromhex('cffaedfe')+b'fixture-not-an-actual-binary',
               MAIN+'Assets.car':b'untouched-fixture',MAIN+'LiveEditAssets/frozen':b'unchanged'}
        if main.get('UILaunchStoryboardName'): files[MAIN+main['UILaunchStoryboardName']+'.storyboardc/Info.plist']=plistlib.dumps({'fixture':True})
        converted=dict(files)
        for n in [MAIN+'Info.plist',EXT+'Info.plist']:
            p=plistlib.loads(files[n]);p['CFBundleIdentifier']='com.alaa.mirsa.setup'+p['CFBundleIdentifier'][len('com.alaa.mirsa'):]
            p['CFBundleVersion']=p['CFBundleShortVersionString']='6.1.5'
            if n==MAIN+'Info.plist':
                p.update(CFBundleName='Mirsa Setup',CFBundleDisplayName='Mirsa Setup',MirsaSetupMode=True)
                p['CFBundleURLTypes']=[t for t in p['CFBundleURLTypes'] if 'mirsa-container' not in t.get('CFBundleURLSchemes',[])]
            converted[n]=plistlib.dumps(p)
        converted[MAIN+'MirsaEmbedded46.ipa']=(Path(__file__).resolve().parents[1]/'build/MirsaEmbedded46.ipa').read_bytes()
        if mutate: mutate(converted)
        for name,data in [('Mirsa.ipa',files),('Mirsa-Setup.ipa',converted)]:
            with zipfile.ZipFile(build/name,'w') as z:
                for n,b in data.items(): z.writestr(n,b)
        (build/'device.sha256').write_text(hashlib.sha256((build/'Mirsa.ipa').read_bytes()).hexdigest()+'  Mirsa.ipa\n')
        (build/'source-revision.txt').write_text('b'*40+'\n')
    def check(self, mutate=None, launch=None, success=False):
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp); self.fixture(root,mutate,launch)
            env={k:v for k,v in os.environ.items() if k not in ('GITHUB_SHA','GITHUB_RUN_ID')}
            result=subprocess.run([sys.executable,str(VERIFY)],cwd=root,env=env,capture_output=True,text=True)
            self.assertEqual(result.returncode==0,success,result.stdout+result.stderr)
    def plist(self,files,key,value,n=MAIN+'Info.plist'):
        p=plistlib.loads(files[n]);p[key]=value;files[n]=plistlib.dumps(p)
    def test_same_launch_keys_and_all_assets(self): self.check(success=True)
    def test_storyboard_resource_preserved(self): self.check(launch={'UILaunchStoryboardName':'LaunchScreen'},success=True)
    def test_full_screen_preserved(self): self.check(launch={'UIRequiresFullScreen':True},success=True)
    def test_reject_modified_sdk(self): self.check(lambda f:self.plist(f,'DTSDKName','iphoneos9.0'))
    def test_reject_modified_launch_keys(self): self.check(lambda f:self.plist(f,'UILaunchScreen',{'wrong':True}))
    def test_reject_dropped_asset(self): self.check(lambda f:f.pop(MAIN+'Assets.car'))
    def test_reject_changed_inspector(self): self.check(lambda f:f.update({MAIN+'LiveEditAssets/frozen':b'tampered'}))
    def test_reject_wrong_main_version(self): self.check(lambda f:self.plist(f,'CFBundleVersion','6.1.3'))
    def test_reject_wrong_extension_version(self): self.check(lambda f:self.plist(f,'CFBundleVersion','6.1.3',EXT+'Info.plist'))
    def test_reject_wrong_extension_prefix(self): self.check(lambda f:self.plist(f,'CFBundleIdentifier','other.activity',EXT+'Info.plist'))

    def test_reject_embedded_byte_change(self): self.check(lambda f:f.update({MAIN+'MirsaEmbedded46.ipa':b'bad'}))
    def test_reject_missing_embedded(self): self.check(lambda f:f.pop(MAIN+'MirsaEmbedded46.ipa'))
    def test_reject_unexpected_file(self): self.check(lambda f:f.update({MAIN+'extra.txt':b'bad'}))

if __name__=='__main__': unittest.main()
