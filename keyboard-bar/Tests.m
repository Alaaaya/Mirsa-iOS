#import "KeyboardBar.m"
#import "KeyboardFixtureReadiness.h"
static NSMutableArray *failures;
static NSUInteger checks;
static NSString *fixtureStage;
static NSUInteger protectedDirectoryRequests, protectedWriteRequests;
static NSDictionary *protectionObservation;
// Observe real Foundation calls, always forwarding unchanged arguments and results.
static void KBObserveProtectionRequests(void){
    Class fm=object_getClass(NSFileManager.defaultManager);
    SEL directory=@selector(createDirectoryAtURL:withIntermediateDirectories:attributes:error:);
    Method dm=class_getInstanceMethod(fm,directory);IMP di=method_getImplementation(dm);
    class_replaceMethod(fm,directory,imp_implementationWithBlock(^BOOL(id obj,NSURL *url,BOOL intermediate,NSDictionary *attrs,NSError **error){
        if([url.lastPathComponent isEqual:@"MirsaKeyboardBar"]&&[attrs[NSFileProtectionKey] isEqual:NSFileProtectionComplete])protectedDirectoryRequests++;
        return ((BOOL(*)(id,SEL,id,BOOL,id,NSError**))di)(obj,directory,url,intermediate,attrs,error);
    }),method_getTypeEncoding(dm));
    NSData *sample=[NSPropertyListSerialization dataWithPropertyList:@{@"test":@YES} format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    Class dataClass=object_getClass(sample);SEL write=@selector(writeToURL:options:error:);
    Method wm=class_getInstanceMethod(dataClass,write);IMP wi=method_getImplementation(wm);
    class_replaceMethod(dataClass,write,imp_implementationWithBlock(^BOOL(id obj,NSURL *url,NSDataWritingOptions options,NSError **error){
        if([url.lastPathComponent isEqual:@"settings-v2.plist"]&&(options&NSDataWritingFileProtectionMask)==NSDataWritingFileProtectionComplete&&(options&NSDataWritingAtomic))protectedWriteRequests++;
        return ((BOOL(*)(id,SEL,id,NSDataWritingOptions,NSError**))wi)(obj,write,url,options,error);
    }),method_getTypeEncoding(wm));
}
static NSURL *KBFixtureOutput(NSString *name){
    NSURL *documents=[[NSURL fileURLWithPath:NSHomeDirectory()] URLByAppendingPathComponent:@"Documents" isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:documents withIntermediateDirectories:YES attributes:nil error:nil];
    return [documents URLByAppendingPathComponent:name];
}
// Non-finite failed geometry must remain reportable without hiding failed CHECKs.
static id KBFixtureNumber(CGFloat value){return isfinite(value)?@(value):NSNull.null;}
static void KBFixtureStage(NSString *stage){
    fixtureStage=[stage copy];
    NSDictionary *state=@{@"stage":stage,@"checks":@(checks),@"failures":failures?:@[]};
    [[NSJSONSerialization dataWithJSONObject:state options:0 error:nil] writeToURL:KBFixtureOutput(@"KeyboardBarProgress.json") atomically:YES];
}
static void KBFixtureException(NSException *exception){
    NSDictionary *state=@{@"passed":@NO,@"checks":@(checks),@"failures":@[exception.name?:@"Exception",exception.reason?:@"Unknown"],@"scope":@"UIKit fixture exception"};
    [[NSJSONSerialization dataWithJSONObject:state options:0 error:nil] writeToURL:KBFixtureOutput(@"KeyboardBarTests.json") atomically:YES];
}
#define CHECK(expr) do {checks++;if(!(expr))[failures addObject:[NSString stringWithFormat:@"[%@] %@",fixtureStage?:@"unknown",@#expr]];}while(0)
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
    // Uses the real production view, not a second layout implementation.
    NSMutableArray *hierarchies=[NSMutableArray array];
    NSDictionary *savedPrefs=[KBPrefs() copy];
    for(NSString *mode in @[@"single",@"double"]){
        KBPrefs()[@"layout"]=mode;KBPrefs()[@"mode"]=@"both";KBPrefs()[@"enabled"]=@YES;KBPrefs()[@"emojiEnabled"]=@YES;KBPrefs()[@"chosen"]=@[@"😀",@"❤️"];
        KBBar *bar=[KBBar new];[bar reload];
        CGFloat preferred=bar.intrinsicContentSize.height;
        bar.frame=CGRectMake(0,0,390,preferred);[bar layoutIfNeeded];
        preferred=bar.intrinsicContentSize.height;
        for(NSNumber *extra in @[@0,@80,@160]){
            bar.frame=CGRectMake(0,0,390,preferred+extra.doubleValue);[bar setNeedsLayout];[bar layoutIfNeeded];
            UIView *tools=[bar valueForKey:@"toolCap"],*emoji=[bar valueForKey:@"emojiCap"];
            CHECK(fabs(CGRectGetMaxY(tools.frame)-CGRectGetMaxY(bar.bounds))<0.01);
            CHECK(bar.intrinsicContentSize.height==preferred);
            CHECK([bar sizeThatFits:CGSizeMake(390,1000)].height==preferred);
            CHECK(emoji.hidden==[mode isEqual:@"single"]);
            if(!emoji.hidden)CHECK(CGRectGetMaxY(emoji.frame)<=CGRectGetMinY(tools.frame));
            NSArray *dump=[bar frameDump];CHECK(dump.count==2);
            [hierarchies addObject:@{@"mode":mode,@"container":NSStringFromCGRect(bar.bounds),@"hierarchy":dump}];
            UIStackView *stack=[bar valueForKey:@"tools"];
            if([mode isEqual:@"single"])CHECK([[(UIButton*)stack.arrangedSubviews.firstObject titleForState:UIControlStateNormal] isEqual:@"😀"]);
        }
    }
    [[NSJSONSerialization dataWithJSONObject:hierarchies options:NSJSONWritingPrettyPrinted error:nil] writeToURL:KBFixtureOutput(@"RowFrameDump.json") atomically:YES];
    [KBPrefs() setDictionary:savedPrefs];

    KBObserveProtectionRequests();
    UIView *root=self.window.rootViewController.view;
    UITextField *field=[[UITextField alloc] initWithFrame:CGRectMake(10,100,260,44)];field.text=@"مرحبا 👨‍👩‍👧‍👦 abc";[root addSubview:field];[field becomeFirstResponder];[KBController attach:field]; // Getter provides an accessory only to a real first responder.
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
    NSDictionary *attributes=[NSFileManager.defaultManager attributesOfItemAtPath:KBPreferencesURL().path error:nil];
    CHECK(protectedDirectoryRequests>0);CHECK(protectedWriteRequests>0);
    CHECK([NSFileManager.defaultManager fileExistsAtPath:KBPreferencesURL().path]);
    // Independent platform experiment. Never infer absent metadata from the production file alone.
    NSURL *probe=KBFixtureOutput(@"protection-probe.dat");NSData *bytes=[@"platform probe" dataUsingEncoding:NSUTF8StringEncoding];
    NSError *completeError=nil,*noneError=nil;
    BOOL completeOK=[bytes writeToURL:probe options:NSDataWritingAtomic|NSDataWritingFileProtectionComplete error:&completeError];
    id completeValue=[NSFileManager.defaultManager attributesOfItemAtPath:probe.path error:nil][NSFileProtectionKey];
    BOOL noneOK=[bytes writeToURL:probe options:NSDataWritingAtomic|NSDataWritingFileProtectionNone error:&noneError];
    id noneValue=[NSFileManager.defaultManager attributesOfItemAtPath:probe.path error:nil][NSFileProtectionKey];
    CHECK(completeOK&&completeError==nil);CHECK(noneOK&&noneError==nil);
#if TARGET_OS_SIMULATOR
    BOOL unavailable=completeValue==nil&&noneValue==nil;
    CHECK(unavailable||([completeValue isEqual:NSFileProtectionComplete]&&[noneValue isEqual:NSFileProtectionNone]));
    CHECK(unavailable?attributes[NSFileProtectionKey]==nil:[attributes[NSFileProtectionKey] isEqual:NSFileProtectionComplete]);
#else
    CHECK([completeValue isEqual:NSFileProtectionComplete]&&[noneValue isEqual:NSFileProtectionNone]);
    CHECK([attributes[NSFileProtectionKey] isEqual:NSFileProtectionComplete]);
#endif
    protectionObservation=@{@"platform":TARGET_OS_SIMULATOR?@"simulator":@"device",@"completeWriteSucceeded":@(completeOK),@"noneWriteSucceeded":@(noneOK),@"completeMetadata":completeValue?:NSNull.null,@"noneMetadata":noneValue?:NSNull.null,@"productionMetadata":attributes[NSFileProtectionKey]?:NSNull.null,@"directoryCompleteRequests":@(protectedDirectoryRequests),@"atomicCompleteWriteRequests":@(protectedWriteRequests),@"limitation":@"Simulator metadata experiment and forwarded production request observation do not prove device lock-state encryption."};
    [[NSJSONSerialization dataWithJSONObject:protectionObservation options:NSJSONWritingPrettyPrinted error:nil] writeToURL:KBFixtureOutput(@"FileProtectionObservation.json") atomically:YES];
    [NSFileManager.defaultManager removeItemAtURL:probe error:nil];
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
                CHECK(KBShared.flushShift==0); // Notifications must not move native accessory rows.
                CHECK(fabs(CGRectGetMaxY(capScreen)-(kbTop-fakeGap))<0.6);
                CHECK(KBShared.frame.size.height>0&&KBShared.frame.origin.y==0);
                CHECK(![KBShared pointInside:CGPointMake(10,KBShared.bounds.size.height+fakeGap) withEvent:nil]);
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
    // Configure while inactive, then allow UIKit to establish one real editing session.
    [KBController attach:field];[field becomeFirstResponder];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC/2),dispatch_get_main_queue(),^{[self holdStep:0 field:field];});
}
- (void)holdStep:(NSUInteger)i field:(UITextField *)field{
    if(i>=7){[self remainingChecks:field];return;}
    KBFixtureStage([NSString stringWithFormat:@"hold-step-%lu",(unsigned long)i]);
    CHECK(!KBSuspended);CHECK(field.isFirstResponder);CHECK(KBActiveField==field);
    NSMutableDictionary *buttons=[KBShared valueForKey:@"buttons"];UIButton *right=buttons[@"right"];
    KBFixtureHold *hold=[KBFixtureHold new];[right addGestureRecognizer:hold];hold.fixtureState=UIGestureRecognizerStateBegan;
    [KBShared cursorHold:hold];NSTimer *timer=[KBShared valueForKey:@"repeat"];CHECK(timer.valid);
    if(i==0){hold.fixtureState=UIGestureRecognizerStateEnded;[KBShared cursorHold:hold];}
    if(i==1){hold.fixtureState=UIGestureRecognizerStateCancelled;[KBShared cursorHold:hold];}
    if(i==2)[KBController keyboardHidden:nil];
    if(i==3)[KBController background:nil];
    if(i==4)[KBShared willMoveToWindow:nil];
    if(i==5)[KBShared reload]; // intentional active-session reload remains covered
    if(i==6)[KBController detach:field];
    CHECK(!timer.valid);CHECK([KBShared valueForKey:@"repeat"]==nil);
    [right removeGestureRecognizer:hold];
    // Balance the synthetic background event before subsequent editing sessions.
    // Production deliberately suppresses accessories until foreground is delivered.
    if(i==3){[KBController foreground:nil];CHECK(!KBSuspended);}
    // End one interaction before beginning the next, with UIKit event-loop turns between sessions.
    [field resignFirstResponder];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC/3),dispatch_get_main_queue(),^{
        if(i+1<7){[KBController attach:field];[field becomeFirstResponder];}
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC/3),dispatch_get_main_queue(),^{[self holdStep:i+1 field:field];});
    });
}
- (void)remainingChecks:(UITextField *)field{
    // Reattach inactive so the secure-trait observer is exercised without synchronous keyboard churn.
    [KBController attach:field];
    KBFixtureStage(@"snippets");
    NSArray *snippets=KBValidatedSnippets(@[@{@"id":@"one",@"label":@"Email",@"value":@"sample"},@{@"id":@"one",@"label":@"duplicate",@"value":@""},@42]);CHECK(snippets.count==1);CHECK([snippets[0][@"value"] isEqual:@"sample"]);
    CHECK([KBPrefix(@"👨‍👩‍👧‍👦👍🏽a",2) isEqual:@"👨‍👩‍👧‍👦👍🏽"]);
    KBFixtureStage(@"secure-detach");
    field.secureTextEntry=YES;CHECK(field.inputAccessoryView!=KBShared);CHECK([KBShared valueForKey:@"repeat"]==nil);
    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"MirsaFixture.Unrelated"];
    [self.window endEditing:YES];
    self.diagnostics=[NSMutableArray array];
    for(NSString *n in @[@"single",@"double"]){[NSFileManager.defaultManager removeItemAtURL:KBFixtureOutput([NSString stringWithFormat:@"shot-%@.ready",n]) error:nil];[NSFileManager.defaultManager removeItemAtURL:KBFixtureOutput([NSString stringWithFormat:@"shot-%@.done",n]) error:nil];}
    [self keyboardPhase:0];
}
- (void)keyboardPhase:(NSUInteger)mode{
    if(mode>=2){[self finish];return;}
    KBFixtureStage(mode?@"real-keyboard-double":@"real-keyboard-single");
    // Earlier configuration-negative tests intentionally empty tools and emoji.
    // Each screenshot must instead exercise the complete requested row layout.
    KBPrefs()[@"enabled"]=@YES;KBPrefs()[@"mode"]=@"both";KBPrefs()[@"emojiEnabled"]=@YES;
    KBPrefs()[@"chosen"]=@[@"😀",@"❤️"];KBPrefs()[@"recent"]=@[];
    KBPrefs()[@"toolOrder"]=KBToolKeys();KBPrefs()[@"enabledTools"]=KBToolKeys();
    KBPrefs()[@"layout"]=mode?@"double":@"single";[KBShared reload];
    UIView *root=self.window.rootViewController.view;
    UITextView *tv=[[UITextView alloc] initWithFrame:CGRectMake(10,100,root.bounds.size.width-20,100)];[root addSubview:tv];
    // DidShow may predate observer registration when a keyboard session is reused.
    // Require the live UIKit-hosted accessory and editing session, not a notification alone.
    __block BOOL didShow=NO;
    __block BOOL retried=NO;
    __block NSUInteger consecutiveReady=0;
    NSMutableArray *readiness=[NSMutableArray array];
    id token=[NSNotificationCenter.defaultCenter addObserverForName:UIKeyboardDidShowNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){(void)n;didShow=YES;}];
    [tv becomeFirstResponder];[KBController attach:tv];
    __weak KBFixtureApp *weakSelf=self;
    NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:6];
    [NSTimer scheduledTimerWithTimeInterval:.2 repeats:YES block:^(NSTimer *timer){
        KBFixtureApp *me=weakSelf;if(!me){[timer invalidate];[NSNotificationCenter.defaultCenter removeObserver:token];return;}
        UIWindow *keyboardWindow=KBShared.window;
        CGRect liveBar=keyboardWindow?[KBShared convertRect:KBShared.bounds toCoordinateSpace:keyboardWindow.screen.coordinateSpace]:CGRectNull;
        CGRect screen=me.window.screen.bounds;
        CGRect liveIntersection=CGRectIntersection(liveBar,screen);
        CGRect keyboardIntersection=CGRectIntersection(KBKeyboardScreenFrame,screen);
        KBFixtureReadiness state={
            .applicationActive=UIApplication.sharedApplication.applicationState==UIApplicationStateActive,
            .sceneActive=!me.window.windowScene||me.window.windowScene.activationState==UISceneActivationStateForegroundActive,
            .notSuspended=!KBSuspended,
            .firstResponder=tv.isFirstResponder,
            .activeField=KBActiveField==tv,
            .accessoryOwned=tv.inputAccessoryView==KBShared,
            .keyboardWindow=keyboardWindow&&keyboardWindow!=me.window&&!keyboardWindow.hidden&&keyboardWindow.alpha>0,
            .accessoryVisible=!KBShared.hidden&&KBShared.alpha>0&&!CGRectIsNull(liveIntersection)&&liveIntersection.size.width>0&&liveIntersection.size.height>0,
            .keyboardVisible=!CGRectIsNull(keyboardIntersection)&&keyboardIntersection.size.width>0&&keyboardIntersection.size.height>100
        };
        BOOL ready=KBFixtureKeyboardReady(state);
        consecutiveReady=ready?consecutiveReady+1:0;
        [readiness addObject:@{@"didShow":@(didShow),@"ready":@(ready),@"retried":@(retried),@"applicationActive":@(state.applicationActive),@"sceneActive":@(state.sceneActive),@"notSuspended":@(state.notSuspended),@"firstResponder":@(state.firstResponder),@"activeField":@(state.activeField),@"accessoryOwned":@(state.accessoryOwned),@"keyboardWindow":@(state.keyboardWindow),@"accessoryVisible":@(state.accessoryVisible),@"keyboardVisible":@(state.keyboardVisible),@"windowClass":keyboardWindow?NSStringFromClass(keyboardWindow.class):@"nil"}];
        [[NSJSONSerialization dataWithJSONObject:readiness options:0 error:nil] writeToURL:KBFixtureOutput(mode?@"readiness-double.json":@"readiness-single.json") atomically:YES];
        if(consecutiveReady<2&&[deadline timeIntervalSinceNow]>0){
            // Exactly one real responder retry within the original six-second bound.
            // Never fake lifecycle or keyboard notifications to satisfy readiness.
            if(!ready&&!retried&&[deadline timeIntervalSinceNow]<3){
                retried=YES;[tv resignFirstResponder];
                dispatch_async(dispatch_get_main_queue(),^{[tv becomeFirstResponder];[KBController attach:tv];});
            }
            return;
        }
        [timer invalidate];[NSNotificationCenter.defaultCenter removeObserver:token];
        [me measureKeyboard:mode textView:tv shown:consecutiveReady>=2];
    }];
}
- (void)measureKeyboard:(NSUInteger)mode textView:(UITextView *)tv shown:(BOOL)shown{
    CHECK(!KBSuspended);
    CHECK(shown); // the real software keyboard must appear (hardware keyboard disconnected by the script)
    UIWindow *win=KBShared.window;CHECK(win!=nil&&tv.inputAccessoryView==KBShared);
    [KBShared layoutIfNeeded];
    CGRect K=KBKeyboardScreenFrame;CHECK(!CGRectIsNull(K)&&K.size.height>100&&K.origin.y<win.screen.bounds.size.height);
    CGRect barScreen=[win convertRect:[KBShared convertRect:KBShared.bounds toView:nil] toCoordinateSpace:win.screen.coordinateSpace];
    UIView *cap=[KBShared valueForKey:@"toolCap"];
    CGRect capScreen=[win convertRect:[cap.superview convertRect:cap.frame toView:nil] toCoordinateSpace:win.screen.coordinateSpace];
    UIView *emoji=[KBShared valueForKey:@"emojiCap"];
    UIStackView *tools=[KBShared valueForKey:@"tools"],*emojis=[KBShared valueForKey:@"emojiStack"];
    CHECK([KBPrefs()[@"mode"] isEqual:@"both"]&&[KBPrefs()[@"emojiEnabled"] boolValue]);
    CHECK(tools.arrangedSubviews.count>KBToolKeys().count-1);
    CHECK(emoji.hidden==(mode==0));
    CHECK(mode==0||emojis.arrangedSubviews.count==2);
    CHECK(fabs(KBShared.bounds.size.height-KBRowsHeight(KBRowHeight,mode!=0))<0.6);
    if(mode){CHECK(CGRectGetMaxY(emoji.frame)<=CGRectGetMinY(cap.frame));}
    CGFloat target=CGRectGetMinY(K);
    CHECK(KBShared.flushShift==0&&CGAffineTransformIsIdentity(KBShared.transform));
    CHECK(CGRectGetMaxY(cap.frame)<=CGRectGetMaxY(KBShared.bounds));
    // Independent edge: the window's keyboardLayoutGuide is computed by UIKit from the live keyboard, not from our notification heuristic.
    CGFloat guideTop=CGRectGetMinY([win convertRect:win.keyboardLayoutGuide.layoutFrame toCoordinateSpace:win.screen.coordinateSpace]);
    CHECK(isfinite(guideTop)); // Record the independent edge without guessing whether UIKit includes its accessory.
    CHECK(CGRectGetMaxY(capScreen)<=win.screen.bounds.size.height);
    [self.diagnostics addObject:@{@"layout":mode?@"double":@"single",@"keyboardFrameEnd":NSStringFromCGRect(K),@"barScreen":NSStringFromCGRect(barScreen),@"capsuleScreen":NSStringFromCGRect(capScreen),@"targetKeyboardTop":KBFixtureNumber(target),@"flushShift":KBFixtureNumber(KBShared.flushShift),@"barSafeAreaBottom":KBFixtureNumber(KBShared.safeAreaInsets.bottom),@"windowSafeAreaBottom":KBFixtureNumber(win.safeAreaInsets.bottom),@"keyboardGuideTop":KBFixtureNumber(CGRectGetMinY([win convertRect:win.keyboardLayoutGuide.layoutFrame toCoordinateSpace:win.screen.coordinateSpace]))}];
    NSString *name=mode?@"double":@"single";
    [@"ready" writeToURL:KBFixtureOutput([NSString stringWithFormat:@"shot-%@.ready",name]) atomically:YES encoding:NSUTF8StringEncoding error:nil];
    // Cold simulator capture can exceed 20 seconds; keep a finite command budget plus ACK overhead.
    NSURL *ack=KBFixtureOutput([NSString stringWithFormat:@"shot-%@.done",name]);NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:75];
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
    NSDictionary *result=@{@"checks":@(checks),@"failures":failures,@"passed":@(failures.count==0),@"keyboardMeasurements":self.diagnostics?:@[],@"fileProtectionObservation":protectionObservation?:@{},@"scope":@"UIKit fixture with real software keyboard in simulator, not arbitrary apps, device UI, clipboard prompt or SDK26 glass clearance"};
    NSURL *output=KBFixtureOutput(@"KeyboardBarTests.json");
    NSError *error=nil;
    NSData *data=[NSJSONSerialization dataWithJSONObject:result options:NSJSONWritingPrettyPrinted error:&error];
    if(!data){
        [failures addObject:[NSString stringWithFormat:@"Result serialization failed: %@",error.localizedDescription?:@"unknown"]];
        result=@{@"checks":@(checks),@"failures":failures,@"passed":@NO,@"scope":@"UIKit fixture result serialization failure"};
        data=[NSJSONSerialization dataWithJSONObject:result options:0 error:nil];
    }
    [data writeToURL:output atomically:YES];
}
@end
int main(int argc,char **argv){@autoreleasepool{return UIApplicationMain(argc,argv,nil,NSStringFromClass(KBFixtureApp.class));}}
