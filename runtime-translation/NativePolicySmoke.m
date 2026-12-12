// Compile/link on iOS simulator and execute via simulator-smoke.sh.
#define MIRSA_RUNTIME_TESTING 1
#import "RuntimeTranslate.m"
#import <assert.h>
#import <objc/runtime.h>
static NSInteger fixtureCode,fixtureCalls,fixtureItems;
static NSArray *fixtureItemTexts;
// Generated public UI fixtures only, no production text, accounts or network.
static NSArray *fixtureDictionaryEntries;
static NSUInteger fixtureDictionaryPageSize; // 0 = one unpaged reply (old clients); >0 = slice by cursor/limit
// Overflow probes outlive cancellation on a busy simulator. Select their reply
// from the immutable request path, never a mutable global scenario flag.
static NSUInteger FixtureOverflowBytes(NSURLRequest *request) {
 if([request.URL.path isEqual:@"/overflow-refresh"])return 8*1024*1024+1;
 if([request.URL.path isEqual:@"/overflow-missing"])return 65537;
 return 0;
}
static NSUInteger fixtureOverflowRefreshCalls,fixtureOverflowMissingCalls;
// Real runtime HTTP is called on onlineQueue while the UI run loop remains
// live. Keep that topology for explicit transport probes too: a nil result
// from a starved main-thread request is not proof of byte-limit rejection.
static NSDictionary *FixtureOnlinePost(NSString *action,NSArray *items) {
 assert(NSThread.isMainThread);
 __block NSDictionary *result=nil;
 dispatch_group_t group=dispatch_group_create();
 dispatch_group_async(group,dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
  result=OnlinePost(action,items);
 });
 NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:8];
 while(dispatch_group_wait(group,DISPATCH_TIME_NOW)!=0){
  assert(deadline.timeIntervalSinceNow>0); // production keeps its own six-second limit
  [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
 }
 return result;
}
static NSString *FixtureSource(NSUInteger n) {
 NSMutableString *suffix=[NSMutableString string];
 do{[suffix insertString:[NSString stringWithFormat:@"%c",(int)('a'+n%26)] atIndex:0];n/=26;}while(n);
 return [@"Menu item " stringByAppendingString:suffix];
}
static NSTimeInterval FixtureNow(void){return 2000000010;}
// Delegate-only overflow probes must not construct a real URL loading task.
// Cancelling a suspended task can still invoke NSURLProtocol asynchronously.
@interface MirsaCancellationProbe : NSObject
@property(nonatomic) NSUInteger cancellations;
- (void)cancel;
@end
@implementation MirsaCancellationProbe
- (void)cancel { self.cancellations++; }
@end
@interface MirsaFallbackProtocol : NSURLProtocol
@property(atomic) BOOL fixtureStopped;
@property(atomic,strong) NSData *fixtureReply;
@property(nonatomic) NSUInteger fixtureOffset;
- (void)fixtureDeliverNextChunk;
@end
@implementation MirsaFallbackProtocol
// NSURLProtocol cancellation is asynchronous. The old overflow handler pushed
// all 257 chunks even after header rejection, occupying the loader/callback
// machinery while the next request's five-second deadline was already running.
// Yield between chunks and honor stopLoading instead of flooding a cancelled
// session. Only overflow probes use this main-loop delivery; their caller keeps
// that loop live through FixtureOnlinePost. Normal dictionary fixtures retain
// their original transport topology.
- (void)fixtureDeliverNextChunk {
 assert(NSThread.isMainThread);
#if !defined(MIRSA_FIXTURE_NEGATIVE_CANCEL)
 if(self.fixtureStopped)return;
#endif
 NSData *reply=self.fixtureReply;
 if(self.fixtureOffset>=reply.length){[self.client URLProtocolDidFinishLoading:self];return;}
 NSUInteger length=MIN((NSUInteger)32768,reply.length-self.fixtureOffset);
 NSData *chunk=[reply subdataWithRange:NSMakeRange(self.fixtureOffset,length)];
 self.fixtureOffset+=length;
 [self.client URLProtocol:self didLoadData:chunk];
 dispatch_async(dispatch_get_main_queue(),^{[self fixtureDeliverNextChunk];});
}
+ (BOOL)canInitWithRequest:(NSURLRequest *)request { return [request.URL.host isEqual:@"staging.fixture.invalid"]; }
+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request { return request; }
- (void)startLoading {
 NSData *body=self.request.HTTPBody;
 if(!body && self.request.HTTPBodyStream){
  NSInputStream *stream=self.request.HTTPBodyStream;[stream open];NSMutableData *data=[NSMutableData data];uint8_t b[1024];NSInteger n;
  while((n=[stream read:b maxLength:sizeof(b)])>0)[data appendBytes:b length:(NSUInteger)n];
  [stream close];body=data;
 }
 NSDictionary *request=[NSJSONSerialization JSONObjectWithData:body options:0 error:NULL];
 NSUInteger overflowBytes=FixtureOverflowBytes(self.request);
 if(fixtureDictionaryEntries || overflowBytes){
  NSData *reply;
  if(overflowBytes){
   if([self.request.URL.path isEqual:@"/overflow-refresh"]){
    assert([request[@"action"] isEqual:@"refresh"] && !request[@"items"]);
    @synchronized(MirsaFallbackProtocol.class){fixtureOverflowRefreshCalls++;}
   }else{
    NSArray *probeItems=request[@"items"];
    assert([request[@"action"] isEqual:@"missing"] && probeItems.count==1);
    assert([probeItems[0][@"text"] isEqual:@"设置"]);
    @synchronized(MirsaFallbackProtocol.class){fixtureOverflowMissingCalls++;}
   }
   reply=[NSMutableData dataWithLength:overflowBytes];
  }
  else if(fixtureDictionaryPageSize>0){
   // Paged refresh fixture: the cursor is the index of the next entry
   // (an opaque string to the dylib, like the server's uuid cursor).
   NSUInteger total=fixtureDictionaryEntries.count;
   NSUInteger cursor=[request[@"cursor"] isKindOfClass:NSString.class] ? (NSUInteger)[request[@"cursor"] integerValue] : 0;
   NSUInteger limit=[request[@"limit"] isKindOfClass:NSNumber.class] ? (NSUInteger)[request[@"limit"] unsignedIntegerValue] : 5000;
   if(cursor>total)cursor=total;
   NSUInteger end=MIN(total,cursor+limit);
   NSArray *page=[fixtureDictionaryEntries subarrayWithRange:NSMakeRange(cursor,end-cursor)];
   id next=end<total ? [NSString stringWithFormat:@"%lu",(unsigned long)end] : [NSNull null];
   reply=[NSJSONSerialization dataWithJSONObject:
    @{@"bundleId":request[@"bundleId"],@"revision":request[@"revision"],@"entries":page,@"nextCursor":next,@"total":@(total)} options:0 error:NULL];
  } else {
   reply=[NSJSONSerialization dataWithJSONObject:
    @{@"bundleId":request[@"bundleId"],@"revision":request[@"revision"],@"entries":fixtureDictionaryEntries} options:0 error:NULL];
  }
  NSHTTPURLResponse *response=[[NSHTTPURLResponse alloc]initWithURL:self.request.URL statusCode:200 HTTPVersion:@"HTTP/1.1"
    headerFields:@{@"Content-Type":@"application/json",@"Content-Length":[NSString stringWithFormat:@"%lu",(unsigned long)reply.length]}];
  [self.client URLProtocol:self didReceiveResponse:response cacheStoragePolicy:NSURLCacheStorageNotAllowed];
  if(overflowBytes){
   self.fixtureReply=reply;
   dispatch_async(dispatch_get_main_queue(),^{[self fixtureDeliverNextChunk];});
   return;
  }
  // Normal dictionary fixtures still deliver their original chunked response.
  for(NSUInteger offset=0;offset<reply.length;offset+=32768)
   [self.client URLProtocol:self didLoadData:[reply subdataWithRange:NSMakeRange(offset,MIN((NSUInteger)32768,reply.length-offset))]];
  [self.client URLProtocolDidFinishLoading:self];return;
 }
 NSArray *items=request[@"items"];
 // Public fixture labels only; name every unexpected text so a regression is diagnosable from CI logs.
 if(items.count!=3)NSLog(@"Unexpected fallback fixture request action=%@ path=%@ itemCount=%lu texts=%@",request[@"action"],self.request.URL.path,(unsigned long)items.count,[items valueForKey:@"text"]);
 assert([request[@"action"] isEqual:@"missing"] && items.count==3);
 @synchronized(MirsaFallbackProtocol.class){fixtureCalls++;fixtureItems=items.count;fixtureItemTexts=[items valueForKey:@"text"];}
 NSMutableArray *entries=[NSMutableArray array];
 for(NSDictionary *item in items)[entries addObject:@{@"source":item[@"text"],@"labelId":NSUUID.UUID.UUIDString,@"reviewId":NSUUID.UUID.UUIDString,@"kind":@"missing",@"version":@1}];
 NSMutableArray *networkEntries=[NSMutableArray array];
 for(NSDictionary *item in items)[networkEntries addObject:@{@"source":item[@"text"],@"translation":@"ترجمة مرفوضة",@"version":@999,@"provenance":@"kat"}];
 NSDictionary *reply=@{@"bundleId":request[@"bundleId"],@"revision":request[@"revision"],@"translations":@{},@"entries":fixtureCode==200?@[]:networkEntries,
  @"deferred":fixtureCode==200?@"kat_review_required":[NSString stringWithFormat:@"provider_%ld",(long)fixtureCode],@"queue":@{@"persisted":@YES,@"entries":entries}};
 NSHTTPURLResponse *response=[[NSHTTPURLResponse alloc]initWithURL:self.request.URL statusCode:fixtureCode HTTPVersion:@"HTTP/1.1" headerFields:@{@"Content-Type":@"application/json"}];
 [self.client URLProtocol:self didReceiveResponse:response cacheStoragePolicy:NSURLCacheStorageNotAllowed];
 [self.client URLProtocol:self didLoadData:[NSJSONSerialization dataWithJSONObject:reply options:0 error:NULL]];
 [self.client URLProtocolDidFinishLoading:self];
}
- (void)stopLoading { self.fixtureStopped=YES; }
@end
@interface NSURLSessionConfiguration (MirsaFallbackFixture)
+ (NSURLSessionConfiguration *)mirsaFixtureConfiguration;
@end
@implementation NSURLSessionConfiguration (MirsaFallbackFixture)
+ (NSURLSessionConfiguration *)mirsaFixtureConfiguration {
 NSURLSessionConfiguration *config=[self mirsaFixtureConfiguration]; // original after swap
 config.protocolClasses=@[MirsaFallbackProtocol.class];return config;
}
@end
// Deterministic fixture-only negative control, independent of network timing.
// Cancellation queued by the first chunk must run before the next chunk. The
// negative build removes only the cancellation guard and must fail this check.
@interface MirsaFixtureCancellationClient : NSObject <NSURLProtocolClient>
@property(nonatomic) NSUInteger chunks;
@property(nonatomic) BOOL finished;
@property(nonatomic) BOOL drained;
@end
@implementation MirsaFixtureCancellationClient
- (void)URLProtocol:(NSURLProtocol *)protocol didLoadData:(NSData *)data {
 (void)data;self.chunks++;
 if(self.chunks==1)dispatch_async(dispatch_get_main_queue(),^{
  [protocol stopLoading];
  dispatch_async(dispatch_get_main_queue(),^{self.drained=YES;});
 });
}
- (void)URLProtocolDidFinishLoading:(NSURLProtocol *)protocol {(void)protocol;self.finished=YES;}
- (void)URLProtocol:(NSURLProtocol *)protocol didFailWithError:(NSError *)error {(void)protocol;(void)error;assert(NO);}
- (void)URLProtocol:(NSURLProtocol *)protocol didReceiveResponse:(NSURLResponse *)response cacheStoragePolicy:(NSURLCacheStoragePolicy)policy {(void)protocol;(void)response;(void)policy;}
- (void)URLProtocol:(NSURLProtocol *)protocol wasRedirectedToRequest:(NSURLRequest *)request redirectResponse:(NSURLResponse *)response {(void)protocol;(void)request;(void)response;assert(NO);}
- (void)URLProtocol:(NSURLProtocol *)protocol didReceiveAuthenticationChallenge:(NSURLAuthenticationChallenge *)challenge {(void)protocol;(void)challenge;assert(NO);}
- (void)URLProtocol:(NSURLProtocol *)protocol didCancelAuthenticationChallenge:(NSURLAuthenticationChallenge *)challenge {(void)protocol;(void)challenge;}
- (void)URLProtocol:(NSURLProtocol *)protocol cachedResponseIsValid:(NSCachedURLResponse *)cachedResponse {(void)protocol;(void)cachedResponse;}
@end
static void FixtureAssertCancelledDeliveryStops(void) {
 MirsaFixtureCancellationClient *client=[MirsaFixtureCancellationClient new];
 MirsaFallbackProtocol *protocol=[[MirsaFallbackProtocol alloc] initWithRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:@"https://staging.fixture.invalid/cancellation-probe"]] cachedResponse:nil client:client];
 protocol.fixtureReply=[NSData dataWithBytesNoCopy:calloc(65537,1) length:65537 freeWhenDone:YES];
 [protocol fixtureDeliverNextChunk];
 NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:2];
 while(!client.drained){
  assert(deadline.timeIntervalSinceNow>0);
  [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
 }
 NSLog(@"Cancelled fixture delivery observed chunks=%lu finished=%d",(unsigned long)client.chunks,client.finished);
 assert(client.chunks==1 && !client.finished);
}
int main(int argc,char **argv) {@autoreleasepool {
 FixtureAssertCancelledDeliveryStops();
 assert(NetworkSafe(@"设置"));
 assert(NetworkSafe(@"设置 %@") && NetworkSafe(@"설정 %lld") && NetworkSafe(@"せってい %.*f"));
 assert(HasCJK(@"せってい") && HasCJK(@"설정") && HasCJK(@"ㄱ"));
 assert(PlaceholdersPreserved(@"设置 %lld %.*f %%",@"الإعدادات %lld %.*f %%"));
 assert(!PlaceholdersPreserved(@"设置 %lld %.*f",@"الإعدادات %.*f %lld"));
 assert(!PlaceholdersPreserved(@"设置 %lld",@"الإعدادات %ld"));
 assert(!PlaceholdersPreserved(@"设置 %.*f",@"الإعدادات %.2f"));
 assert(!PlaceholdersPreserved(@"设置 %%",@"الإعدادات %"));
 assert(PlaceholdersPreserved(@"设置 %1$*2$.*3$f %4$lld",@"الإعدادات %4$lld %1$*2$.*3$f"));
 assert(!PlaceholdersPreserved(@"设置 %1$*2$.*3$f",@"الإعدادات %1$*3$.*2$f"));
 assert(!PlaceholdersPreserved(@"设置 %1$*.*3$f %4$lld",@"الإعدادات %4$lld %1$*.*3$f"));
 assert(!PlaceholdersPreserved(@"<b data='%lld'>设置 %.*f</b>",@"<b data='%.*f'>إعدادات %lld</b>"));
 assert([IsolateLatin(@"قيمة %lld و%.*f و%1$*2$.*3$f %%") isEqual:@"قيمة %lld و%.*f و%1$*2$.*3$f %%"]);

 for(NSString *s in @[@"用户邮件 test@example.com",@"设置 https://example.com",@"设置 /private/test",@"密码 abc",@"订单 123456",@"设置 api_key=abc",@"设置 example.org"]){assert(!NetworkSafe(s));}
 assert([Placeholders(@"النسخة %1$@ %@ %02d {build}") isEqual:Placeholders(@"版本 %1$@ %@ %02d {build}")]);
 assert(![Placeholders(@"版本 %@") isEqual:Placeholders(@"النسخة %d")]);
 NSMutableString *s=[NSMutableString string];
 for(int i=0;i<4095;i++)[s appendString:@"中"];
 [s appendString:@"𠀀"];
 NSString *cut=SafePrefix(s,4096);
 assert(cut.length==4095 && [cut dataUsingEncoding:NSUTF8StringEncoding]);
 assert(HasCJK(@"𠀀") && !HasCJK(@"مرحبا"));
 // Verify permission repair of an existing app-local diagnostic file.
 NSString *dir=[NSHomeDirectory() stringByAppendingPathComponent:@"Documents"];
 [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
 NSString *path=[dir stringByAppendingPathComponent:@"MirsaTranslateMissing.txt"];
 [[NSFileManager defaultManager] removeItemAtPath:path error:NULL];
 int fd=open(path.fileSystemRepresentation,O_WRONLY|O_CREAT,0644);assert(fd>=0);close(fd);chmod(path.fileSystemRepresentation,0644);
 LogMissing(s,s);dispatch_sync(missingQueue,^{});
 struct stat st;assert(lstat(path.fileSystemRepresentation,&st)==0 && (st.st_mode&0777)==0600);
 NSData *lines=[NSData dataWithContentsOfFile:path];assert(lines.length>0);
 // Symlinks must not be followed or modify the target.
 [[NSFileManager defaultManager] removeItemAtPath:path error:NULL];
 NSString *target=[dir stringByAppendingPathComponent:@"MirsaTranslateSmokeTarget"];
 [@"sentinel" writeToFile:target atomically:YES encoding:NSUTF8StringEncoding error:NULL];
 assert(symlink(target.fileSystemRepresentation,path.fileSystemRepresentation)==0);
 LogMissing(@"另一项",@"另一项");dispatch_sync(missingQueue,^{});
 assert([[NSString stringWithContentsOfFile:target encoding:NSUTF8StringEncoding error:NULL] isEqual:@"sentinel"]);
 [[NSFileManager defaultManager] removeItemAtPath:path error:NULL];
 [[NSFileManager defaultManager] removeItemAtPath:target error:NULL];
 // Signed public vector has no corresponding server capability, so it grants nothing online.
 assert(argc==2);
 NSDictionary *c=[NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:@(argv[1])] options:0 error:NULL];
 assert(ValidActivation(c,@"com.example.activationfixture",2000000010));
 onlineClock=FixtureNow;onlineTestActivationBundle=@"com.example.activationfixture";
 assert(!ValidActivation(c,@"com.other.app",2000000010));
 assert(!ValidActivation(c,@"com.example.activationfixture",2000086401));
 for(NSString *key in @[@"activation",@"revision",@"installationId",@"token"]){
  NSMutableDictionary *bad=[c mutableCopy];bad[key]=@"tampered";
  assert(!ValidActivation(bad,@"com.example.activationfixture",2000000010));
 }
 NSString *suite=[@"mirsa.queue.smoke." stringByAppendingString:NSUUID.UUID.UUIDString];
 NSUserDefaults *prefs=[[NSUserDefaults alloc] initWithSuiteName:suite];
 assert(BannerShouldShow(prefs,@"com.first.app",YES));
 assert(!BannerShouldShow(prefs,@"com.first.app",NO));
 BannerPresentInWindow(nil,prefs,@"com.first.app",YES);
 assert(BannerShouldShow(prefs,@"com.first.app",YES)); // never marked on unavailable window
 [prefs setBool:YES forKey:BannerPreferenceKey(@"com.first.app")];
 NSUserDefaults *restarted=[[NSUserDefaults alloc] initWithSuiteName:suite];
 assert(!BannerShouldShow(restarted,@"com.first.app",YES));
 assert(BannerShouldShow(restarted,@"com.second.app",YES));
 assert(!pendingTranslationAlert);BannerRemove();
 // Actual modal visibility, duration, dismissal and persistence are separately
 // exercised by RuntimeTranslate25UITests against a UIApplication fixture.
 [prefs removePersistentDomainForName:suite];
 onlineConfig=c;onlinePositive=[NSMutableDictionary dictionary];onlineMeta=[NSMutableDictionary dictionary];onlineUncovered=[NSMutableSet setWithObject:@"设置"];
 ApplyOnlineEntries(@[@{@"source":@"设置",@"translation":@"الإعدادات",@"provenance":@"kat",@"version":@2}]);
 assert([OnlineLookup(@"设置") isEqual:@"الإعدادات"] && !onlineUncovered.count);
 assert([onlineMeta[@"设置"][@"p"] isEqual:@"kat"] && [onlineMeta[@"设置"][@"v"] integerValue]==2);
 ApplyOnlineEntries(@[@{@"source":@"设置",@"translation":@"خطأ",@"provenance":@"gemini",@"version":@99}]);
 assert([OnlineLookup(@"设置") isEqual:@"الإعدادات"]); // late Gemini cannot replace Kat
 // A Muse correction is reviewed text too: it replaces Gemini, and a later
 // Gemini entry never replaces it, even with a higher version.
 ApplyOnlineEntries(@[@{@"source":@"Muse test",@"translation":@"اختبار أولي",@"version":@1,@"provenance":@"gemini"}]);
 assert([OnlineLookup(@"Muse test") isEqual:@"اختبار أولي"]);
 ApplyOnlineEntries(@[@{@"source":@"Muse test",@"translation":@"تصحيح موسى",@"version":@2,@"provenance":@"muse"}]);
 assert([OnlineLookup(@"Muse test") isEqual:@"تصحيح موسى"] && [onlineMeta[@"Muse test"][@"p"] isEqual:@"muse"]);
 ApplyOnlineEntries(@[@{@"source":@"Muse test",@"translation":@"خطأ",@"version":@99,@"provenance":@"gemini"}]);
 assert([OnlineLookup(@"Muse test") isEqual:@"تصحيح موسى"]); // late Gemini cannot replace Muse
 assert(ProvenanceValid(@"muse"));
 ApplyOnlineEntries(@[@{@"source":@"说明",@"translation":@"شرح"}]);
 assert(!OnlineLookup(@"说明")); // unversioned candidates remain rejected
 onlinePositive=[NSMutableDictionary dictionary];onlineMeta=[NSMutableDictionary dictionary];LoadOnlineCache();
 assert([OnlineLookup(@"设置") isEqual:@"الإعدادات"]); // exact next-launch load path
 NSString *oldKey=DictionaryCacheKey();
 NSMutableDictionary *other=[c mutableCopy];other[@"revision"]=[@"b" stringByPaddingToLength:64 withString:@"b" startingAtIndex:0];
 onlineConfig=other;onlinePositive=[NSMutableDictionary dictionary];onlineMeta=[NSMutableDictionary dictionary];LoadOnlineCache();assert(!OnlineLookup(@"设置"));
 onlineConfig=c;
 ApplyOnlineEntries(@[@{@"source":@"设置 %d",@"translation":@"الإعدادات %@",@"provenance":@"kat",@"version":@2}]);
 assert(!OnlineLookup(@"设置 %d")); // placeholders never changed
 [NSUserDefaults.standardUserDefaults removeObjectForKey:oldKey];
 // Exercise REAL runtime queue batching and original-rendering path on both fallback kinds.
 Method original=class_getClassMethod(NSURLSessionConfiguration.class,@selector(ephemeralSessionConfiguration));
 Method mocked=class_getClassMethod(NSURLSessionConfiguration.class,@selector(mirsaFixtureConfiguration));
 method_exchangeImplementations(original,mocked);
 // Ten thousand Kat-authored synthetic entries must survive every dictionary path.
 // Keep English public UI sources alphabetic, so the privacy screen stays unchanged.
 NSMutableArray *large=[NSMutableArray array];
 NSMutableDictionary *embedded=[NSMutableDictionary dictionary];
 NSString *arabic=@"خيار من قائمة التطبيق لعرض تفاصيل العنصر المحدد";
 for(NSUInteger i=0;i<10000;i++){
  NSString *source=FixtureSource(i);assert(DictionarySourceSafe(source));
  [large addObject:@{@"source":source,@"translation":arabic,@"version":@1,@"provenance":@"kat"}];
  embedded[source]=arabic;
 }
 NSString *last=FixtureSource(9999);
 NSDictionary *savedTable=table,*savedPieces=pieces;
 NSArray *savedRules=rules,*savedPieceKeys=pieceKeys;
 ApplyEmbeddedConfig(@{@"translations":embedded,@"substrings":@{},@"regex":@[]});
 enabled=YES;assert(table.count==10000 && [Translate(last) isEqual:arabic]);
 InstallTranslationHooks();
 UILabel *largeLabel=[UILabel new];largeLabel.text=last;assert([largeLabel.text isEqual:arabic]);
 table=@{};pieces=@{};rules=@[];pieceKeys=@[];
 NSMutableDictionary *largeConfig=[c mutableCopy];largeConfig[@"endpoint"]=@"https://staging.fixture.invalid/runtime";
 onlineConfig=largeConfig;onlinePositive=[NSMutableDictionary dictionary];onlineMeta=[NSMutableDictionary dictionary];
 onlineNegative=[NSMutableDictionary dictionary];onlinePending=[NSMutableSet set];onlinePendingOrder=[NSMutableArray array];onlineUncovered=[NSMutableSet set];
 onlineQueue=dispatch_queue_create("mirsa.runtime.fixture.large",DISPATCH_QUEUE_SERIAL);
 fixtureDictionaryEntries=large;onlineLastRefresh=0;onlineRefreshScheduled=YES;
 NSData *wire=[NSJSONSerialization dataWithJSONObject:@{@"entries":large} options:0 error:NULL];
 assert(wire.length>1048576 && wire.length<8*1024*1024);
 RefreshOnlineDictionary();
 assert(onlinePositive.count==10000 && [Translate(last) isEqual:arabic]);
 largeLabel.text=last;assert([largeLabel.text isEqual:arabic]);
 assert([onlineMeta[last][@"p"] isEqual:@"kat"] && [onlineMeta[last][@"v"] integerValue]==1);
 NSData *cached=[NSUserDefaults.standardUserDefaults objectForKey:DictionaryCacheKey()];
 assert(cached.length>1048576 && cached.length<=8*1024*1024);
 onlinePositive=[NSMutableDictionary dictionary];onlineMeta=[NSMutableDictionary dictionary];
 LoadOnlineCache();assert(onlinePositive.count==10000 && [Translate(last) isEqual:arabic]);
 largeLabel.text=last;assert([largeLabel.text isEqual:arabic]);
 // Scope, monotonic provenance, and expiry remain enforced on the large dictionary.
 ApplyOnlineEntries(@[@{@"source":last,@"translation":@"نص آخر",@"version":@999,@"provenance":@"gemini"}]);
 assert([Translate(last) isEqual:arabic]);
 NSMutableDictionary *expired=[largeConfig mutableCopy];expired[@"expiresAt"]=@"2000-01-01T00:00:00Z";
 onlineConfig=expired;assert([Translate(last) isEqual:last]);onlineConfig=largeConfig;
 // Refresh response byte overflow fails closed without replacing the cache.
 NSMutableDictionary *overflowConfig=[largeConfig mutableCopy];
 overflowConfig[@"endpoint"]=@"https://staging.fixture.invalid/overflow-refresh";onlineConfig=overflowConfig;
 assert(!FixtureOnlinePost(@"refresh",nil));
 @synchronized(MirsaFallbackProtocol.class){NSLog(@"Overflow refresh observed calls=%lu",(unsigned long)fixtureOverflowRefreshCalls);assert(fixtureOverflowRefreshCalls==1);}
 assert(onlinePositive.count==10000 && [[NSUserDefaults.standardUserDefaults objectForKey:DictionaryCacheKey()] isEqual:cached]);
 // Missing retains its separate 64KiB transport cap even for these larger apps.
 overflowConfig=[largeConfig mutableCopy];
 overflowConfig[@"endpoint"]=@"https://staging.fixture.invalid/overflow-missing";onlineConfig=overflowConfig;
 assert(!FixtureOnlinePost(@"missing",@[@{@"id":@"s0",@"text":@"设置"}]));
 @synchronized(MirsaFallbackProtocol.class){NSLog(@"Overflow missing observed calls=%lu",(unsigned long)fixtureOverflowMissingCalls);assert(fixtureOverflowMissingCalls==1);}
 fixtureDictionaryEntries=nil;onlineConfig=largeConfig;
 // Model a late startLoading after the overflow scenario has ended. Its route
 // and size stay correct even when all shared dictionary state is cleared.
 assert(FixtureOverflowBytes([NSURLRequest requestWithURL:[NSURL URLWithString:@"https://staging.fixture.invalid/overflow-refresh"]])==8*1024*1024+1);
 assert(FixtureOverflowBytes([NSURLRequest requestWithURL:[NSURL URLWithString:@"https://staging.fixture.invalid/overflow-missing"]])==65537);
 assert(!FixtureOverflowBytes([NSURLRequest requestWithURL:[NSURL URLWithString:@"https://staging.fixture.invalid/runtime"]]));
 // Unknown-length chunked overflow is rejected by the actual delegate as well.
 // A session satisfies the delegate API nonnull contract; no task is created.
 NSURLSession *probeSession=[NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration];
 MirsaCancellationProbe *cancelled=[MirsaCancellationProbe new];
 for(NSNumber *cap in @[@(8*1024*1024),@65536]){
  for(NSUInteger extra=0;extra<=1;extra++){
   MirsaNoRedirect *headerProbe=[MirsaNoRedirect new];headerProbe.maximumBodyBytes=cap.unsignedIntegerValue;
   NSHTTPURLResponse *response=[[NSHTTPURLResponse alloc] initWithURL:[NSURL URLWithString:@"https://staging.fixture.invalid/header-probe"] statusCode:200 HTTPVersion:@"HTTP/1.1" headerFields:@{@"Content-Length":[NSString stringWithFormat:@"%lu",(unsigned long)(cap.unsignedIntegerValue+extra)]}];
   __block BOOL checked=NO;
   [headerProbe URLSession:probeSession dataTask:(NSURLSessionDataTask *)(id)cancelled didReceiveResponse:response completionHandler:^(NSURLSessionResponseDisposition disposition){
    assert(disposition==(extra?NSURLSessionResponseCancel:NSURLSessionResponseAllow));checked=YES;
   }];
   assert(checked);
  }
 }
 MirsaNoRedirect *bounded=[MirsaNoRedirect new];
 [bounded URLSession:probeSession dataTask:(NSURLSessionDataTask *)(id)cancelled didReceiveData:[NSMutableData dataWithLength:8*1024*1024+1]];
 assert(bounded.error && !bounded.body.length && cancelled.cancellations==1);
 bounded=[MirsaNoRedirect new];bounded.maximumBodyBytes=65536;
 [bounded URLSession:probeSession dataTask:(NSURLSessionDataTask *)(id)cancelled didReceiveData:[NSMutableData dataWithLength:65537]];
 assert(bounded.error && !bounded.body.length && cancelled.cancellations==2);
 [probeSession finishTasksAndInvalidate];
 // Oversized cache is rejected before parsing, leaving no partial dictionary.
 [NSUserDefaults.standardUserDefaults setObject:[NSMutableData dataWithLength:8*1024*1024+1] forKey:DictionaryCacheKey()];
 onlinePositive=[NSMutableDictionary dictionary];onlineMeta=[NSMutableDictionary dictionary];LoadOnlineCache();assert(!onlinePositive.count);
 [NSUserDefaults.standardUserDefaults setObject:cached forKey:DictionaryCacheKey()];
 LoadOnlineCache();assert(onlinePositive.count==10000);
 // No entry-count cap any more: a batch of 20001 entries applies in full
 // (duplicates of one source collapse to that source), and distinct sources
 // past the old 20k ceiling merge like any other.
 NSMutableArray *tooMany=[NSMutableArray arrayWithCapacity:20001];
 for(NSUInteger i=0;i<20001;i++)[tooMany addObject:large[0]];
 ApplyOnlineEntries(tooMany);assert(onlinePositive.count==10000);
 assert(MirsaRuntimeTestApplyJSON([[[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:@{@"entries":tooMany} options:0 error:NULL] encoding:NSUTF8StringEncoding] UTF8String]));
 for(NSUInteger i=10000;i<20001;i++){
  NSString *source=FixtureSource(i);
  os_unfair_lock_lock(&onlineLock);
  BOOL merged=MergeOnlineLocked(source,arabic,1,@"kat");
  os_unfair_lock_unlock(&onlineLock);assert(merged);
 }
 assert(onlinePositive.count==20001 && [OnlineLookup(FixtureSource(20000)) isEqual:arabic]);
 // Existing entries can still receive newer Kat versions at the capacity limit.
 ApplyOnlineEntries(@[@{@"source":last,@"translation":arabic,@"version":@2,@"provenance":@"kat"}]);
 assert([onlineMeta[last][@"v"] integerValue]==2);
 [NSUserDefaults.standardUserDefaults removeObjectForKey:DictionaryCacheKey()];
 // Fifty thousand entries arrive through the paged refresh (5000 per page,
 // 10 pages) and merge in full, with a cache roundtrip under the 8MiB cap.
 // A short Arabic translation keeps the 50k-entry cache near 3MiB.
 NSMutableArray *huge=[NSMutableArray array];
 for(NSUInteger i=0;i<50000;i++)[huge addObject:@{@"source":FixtureSource(i),@"translation":@"ترجمة",@"version":@1,@"provenance":@"kat"}];
 NSMutableDictionary *hugeConfig=[c mutableCopy];hugeConfig[@"endpoint"]=@"https://staging.fixture.invalid/runtime";
 onlineConfig=hugeConfig;onlinePositive=[NSMutableDictionary dictionary];onlineMeta=[NSMutableDictionary dictionary];
 onlineNegative=[NSMutableDictionary dictionary];onlinePending=[NSMutableSet set];onlinePendingOrder=[NSMutableArray array];onlineUncovered=[NSMutableSet set];
 onlineQueue=dispatch_queue_create("mirsa.runtime.fixture.huge",DISPATCH_QUEUE_SERIAL);
 fixtureDictionaryEntries=huge;fixtureDictionaryPageSize=5000;onlineLastRefresh=0;onlineRefreshScheduled=YES;
 RefreshOnlineDictionary();
 assert(onlinePositive.count==50000 && [Translate(FixtureSource(49999)) isEqual:@"ترجمة"]);
 assert([onlineMeta[FixtureSource(49999)][@"p"] isEqual:@"kat"]);
 NSData *hugeCached=[NSUserDefaults.standardUserDefaults objectForKey:DictionaryCacheKey()];
 assert(hugeCached.length>1048576 && hugeCached.length<=8*1024*1024);
 onlinePositive=[NSMutableDictionary dictionary];onlineMeta=[NSMutableDictionary dictionary];
 LoadOnlineCache();assert(onlinePositive.count==50000 && [Translate(FixtureSource(49999)) isEqual:@"ترجمة"]);
 fixtureDictionaryEntries=nil;fixtureDictionaryPageSize=0;
 // End the large-dictionary UI scenario before replacing its dictionary. The
 // runtime intentionally remembers live label sources for deferred reapply;
 // retaining this source would add FixtureSource(9999) to the next batch.
 largeLabel.text=nil;
 assert(![objc_getAssociatedObject(largeLabel,&sourceRecordsKey) count]);
 [NSUserDefaults.standardUserDefaults removeObjectForKey:DictionaryCacheKey()];
 onlinePositive=[NSMutableDictionary dictionary];onlineMeta=[NSMutableDictionary dictionary];onlineConfig=c;
 table=savedTable;pieces=savedPieces;rules=savedRules;pieceKeys=savedPieceKeys;
 onlineRefreshScheduled=NO;onlineLastRefresh=0;
 NSLog(@"Native 10000-entry embedded / full refresh / cache roundtrip and bounded overflow smoke passed");
 onlineClock=FixtureNow;onlineTestActivationBundle=@"com.example.activationfixture";
 enabled=YES; // Execute the actual render path, not its disabled early return.
 for(NSNumber *code in @[@429,@503,@403,@200]){
  NSMutableDictionary *fixture=[c mutableCopy];fixture[@"endpoint"]=@"https://staging.fixture.invalid/runtime";
  fixture[@"expiresAt"]=@"2033-05-19T03:33:20Z";onlineConfig=fixture;
  onlinePositive=[NSMutableDictionary dictionary];onlineMeta=[NSMutableDictionary dictionary];onlinePending=[NSMutableSet set];onlinePendingOrder=[NSMutableArray array];
  onlineNegative=[NSMutableDictionary dictionary];onlineUncovered=[NSMutableSet set];onlineAttempts=[NSMutableDictionary dictionary];onlineBudgetStart=0;onlineAttemptStart=0;onlineIssued=0;onlineWaiting=0;onlineFlushScheduled=NO;onlineFlushRunning=NO;onlineFlushGeneration++;onlineFlushDeadline=0;
  onlineQueue=dispatch_queue_create("mirsa.runtime.fixture.batch",DISPATCH_QUEUE_SERIAL);
  fixtureCode=code.integerValue;fixtureCalls=0;fixtureItems=0;fixtureItemTexts=nil;
  NSArray *sources=@[@"重试按钮",@"帮助按钮",@"更多按钮"];
  NSTimeInterval started=NSDate.date.timeIntervalSince1970;
  for(NSString *source in sources){assert([Translate(source) isEqual:source]);}
  assert(onlineWaiting==3); // Translate itself enqueued the missing labels.
  assert(NSDate.date.timeIntervalSince1970-started<0.2); // rendering did not wait for HTTP
  NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:5];
  BOOL waiting=YES;
  while(waiting && deadline.timeIntervalSinceNow>0){
   [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
   os_unfair_lock_lock(&onlineLock);waiting=onlineNegative.count!=3 || onlineFlushRunning;os_unfair_lock_unlock(&onlineLock);
  }
  assert(!waiting);
  // A transient failure intentionally retains pending work for its bounded retry.
  os_unfair_lock_lock(&onlineLock);
  if(fixtureCode==200){
   assert(!onlineWaiting && !onlinePending.count && !onlineFlushScheduled);
   assert(onlineRefreshScheduled); // persisted Kat-only queue follows dictionary refresh, not repeated missing
  }else{
   assert(onlineWaiting==3 && onlinePending.count==3 && onlineFlushScheduled);
   assert(onlineFlushDeadline>=FixtureNow()+59);
  }
  assert(onlineIssued==3);
  for(NSString *source in sources)assert([onlineAttempts[source] unsignedIntegerValue]==1);
  os_unfair_lock_unlock(&onlineLock);
  @synchronized(MirsaFallbackProtocol.class){assert(fixtureCalls==1 && fixtureItems==3);
  // Encounter order, not alphabetical: the batch keeps the order the
  // texts were first seen on screen (重试/帮助/更多), while the old
  // sorted set would have sent 帮助/更多/重试.
  assert([fixtureItemTexts isEqualToArray:sources]);}
  for(NSString *source in sources){assert(!OnlineLookup(source));assert([Translate(source) isEqual:source]);}
  assert(!onlinePositive.count && onlineNegative.count==3);
  assert(!OnlineDenied() && OnlineUsable());
  NSString *explicitKey=[@"MirsaTranslationExplicitRevoked26." stringByAppendingString:ActivationHash(onlineConfig[@"token"])];
  assert(![NSUserDefaults.standardUserDefaults boolForKey:explicitKey]);
  // The final 200 succeeds after the 403 using the same signed activation.
  os_unfair_lock_lock(&onlineLock);
  [onlinePending removeAllObjects];[onlinePendingOrder removeAllObjects];onlineWaiting=0;
  onlineFlushScheduled=NO;onlineFlushDeadline=0;onlineFlushGeneration++;
  os_unfair_lock_unlock(&onlineLock);
 }
 method_exchangeImplementations(original,mocked);
 NSLog(@"Native 429/503/403 reject network entries without permanent denial; persisted Kat-only 200 recovers");
 // Invalid activation cannot reach the transport, including through a retry path.
 NSInteger previousCalls=fixtureCalls;
 NSMutableDictionary *badActivation=[onlineConfig mutableCopy];badActivation[@"activation"]=@"tampered";onlineConfig=badActivation;
 assert(!OnlineUsable() && !OnlinePost(@"missing",@[@{@"id":@"s0",@"text":@"重试按钮"}]));
 assert(fixtureCalls==previousCalls);
 NSLog(@"Native policy, activation, queue cache and banner persistence smoke passed");return 0;
}}
