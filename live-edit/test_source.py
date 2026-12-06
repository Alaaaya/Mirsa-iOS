#!/usr/bin/env python3
"""Source/package regressions. These do not substitute for the UIKit simulator fixture."""
import hashlib, json, pathlib, re, struct, unittest
ROOT=pathlib.Path(__file__).resolve().parents[1]
class LiveEditRegression(unittest.TestCase):
 def test_native_device_asset(self):
  proof=json.loads((ROOT/'live-edit/build-proof.json').read_text())
  for name,digest in proof['files'].items():self.assertEqual(hashlib.sha256((ROOT/name).read_bytes()).hexdigest(),digest,name)
  blob=(ROOT/'ios-app/LiveEditAssets/MirsaLiveEdit.dylib').read_bytes()
  magic,cpu,sub,kind,ncmds,size,flags,reserved=struct.unpack_from('<8I',blob)
  self.assertEqual(magic,0xfeedfacf);self.assertEqual(cpu,0x100000c);self.assertEqual(kind,6)
  offset=32;loads=[];commands=[]
  for _ in range(ncmds):
   command,length=struct.unpack_from('<II',blob,offset);self.assertGreaterEqual(length,8);self.assertLessEqual(offset+length,len(blob));commands.append(command)
   if command in [0xc,0xd]:
    start=struct.unpack_from('<I',blob,offset+8)[0];loads.append(blob[offset+start:offset+length].split(b'\0')[0].decode())
   offset+=length
  self.assertEqual(offset,32+size);self.assertIn(0x1d,commands)
  for name in ['UIKit','LocalAuthentication','Security','Foundation']:self.assertTrue(any('/'+name+'.framework/' in x for x in loads),name)
  self.assertIn('@rpath/MirsaLiveEdit.dylib',loads)
 def test_languages(self):
  rows=json.loads((ROOT/'live-edit/strings.json').read_text());self.assertGreater(len(rows),35)
  for key,row in rows.items():
   self.assertEqual(len(row),5,key);self.assertTrue(all(isinstance(x,str) and x for x in row),key)
  source=(ROOT/'live-edit/LiveEdit.m').read_text()
  for key in re.findall(r'LT\(@"([^"]+)"\)',source):self.assertIn(key,rows)
  for text in ['LiveEditText.swift','../../live-edit/Strings.inc']:
   p=ROOT/'ios-app/Apps'/text
   self.assertTrue(p.exists())
 def test_wired_native_signing(self):
  signing=(ROOT/'ios-app/Apps/PersonalCertificateView.swift').read_text()
  self.assertIn('try LiveEditSigning.apply(app: app, info: &info, enabled: options.liveEdit)',signing)
  self.assertEqual(signing.count('try LiveEditSigning.verifyPacked(output)'),2)
  self.assertIn('try LiveEditSigning.verify(app: app)',signing)
  ui=(ROOT/'ios-app/Apps/PersonalProjectDetailView.swift').read_text()
  self.assertIn('DisclosureGroup {',ui);self.assertIn('draft.liveEdit ?? false',ui);self.assertIn('options.liveEdit = draft.liveEdit ?? false',ui)
  native=(ROOT/'ios-app/Apps/LiveEditSigning.swift').read_text()
  self.assertIn('IPAEditorService.run("inject"',native);self.assertNotIn('Process(',native)
  self.assertIn('destinationOfSymbolicLink',native);self.assertIn('loads.filter',native)
 def test_runtime_guards(self):
  s=(ROOT/'live-edit/LiveEdit.m').read_text()
  for expected in ['numberOfTouchesRequired=3','numberOfTapsRequired=2','LEValidEdit','NSMapTable weakToStrongObjectsMapTable','LEVersion()','O_NOFOLLOW','openat(', 'unlinkat(', 'AT_SYMLINK_NOFOLLOW','MirsaLiveEditAccountProtection','LAPolicyDeviceOwnerAuthentication','kSecUseAuthenticationUIFail','kSecUseAuthenticationContext','UIApplicationWillResignActiveNotification','self.network.count>=40','1048576','[self activeRoot]','atomic_load(&LEWantsCapture)','MirsaLiveEditController','MirsaLiveEditList']:
   self.assertIn(expected,s)
  for forbidden in ['NSSelectorFromString','performSelector:','NSClassFromString','NSLog(', 'SecItemUpdate(', 'SecItemDelete(', 'NSURLProtocol registerClass','evaluateJavaScript']:
   self.assertNotIn(forbidden,s)
  self.assertIn('if (![obj isKindOfClass:NSDictionary.class]) return NO',s)
 def test_workflows_build_original_source(self):
  for name in ['precise-build.yml','final-bundle25.yml']:
   s=(ROOT/'.github/workflows'/name).read_text();self.assertIn('bash live-edit/build.sh',s)
 def test_real_uikit_fixture_not_fake_clearance(self):
  s=(ROOT/'live-edit/Tests.m').read_text()
  self.assertGreaterEqual(s.count('CHECK('),40)
  for name in ['LEValidEdit','recordRequest:','safeFile:','[LE refresh]','[LE restore:label]','[LE background]']:
   self.assertIn(name,s)
 def test_inspector_selection_and_sensitive_inputs(self):
  s=(ROOT/'live-edit/LiveEdit.m').read_text()
  select=s.split('- (void)select:',1)[1].split('- (void)chooseView:',1)[0]
  self.assertEqual(select.count('LECollect('),1)
  self.assertNotIn('LEVisibleViewAtPoint(',select)
  self.assertIn('UIView *v=views.firstObject',select)
  for expected in ['LEPassthrough','alpha*=v.alpha','convertPoint:point fromView:v','UITextContentTypePassword','UITextContentTypeNewPassword','UITextContentTypeOneTimeCode','UITextContentTypeCreditCardNumber','UITextContentTypeUsername']:
   self.assertIn(expected,s)
 def test_safe_metadata_and_weak_observation(self):
  s=(ROOT/'live-edit/LiveEdit.m').read_text()
  for expected in ['class_copyPropertyList','class_copyIvarList','class_copyMethodList','class_getSuperclass','NSPointerFunctionsWeakMemory|NSPointerFunctionsObjectPointerPersonality','self.observed.count<5000','rows.count>=3000','rows.count<1500','updateSearchResultsForSearchController','self.filtered[p.row]','CGAffineTransformIsIdentity']:
   self.assertIn(expected,s)
  for forbidden in ['object_getIvar','object_setIvar','ivar_getOffset','malloc_get_all_zones','objc_msgSend','method_invoke','valueForKey:','setValue:','NSInvocation']:
   self.assertNotIn(forbidden,s)
 def test_inspector_fixtures_cover_real_callbacks(self):
  s=(ROOT/'live-edit/Tests.m').read_text()
  for expected in ['[selector select:tap]','selector.selections==2','UITextContentTypeOneTimeCode','UITextContentTypeNewPassword','selector.highlight==nil','weakObserved==nil','button.configuration','treeViews.count==treeRows.count','searchList.filtered']:
   self.assertIn(expected,s)
if __name__=='__main__': unittest.main(verbosity=2)
