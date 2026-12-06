#define LE_TESTING 1
#import "LiveEdit.m"

static NSMutableArray *failures;
static NSUInteger checks;
#define CHECK(expr) do { checks++;if(!(expr))[failures addObject:@#expr]; }while(0)
static NSMutableDictionary *Edit(UIView *v, NSDictionary *props) {
    return [@{@"path":LEPath(v),@"version":LEVersion(),@"enabled":@YES,@"props":props} mutableCopy];
}
// Exercise the production wrapper without issuing a network request.
static NSURLResponse *fixtureResponse;
static NSData *fixtureData;
static NSUInteger callbacks;
static NSURLSessionDataTask *LEFakeTask(id target,SEL cmd,NSURLRequest *request,void (^completion)(NSData *,NSURLResponse *,NSError *)) {
    (void)target;(void)cmd;(void)request;
    completion(fixtureData,fixtureResponse,nil);return nil;
}
static void LERunFakeRequest(NSURLRequest *request) {
    LETask(nil,NULL,request,^(NSData *d,NSURLResponse *r,NSError *e){CHECK(d==fixtureData && r==fixtureResponse && e==nil);callbacks++;});
}
@interface LETestApp : UIResponder <UIApplicationDelegate>
@property(nonatomic,strong) UIWindow *window;
@end
@implementation LETestApp
- (BOOL)application:(UIApplication *)app didFinishLaunchingWithOptions:(NSDictionary *)options {
    (void)app;(void)options;
    failures=[NSMutableArray array];
    self.window=[[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];self.window.rootViewController=[UIViewController new];[self.window makeKeyAndVisible];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC),dispatch_get_main_queue(),^{[self run];});return YES;
}
- (void)run {
    LE=[MirsaLiveEditController new];[LE.timer invalidate];LE.timer=nil;[LE.edits removeAllObjects];LE.window=self.window;
    UIView *root=self.window.rootViewController.view;
    UILabel *label=[[UILabel alloc] initWithFrame:CGRectMake(20,100,200,40)];label.text=@"Fixture original";label.accessibilityIdentifier=@"fixture.title";[root addSubview:label];
    CHECK(LESafeView(label));
    NSArray *stable=LEPath(label);label.text=@"changed";CHECK([stable isEqual:LEPath(label)]);label.text=@"Fixture original";
    UITextField *secure=[UITextField new];secure.secureTextEntry=YES;[root addSubview:secure];CHECK(!LESafeView(secure));UILabel *nestedSecret=[UILabel new];[secure addSubview:nestedSecret];CHECK(!LESafeView(nestedSecret));
    UITextView *input=[UITextView new];[root addSubview:input];CHECK(!LESafeView(input));
    UILabel *secret=[UILabel new];secret.accessibilityIdentifier=@"password.value";[root addSubview:secret];CHECK(!LESafeView(secret));
    CHECK(LESecret(@"Authorization"));CHECK(LESecret(@"Set-Cookie"));CHECK(LESecret(@"api_key"));CHECK(LESecret(@"Password"));
    NSMutableDictionary *edit=Edit(label,@{@"text":@"Fixture edit",@"size":@22,@"alpha":@0.8,@"radius":@4,@"color":@[@0,@0,@0,@1],@"hidden":@NO});
    CHECK(LEValidEdit(edit));
    for(id bad in @[@{ @"selector":@"performSelector:"},@{@"size":@121},@{@"size":@5},@{@"alpha":@2},@{@"color":@[@1,@0,@0]},@{@"text":@4}]) {NSMutableDictionary *e=[edit mutableCopy];e[@"props"]=bad;CHECK(!LEValidEdit(e));}
    NSMutableDictionary *deep=[edit mutableCopy];NSMutableArray *parts=[NSMutableArray array];for(NSUInteger i=0;i<41;i++)[parts addObject:[stable lastObject]];deep[@"path"]=parts;CHECK(!LEValidEdit(deep));
    NSMutableDictionary *badID=[edit mutableCopy];badID[@"path"]=@[@{@"class":@"UILabel",@"id":@"access_token",@"index":@0}];CHECK(!LEValidEdit(badID));
    NSMutableDictionary *badIndex=[edit mutableCopy];badIndex[@"path"]=@[@{@"class":@"UILabel",@"id":@"ok",@"index":@(-1)}];CHECK(!LEValidEdit(badIndex));
    [LE apply:edit[@"props"] to:label];CHECK([label.text isEqual:@"Fixture edit"]);CHECK(label.font.pointSize==22);CHECK(fabs(label.alpha-.8)<.001);CHECK(label.layer.cornerRadius==4);
    [LE restore:label];CHECK([label.text isEqual:@"Fixture original"]);CHECK(label.alpha==1);CHECK(label.layer.cornerRadius==0);
    LE.selected=label;[LE change:@"text" value:@"Persisted replacement"];CHECK([label.text isEqual:@"Persisted replacement"]);CHECK(LE.edits.count==1);
    NSDictionary *onDisk=[NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfURL:LE.store] options:0 error:nil];CHECK([onDisk[@"bundle"] isEqual:NSBundle.mainBundle.bundleIdentifier]);CHECK([onDisk[@"edits"] count]==1);
    CHECK(![[[NSString alloc] initWithData:[NSData dataWithContentsOfURL:LE.store] encoding:NSUTF8StringEncoding] containsString:@"Fixture original"]);
    [LE resetApplied];LE.edits[0][@"enabled"]=@NO;[LE refresh];CHECK([label.text isEqual:@"Fixture original"]);
    LE.edits[0][@"enabled"]=@YES;LE.edits[0][@"version"]=@"different-version";[LE refresh];CHECK([label.text isEqual:@"Fixture original"]);CHECK(![LE matches:LE.edits[0]]);
    LE.edits[0][@"version"]=LEVersion();[LE refresh];CHECK([label.text isEqual:@"Persisted replacement"]);CHECK([LE matches:LE.edits[0]]);
    CHECK(!label.userInteractionEnabled);
    NSUInteger budget=5000;BOOL blocked=NO;
    CGPoint point=[label convertPoint:CGPointMake(5,5) toView:self.window];
    CHECK(LEVisibleViewAtPoint(self.window,point,0,&budget,&blocked)==label);
    secure.frame=label.frame;[root bringSubviewToFront:secure];budget=5000;blocked=NO;
    CHECK(LEVisibleViewAtPoint(self.window,point,0,&budget,&blocked)==nil && blocked);
    secure.hidden=YES;budget=5000;blocked=NO;
    CHECK(LEVisibleViewAtPoint(self.window,point,0,&budget,&blocked)==label);
    UIScrollView *scroller=[[UIScrollView alloc] initWithFrame:CGRectMake(20,180,180,60)];
    scroller.contentSize=CGSizeMake(180,240);scroller.clipsToBounds=YES;[root addSubview:scroller];
    UILabel *scrollLabel=[[UILabel alloc] initWithFrame:CGRectMake(0,125,120,20)];[scroller addSubview:scrollLabel];
    scroller.contentOffset=CGPointMake(0,110);budget=5000;blocked=NO;
    CHECK(LEVisibleViewAtPoint(self.window,[scrollLabel convertPoint:CGPointMake(4,4) toView:self.window],0,&budget,&blocked)==scrollLabel);
    scroller.contentOffset=CGPointZero;budget=5000;blocked=NO;
    CHECK(LEVisibleViewAtPoint(self.window,[scrollLabel convertPoint:CGPointMake(4,4) toView:self.window],0,&budget,&blocked)!=scrollLabel);
    NSMutableDictionary *first=LE.edits.firstObject;NSArray *stale=[LE.edits copy];
    CHECK([LE managedEdit:stale row:2]==first);CHECK([LE managedEdit:stale row:NSUIntegerMax]==nil);
    [LE.edits removeObjectIdenticalTo:first];CHECK([LE managedEdit:stale row:2]==nil);
    NSDictionary *doc=@{@"schema":@1,@"bundle":NSBundle.mainBundle.bundleIdentifier,@"edits":@[first]};
    CHECK([LE importDocument:doc]);CHECK([LE managedEdit:stale row:2]==nil);
    CHECK(![LE.edits.firstObject[@"enabled"] boolValue]);CHECK([LE managedEdit:[LE.edits copy] row:2]==LE.edits.firstObject);
    NSMutableDictionary *empty=[doc mutableCopy];empty[@"edits"]=@[];CHECK([LE importDocument:empty]);CHECK(LE.edits.count==0);
    NSURL *home=[LE activeRoot];CHECK(home!=nil);
    NSURL *dir=[home URLByAppendingPathComponent:@"Documents/Fixture" isDirectory:YES];[NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];CHECK([LE safeFile:dir]);
    NSURL *sample=[dir URLByAppendingPathComponent:@"sample.txt"];NSData *sampleData=[@"fixture file" dataUsingEncoding:NSUTF8StringEncoding];[sampleData writeToURL:sample atomically:YES];CHECK([[LE readFile:sample] isEqual:sampleData]);CHECK([LE deleteFile:sample]);CHECK([LE readFile:sample]==nil);
    CHECK(![LE safeFile:[home URLByAppendingPathComponent:@"Library/Preferences/secret.plist"]]);CHECK(![LE safeFile:[home URLByAppendingPathComponent:@"Library/Cookies/test"]]);CHECK(![LE safeFile:[home URLByAppendingPathComponent:@"Documents/accounts/test"]]);CHECK(![LE safeFile:[NSURL fileURLWithPath:@"/etc/passwd"]]);
    NSURL *link=[dir URLByAppendingPathComponent:@"escape"];[NSFileManager.defaultManager createSymbolicLinkAtPath:link.path withDestinationPath:@"/etc" error:nil];CHECK(![LE safeFile:[link URLByAppendingPathComponent:@"passwd"]]);[NSFileManager.defaultManager removeItemAtURL:link error:nil];
    LE.capture=YES;NSMutableURLRequest *request=[NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"https://user:password@example.invalid/private/token?secret=secretvalue"]];request.HTTPMethod=@"POST";[request setValue:@"Bearer secretvalue" forHTTPHeaderField:@"Authorization"];request.HTTPBody=[@"password=secretvalue" dataUsingEncoding:NSUTF8StringEncoding];
    NSHTTPURLResponse *response=[[NSHTTPURLResponse alloc] initWithURL:request.URL statusCode:200 HTTPVersion:@"HTTP/1.1" headerFields:@{@"Set-Cookie":@"session=secretvalue"}];
    // Keep the old recordRequest: policy gate covered by the current immutable snapshot API.
    NSDictionary *safeFields=LECompletionSnapshot(LERequestSnapshot(request,NO),response,nil,nil,NO);
    [LE recordSnapshot:safeFields raw:nil];CHECK(LE.network.count==1);
    CHECK(![safeFields.description containsString:@"secretvalue"]);CHECK(![safeFields.description containsString:@"/private/token"]);
    [LE.network removeAllObjects];
    LE.reveal=YES;LE.revealUntil=[NSDate dateWithTimeIntervalSinceNow:30];LEDataTask=LEFakeTask;
    __weak NSURLResponse *weakResponse;
    __weak NSData *weakData;
    @autoreleasepool {
        NSMutableURLRequest *large=[request mutableCopy];
        large.HTTPBody=[[NSMutableData alloc] initWithLength:1024*1024];
        fixtureData=[[NSMutableData alloc] initWithLength:1024*1024];
        fixtureResponse=[[NSHTTPURLResponse alloc] initWithURL:large.URL statusCode:200 HTTPVersion:@"HTTP/1.1" headerFields:@{}];
        weakResponse=fixtureResponse;weakData=fixtureData;
        for(NSUInteger i=0;i<60;i++)LERunFakeRequest(large);
        fixtureResponse=nil;fixtureData=nil;
    }
    CHECK(callbacks==60);CHECK(atomic_load(&LEPending)==LEMaxPending);CHECK(weakResponse==nil);CHECK(weakData==nil);
    dispatch_async(dispatch_get_main_queue(),^{
        CHECK(atomic_load(&LEPending)==0);CHECK(LE.network.count==LEMaxPending);
        NSDictionary *raw=LE.network.firstObject[@"raw"];CHECK(raw!=nil);
        CHECK([raw[@"requestBody"] length]==8192);CHECK([raw[@"responseBody"] length]==8192);
        CHECK(![raw[@"url"] containsString:@"secretvalue"]);CHECK(![raw[@"url"] containsString:@"user:"]);
        for(NSUInteger i=0;i<60;i++)[LE recordSnapshot:safeFields raw:nil];
        CHECK(LE.network.count==40);
        [LE.network removeAllObjects];LERunFakeRequest(request);
        CHECK(atomic_load(&LEPending)==1);
        atomic_store(&LERawDeadline,LENow());
        dispatch_async(dispatch_get_main_queue(),^{
            CHECK(atomic_load(&LEPending)==0);CHECK(LE.network.count==1);CHECK(LE.network.firstObject[@"raw"]==nil);
            [LE.network removeAllObjects];LERunFakeRequest(request);CHECK(atomic_load(&LEPending)==1);
            [LE resignActive];LE.capture=YES;
            dispatch_async(dispatch_get_main_queue(),^{
                CHECK(atomic_load(&LEPending)==0);CHECK(LE.network.count==0);
                [LE background];CHECK(!LE.capture);CHECK(!LE.reveal);CHECK(LE.network.count==0);
                [LE resetApplied];[LE.edits removeAllObjects];[LE save];[self finish:home root:root];
            });
        });
    });
}
- (void)finish:(NSURL *)home root:(UIView *)root {
    NSDictionary *result=@{@"checks":@(checks),@"failures":failures,@"passed":@(failures.count==0),@"scope":@"UIKit fixture, not arbitrary guest or device clearance"};
    NSURL *output=[home URLByAppendingPathComponent:@"Documents/LiveEditTests.json"];[[NSJSONSerialization dataWithJSONObject:result options:NSJSONWritingPrettyPrinted error:nil] writeToURL:output atomically:YES];
    UILabel *done=[[UILabel alloc] initWithFrame:root.bounds];done.text=failures.count?@"FAIL":@"PASS";[root addSubview:done];
}
@end
int main(int argc,char **argv){@autoreleasepool{return UIApplicationMain(argc,argv,nil,NSStringFromClass(LETestApp.class));}}
