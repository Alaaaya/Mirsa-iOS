#!/usr/bin/env python3
"""Source/packaging regression tests. Does not claim native execution."""
import json,re,struct,unittest
from pathlib import Path
class RuntimeTests(unittest.TestCase):
 def test_empty_generic_table(self):
  c=json.loads(Path("runtime-table.json").read_text())
  self.assertEqual(c["translations"],{});self.assertEqual(c["substrings"],{});self.assertEqual(c["regex"],[])
 def test_logger(self):
  s=Path("RuntimeTranslate.m").read_text();o=Path("Online.h").read_text()
  for token in ("O_NOFOLLOW","fchmod(fd,0600)","st.st_nlink==1","missingWaiting<16","1024*1024","SafePrefix(result,4096)"):
   self.assertIn(token,s)
  self.assertIn("CFStringIsSurrogateHighCharacter",o)
  # The 20k merge cap is gone: the dictionary arrives in pages and merges
  # in full. The comment documents the removal in OnlineMerge.h.
  self.assertNotIn("onlinePositive.count>=20000",Path("OnlineMerge.h").read_text())
  self.assertIn("No entry-count cap",Path("OnlineMerge.h").read_text())
 def test_online_bounds(self):
  s=Path("Online.h").read_text()
  for token in ("onlinePending.count>=128","batch.count>=16","chars+source.length>2048","ScheduleOnlineFlushLocked(0.15)","onlineIssued>=128","DISPATCH_QUEUE_SERIAL","timeoutInterval:5","timeoutIntervalForResource=5","6*NSEC_PER_SEC","d.length>self.maximumBodyBytes-self.body.length","now-onlineBudgetStart>=60","NSURLSessionConfiguration.ephemeralSessionConfiguration"):
   self.assertIn(token,s)
 def test_large_dictionary_bounds(self):
  s=Path("Online.h").read_text();runtime=Path("RuntimeTranslate.m").read_text()
  # Per-page transport bounds stay (8MiB per response/cache), but the 20k
  # entry caps are gone on every path: the dictionary arrives in pages.
  for token in ("delegate.maximumBodyBytes=items?65536:8*1024*1024",
                "d.length<=8*1024*1024",
                "[stored length]>8*1024*1024",
                "if(items && delegate.body.length>65536)return nil",
                "OnlinePostPaged", "nextCursor", "page<1000"):
   self.assertIn(token,s)
  for token in ("entries.count>20000", "e.count>20000"):
   self.assertNotIn(token,s)
  self.assertIn("override.length<=8*1024*1024",runtime)
  self.assertIn("data.length>8*1024*1024",runtime)
  self.assertNotIn('[obj[@"entries"] count]>20000',runtime)
  # Unrelated render-cache, request, negative and attempt budgets stay small.
  self.assertIn("cache.countLimit=2048;cache.totalCostLimit=1024*1024",runtime)
  self.assertIn("onlineNegative.count>2048",s)
  self.assertIn("onlineAttempts.count>=2048",s)
  smoke=Path("NativePolicySmoke.m").read_text()
  for token in ("i<10000", "RefreshOnlineDictionary();", "LoadOnlineCache();",
                "onlinePositive.count==10000", "onlinePositive.count==20001",
                "onlinePositive.count==50000", "fixtureDictionaryPageSize",
                "FixtureOverflowBytes", "8*1024*1024+1", "ApplyEmbeddedConfig"):
   self.assertIn(token,smoke)
 def test_overflow_fixture_keeps_ui_loop_live(self):
  smoke=Path("NativePolicySmoke.m").read_text()
  helper=smoke.split("static NSDictionary *FixtureOnlinePost",1)[1].split("static NSString *FixtureSource",1)[0]
  for token in ("assert(NSThread.isMainThread)", "dispatch_group_async", "result=OnlinePost(action,items)",
                "dispatch_group_wait(group,DISPATCH_TIME_NOW)", "runMode:NSDefaultRunLoopMode",
                "assert(deadline.timeIntervalSinceNow>0)", "dateWithTimeIntervalSinceNow:8"):
   self.assertIn(token,helper)
  self.assertIn('assert(!FixtureOnlinePost(@"refresh",nil))',smoke)
  self.assertIn('assert(!FixtureOnlinePost(@"missing",@[@{@"id":@"s0",@"text":@"设置"}]))',smoke)
  for route in ("Refresh","Missing"):
   self.assertIn("assert(fixtureOverflow"+route+"Calls==1)",smoke)
  # No production timeout/cap relaxation accompanies a test scheduling fix.
  transport=Path("Online.h").read_text()
  for token in ("6*NSEC_PER_SEC","delegate.maximumBodyBytes=items?65536:8*1024*1024",
                "if(items && delegate.body.length>65536)return nil"):
   self.assertIn(token,transport)
 def test_overflow_fixture_cancellation_yields(self):
  smoke=Path("NativePolicySmoke.m").read_text()
  method=smoke.split("- (void)fixtureDeliverNextChunk {",1)[1].split("+ (BOOL)canInitWithRequest",1)[0]
  for token in ("if(self.fixtureStopped)return", "dispatch_async(dispatch_get_main_queue()", "fixtureOffset+=length"):
   self.assertIn(token,method)
  self.assertIn("- (void)stopLoading { self.fixtureStopped=YES; }",smoke)
  self.assertIn("assert(client.chunks==1 && !client.finished)",smoke)
  self.assertIn("disposition==(extra?NSURLSessionResponseCancel:NSURLSessionResponseAllow)",smoke)
  shell=Path("simulator-smoke.sh").read_text()
  self.assertIn("-DMIRSA_FIXTURE_NEGATIVE_CANCEL=1",shell)
  self.assertIn('test "$negative_status" -eq 134',shell)
 def test_overflow_fixture_request_isolation(self):
  smoke=Path("NativePolicySmoke.m").read_text()
  # A cancelled/late overflow probe must not enter the three-label batch mock.
  helper=smoke.split("static NSUInteger FixtureOverflowBytes",1)[1].split("static NSUInteger fixtureOverflow",1)[0]
  self.assertNotIn("fixtureDictionaryEntries",helper)
  self.assertNotIn("onlineConfig",helper)
  self.assertNotIn("fixtureLargeResponse",smoke)
  for route,size in (("refresh","8*1024*1024+1"),("missing","65537")):
   self.assertIn('if([request.URL.path isEqual:@"/overflow-'+route+'"])return '+size,helper)
   self.assertIn('overflowConfig[@"endpoint"]=@"https://staging.fixture.invalid/overflow-'+route+'"',smoke)
   self.assertIn("fixtureOverflow"+route.title()+"Calls==1",smoke)
  clear=smoke.index("fixtureDictionaryEntries=nil;onlineConfig=largeConfig;")
  late_checks=smoke.index("// Model a late startLoading",clear)
  self.assertLess(clear,late_checks)
  self.assertIn('assert(!FixtureOverflowBytes(',smoke[late_checks:])
  # The real fallback batch/ordering assertions are not relaxed for overflow.
  self.assertIn('assert([request[@"action"] isEqual:@"missing"] && items.count==3)',smoke)
  self.assertIn("assert(fixtureCalls==1 && fixtureItems==3)",smoke)
  self.assertIn("assert([fixtureItemTexts isEqualToArray:sources])",smoke)
 def test_scoped_contract(self):
  s=Path("Online.h").read_text()
  for token in ('@"missing"','@"consent":@YES','@"items"','@"s%lu"','OnlineExpiry','@"mrt1'):
   # token pattern contains ^ prefix, check separately
   if token=='@"mrt1':continue
   self.assertIn(token,s)
  self.assertIn('^mrt1',s);self.assertIn('NSBundle.mainBundle.bundleIdentifier',s)
  self.assertIn('PlaceholdersPreserved(s,v)',s);self.assertIn('ApplyOnlineEntries(obj[@"entries"])',s)
  self.assertIn('[obj[@"revision"] isEqual:onlineConfig[@"revision"]]',s)
 def test_binary_macho_signature_bounds(self):
  d=Path("out/MirsaTranslate.dylib").read_bytes()
  magic,cpu,sub,kind,ncmds,size,flags,res=struct.unpack_from("<8I",d)
  self.assertEqual(magic,0xfeedfacf);self.assertEqual(cpu,0x100000c);self.assertEqual(kind,6)
  off=32;sig=False
  for _ in range(ncmds):
   cmd,length=struct.unpack_from("<II",d,off);self.assertGreaterEqual(length,8);self.assertLessEqual(off+length,32+size)
   if cmd==0x1d:
    a,b=struct.unpack_from("<II",d,off+8);self.assertLessEqual(a+b,len(d));sig=True
   off+=length
  self.assertEqual(off,32+size);self.assertTrue(sig)
 def test_drift_fixture_and_bidi(self):
  c=json.loads(Path("fixtures/DriftTranslations.json").read_text())
  for k,v in {"可用":"متاح","实验":"تجريبي","（在范围内）":"ضمن النطاق","需要":"يتطلب"}.items():
   self.assertEqual(c["translations"][k],v);self.assertEqual(c["substrings"][k],v)
  hits=[r for r in c["regex"] if re.search(r["pattern"],"iOS 27.0.1（构建 24A446）")]
  self.assertEqual(len(hits),1)
  m=re.search(hits[0]["pattern"],"iOS 27.0.1（构建 24A446）")
  self.assertEqual(m.group(2),"24A446")
  s=Path("Bidi.h").read_text();self.assertIn("0x2066",s);self.assertIn("intersectsIndexesInRange",s)
 def test_exact_token_patterns(self):
  root=Path("..")
  swift=(root/"ios-app/Apps/ArabicIPALocalizer.swift").read_text()
  printf=re.search(r'static let printfRegex = .*?pattern: #"(.*?)"#',swift).group(1)
  suffix=re.search(r'static let tokenRegex = .*?pattern \+ #"(.*?)"#',swift).group(1)
  header=Path("Tokens.h").read_text()
  self.assertIn(printf.replace(chr(92),chr(92)*2),header)
  self.assertIn(suffix.replace(chr(92),chr(92)*2),header)
  self.assertIn("implicitStar",header)
 def test_no_ui_wait(self):
  s=Path("Online.h").read_text()
  self.assertIn("dispatch_semaphore_wait",s)
  self.assertIn("dispatch_async(onlineQueue",s)
  self.assertIn("ScheduleOnlineFlushLocked(0.15)",s)
  s=Path("RuntimeTranslate.m").read_text();self.assertIn("if(remote)return IsolateLatin(remote);",s)
  self.assertIn('[s isEqualToString:result] && !HasLocalHistoryPrefix(s)',s)
if __name__=="__main__":unittest.main()
