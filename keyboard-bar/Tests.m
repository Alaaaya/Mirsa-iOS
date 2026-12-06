#import "KeyboardBar.m"
static NSMutableArray *failures;
static NSUInteger checks;
static NSURL *KBFixtureOutput(NSString *name){
    NSURL *documents=[[NSURL fileURLWithPath:NSHomeDirectory()] URLByAppendingPathComponent:@"Documents" isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:documents withIntermediateDirectories:YES attributes:nil error:nil];
    return [documents URLByAppendingPathComponent:name];
}
static void KBFixtureStage(NSString *stage){
    NSDictionary *state=@{@"stage":stage,@"checks":@(checks),@"failures":failures?:@[]};
    [[NSJSONSerialization dataWithJSONObject:state options:0 error:nil] writeToURL:KBFixtureOutput(@"KeyboardBarProgress.json") atomically:YES];
}
static void KBFixtureException(NSException *exception){
    NSDictionary *state=@{@"passed":@NO,@"checks":@(checks),@"failures":@[exception.name?:@"Exception",exception.reason?:@"Unknown"],@"scope":@"UIKit fixture exception"};
    [[NSJSONSerialization dataWithJSONObject:state options:0 error:nil] writeToURL:KBFixtureOutput(@"KeyboardBarTests.json") atomically:YES];
}
#define CHECK(expr) do {checks++;if(!(expr))[failures addObject:@#expr];}while(0)
@interface KBFixtureHold : UILongPressGestureRecognizer
@property(nonatomic) UIGestureRecognizerState fixtureState;
@end
@implementation KBFixtureHold
- (UIGestureRecognizerState)state{return self.fixtureState;}
@end
@interface KBFixtureApp : UIResponder <UIApplicationDelegate>
@property(nonatomic,strong) UIWindow *window;
@property(nonatomic,strong) NSMutableArray *diagnostics;
@end
@implementation KBFixtureApp
- (BOOL)application:(UIApplication *)app didFinishLaunchingWithOptions:(NSDictionary *)options{
    (void)app;(void)options;NSSetUncaughtExceptionHandler(KBFixtureException);failures=[NSMutableArray array];self.window=[[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];self.window.rootViewController=[UIViewController new];[self.window makeKeyAndVisible];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC),dispatch_get_main_queue(),^{@try{[self run];}@catch(NSException *exception){KBFixtureException(exception);}});return YES;
}
- (void)run{
    KBFixtureStage(@"begin");
    UIView *root=self.window.rootViewController.view;
    UITextField *field=[[UITextField alloc] initWithFrame:CGRectMake(10,100,260,44)];field.text=@"مرحبا 👨‍👩‍👧‍👦 abc";[root addSubview:field];[field becomeFirstResponder];[KBController attach:field];
    KBFixtureStage(@"attached");
    CHECK(field.inputAccessoryView==KBShared);
    CHECK(KBValidEmoji(@"👨‍👩‍👧‍👦"));CHECK(!KBValidEmoji(@"ab"));
    NSArray *order=KBValidatedTools(@[@"right",@"bad",@"right",@"left"],YES);CHECK([order[0] isEqual:@"right"]);CHECK([order[1] isEqual:@"left"]);CHECK(order.count==11);CHECK(KBValidatedTools(@[],NO).count==0);
    KBFixtureStage(@"seed");
    NSDictionary *seed=@{@"haptics":@YES},*saved=@{@"signedSeed":seed,@"chosen":@[@"🔥"]};
    CHECK(KBSavedForSeed(saved,seed)==saved);CHECK(KBSavedForSeed(saved,@{@"haptics":@NO})==nil);
    NSString *sentinel=@"MirsaFixture.Unrelated";[NSUserDefaults.standardUserDefaults setObject:@"keep" forKey:sentinel];
    KBFixtureStage(@"configure");
    MirsaKeyboardBarConfigure(@{@"enabledTools":@[],@"chosen":@[],@"mode":@"tools",@"haptics":@YES});
    CHECK([KBPrefs()[@"enabledTools"] count]==0);CHECK([KBPrefs()[@"haptics"] boolValue]);CHECK([[NSUserDefaults.standardUserDefaults stringForKey:sentinel] isEqual:@"keep"]);
    KBFixtureStage(@"disk");
    NSDictionary *disk=[NSDictionary dictionaryWithContentsOfURL:KBPreferencesURL()];CHECK([disk[@"haptics"] boolValue]);CHECK([disk[@"enabledTools"] count]==0);
    NSNumber *excluded=nil;[KBPreferencesURL() getResourceValue:&excluded forKey:NSURLIsExcludedFromBackupKey error:nil];CHECK(excluded.boolValue);
    NSDictionary *attributes=[NSFileManager.defaultManager attributesOfItemAtPath:KBPreferencesURL().path error:nil];CHECK([attributes[NSFileProtectionKey] isEqual:NSFileProtectionComplete]);
    KBFixtureStage(@"layout");
    KBShared.frame=CGRectMake(0,0,320,KBShared.frame.size.height);[KBShared setNeedsLayout];[KBShared layoutIfNeeded];
    UIButton *gear=[KBShared valueForKey:@"gear"],*hide=[KBShared valueForKey:@"hide"];CHECK(!gear.hidden);CHECK(gear.frame.size.width>=44);CHECK(CGRectGetMaxX(hide.frame)<=CGRectGetMinX(gear.frame));
    CHECK(gear.superview.semanticContentAttribute!=UISemanticContentAttributeForceRightToLeft);CHECK(KBShared.semanticContentAttribute==UISemanticContentAttributeForceLeftToRight);
    KBFixtureStage(@"flush-geometry");
    {
        UIWindow *win=self.window;CGSize screen=win.screen.bounds.size;CGFloat inset=37; // second window with a nonzero origin and a bottom safe-area inset
        UIWindow *host=[[UIWindow alloc] initWithFrame:CGRectMake(0,inset,screen.width,screen.height-inset)];host.rootViewController=[UIViewController new];host.rootViewController.additionalSafeAreaInsets=UIEdgeInsetsMake(0,0,34,0);host.hidden=NO;[host layoutIfNeeded];
        for(NSUInteger layoutMode=0;layoutMode<2;layoutMode++){
            KBPrefs()[@"layout"]=layoutMode?@"double":@"single";[KBShared reload];
            UIView *holder=[[UIView alloc] initWithFrame:CGRectMake(0,0,screen.width,KBShared.frame.size.height)];[host.rootViewController.view addSubview:holder];
            CGRect bf=KBShared.frame;bf.origin=CGPointZero;bf.size.width=screen.width;KBShared.frame=bf;[holder addSubview:KBShared];
            CGFloat heights[4]={300,340,260,300};
            for(NSUInteger step=0;step<4;step++){ // successive keyboard frame changes on the same bar
                CGFloat kbH=heights[step],kbTop=screen.height-kbH,fakeGap=20+step*7;
                CGRect hf=holder.frame;hf.origin.y=kbTop-inset-hf.size.height-fakeGap;holder.frame=hf; // system left a gap above the keyboard
                CGRect kb=CGRectMake(0,kbTop,screen.width,kbH);
                [NSNotificationCenter.defaultCenter postNotificationName:UIKeyboardWillChangeFrameNotification object:nil userInfo:@{UIKeyboardFrameEndUserInfoKey:[NSValue valueWithCGRect:kb]}];
                [KBShared layoutIfNeeded];
                UIView *cap=[KBShared valueForKey:@"toolCap"];
                CGRect capScreen=[host convertRect:[cap.superview convertRect:cap.frame toView:nil] toCoordinateSpace:host.screen.coordinateSpace];
                CHECK(host.frame.origin.y==inset&&KBShared.window==host);
                CHECK(fabs(CGRectGetMaxY(capScreen)-kbTop)<0.6); // real laid-out capsule bottom sits on the keyboard top in screen space
                CHECK(KBShared.frame.size.height>0&&KBShared.frame.origin.y==0);
                CHECK([KBShared pointInside:CGPointMake(10,KBShared.bounds.size.height+fakeGap) withEvent:nil]);
                {UIView *top=[KBShared valueForKey:@"emojiCap"];CGRect ts=[host convertRect:[top.superview convertRect:top.frame toView:nil] toCoordinateSpace:host.screen.coordinateSpace];CHECK(top.hidden||CGRectGetMaxY(ts)<=CGRectGetMinY(capScreen));}
            }
            CGRect floating=CGRectMake(40,screen.height-300,screen.width-120,300);
            [NSNotificationCenter.defaultCenter postNotificationName:UIKeyboardWillChangeFrameNotification object:nil userInfo:@{UIKeyboardFrameEndUserInfoKey:[NSValue valueWithCGRect:floating]}];
            [KBShared layoutIfNeeded];CHECK(KBShared.flushShift==0); // floating keyboard is deliberately left to the system
            [NSNotificationCenter.defaultCenter postNotificationName:UIKeyboardWillChangeFrameNotification object:nil userInfo:@{UIKeyboardFrameEndUserInfoKey:[NSValue valueWithCGRect:CGRectMake(0,screen.height-300,screen.width,300)]}];
            [KBController keyboardHidden:nil];[KBShared layoutIfNeeded];CHECK(KBShared.flushShift==0);
            [KBShared removeFromSuperview];[holder removeFromSuperview];
        }
        host.hidden=YES;
        KBPrefs()[@"layout"]=@"single";[KBShared reload];[KBShared layoutIfNeeded];
        UIButton *sa=((NSMutableDictionary *)[KBShared valueForKey:@"buttons"])[@"selectAll"];
        UIImage *ibeam=[sa imageForState:UIControlStateNormal];CHECK(ibeam!=nil&&ibeam.isSymbolImage&&ibeam.size.width>0);
        CHECK(sa.imageView.contentMode==UIViewContentModeScaleAspectFit&&!sa.imageView.clipsToBounds);
        UIGraphicsImageRenderer *rr=[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(40,40)];
        UIImage *render=[rr imageWithActions:^(UIGraphicsImageRendererContext *ctx){(void)ctx;[[ibeam imageWithTintColor:UIColor.blackColor renderingMode:UIImageRenderingModeAlwaysOriginal] drawInRect:CGRectMake(10,10,ibeam.size.width,ibeam.size.height)];}];
        CHECK(render.size.width==40&&ibeam.size.width<=40&&ibeam.size.height<=40);
    }
    KBFixtureStage(@"secure-traits");
    UITextField *password=[UITextField new];password.secureTextEntry=YES;CHECK(!KBEligible(password));password.secureTextEntry=NO;password.textContentType=UITextContentTypePassword;CHECK(!KBEligible(password));
    KBFixtureStage(@"custom-accessory");
    UITextField *custom=[UITextField new];UIView *original=[UIView new];custom.inputAccessoryView=original;[KBController attach:custom];CHECK(custom.inputAccessoryView==original);
    [field becomeFirstResponder];[KBController attach:field];
    KBFixtureStage(@"hold-setup");
    NSMutableDictionary *buttons=[KBShared valueForKey:@"buttons"];UIButton *right=buttons[@"right"];KBFixtureHold *hold=[KBFixtureHold new];[right addGestureRecognizer:hold];hold.fixtureState=UIGestureRecognizerStateBegan;
    for(NSUInteger i=0;i<7;i++){
    KBFixtureStage(@"hold-step");
        [KBShared cursorHold:hold];NSTimer *timer=[KBShared valueForKey:@"repeat"];CHECK(timer.valid);
        if(i==0){hold.fixtureState=UIGestureRecognizerStateEnded;[KBShared cursorHold:hold];hold.fixtureState=UIGestureRecognizerStateBegan;}
        if(i==1){hold.fixtureState=UIGestureRecognizerStateCancelled;[KBShared cursorHold:hold];hold.fixtureState=UIGestureRecognizerStateBegan;}
        if(i==2)[KBController keyboardHidden:nil];
        if(i==3)[KBController background:nil];
        if(i==4)[KBShared willMoveToWindow:nil];
        if(i==5)[KBShared reload];
        if(i==6)[KBController detach:field];
        CHECK(!timer.valid);CHECK([KBShared valueForKey:@"repeat"]==nil);
        if(i==3||i==6){[field becomeFirstResponder];[KBController attach:field];}
    }
    KBFixtureStage(@"snippets");
    NSArray *snippets=KBValidatedSnippets(@[@{@"id":@"one",@"label":@"Email",@"value":@"sample"},@{@"id":@"one",@"label":@"duplicate",@"value":@""},@42]);CHECK(snippets.count==1);CHECK([snippets[0][@"value"] isEqual:@"sample"]);
    CHECK([KBPrefix(@"👨‍👩‍👧‍👦👍🏽a",2) isEqual:@"👨‍👩‍👧‍👦👍🏽"]);
    KBFixtureStage(@"secure-detach");
    field.secureTextEntry=YES;CHECK(field.inputAccessoryView!=KBShared);CHECK([KBShared valueForKey:@"repeat"]==nil);
    [NSUserDefaults.standardUserDefaults removeObjectForKey:sentinel];
    [self.window endEditing:YES];
    self.diagnostics=[NSMutableArray array];
    for(NSString *n in @[@"single",@"double"]){[NSFileManager.defaultManager removeItemAtURL:KBFixtureOutput([NSString stringWithFormat:@"shot-%@.ready",n]) error:nil];[NSFileManager.defaultManager removeItemAtURL:KBFixtureOutput([NSString stringWithFormat:@"shot-%@.done",n]) error:nil];}
    [self keyboardPhase:0];
}
- (void)keyboardPhase:(NSUInteger)mode{
    if(mode>=2){[self finish];return;}
    KBFixtureStage(mode?@"real-keyboard-double":@"real-keyboard-single");
    KBPrefs()[@"layout"]=mode?@"double":@"single";[KBShared reload];
    UIView *root=self.window.rootViewController.view;
    UITextView *tv=[[UITextView alloc] initWithFrame:CGRectMake(10,100,root.bounds.size.width-20,100)];[root addSubview:tv];
    __block BOOL shown=NO;
    id token=[NSNotificationCenter.defaultCenter addObserverForName:UIKeyboardDidShowNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){(void)n;shown=YES;}];
    [tv becomeFirstResponder];[KBController attach:tv];
    __weak KBFixtureApp *weakSelf=self;
    NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:6];
    [NSTimer scheduledTimerWithTimeInterval:.2 repeats:YES block:^(NSTimer *timer){
        KBFixtureApp *me=weakSelf;if(!me){[timer invalidate];return;}
        if(!shown&&[deadline timeIntervalSinceNow]>0)return;
        [timer invalidate];[NSNotificationCenter.defaultCenter removeObserver:token];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC/2),dispatch_get_main_queue(),^{[me measureKeyboard:mode textView:tv shown:shown];});
    }];
}
- (void)measureKeyboard:(NSUInteger)mode textView:(UITextView *)tv shown:(BOOL)shown{
    CHECK(shown); // the real software keyboard must appear (hardware keyboard disconnected by the script)
    UIWindow *win=KBShared.window;CHECK(win!=nil&&tv.inputAccessoryView==KBShared);
    [KBShared layoutIfNeeded];
    CGRect K=KBKeyboardScreenFrame;CHECK(!CGRectIsNull(K)&&K.size.height>100&&K.origin.y<win.screen.bounds.size.height);
    CGRect barScreen=[win convertRect:[KBShared convertRect:KBShared.bounds toView:nil] toCoordinateSpace:win.screen.coordinateSpace];
    UIView *cap=[KBShared valueForKey:@"toolCap"];
    CGRect capScreen=[win convertRect:[cap.superview convertRect:cap.frame toView:nil] toCoordinateSpace:win.screen.coordinateSpace];
    CGFloat target=KBKeyboardTargetTop(K,barScreen);
    CHECK(fabs(CGRectGetMaxY(capScreen)-target)<0.6);
    // Independent edge: the window's keyboardLayoutGuide is computed by UIKit from the live keyboard, not from our notification heuristic.
    CGFloat guideTop=CGRectGetMinY([win convertRect:win.keyboardLayoutGuide.layoutFrame toCoordinateSpace:win.screen.coordinateSpace]);
    CHECK(fabs(CGRectGetMaxY(capScreen)-guideTop)<1.0);
    CHECK(CGRectGetMaxY(capScreen)<=win.screen.bounds.size.height);
    [self.diagnostics addObject:@{@"layout":mode?@"double":@"single",@"keyboardFrameEnd":NSStringFromCGRect(K),@"barScreen":NSStringFromCGRect(barScreen),@"capsuleScreen":NSStringFromCGRect(capScreen),@"targetKeyboardTop":@(target),@"flushShift":@(KBShared.flushShift),@"barSafeAreaBottom":@(KBShared.safeAreaInsets.bottom),@"windowSafeAreaBottom":@(win.safeAreaInsets.bottom),@"keyboardGuideTop":@(CGRectGetMinY([win convertRect:win.keyboardLayoutGuide.layoutFrame toCoordinateSpace:win.screen.coordinateSpace]))}];
    NSString *name=mode?@"double":@"single";
    [@"ready" writeToURL:KBFixtureOutput([NSString stringWithFormat:@"shot-%@.ready",name]) atomically:YES encoding:NSUTF8StringEncoding error:nil];
    NSURL *ack=KBFixtureOutput([NSString stringWithFormat:@"shot-%@.done",name]);NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:5];
    __weak KBFixtureApp *weakSelf=self;
    [NSTimer scheduledTimerWithTimeInterval:.2 repeats:YES block:^(NSTimer *timer){
        KBFixtureApp *me=weakSelf;if(!me){[timer invalidate];return;}
        BOOL done=[NSFileManager.defaultManager fileExistsAtPath:ack.path];
        if(!done&&[deadline timeIntervalSinceNow]>0)return;
        [timer invalidate];
        CHECK(done); // screenshot captured by the script
        [tv resignFirstResponder];[KBController detach:tv];[tv removeFromSuperview];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC/2),dispatch_get_main_queue(),^{[me keyboardPhase:mode+1];});
    }];
}
- (void)finish{
    KBFixtureStage(@"finish");
    NSDictionary *result=@{@"checks":@(checks),@"failures":failures,@"passed":@(failures.count==0),@"keyboardMeasurements":self.diagnostics?:@[],@"scope":@"UIKit fixture with real software keyboard in simulator, not arbitrary apps, device UI, clipboard prompt or SDK26 glass clearance"};
    NSURL *output=KBFixtureOutput(@"KeyboardBarTests.json");
    [[NSJSONSerialization dataWithJSONObject:result options:NSJSONWritingPrettyPrinted error:nil] writeToURL:output atomically:YES];
}
@end
int main(int argc,char **argv){@autoreleasepool{return UIApplicationMain(argc,argv,nil,NSStringFromClass(KBFixtureApp.class));}}
