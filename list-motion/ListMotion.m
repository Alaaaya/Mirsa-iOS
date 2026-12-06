#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <math.h>

// Mirsa list motion. Original code. Main-thread UIKit only.
// Entering cells of UITableView / UICollectionView get an explicit Core Animation from a composed
// start state to their unchanged model values, so nothing is accumulated and nothing needs restoring
// except removing our own animation keys. No delegate replacement, no arbitrary selectors.

// Documented runtime notifications (posted by the long-screenshot module while it captures):
NSString * const MirsaAddonsLongCaptureWillBegin = @"MirsaAddonsLongCaptureWillBegin";
NSString * const MirsaAddonsLongCaptureDidEnd = @"MirsaAddonsLongCaptureDidEnd";
NSString * const MirsaListMotionConfigDidChange = @"MirsaListMotionConfigDidChange";
static NSString * const LMDefaultsKey = @"MirsaListMotion.prefs.v1";
static NSString * const LMPlistName = @"MirsaListMotion";
static NSString * const LMKeyPrefix = @"mirsa.listmotion.";
static const NSUInteger LMMaxPerTick = 12;

static NSArray<NSString*> *LMStyles(void){return @[@"slide",@"fade",@"scale",@"flip",@"bounce",@"wave"];}
static NSString *LMLang(void){
    for(NSString *n in @[LMPlistName,@"MirsaLiveEdit"]){
        NSString *p=[NSBundle.mainBundle pathForResource:n ofType:@"plist"];
        NSDictionary *d=p?[NSDictionary dictionaryWithContentsOfFile:p]:nil;
        if([d[@"language"] isKindOfClass:NSString.class])return d[@"language"];
    }
    return @"en";
}
static NSString *LT(NSString *key){
    static NSDictionary *t;static dispatch_once_t once;
    dispatch_once(&once,^{t=@{
        @"title":@[@"List motion",@"حركة القوائم",@"Listenanimation",@"Livîna lîsteyan",@"جووڵەی لیستەکان"],
        @"style":@[@"Style",@"النمط",@"Stil",@"Şêwe",@"شێواز"],
        @"slide":@[@"Slide from side",@"انزلاق من الجانب",@"Von der Seite gleiten",@"Ji kêlekê bişemite",@"خزین لە لا"],
        @"fade":@[@"Fade",@"تلاشي",@"Einblenden",@"Fade",@"کاڵبوونەوە"],
        @"scale":@[@"Scale up",@"تكبير",@"Vergrößern",@"Mezin bibe",@"گەورەبوون"],
        @"flip":@[@"Flip",@"قلب",@"Kippen",@"Zivirandin",@"هەڵگەڕانەوە"],
        @"bounce":@[@"Bounce",@"ارتداد",@"Federn",@"Bazdan",@"بازدان"],
        @"wave":@[@"Wave cascade",@"موجة متتابعة",@"Wellen-Kaskade",@"Pêla rêzkirî",@"شەپۆلی ڕیزکراو"],
        @"speed":@[@"Speed",@"السرعة",@"Tempo",@"Lez",@"خێرایی"],
        @"down":@[@"Only when scrolling down",@"فقط عند النزول",@"Nur beim Abwärtsscrollen",@"Tenê dema ber bi jêr ve",@"تەنها لە کاتی خوارەوە"],
        @"on":@[@"Enabled",@"مفعّل",@"Aktiv",@"Çalak",@"چالاک"],
        @"note":@[@"Skipped automatically when Reduce Motion is on. Which add-ons are included is chosen when signing.",@"يتوقف تلقائياً عند تفعيل تقليل الحركة. اختيار الإضافات يتم عند التوقيع.",@"Wird bei „Bewegung reduzieren“ automatisch übersprungen. Die Auswahl der Erweiterungen erfolgt beim Signieren.",@"Dema Kêmkirina Livînê çalak be bixwe derbas dibe. Pêvek di dema îmzekirinê de têne hilbijartin.",@"کاتێک کەمکردنەوەی جووڵە چالاکە خۆکارانە دەوەستێت. زیادکراوەکان لە کاتی واژۆکردن دیاری دەکرێن."],
        @"done":@[@"Done",@"تم",@"Fertig",@"Temam",@"تەواو"]};});
    NSUInteger col=[@[@"en",@"ar",@"de",@"kmr",@"ckb"] indexOfObject:LMLang()];if(col==NSNotFound)col=0;
    return t[key][col]?:key;
}

