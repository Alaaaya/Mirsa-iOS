#import "KeyboardBar.m"
static NSURL *EdgeOutput(NSString *name){return [[NSURL fileURLWithPath:NSHomeDirectory()] URLByAppendingPathComponent:[@"Documents/" stringByAppendingString:name]];}
static void EdgeSave(NSString *name,id value){[[NSJSONSerialization dataWithJSONObject:value options:NSJSONWritingPrettyPrinted error:nil] writeToURL:EdgeOutput(name) atomically:YES];}
static void EdgeTree(UIView *view,NSMutableArray *out,NSUInteger depth){
    if(depth>14||out.count>=180)return;
    NSString *name=NSStringFromClass(view.class);
    if([name containsString:@"Input"]||[name containsString:@"Keyboard"]||view==KBShared){
        CGRect frame=[view convertRect:view.bounds toCoordinateSpace:view.window.screen.coordinateSpace];
        [out addObject:@{@"class":name,@"screenFrame":NSStringFromCGRect(frame),@"hidden":@(view.hidden)}];
    }
    for(UIView *child in view.subviews)EdgeTree(child,out,depth+1);
}
@interface EdgeTextView : UITextView
@end
@implementation EdgeTextView
- (UITextInputMode *)textInputMode{for(UITextInputMode *mode in UITextInputMode.activeInputModes)if([mode.primaryLanguage hasPrefix:@"ar"])return mode;return super.textInputMode;}
@end
@interface EdgeApp : UIResponder <UIApplicationDelegate>
@property(nonatomic,strong) UIWindow *window;
@property(nonatomic,strong) EdgeTextView *field;
@property(nonatomic,strong) NSMutableArray *results;
@end
@implementation EdgeApp
- (BOOL)application:(UIApplication *)app didFinishLaunchingWithOptions:(NSDictionary *)options{
    (void)app;(void)options;self.results=[NSMutableArray array];self.window=[[UIWindow alloc]initWithFrame:UIScreen.mainScreen.bounds];self.window.rootViewController=[UIViewController new];self.window.rootViewController.view.backgroundColor=KBPurple();[self.window makeKeyAndVisible];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC),dispatch_get_main_queue(),^{[self phase:0];});return YES;
}
- (void)phase:(NSUInteger)index{
    if(index==2){EdgeSave(@"edge-result.json",@{@"measurements":self.results,@"scope":@"Real Arabic simulator keyboard, baseline investigation; no inferred pass."});return;}
    EdgeSave(@"edge-progress.json",@{@"phase":@(index),@"state":@"configuring"});
    MirsaKeyboardBarConfigure(@{@"layout":index?@"double":@"single",@"mode":@"both",@"emojiEnabled":@YES,@"chosen":@[@"😀",@"❤️"],@"autoRecent":@NO});
    self.field=[[EdgeTextView alloc]initWithFrame:CGRectMake(20,100,self.window.bounds.size.width-40,100)];self.field.text=@"مرحبا كيف حالك ";self.field.font=[UIFont systemFontOfSize:22];self.field.autocorrectionType=UITextAutocorrectionTypeYes;self.field.spellCheckingType=UITextSpellCheckingTypeYes;
    [self.window.rootViewController.view addSubview:self.field];[self.field becomeFirstResponder];[KBController attach:self.field];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC),dispatch_get_main_queue(),^{[self measure:index];});
}
- (void)measure:(NSUInteger)index{
    [self.window layoutIfNeeded];[KBShared layoutIfNeeded];
    NSMutableArray *tree=[NSMutableArray array];for(UIWindow *window in UIApplication.sharedApplication.windows)EdgeTree(window,tree,0);
    UIWindow *w=KBShared.window;CGRect bar=[KBShared convertRect:KBShared.bounds toCoordinateSpace:w.screen.coordinateSpace];UIView *cap=[KBShared valueForKey:@"toolCap"];CGRect capsule=[cap convertRect:cap.bounds toCoordinateSpace:w.screen.coordinateSpace];
    CGRect guide=[self.window.rootViewController.view convertRect:self.window.rootViewController.view.keyboardLayoutGuide.layoutFrame toCoordinateSpace:self.window.screen.coordinateSpace];
    [self.results addObject:@{@"mode":index?@"double":@"single",@"language":self.field.textInputMode.primaryLanguage?:@"missing",@"autocorrection":@(self.field.autocorrectionType),@"keyboardNotification":NSStringFromCGRect(KBKeyboardScreenFrame),@"bar":NSStringFromCGRect(bar),@"capsule":NSStringFromCGRect(capsule),@"hostGuide":NSStringFromCGRect(guide),@"shift":@(KBShared.flushShift),@"views":tree}];
    NSString *name=index?@"double":@"single";EdgeSave(@"edge-progress.json",@{@"phase":@(index),@"state":@"screenshot"});EdgeSave([NSString stringWithFormat:@"edge-%@.ready",name],@{});
    NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:10];
    [NSTimer scheduledTimerWithTimeInterval:.2 repeats:YES block:^(NSTimer *timer){
        if(![NSFileManager.defaultManager fileExistsAtPath:EdgeOutput([NSString stringWithFormat:@"edge-%@.done",name]).path]&&deadline.timeIntervalSinceNow>0)return;
        [timer invalidate];[self.field resignFirstResponder];[KBController detach:self.field];[self.field removeFromSuperview];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC),dispatch_get_main_queue(),^{[self phase:index+1];});
    }];
}
@end
int main(int argc,char **argv){@autoreleasepool{return UIApplicationMain(argc,argv,nil,NSStringFromClass(EdgeApp.class));}}
