#import "KeyboardBar.m"
static NSMutableArray *failures;
static NSUInteger checks;
#define CHECK(expr) do {checks++;if(!(expr))[failures addObject:@#expr];}while(0)
@interface KBFixtureHold : UILongPressGestureRecognizer
@property(nonatomic) UIGestureRecognizerState fixtureState;
@end
@implementation KBFixtureHold
- (UIGestureRecognizerState)state{return self.fixtureState;}
@end
@interface KBFixtureApp : UIResponder <UIApplicationDelegate>
@property(nonatomic,strong) UIWindow *window;
@end
@implementation KBFixtureApp
- (BOOL)application:(UIApplication *)app didFinishLaunchingWithOptions:(NSDictionary *)options{
    (void)app;(void)options;failures=[NSMutableArray array];self.window=[[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];self.window.rootViewController=[UIViewController new];[self.window makeKeyAndVisible];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC),dispatch_get_main_queue(),^{[self run];});return YES;
}
- (void)run{
    UIView *root=self.window.rootViewController.view;
    UITextField *field=[[UITextField alloc] initWithFrame:CGRectMake(10,100,260,44)];field.text=@"مرحبا 👨‍👩‍👧‍👦 abc";[root addSubview:field];[field becomeFirstResponder];[KBController attach:field];
    CHECK(field.inputAccessoryView==KBShared);
    CHECK(KBValidEmoji(@"👨‍👩‍👧‍👦"));CHECK(!KBValidEmoji(@"ab"));
    NSArray *order=KBValidatedTools(@[@"right",@"bad",@"right",@"left"],YES);CHECK([order[0] isEqual:@"right"]);CHECK([order[1] isEqual:@"left"]);CHECK(order.count==11);CHECK(KBValidatedTools(@[],NO).count==0);
    NSDictionary *seed=@{@"haptics":@YES},*saved=@{@"signedSeed":seed,@"chosen":@[@"🔥"]};
    CHECK(KBSavedForSeed(saved,seed)==saved);CHECK(KBSavedForSeed(saved,@{@"haptics":@NO})==nil);
    NSString *sentinel=@"MirsaFixture.Unrelated";[NSUserDefaults.standardUserDefaults setObject:@"keep" forKey:sentinel];
    MirsaKeyboardBarConfigure(@{@"enabledTools":@[],@"chosen":@[],@"mode":@"tools",@"haptics":@YES});
    CHECK([KBPrefs()[@"enabledTools"] count]==0);CHECK([KBPrefs()[@"haptics"] boolValue]);CHECK([[NSUserDefaults.standardUserDefaults stringForKey:sentinel] isEqual:@"keep"]);
    NSDictionary *disk=[NSDictionary dictionaryWithContentsOfURL:KBPreferencesURL()];CHECK([disk[@"haptics"] boolValue]);CHECK([disk[@"enabledTools"] count]==0);
    NSNumber *excluded=nil;[KBPreferencesURL() getResourceValue:&excluded forKey:NSURLIsExcludedFromBackupKey error:nil];CHECK(excluded.boolValue);
    NSDictionary *attributes=[NSFileManager.defaultManager attributesOfItemAtPath:KBPreferencesURL().path error:nil];CHECK([attributes[NSFileProtectionKey] isEqual:NSFileProtectionComplete]);
    KBShared.frame=CGRectMake(0,0,320,KBShared.frame.size.height);[KBShared setNeedsLayout];[KBShared layoutIfNeeded];
    UIButton *gear=[KBShared valueForKey:@"gear"],*hide=[KBShared valueForKey:@"hide"];CHECK(!gear.hidden);CHECK(gear.frame.size.width>=44);CHECK(CGRectGetMaxX(hide.frame)<=CGRectGetMinX(gear.frame));
    CHECK(gear.superview.semanticContentAttribute!=UISemanticContentAttributeForceRightToLeft);CHECK(KBShared.semanticContentAttribute==UISemanticContentAttributeForceLeftToRight);
    UITextField *password=[UITextField new];password.secureTextEntry=YES;CHECK(!KBEligible(password));password.secureTextEntry=NO;password.textContentType=UITextContentTypePassword;CHECK(!KBEligible(password));
    UITextField *custom=[UITextField new];UIView *original=[UIView new];custom.inputAccessoryView=original;[KBController attach:custom];CHECK(custom.inputAccessoryView==original);
    [field becomeFirstResponder];[KBController attach:field];
    NSMutableDictionary *buttons=[KBShared valueForKey:@"buttons"];UIButton *right=buttons[@"right"];KBFixtureHold *hold=[KBFixtureHold new];[right addGestureRecognizer:hold];hold.fixtureState=UIGestureRecognizerStateBegan;
    for(NSUInteger i=0;i<7;i++){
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
    NSArray *snippets=KBValidatedSnippets(@[@{@"id":@"one",@"label":@"Email",@"value":@"sample"},@{@"id":@"one",@"label":@"duplicate",@"value":@""},@42]);CHECK(snippets.count==1);CHECK([snippets[0][@"value"] isEqual:@"sample"]);
    CHECK([KBPrefix(@"👨‍👩‍👧‍👦👍🏽a",2) isEqual:@"👨‍👩‍👧‍👦👍🏽"]);
    field.secureTextEntry=YES;CHECK(field.inputAccessoryView!=KBShared);CHECK([KBShared valueForKey:@"repeat"]==nil);
    [NSUserDefaults.standardUserDefaults removeObjectForKey:sentinel];
    NSDictionary *result=@{@"checks":@(checks),@"failures":failures,@"passed":@(failures.count==0),@"scope":@"UIKit fixture, not arbitrary apps, device UI, clipboard prompt or SDK26 glass clearance"};
    NSURL *home=[NSURL fileURLWithPath:NSHomeDirectory()];NSURL *output=[home URLByAppendingPathComponent:@"Documents/KeyboardBarTests.json"];
    [[NSJSONSerialization dataWithJSONObject:result options:NSJSONWritingPrettyPrinted error:nil] writeToURL:output atomically:YES];
}
@end
int main(int argc,char **argv){@autoreleasepool{return UIApplicationMain(argc,argv,nil,NSStringFromClass(KBFixtureApp.class));}}