static NSMutableDictionary *LMPrefs(void){
    static NSMutableDictionary *p;if(p)return p;
    NSDictionary *saved=[NSUserDefaults.standardUserDefaults dictionaryForKey:LMDefaultsKey];
    NSString *plist=[NSBundle.mainBundle pathForResource:LMPlistName ofType:@"plist"];
    NSDictionary *seed=plist?[NSDictionary dictionaryWithContentsOfFile:plist]:nil;
    id style=saved[@"style"]?:seed[@"style"];if(![LMStyles() containsObject:style])style=@"slide";
    id sp=saved[@"speed"]?:seed[@"speed"];double speed=[sp isKindOfClass:NSNumber.class]?[sp doubleValue]:1;if(!isfinite(speed))speed=1;speed=MIN(2,MAX(0.5,speed));
    id dn=saved[@"down"]?:seed[@"down"];id en=saved[@"enabled"]?:seed[@"enabled"];
    p=[@{@"style":style,@"speed":@(speed),@"down":@([dn isKindOfClass:NSNumber.class]?[dn boolValue]:NO),@"enabled":@([en isKindOfClass:NSNumber.class]?[en boolValue]:YES)} mutableCopy];
    return p;
}
static void LMSave(void){
    [NSUserDefaults.standardUserDefaults setObject:[LMPrefs() copy] forKey:LMDefaultsKey];
    [NSNotificationCenter.defaultCenter postNotificationName:MirsaListMotionConfigDidChange object:nil];
}
// Explicit configure interface. Keys: enabled (BOOL), style (slide|fade|scale|flip|bounce|wave), speed (0.5...2), down (BOOL).
void MirsaListMotionConfigure(NSDictionary *c){
    if(![c isKindOfClass:NSDictionary.class])return;
    NSMutableDictionary *p=LMPrefs();
    if([c[@"enabled"] isKindOfClass:NSNumber.class])p[@"enabled"]=@([c[@"enabled"] boolValue]);
    if([LMStyles() containsObject:c[@"style"]])p[@"style"]=c[@"style"];
    if([c[@"speed"] isKindOfClass:NSNumber.class]&&isfinite([c[@"speed"] doubleValue]))p[@"speed"]=@(MIN(2,MAX(0.5,[c[@"speed"] doubleValue])));
    if([c[@"down"] isKindOfClass:NSNumber.class])p[@"down"]=@([c[@"down"] boolValue]);
    LMSave();
}

static BOOL LMPaused;
static NSHashTable<UIScrollView*> *LMTouched; // scroll views that currently hold our animations
static const void *LMKnownKey=&LMKnownKey,*LMLastYKey=&LMLastYKey,*LMGestureKey=&LMGestureKey;

