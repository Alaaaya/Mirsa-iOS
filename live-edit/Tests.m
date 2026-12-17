#define LE_TESTING 1
#import "LiveEdit.m"

static NSMutableArray *failures;
static NSUInteger checks;
#define CHECK(expr) do { checks++;if(!(expr))[failures addObject:[NSString stringWithFormat:@"line %d: %s",__LINE__,#expr]]; }while(0)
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
@interface _UITestPassthroughView : UIView
@end
@implementation _UITestPassthroughView
@end
@interface MirsaFixtureTap : UITapGestureRecognizer
@property(nonatomic) CGPoint fixturePoint;
@end
@implementation MirsaFixtureTap
- (CGPoint)locationInView:(UIView *)view {(void)view;return self.fixturePoint;}
@end
@interface MirsaFixtureController : MirsaLiveEditController
@property(nonatomic) NSUInteger selections;
@end
@implementation MirsaFixtureController
- (void)properties {self.selections++;}
@end
@interface LETestApp : UIResponder <UIApplicationDelegate>
@property(nonatomic,strong) UIWindow *window;
@end
@implementation LETestApp
- (BOOL)application:(UIApplication *)app didFinishLaunchingWithOptions:(NSDictionary *)options {
    (void)app;(void)options;
    failures=[NSMutableArray array];
    self.window=[[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];self.window.rootViewController=[UIViewController new];[self.window makeKeyAndVisible];
    [self runWhenActive:0];return YES;
}
// Simulator launch may still be inactive after a fixed delay, especially on
// the second install. Exercise real foreground policy, never bypass it.
- (void)runWhenActive:(NSUInteger)attempt {
    BOOL ready=UIApplication.sharedApplication.applicationState==UIApplicationStateActive;
    BOOL foreground=NO;
    for(UIScene *scene in UIApplication.sharedApplication.connectedScenes)
        if(scene.activationState==UISceneActivationStateForegroundActive)foreground=YES;
    if(ready && foreground){[self run];return;}
    if(attempt>=120){
        CHECK(ready && foreground);
        NSURL *home=[NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject.URLByDeletingLastPathComponent;
        [self finish:home root:self.window.rootViewController.view];return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC/4),dispatch_get_main_queue(),^{[self runWhenActive:attempt+1];});
}
- (void)run {
    CHECK(UIApplication.sharedApplication.applicationState==UIApplicationStateActive);
    LE=[MirsaLiveEditController new];[LE.timer invalidate];LE.timer=nil;[LE.edits removeAllObjects];LE.window=self.window;
    UIView *root=self.window.rootViewController.view;
    UILabel *label=[[UILabel alloc] initWithFrame:CGRectMake(20,100,200,40)];label.text=@"Fixture original";label.accessibilityIdentifier=@"fixture.title";[root addSubview:label];
    CHECK(LESafeView(label));
    NSArray *stable=LEPath(label);label.text=@"changed";CHECK([stable isEqual:LEPath(label)]);label.text=@"Fixture original";
    UITextField *secure=[UITextField new];secure.secureTextEntry=YES;[root addSubview:secure];CHECK(!LESafeView(secure));UILabel *nestedSecret=[UILabel new];[secure addSubview:nestedSecret];CHECK(!LESafeView(nestedSecret));
    UITextView *input=[UITextView new];[root addSubview:input];CHECK(LESafeView(input));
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
    UILabel *styled=[[UILabel alloc] initWithFrame:CGRectMake(20,200,200,40)];
    NSAttributedString *styledText=[[NSAttributedString alloc] initWithString:@"Styled" attributes:@{NSForegroundColorAttributeName:UIColor.systemRedColor,NSFontAttributeName:[UIFont boldSystemFontOfSize:18]}];
    styled.attributedText=styledText;[root addSubview:styled];
    [LE apply:@{@"text":@"Restyled"} to:styled];
    CHECK([styled.text isEqual:@"Restyled"]);CHECK(styled.attributedText!=nil);
    CHECK([[styled.attributedText attribute:NSForegroundColorAttributeName atIndex:0 effectiveRange:nil] isEqual:UIColor.systemRedColor]);
    [LE restore:styled];CHECK([styled.text isEqual:@"Styled"]);
    UIColor *origColor=label.textColor;UIFont *origFont=label.font;
    [LE apply:@{@"textColor":@[@1,@0,@0,@1],@"fontName":@"serif"} to:label];
    CGFloat cr=0,cg=0,cb=0,ca=0;[label.textColor getRed:&cr green:&cg blue:&cb alpha:&ca];
    CHECK(cr==1 && cg==0 && cb==0 && ca==1);CHECK(label.font!=origFont);
    [LE restore:label];CHECK([label.textColor isEqual:origColor]);CHECK(label.font==origFont);
    LE.selected=label;[LE change:@"text" value:@"Persisted replacement"];CHECK([label.text isEqual:@"Persisted replacement"]);CHECK(LE.edits.count==1);
    NSDictionary *onDisk=[NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfURL:LE.store] options:0 error:nil];CHECK([onDisk[@"bundle"] isEqual:NSBundle.mainBundle.bundleIdentifier]);CHECK([onDisk[@"edits"] count]==1);
    CHECK(![[[NSString alloc] initWithData:[NSData dataWithContentsOfURL:LE.store] encoding:NSUTF8StringEncoding] containsString:@"Fixture original"]);
    [LE resetApplied];LE.edits[0][@"enabled"]=@NO;[LE refresh];CHECK([label.text isEqual:@"Fixture original"]);
    LE.edits[0][@"enabled"]=@YES;LE.edits[0][@"version"]=@"different-version";[LE refresh];CHECK([label.text isEqual:@"Fixture original"]);CHECK(![LE matches:LE.edits[0]]);
    LE.edits[0][@"version"]=LEVersion();[LE refresh];CHECK([label.text isEqual:@"Persisted replacement"]);CHECK([LE matches:LE.edits[0]]);
    // Regression: identical labels on different screens are never broadcast targets.
    [LE resetApplied];[LE.edits removeAllObjects];
    UIViewController *other=[UIViewController new];
    UIWindow *otherWindow=[[UIWindow alloc] initWithFrame:self.window.frame];otherWindow.rootViewController=other;
    UILabel *twin=[[UILabel alloc] initWithFrame:label.frame];twin.accessibilityIdentifier=label.accessibilityIdentifier;twin.text=@"Fixture original";[other.view addSubview:twin];
    [LE change:@"text" value:@"Only selected" view:label];
    NSMutableDictionary *one=LE.edits.lastObject;
    CHECK(![LE edit:one matchesView:twin]);CHECK([twin.text isEqual:@"Fixture original"]);
    [LE resetView:label];CHECK([label.text isEqual:@"Fixture original"]);CHECK(LE.edits.count==0);
    [LE refresh];CHECK([label.text isEqual:@"Fixture original"]);
    // Re-render is accepted only after the previous live instance is gone and
    // controller/path/frame all agree. A moved frame fails closed.
    [LE change:@"text" value:@"Only selected" view:label];one=LE.edits.lastObject;
    CGRect oldFrame=label.frame;label.frame=CGRectOffset(oldFrame,0,1);
    CHECK(![LE edit:one matchesView:label]);label.frame=oldFrame;
    [LE resetView:label];label.text=@"Fixture original";
    // Native cell prepareForReuse restores before the app configures a new row.
    LEInstallReuseGuards();
    UITableViewCell *cell=[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"same"];
    UILabel *cellLabel=[[UILabel alloc] initWithFrame:CGRectMake(1,1,100,20)];cellLabel.text=@"Row A";[cell.contentView addSubview:cellLabel];[root addSubview:cell];
    [LE change:@"text" value:@"Edited A" view:cellLabel];one=LE.edits.lastObject;
    [cell prepareForReuse];CHECK([cellLabel.text isEqual:@"Row A"]);
    cellLabel.text=@"Row B";CHECK(![LE edit:one matchesView:cellLabel]);
    [LE resetView:cellLabel];CHECK([cellLabel.text isEqual:@"Row B"]);
    // Reconfiguration without prepareForReuse is also rejected, not overwritten.
    [LE change:@"text" value:@"Edited B" view:cellLabel];one=LE.edits.lastObject;cellLabel.text=@"Row C";
    CHECK(![LE edit:one matchesView:cellLabel]);[LE resetView:cellLabel];CHECK([cellLabel.text isEqual:@"Row C"]);
    [LE change:@"text" value:@"One" view:label];[LE change:@"text" value:@"Two" view:styled];
    [LE change:@"text" value:@"Other screen" view:twin];
    [LE resetScreen:label];CHECK([label.text isEqual:@"Fixture original"]);CHECK([styled.text isEqual:@"Styled"]);
    CHECK([twin.text isEqual:@"Other screen"]);CHECK(LE.edits.count==1);
    [LE resetView:twin];CHECK([twin.text isEqual:@"Fixture original"]);CHECK(LE.edits.count==0);
    __weak UILabel *gone=nil;NSMutableDictionary *rerenderEdit=nil;
    @autoreleasepool {
        UILabel *firstRender=[[UILabel alloc] initWithFrame:CGRectMake(2,2,101,21)];firstRender.text=@"Render";[root addSubview:firstRender];
        [LE change:@"text" value:@"Rendered edit" view:firstRender];rerenderEdit=LE.edits.lastObject;
        gone=firstRender;[firstRender removeFromSuperview];
    }
    CHECK(gone==nil);
    UILabel *nextRender=[[UILabel alloc] initWithFrame:CGRectMake(2,2,101,21)];nextRender.text=@"Render";[root addSubview:nextRender];
    CHECK([LE edit:rerenderEdit matchesView:nextRender]);
    [LE apply:rerenderEdit[@"props"] to:nextRender];CHECK([nextRender.text isEqual:@"Rendered edit"]);
    [LE resetView:nextRender];CHECK([nextRender.text isEqual:@"Render"]);[nextRender removeFromSuperview];
    // Old path-only imported edits cannot silently resume broad targeting.
    CHECK(![LE edit:Edit(label,@{@"text":@"Legacy"}) matchesView:label]);
    NSString *testLanguage=[NSDictionary dictionaryWithContentsOfFile:[NSBundle.mainBundle pathForResource:@"MirsaLiveEdit" ofType:@"plist"]][@"language"] ?: @"en";
    CHECK([LT(@"resetAll") isEqual:[testLanguage isEqual:@"ar"]?@"استعادة الكل في هذه الشاشة":@"Reset all on this screen"]);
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
    UILabel *scrollLabel=[[UILabel alloc] initWithFrame:CGRectMake(0,125,120,20)];scrollLabel.text=@"Scrolled";[scroller addSubview:scrollLabel];
    scroller.contentOffset=CGPointMake(0,110);budget=5000;blocked=NO;
    CHECK(LEVisibleViewAtPoint(self.window,[scrollLabel convertPoint:CGPointMake(4,4) toView:self.window],0,&budget,&blocked)==scrollLabel);
    scroller.contentOffset=CGPointZero;budget=5000;blocked=NO;
    CHECK(LEVisibleViewAtPoint(self.window,[scrollLabel convertPoint:CGPointMake(4,4) toView:self.window],0,&budget,&blocked)!=scrollLabel);
    // Isolated selection tree, independent of the application's layout and timers.
    UIView *fixture=[[UIView alloc] initWithFrame:CGRectMake(0,0,250,250)];
    _UITestPassthroughView *pass=[[_UITestPassthroughView alloc] initWithFrame:fixture.bounds];[fixture addSubview:pass];
    UILabel *deepLabel=[[UILabel alloc] initWithFrame:CGRectMake(10,10,90,30)];deepLabel.text=@"Deep";[pass addSubview:deepLabel];
    budget=5000;blocked=NO;CHECK(LEVisibleViewAtPoint(fixture,CGPointMake(20,20),0,&budget,&blocked)==deepLabel);
    CHECK(!LEContent(pass));CHECK(!deepLabel.userInteractionEnabled);
    UILabel *front=[[UILabel alloc] initWithFrame:deepLabel.frame];front.text=@"Front";[pass addSubview:front];
    NSMutableArray *stack=[NSMutableArray array];budget=5000;blocked=NO;LECollect(fixture,CGPointMake(20,20),0,&budget,1,stack,&blocked);
    CHECK(stack.count==2);CHECK(stack[0]==front);CHECK(stack[1]==deepLabel);
    front.hidden=YES;budget=5000;blocked=NO;CHECK(LEVisibleViewAtPoint(fixture,CGPointMake(20,20),0,&budget,&blocked)==deepLabel);
    front.hidden=NO;front.alpha=0;budget=5000;blocked=NO;CHECK(LEVisibleViewAtPoint(fixture,CGPointMake(20,20),0,&budget,&blocked)==deepLabel);
    front.alpha=.05;pass.alpha=.005;budget=5000;blocked=NO;CHECK(LEVisibleViewAtPoint(fixture,CGPointMake(20,20),0,&budget,&blocked)==nil);
    pass.alpha=1;front.alpha=1;pass.clipsToBounds=YES;front.frame=CGRectMake(260,10,90,30);budget=5000;blocked=NO;
    CHECK(LEVisibleViewAtPoint(fixture,CGPointMake(270,20),0,&budget,&blocked)!=front);
    pass.clipsToBounds=NO;budget=5000;blocked=NO;CHECK(LEVisibleViewAtPoint(fixture,CGPointMake(270,20),0,&budget,&blocked)==front);
    front.transform=CGAffineTransformMakeRotation(.2);CGPoint transformed=[front convertPoint:CGPointMake(10,10) toView:fixture];budget=5000;blocked=NO;
    CHECK(LEVisibleViewAtPoint(fixture,transformed,0,&budget,&blocked)==front);
    // A transparent system layer covering the point as a sibling must never win over the real element.
    UIView *fixture2=[[UIView alloc] initWithFrame:CGRectMake(0,0,250,250)];
    UILabel *underLabel=[[UILabel alloc] initWithFrame:CGRectMake(10,10,90,30)];underLabel.text=@"Under";[fixture2 addSubview:underLabel];
    _UITestPassthroughView *cover=[[_UITestPassthroughView alloc] initWithFrame:fixture2.bounds];[fixture2 addSubview:cover];
    budget=5000;blocked=NO;CHECK(LEVisibleViewAtPoint(fixture2,CGPointMake(20,20),0,&budget,&blocked)==underLabel);
    UIView *clearCover=[[UIView alloc] initWithFrame:fixture2.bounds];clearCover.backgroundColor=UIColor.clearColor;[fixture2 addSubview:clearCover];
    budget=5000;blocked=NO;CHECK(LEVisibleViewAtPoint(fixture2,CGPointMake(20,20),0,&budget,&blocked)==underLabel);
    NSMutableArray *coverStack=[NSMutableArray array];budget=5000;blocked=NO;LECollect(fixture2,CGPointMake(20,20),0,&budget,1,coverStack,&blocked);
    CHECK(coverStack.count==1);CHECK(coverStack[0]==underLabel);
    UILabel *emptyLabel=[UILabel new];CHECK(!LEContent(emptyLabel));
    UIButton *button=[UIButton buttonWithType:UIButtonTypeSystem];button.backgroundColor=UIColor.clearColor;CHECK(!LEContent(button));[button setTitle:@"Normal" forState:UIControlStateNormal];[button setTitle:@"Selected" forState:UIControlStateSelected];
    button.selected=YES;[LE apply:@{@"text":@"Changed",@"buttonState":@(UIControlStateSelected),@"size":@23} to:button];CHECK([button.currentTitle isEqual:@"Changed"]);CHECK([[button titleForState:UIControlStateNormal] isEqual:@"Normal"]);CHECK(button.titleLabel.font.pointSize==23);
    button.selected=NO;[LE apply:@{@"text":@"Changed",@"buttonState":@(UIControlStateSelected)} to:button];CHECK([button.currentTitle isEqual:@"Normal"]);
    [LE restore:button];CHECK([[button titleForState:UIControlStateSelected] isEqual:@"Selected"]);CHECK([[button titleForState:UIControlStateNormal] isEqual:@"Normal"]);
    UIButtonConfiguration *config=[UIButtonConfiguration plainButtonConfiguration];config.title=@"Config";button.configuration=config;[LE apply:@{@"text":@"Configured"} to:button];CHECK([button.configuration.title isEqual:@"Configured"]);[LE restore:button];CHECK([button.configuration.title isEqual:@"Config"]);
    UITextField *field=[UITextField new];field.font=[UIFont systemFontOfSize:17];field.text=@"Input";field.placeholder=@"Hint";CHECK(LESafeView(field));
    [LE apply:@{@"text":@"Edited input",@"placeholder":@"Edited hint",@"size":@19} to:field];CHECK([field.text isEqual:@"Edited input"]);CHECK([field.placeholder isEqual:@"Edited hint"]);CHECK(field.font.pointSize==19);
    [LE restore:field];CHECK([field.text isEqual:@"Input"]);CHECK([field.placeholder isEqual:@"Hint"]);
    input.text=@"Multiline";input.font=[UIFont systemFontOfSize:15];[LE apply:@{@"text":@"Replaced",@"size":@21} to:input];CHECK([input.text isEqual:@"Replaced"]);CHECK(input.font.pointSize==21);
    [LE restore:input];CHECK([input.text isEqual:@"Multiline"]);CHECK(input.font.pointSize==15);
    input.secureTextEntry=YES;CHECK(!LESafeView(input));input.secureTextEntry=NO;
    field.textContentType=UITextContentTypePassword;field.secureTextEntry=NO;CHECK(!LESafeView(field));
    field.textContentType=UITextContentTypeNewPassword;CHECK(!LESafeView(field));
    field.textContentType=UITextContentTypeOneTimeCode;CHECK(!LESafeView(field));
    UILabel *inputChild=[UILabel new];inputChild.text=@"Protected";[field addSubview:inputChild];CHECK(!LESafeView(inputChild));
    field.textContentType=UITextContentTypeCreditCardNumber;CHECK(!LESafeView(field));field.textContentType=nil;CHECK(LESafeView(field));
    input.textContentType=UITextContentTypePassword;CHECK(!LESafeView(input));input.textContentType=UITextContentTypeOneTimeCode;CHECK(!LESafeView(input));input.textContentType=nil;
    MirsaFixtureController *selector=[MirsaFixtureController new];[selector.timer invalidate];selector.timer=nil;selector.window=self.window;
    UILabel *retapLabel=[[UILabel alloc] initWithFrame:CGRectMake(20,350,120,40)];retapLabel.text=@"Retap";[root addSubview:retapLabel];
    selector.bar=[[UIView alloc] initWithFrame:CGRectMake(0,500,200,50)];selector.bar.accessibilityIdentifier=@"MirsaLiveEdit.bar";[self.window addSubview:selector.bar];
    MirsaFixtureTap *tap=[MirsaFixtureTap new];tap.fixturePoint=[retapLabel convertPoint:CGPointMake(4,4) toView:self.window];
    [selector select:tap];CHECK(selector.selected==retapLabel);CHECK(selector.selections==1);
    [selector select:tap];CHECK(selector.selected==retapLabel);CHECK(selector.selections==2);
    [selector background];CHECK(selector.selected==nil);CHECK(selector.bar==nil);CHECK(selector.highlight==nil);[retapLabel removeFromSuperview];
    CGRect originalFrame=label.frame;[LE apply:@{@"frame":@[@12,@14,@140,@44]} to:label];CHECK(CGRectEqualToRect(label.frame,CGRectMake(12,14,140,44)));[LE restore:label];CHECK(CGRectEqualToRect(label.frame,originalFrame));
    CHECK(LEValidEdit(Edit(label,@{@"frame":@[@0,@0,@20,@30]})));CHECK(!LEValidEdit(Edit(label,@{@"frame":@[@0,@0,@(-1),@30]})));CHECK(!LEValidEdit(Edit(label,@{@"buttonState":@100})));
    NSPointerArray *treeViews=[NSPointerArray weakObjectsPointerArray];NSMutableArray *treeRows=[NSMutableArray array];[LE tree:fixture depth:0 views:treeViews rows:treeRows];
    CHECK(treeViews.count==treeRows.count);CHECK(treeRows.count==4);CHECK([treeRows[2] hasPrefix:@"    UILabel"]);
    CHECK([LE metadataRows:label].count>10);CHECK(LE.observed.count>0);
    __weak UIView *weakObserved=nil;@autoreleasepool{UIView *temporary=[UIView new];weakObserved=temporary;[LE.observed addObject:temporary];}CHECK(weakObserved==nil);
    MirsaLiveEditList *searchList=[[MirsaLiveEditList alloc] initWithStyle:UITableViewStyleInsetGrouped];searchList.items=@[@"  UILabel alpha",@"  UIButton beta",@"UIView"];
    [searchList loadViewIfNeeded];searchList.navigationItem.searchController.searchBar.text=@"button";[searchList updateSearchResultsForSearchController:searchList.navigationItem.searchController];
    CHECK(searchList.filtered.count==1);CHECK([searchList.filtered[0] unsignedIntegerValue]==1);
    [LE change:@"text" value:@"Management fixture" view:label];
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
    LEInstallFileLog();atomic_store(&LEWantsFileLog,true);
    NSString *logPath=[dir.path stringByAppendingPathComponent:@"logged.txt"];
    CHECK([[NSFileManager defaultManager] createFileAtPath:logPath contents:[@"logged" dataUsingEncoding:NSUTF8StringEncoding] attributes:nil]);
    CHECK(LEFileLogEntries.count>=1);
    CHECK([LEFileLogEntries.lastObject[@"method"] isEqual:@"create"]);
    CHECK([LEFileLogEntries.lastObject[@"path"] containsString:@"logged.txt"]);
    atomic_store(&LEWantsFileLog,false);
    [[NSFileManager defaultManager] removeItemAtPath:logPath error:nil];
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
    NSDictionary *result=@{@"language":[NSDictionary dictionaryWithContentsOfFile:[NSBundle.mainBundle pathForResource:@"MirsaLiveEdit" ofType:@"plist"]][@"language"] ?: @"en",@"checks":@(checks),@"failures":failures,@"passed":@(failures.count==0),@"scope":@"UIKit fixture, not arbitrary guest or device clearance"};
    NSURL *output=[home URLByAppendingPathComponent:@"Documents/LiveEditTests.json"];[[NSJSONSerialization dataWithJSONObject:result options:NSJSONWritingPrettyPrinted error:nil] writeToURL:output atomically:YES];
    UILabel *done=[[UILabel alloc] initWithFrame:root.bounds];done.text=failures.count?@"FAIL":@"PASS";[root addSubview:done];
}
@end
int main(int argc,char **argv){@autoreleasepool{return UIApplicationMain(argc,argv,nil,NSStringFromClass(LETestApp.class));}}