static CATransform3D LMStart(NSString *style,CGRect b){
    CATransform3D t=CATransform3DIdentity;
    if([style isEqual:@"slide"])t=CATransform3DMakeTranslation(MIN(80,b.size.width*0.25),0,0);
    else if([style isEqual:@"scale"])t=CATransform3DMakeScale(0.85,0.85,1);
    else if([style isEqual:@"flip"]){t.m34=-1.0/700;t=CATransform3DRotate(t,(CGFloat)(M_PI/3),1,0,0);}
    else if([style isEqual:@"bounce"])t=CATransform3DMakeTranslation(0,48,0);
    else if([style isEqual:@"wave"])t=CATransform3DMakeTranslation(0,28,0);
    return t;
}
static void LMAnimate(UIView *cell,NSString *style,double speed,NSTimeInterval delay){
    CALayer *l=cell.layer;
    for(NSString *k in l.animationKeys)if([k hasPrefix:LMKeyPrefix])[l removeAnimationForKey:k];
    if(l.animationKeys.count)return; // an app animation is running, never fight it
    NSTimeInterval d=0.38/speed;
    CATransform3D base=l.transform;
    CATransform3D from=CATransform3DConcat(LMStart(style,cell.bounds),base);
    CABasicAnimation *op=[CABasicAnimation animationWithKeyPath:@"opacity"];
    op.fromValue=@0;op.toValue=@(l.opacity);op.duration=d*0.8;op.beginTime=CACurrentMediaTime()+delay;op.fillMode=kCAFillModeBackwards;op.timingFunction=[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    [l addAnimation:op forKey:[LMKeyPrefix stringByAppendingString:@"o"]];
    if(![style isEqual:@"fade"]){
        CABasicAnimation *tr;
        if([style isEqual:@"bounce"]){CASpringAnimation *s=[CASpringAnimation animationWithKeyPath:@"transform"];s.damping=9;s.stiffness=220;s.mass=1;s.initialVelocity=0;d=s.settlingDuration/speed;s.duration=MIN(0.9,d);tr=s;}
        else{tr=[CABasicAnimation animationWithKeyPath:@"transform"];tr.duration=d;tr.timingFunction=[CAMediaTimingFunction functionWithControlPoints:0.2 :0.8 :0.2 :1];}
        tr.fromValue=[NSValue valueWithCATransform3D:from];tr.toValue=[NSValue valueWithCATransform3D:base];tr.beginTime=CACurrentMediaTime()+delay;tr.fillMode=kCAFillModeBackwards;
        [l addAnimation:tr forKey:[LMKeyPrefix stringByAppendingString:@"t"]];
    }
}
static void LMClearAll(void){
    for(UIScrollView *sv in LMTouched.allObjects)
        for(UIView *c in sv.subviews)for(NSString *k in c.layer.animationKeys)if([k hasPrefix:LMKeyPrefix])[c.layer removeAnimationForKey:k];
    [LMTouched removeAllObjects];
}

typedef NSArray<UIView*> *(^LMCells)(UIScrollView *);
static void LMTick(UIScrollView *sv){
    if(!sv.window)return;
    NSArray<UIView*> *visible=nil;
    if([sv isKindOfClass:UITableView.class])visible=((UITableView*)sv).visibleCells;
    else if([sv isKindOfClass:UICollectionView.class])visible=((UICollectionView*)sv).visibleCells;
    else return;
    NSHashTable *known=objc_getAssociatedObject(sv,LMKnownKey);
    if(!known){known=[NSHashTable weakObjectsHashTable];objc_setAssociatedObject(sv,LMKnownKey,known,OBJC_ASSOCIATION_RETAIN_NONATOMIC);}
    NSNumber *last=objc_getAssociatedObject(sv,LMLastYKey);
    CGFloat y=sv.contentOffset.y;
    objc_setAssociatedObject(sv,LMLastYKey,@(y),OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    BOOL user=sv.isDragging||sv.isDecelerating;
    BOOL motion=!UIAccessibilityIsReduceMotionEnabled()&&!LMPaused&&[LMPrefs()[@"enabled"] boolValue];
    BOOL down=last&&y>last.doubleValue+0.5;
    BOOL ok=motion&&user&&(!last||fabs(y-last.doubleValue)>0.5)&&(![LMPrefs()[@"down"] boolValue]||down);
    NSMutableArray<UIView*> *fresh=[NSMutableArray array];
    for(UIView *c in visible){if(![known containsObject:c]){if(ok&&fresh.count<LMMaxPerTick)[fresh addObject:c];}}
    if(known.count!=visible.count||fresh.count){[known removeAllObjects];for(UIView *c in visible)[known addObject:c];}
    if(!fresh.count)return;
    // order along scroll direction for the stagger
    [fresh sortUsingComparator:^NSComparisonResult(UIView *a,UIView *b){return a.frame.origin.y<b.frame.origin.y?NSOrderedAscending:a.frame.origin.y>b.frame.origin.y?NSOrderedDescending:(a.frame.origin.x<b.frame.origin.x?NSOrderedAscending:NSOrderedDescending);}];
    NSString *style=LMPrefs()[@"style"];double speed=[LMPrefs()[@"speed"] doubleValue];
    BOOL wave=[style isEqual:@"wave"];
    NSUInteger i=0;
    for(UIView *c in fresh){LMAnimate(c,style,speed,wave?MIN(i,6)*0.035/speed:0);i++;}
    if(!LMTouched)LMTouched=[NSHashTable weakObjectsHashTable];
    [LMTouched addObject:sv];
}

static void LMHook(Class cls){
    SEL sel=@selector(layoutSubviews);
    Method m=class_getInstanceMethod(cls,sel);if(!m)return;
    if(class_getMethodImplementation(cls,sel)!=method_getImplementation(m))return;
    __block IMP orig=method_getImplementation(m);
    IMP imp=imp_implementationWithBlock(^(UIScrollView *self_){
        ((void(*)(id,SEL))orig)(self_,sel);
        LMTick(self_);
    });
    // Replace only when the class owns the method, so subclasses chain through super naturally.
    if(!class_addMethod(cls,sel,imp,method_getTypeEncoding(m))){orig=method_setImplementation(m,imp);}
    else{ /* class did not own it; added override must call superclass implementation */
        Method sup=class_getInstanceMethod(class_getSuperclass(cls),sel);orig=method_getImplementation(sup);}
}

// ---- settings UI ----
@interface LMSettings : UITableViewController
@end
@implementation LMSettings
- (void)viewDidLoad{
    [super viewDidLoad];
    self.title=LT(@"title");self.overrideUserInterfaceStyle=UIUserInterfaceStyleDark;
    self.view.semanticContentAttribute=UISemanticContentAttributeForceLeftToRight;
    self.tableView.backgroundColor=[UIColor colorWithRed:0.09 green:0.06 blue:0.16 alpha:1];
    self.navigationController.navigationBar.tintColor=[UIColor colorWithRed:0.70 green:0.55 blue:1 alpha:1];
    self.navigationItem.leftBarButtonItem=[[UIBarButtonItem alloc] initWithTitle:LT(@"done") style:UIBarButtonItemStyleDone target:self action:@selector(close)];
}
- (void)close{[self dismissViewControllerAnimated:YES completion:nil];}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)t{(void)t;return 3;}
- (NSInteger)tableView:(UITableView *)t numberOfRowsInSection:(NSInteger)s{(void)t;return s==0?2:s==1?(NSInteger)LMStyles().count:1;}
- (NSString *)tableView:(UITableView *)t titleForHeaderInSection:(NSInteger)s{(void)t;return s==1?LT(@"style"):nil;}
- (NSString *)tableView:(UITableView *)t titleForFooterInSection:(NSInteger)s{(void)t;return s==2?LT(@"note"):nil;}
- (UITableViewCell *)tableView:(UITableView *)t cellForRowAtIndexPath:(NSIndexPath *)ip{
    UITableViewCell *c=[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    UIColor *bar=[UIColor colorWithRed:0x2A/255.0 green:0x1C/255.0 blue:0x4A/255.0 alpha:1];
    c.backgroundColor=bar;c.textLabel.textColor=UIColor.whiteColor;c.selectionStyle=UITableViewCellSelectionStyleNone;
    UIColor *accent=[UIColor colorWithRed:0.70 green:0.55 blue:1 alpha:1];
    if(ip.section==0&&ip.row==0){c.textLabel.text=LT(@"on");UISwitch *s=[UISwitch new];s.onTintColor=accent;s.on=[LMPrefs()[@"enabled"] boolValue];s.accessibilityLabel=LT(@"on");[s addTarget:self action:@selector(toggled:) forControlEvents:UIControlEventValueChanged];s.tag=1;c.accessoryView=s;}
    else if(ip.section==0){c.textLabel.text=LT(@"down");UISwitch *s=[UISwitch new];s.onTintColor=accent;s.on=[LMPrefs()[@"down"] boolValue];s.accessibilityLabel=LT(@"down");[s addTarget:self action:@selector(toggled:) forControlEvents:UIControlEventValueChanged];s.tag=2;c.accessoryView=s;}
    else if(ip.section==1){NSString *k=LMStyles()[(NSUInteger)ip.row];c.textLabel.text=LT(k);c.selectionStyle=UITableViewCellSelectionStyleDefault;c.accessoryType=[LMPrefs()[@"style"] isEqual:k]?UITableViewCellAccessoryCheckmark:UITableViewCellAccessoryNone;c.tintColor=accent;}
    else{c.textLabel.text=LT(@"speed");UISlider *sl=[[UISlider alloc] initWithFrame:CGRectMake(0,0,150,30)];sl.minimumValue=0.5;sl.maximumValue=2;sl.value=[LMPrefs()[@"speed"] floatValue];sl.minimumTrackTintColor=accent;sl.accessibilityLabel=LT(@"speed");[sl addTarget:self action:@selector(slid:) forControlEvents:UIControlEventTouchUpInside|UIControlEventTouchUpOutside];c.accessoryView=sl;}
    return c;
}
- (void)toggled:(UISwitch *)s{LMPrefs()[s.tag==1?@"enabled":@"down"]=@(s.on);if(s.tag==1&&!s.on)LMClearAll();LMSave();}
- (void)slid:(UISlider *)s{LMPrefs()[@"speed"]=@(MIN(2,MAX(0.5,s.value)));LMSave();}
- (void)tableView:(UITableView *)t didSelectRowAtIndexPath:(NSIndexPath *)ip{
    if(ip.section==1){LMPrefs()[@"style"]=LMStyles()[(NSUInteger)ip.row];LMSave();[t reloadSections:[NSIndexSet indexSetWithIndex:1] withRowAnimation:UITableViewRowAnimationNone];}
}
@end

void MirsaListMotionPresentSettings(void){
    UIViewController *top=nil;
    for(UIScene *sc in UIApplication.sharedApplication.connectedScenes){if(![sc isKindOfClass:UIWindowScene.class])continue;for(UIWindow *w in ((UIWindowScene*)sc).windows)if(w.isKeyWindow){top=w.rootViewController;break;}if(top)break;}
    while(top.presentedViewController)top=top.presentedViewController;
    if([top isKindOfClass:UINavigationController.class]&&[((UINavigationController*)top).viewControllers.firstObject isKindOfClass:LMSettings.class])return;
    if(!top)return;
    [top presentViewController:[[UINavigationController alloc] initWithRootViewController:[[LMSettings alloc] initWithStyle:UITableViewStyleInsetGrouped]] animated:YES completion:nil];
}

@interface LMController : NSObject
@end
@implementation LMController
+ (void)pause:(NSNotification *)n{(void)n;LMPaused=YES;LMClearAll();}
+ (void)resume:(NSNotification *)n{(void)n;LMPaused=NO;}
+ (void)background:(NSNotification *)n{(void)n;LMClearAll();}
+ (void)keyWindow:(NSNotification *)n{
    UIWindow *w=n.object;if(![w isKindOfClass:UIWindow.class]||objc_getAssociatedObject(w,LMGestureKey))return;
    // Settings entry: two-finger triple tap (distinct from live edit three-finger double tap and long screenshot four-finger tap).
    UITapGestureRecognizer *g=[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(open:)];
    g.numberOfTouchesRequired=2;g.numberOfTapsRequired=3;g.cancelsTouchesInView=NO;
    [w addGestureRecognizer:g];objc_setAssociatedObject(w,LMGestureKey,g,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
+ (void)open:(UITapGestureRecognizer *)g{if(g.state==UIGestureRecognizerStateRecognized)MirsaListMotionPresentSettings();}
@end

__attribute__((constructor)) static void MirsaListMotionInit(void){
    dispatch_async(dispatch_get_main_queue(),^{
        LMHook(UITableView.class);LMHook(UICollectionView.class);
        NSNotificationCenter *nc=NSNotificationCenter.defaultCenter;
        [nc addObserver:LMController.class selector:@selector(pause:) name:MirsaAddonsLongCaptureWillBegin object:nil];
        [nc addObserver:LMController.class selector:@selector(resume:) name:MirsaAddonsLongCaptureDidEnd object:nil];
        [nc addObserver:LMController.class selector:@selector(background:) name:UIApplicationDidEnterBackgroundNotification object:nil];
        [nc addObserver:LMController.class selector:@selector(keyWindow:) name:UIWindowDidBecomeKeyNotification object:nil];
        for(UIScene *sc in UIApplication.sharedApplication.connectedScenes)if([sc isKindOfClass:UIWindowScene.class])for(UIWindow *w in ((UIWindowScene*)sc).windows)[LMController keyWindow:[NSNotification notificationWithName:UIWindowDidBecomeKeyNotification object:w]];
    });
}
