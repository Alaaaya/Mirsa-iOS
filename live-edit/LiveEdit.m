#import <UIKit/UIKit.h>
#import <Security/Security.h>
#import <LocalAuthentication/LocalAuthentication.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <objc/runtime.h>
#import <math.h>
#import <mach-o/dyld.h>
#import <fcntl.h>
#import <unistd.h>
#import <sys/stat.h>
#import <stdatomic.h>

// All view operations and edit persistence stay on the main queue. No selectors from imports.
static NSString *LT(NSString *key);
static NSString * const LEName = @"MirsaLiveEdit";
static _Atomic(bool) LEWantsCapture=false;
static _Atomic(bool) LEWantsRaw=false;
static BOOL LESecret(NSString *key) {
    NSString *s = key.lowercaseString;
    for (NSString *word in @[@"pass",@"token",@"secret",@"auth",@"cookie",@"credential",@"session",@"apikey",@"api_key",@"pin",@"private"]) if ([s containsString:word]) return YES;
    return NO;
}
static BOOL LESafeView(UIView *v) {
    if ([v isKindOfClass:UITextField.class] || [v isKindOfClass:UITextView.class]) return NO;
    NSUInteger depth=0;
    for (UIView *p=v; p; p=p.superview) {
        if(++depth>40 || [p isKindOfClass:UITextField.class] || [p isKindOfClass:UITextView.class])return NO;
        if ([p.accessibilityIdentifier hasPrefix:LEName] || LESecret(p.accessibilityIdentifier ?: @"") || p.accessibilityIdentifier.length>256) return NO;
        NSString *name=NSStringFromClass(p.class).lowercaseString;
        if ([name containsString:@"keyboard"] || [name containsString:@"secure"] || [name containsString:@"password"]) return NO;
    }
    return YES;
}
static NSString *LEVersion(void) {
    NSDictionary *i=NSBundle.mainBundle.infoDictionary;
    return [NSString stringWithFormat:@"%@/%@",i[@"CFBundleShortVersionString"] ?: @"",i[@"CFBundleVersion"] ?: @""];
}
static NSArray *LEPath(UIView *v) {
    NSMutableArray *a=[NSMutableArray array];
    while (v && ![v isKindOfClass:UIWindow.class] && a.count<40) {
        NSUInteger index=0;
        for (UIView *s in v.superview.subviews) { if(s==v) break; if(s.class==v.class) index++; }
        NSString *identifier=v.accessibilityIdentifier ?: @"";
        // No label contents, text inputs, credentials or accessibility values are persisted.
        [a insertObject:@{@"class":NSStringFromClass(v.class),@"index":@(index),@"id":identifier} atIndex:0];
        v=v.superview;
    }
    return a;
}
static BOOL LEValidEdit(id obj) {
    if (![obj isKindOfClass:NSDictionary.class]) return NO;
    NSDictionary *e=obj; NSArray *p=e[@"path"]; NSDictionary *props=e[@"props"];
    if (![p isKindOfClass:NSArray.class] || p.count==0 || p.count>40 || ![props isKindOfClass:NSDictionary.class] || props.count>6) return NO;
    if (![e[@"version"] isKindOfClass:NSString.class] || [e[@"version"] length]>128 || ![e[@"enabled"] isKindOfClass:NSNumber.class]) return NO;
    for (id part in p) {
        if (![part isKindOfClass:NSDictionary.class]) return NO;
        if (![part[@"class"] isKindOfClass:NSString.class] || [part[@"class"] length]>200 || ![part[@"id"] isKindOfClass:NSString.class] || [part[@"id"] length]>256 || LESecret(part[@"id"])) return NO;
        if (![part[@"index"] isKindOfClass:NSNumber.class] || [part[@"index"] integerValue]<0 || [part[@"index"] integerValue]>10000) return NO;
    }
    for (NSString *k in props) {
        id value=props[k];
        if ([k isEqual:@"text"]) { if (![value isKindOfClass:NSString.class] || [value length]>2000) return NO; }
        else if ([k isEqual:@"color"]) {
            if (![value isKindOfClass:NSArray.class] || [value count]!=4) return NO;
            for (id n in value) if (![n isKindOfClass:NSNumber.class] || !isfinite([n doubleValue]) || [n doubleValue]<0 || [n doubleValue]>1) return NO;
        } else if ([@[@"hidden",@"alpha",@"size",@"radius"] containsObject:k]) {
            if (![value isKindOfClass:NSNumber.class] || !isfinite([value doubleValue])) return NO;
            double n=[value doubleValue];
            if (n<0 || n>([k isEqual:@"size"] ? 120 : [k isEqual:@"radius"] ? 100 : 1)) return NO;
            if ([k isEqual:@"size"] && n<6) return NO;
        } else return NO;
    }
    return YES;
}

@interface MirsaLiveEditList : UITableViewController
@property(nonatomic,copy) NSArray<NSString *> *items;
@property(nonatomic,copy) void (^choose)(NSUInteger);
@end
@implementation MirsaLiveEditList
- (NSInteger)tableView:(UITableView *)t numberOfRowsInSection:(NSInteger)s { (void)t;(void)s;return self.items.count; }
- (UITableViewCell *)tableView:(UITableView *)t cellForRowAtIndexPath:(NSIndexPath *)p {
    UITableViewCell *c=[t dequeueReusableCellWithIdentifier:@"row"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"row"];
    c.textLabel.text=self.items[p.row]; c.textLabel.numberOfLines=3; c.textLabel.font=[UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline]; return c;
}
- (void)tableView:(UITableView *)t didSelectRowAtIndexPath:(NSIndexPath *)p { [t deselectRowAtIndexPath:p animated:YES]; if(self.choose) self.choose(p.row); }
@end

@interface MirsaLiveEditController : NSObject <UIGestureRecognizerDelegate, UIDocumentPickerDelegate>
@property(nonatomic,strong) NSMutableArray<NSMutableDictionary *> *edits;
@property(nonatomic,strong) NSDictionary<NSString *,NSArray *> *editIndex;
@property(nonatomic,strong) NSMapTable<UIView *,NSDictionary *> *originals;
@property(nonatomic,strong) NSHashTable<UIWindow *> *windows;
@property(nonatomic,weak) UIWindow *window;
@property(nonatomic,weak) UIView *selected;
@property(nonatomic,strong) UIView *highlight;
@property(nonatomic,strong) UIView *bar;
@property(nonatomic,strong) UITapGestureRecognizer *selectionTap;
@property(nonatomic,strong) UINavigationController *navigation;
@property(nonatomic,strong) NSMutableArray *network;
@property(nonatomic,strong) NSHashTable<NSMutableDictionary *> *networkEntries;
@property(nonatomic) BOOL capture;
@property(nonatomic) BOOL reveal;
@property(nonatomic,strong) NSDate *revealUntil;
@property(nonatomic) NSUInteger authGeneration;
@property(nonatomic,strong) LAContext *authorizedContext;
@property(nonatomic,strong) NSTimer *timer;
@property(nonatomic,strong) NSURL *store;
@property(nonatomic,strong) NSHashTable<UILabel *> *secretLabels;
@property(nonatomic,strong) NSHashTable<UIAlertController *> *secretAlerts;
- (void)refresh;
- (void)recordRequest:(NSURLRequest *)r response:(NSURLResponse *)response data:(NSData *)data error:(NSError *)error;
@end
static MirsaLiveEditController *LE;
static void LEShare(UIViewController *from, NSURL *url) {
    UIActivityViewController *s=[[UIActivityViewController alloc] initWithActivityItems:@[url] applicationActivities:nil];
    s.popoverPresentationController.sourceView=from.view;
    s.popoverPresentationController.sourceRect=CGRectMake(CGRectGetMidX(from.view.bounds),CGRectGetMidY(from.view.bounds),1,1);
    [from presentViewController:s animated:YES completion:nil];
}
@implementation MirsaLiveEditController
@synthesize capture=_capture;
@synthesize reveal=_reveal;
- (void)setCapture:(BOOL)value { _capture=value;atomic_store(&LEWantsCapture,value); }
- (void)setReveal:(BOOL)value { _reveal=value;atomic_store(&LEWantsRaw,value); }
- (instancetype)init {
    if ((self=[super init])) {
        _secretLabels=[NSHashTable weakObjectsHashTable];_secretAlerts=[NSHashTable weakObjectsHashTable];
        _edits=[NSMutableArray array]; _originals=[NSMapTable weakToStrongObjectsMapTable]; _windows=[NSHashTable weakObjectsHashTable]; _network=[NSMutableArray array];_networkEntries=[NSHashTable hashTableWithOptions:NSPointerFunctionsWeakMemory|NSPointerFunctionsObjectPointerPersonality];
        NSURL *base=[NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
        base=[base URLByAppendingPathComponent:LEName isDirectory:YES];
        [NSFileManager.defaultManager createDirectoryAtURL:base withIntermediateDirectories:YES attributes:@{NSFileProtectionKey:NSFileProtectionComplete} error:nil];
        _store=[base URLByAppendingPathComponent:@"edits.json"];
        NSDictionary *attrs=[NSFileManager.defaultManager attributesOfItemAtPath:_store.path error:nil];
        if ([attrs fileSize]<=1048576) {
            id doc=[NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfURL:_store] ?: NSData.data options:NSJSONReadingMutableContainers error:nil];
            if ([doc isKindOfClass:NSDictionary.class] && [doc[@"bundle"] isEqual:NSBundle.mainBundle.bundleIdentifier] && [doc[@"edits"] isKindOfClass:NSArray.class] && [doc[@"edits"] count]<=300)
                for (id e in doc[@"edits"]) if(LEValidEdit(e)) [_edits addObject:[e mutableCopy]];
        }
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(background) name:UIApplicationDidEnterBackgroundNotification object:nil];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(resignActive) name:UIApplicationWillResignActiveNotification object:nil];
        _timer=[NSTimer scheduledTimerWithTimeInterval:1 target:self selector:@selector(refresh) userInfo:nil repeats:YES];
    } return self;
}
- (void)purgeRaw { for(NSMutableDictionary *entry in self.networkEntries)[entry removeObjectForKey:@"raw"];for(UIAlertController *alert in self.secretAlerts)alert.message=@"••••"; }
- (void)resignActive { [self purgeRaw];self.capture=NO;self.reveal=NO;self.revealUntil=nil;for(UILabel *label in self.secretLabels)label.text=@"••••";for(UIAlertController *alert in self.secretAlerts)alert.message=@"••••";[self.network removeAllObjects]; }
- (void)background { [self resignActive];self.authGeneration++;self.authorizedContext=nil;[self close]; }
- (void)secretMessage:(NSString *)s {
    UIAlertController *a=[UIAlertController alertControllerWithTitle:LT(@"live") message:s preferredStyle:UIAlertControllerStyleAlert];[self.secretAlerts addObject:a];
    __weak UIAlertController *weakAlert=a;
    [a addAction:[UIAlertAction actionWithTitle:LT(@"done") style:UIAlertActionStyleCancel handler:^(UIAlertAction *x){(void)x;weakAlert.message=@"••••";}]];
    [[self presenter] presentViewController:a animated:YES completion:nil];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,30*NSEC_PER_SEC),dispatch_get_main_queue(),^{a.message=@"••••";});
}
- (void)save {
    NSData *d=[NSJSONSerialization dataWithJSONObject:@{@"schema":@1,@"bundle":NSBundle.mainBundle.bundleIdentifier ?: @"",@"edits":self.edits} options:0 error:nil];
    if (d.length<=1048576) [d writeToURL:self.store options:NSDataWritingAtomic|NSDataWritingFileProtectionComplete error:nil];
}
- (UIViewController *)presenter {
    UIViewController *v=self.window.rootViewController;
    while (v.presentedViewController) v=v.presentedViewController;
    return v;
}
- (void)message:(NSString *)s {
    UIAlertController *a=[UIAlertController alertControllerWithTitle:LT(@"live") message:s preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:LT(@"done") style:UIAlertActionStyleCancel handler:nil]];
    [[self presenter] presentViewController:a animated:YES completion:nil];
}
- (void)ask:(NSString *)title value:(NSString *)value completion:(void (^)(NSString *))block {
    UIAlertController *a=[UIAlertController alertControllerWithTitle:title message:nil preferredStyle:UIAlertControllerStyleAlert];
    [a addTextFieldWithConfigurationHandler:^(UITextField *t){ t.text=value; t.autocorrectionType=UITextAutocorrectionTypeNo; }];
    [a addAction:[UIAlertAction actionWithTitle:LT(@"cancel") style:UIAlertActionStyleCancel handler:nil]];
    [a addAction:[UIAlertAction actionWithTitle:LT(@"save") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action){(void)action; block(a.textFields.firstObject.text ?: @"");}]];
    [[self presenter] presentViewController:a animated:YES completion:nil];
}
- (void)confirm:(NSString *)title completion:(void (^)(void))block {
    UIAlertController *a=[UIAlertController alertControllerWithTitle:title message:LT(@"confirm") preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:LT(@"cancel") style:UIAlertActionStyleCancel handler:nil]];
    [a addAction:[UIAlertAction actionWithTitle:LT(@"delete") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x){(void)x;block();}]];
    [[self presenter] presentViewController:a animated:YES completion:nil];
}
- (void)auth:(void (^)(void))block {
    LAContext *ctx=[LAContext new]; NSError *e=nil;
    if (![ctx canEvaluatePolicy:LAPolicyDeviceOwnerAuthentication error:&e]) { [self message:LT(@"authFailed")];return; }
    NSUInteger generation=++self.authGeneration;
    [ctx evaluatePolicy:LAPolicyDeviceOwnerAuthentication localizedReason:LT(@"authenticate") reply:^(BOOL ok,NSError *err){(void)err;dispatch_async(dispatch_get_main_queue(),^{if(generation!=self.authGeneration)return;if(ok){self.authorizedContext=ctx;[self completeAuth:block generation:generation remaining:30];}else [self message:LT(@"authFailed")];});}];
}
- (void)completeAuth:(void (^)(void))block generation:(NSUInteger)generation remaining:(NSUInteger)remaining {
    if(generation!=self.authGeneration)return;
    if(UIApplication.sharedApplication.applicationState==UIApplicationStateActive){block();return;}
    if(!remaining)return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC/10),dispatch_get_main_queue(),^{[self completeAuth:block generation:generation remaining:remaining-1];});
}
- (void)list:(NSString *)title items:(NSArray *)items choose:(void (^)(NSUInteger))choose {
    MirsaLiveEditList *l=[[MirsaLiveEditList alloc] initWithStyle:UITableViewStyleInsetGrouped]; l.title=title;l.items=items;l.choose=choose;
    l.view.accessibilityIdentifier=[LEName stringByAppendingString:@".list"];
    if (self.navigation.presentingViewController) [self.navigation pushViewController:l animated:YES];
    else {
        self.navigation=[[UINavigationController alloc] initWithRootViewController:l];
        l.navigationItem.leftBarButtonItem=[[UIBarButtonItem alloc] initWithTitle:LT(@"done") style:UIBarButtonItemStyleDone target:self action:@selector(dismiss)];
        [[self presenter] presentViewController:self.navigation animated:YES completion:nil];
    }
}
- (void)dismiss { [self.navigation dismissViewControllerAnimated:YES completion:nil]; }
- (void)refresh {
    if (UIApplication.sharedApplication.applicationState!=UIApplicationStateActive) return;
    NSMutableDictionary *index=[NSMutableDictionary dictionary];
    for(NSDictionary *e in self.edits)if([e[@"enabled"] boolValue] && [e[@"version"] isEqual:LEVersion()]){NSString *name=[e[@"path"] lastObject][@"class"];if(!index[name])index[name]=[NSMutableArray array];[index[name] addObject:e];}self.editIndex=index;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) if ([scene isKindOfClass:UIWindowScene.class] && scene.activationState==UISceneActivationStateForegroundActive) {
        for (UIWindow *w in ((UIWindowScene *)scene).windows) {
            if (!w.isKeyWindow || !w.rootViewController || [NSStringFromClass(w.class) containsString:@"TextEffects"]) continue;
            if (![self.windows containsObject:w]) {
                [self.windows addObject:w]; UITapGestureRecognizer *g=[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(open:)];
                g.numberOfTouchesRequired=3;g.numberOfTapsRequired=2;g.cancelsTouchesInView=NO;g.delegate=self; [w addGestureRecognizer:g];
            }
            if(self.editIndex.count)[self walk:w budget:[NSMutableArray arrayWithObject:@0]];
        }
    }
    if (self.reveal && [self.revealUntil timeIntervalSinceNow]<=0) {self.reveal=NO;self.revealUntil=nil;[self purgeRaw];}
    if (self.selected && self.highlight.superview) self.highlight.frame=[self.selected convertRect:self.selected.bounds toView:self.window];
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldReceiveTouch:(UITouch *)t {
    if (g==self.selectionTap) return !self.navigation.presentingViewController && ![t.view isDescendantOfView:self.bar];
    return ![t.view isDescendantOfView:self.bar] && !self.navigation.presentingViewController;
}
- (void)walk:(UIView *)v budget:(NSMutableArray *)budget {
    NSUInteger n=[budget[0] unsignedIntegerValue]; if(n>=5000) return;budget[0]=@(n+1);
    if ([v.accessibilityIdentifier hasPrefix:LEName]) return;
    NSArray *candidates=self.editIndex[NSStringFromClass(v.class)];
    if(candidates.count && LESafeView(v)){NSArray *path=LEPath(v);for(NSDictionary *e in candidates)if([e[@"path"] isEqual:path])[self apply:e[@"props"] to:v];}
    for(UIView *s in v.subviews) [self walk:s budget:budget];
}
- (void)remember:(UIView *)v {
    if([self.originals objectForKey:v])return;
    NSMutableDictionary *o=[@{@"hidden":@(v.hidden),@"alpha":@(v.alpha),@"radius":@(v.layer.cornerRadius),@"background":v.backgroundColor ?: UIColor.clearColor} mutableCopy];
    if([v isKindOfClass:UILabel.class]) {UILabel *l=(id)v; o[@"text"]=l.text ?: @"";o[@"font"]=l.font;o[@"textColor"]=l.textColor;}
    // Button titles can represent passwords too. Editing is deliberately UILabel-only.
    [self.originals setObject:o forKey:v];
}
- (void)apply:(NSDictionary *)p to:(UIView *)v {
    if(!LESafeView(v))return;[self remember:v];
    if(p[@"hidden"])v.hidden=[p[@"hidden"] boolValue];
    if(p[@"alpha"])v.alpha=[p[@"alpha"] doubleValue];
    if(p[@"radius"])v.layer.cornerRadius=[p[@"radius"] doubleValue];
    if(p[@"color"]) {NSArray *c=p[@"color"];v.backgroundColor=[UIColor colorWithRed:[c[0] doubleValue] green:[c[1] doubleValue] blue:[c[2] doubleValue] alpha:[c[3] doubleValue]];}
    if([v isKindOfClass:UILabel.class]) {UILabel *l=(id)v;if(p[@"text"])l.text=p[@"text"];if(p[@"size"])l.font=[l.font fontWithSize:[p[@"size"] doubleValue]];}
}
- (void)restore:(UIView *)v {
    NSDictionary *o=[self.originals objectForKey:v];if(!o)return;
    v.hidden=[o[@"hidden"] boolValue];v.alpha=[o[@"alpha"] doubleValue];v.layer.cornerRadius=[o[@"radius"] doubleValue];v.backgroundColor=o[@"background"];
    if([v isKindOfClass:UILabel.class]){UILabel *l=(id)v;l.text=o[@"text"];l.font=o[@"font"];l.textColor=o[@"textColor"];}
    [self.originals removeObjectForKey:v];
}
- (void)resetApplied { for(UIView *v in self.originals.keyEnumerator.allObjects) [self restore:v]; }
- (void)change:(NSString *)key value:(id)value {
    UIView *v=self.selected;if(!v || !LESafeView(v))return;
    NSArray *path=LEPath(v);NSMutableDictionary *found=nil;
    for(NSMutableDictionary *e in self.edits)if([e[@"path"] isEqual:path] && [e[@"version"] isEqual:LEVersion()]){found=e;break;}
    if(!found){if(self.edits.count>=300){[self message:LT(@"limit")];return;}found=[@{@"path":path,@"version":LEVersion(),@"enabled":@YES,@"props":@{}} mutableCopy];[self.edits addObject:found];}
    NSMutableDictionary *p=[found[@"props"] mutableCopy];p[key]=value;found[@"props"]=p;found[@"enabled"]=@YES;
    if(LEValidEdit(found)){[self apply:p to:v];[self save];}
}
- (void)open:(UITapGestureRecognizer *)g {
    if(self.bar){[self close];return;}self.window=(UIWindow *)g.view;
    UIView *bar=[[UIView alloc] initWithFrame:CGRectZero];bar.accessibilityIdentifier=[LEName stringByAppendingString:@".bar"];
    bar.backgroundColor=[UIColor colorWithRed:0.10 green:0.08 blue:0.15 alpha:0.98];bar.layer.cornerRadius=18;
    bar.layer.borderWidth=1;bar.layer.borderColor=[UIColor colorWithWhite:1 alpha:.16].CGColor;bar.translatesAutoresizingMaskIntoConstraints=NO;
    UIStackView *stack=[[UIStackView alloc] init];stack.axis=UILayoutConstraintAxisHorizontal;stack.distribution=UIStackViewDistributionFillEqually;stack.translatesAutoresizingMaskIntoConstraints=NO;
    for(NSString *key in @[@"edit",@"edits",@"advanced",@"done"]) {
        UIButton *b=[UIButton buttonWithType:UIButtonTypeSystem];[b setTitle:LT(key) forState:UIControlStateNormal];[b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];b.titleLabel.font=[UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];b.accessibilityIdentifier=key;
        [b addTarget:self action:@selector(toolbar:) forControlEvents:UIControlEventTouchUpInside];[stack addArrangedSubview:b];
    }
    [bar addSubview:stack];[self.window addSubview:bar];self.bar=bar;
    [NSLayoutConstraint activateConstraints:@[[bar.leadingAnchor constraintEqualToAnchor:self.window.safeAreaLayoutGuide.leadingAnchor constant:12],[bar.trailingAnchor constraintEqualToAnchor:self.window.safeAreaLayoutGuide.trailingAnchor constant:-12],[bar.bottomAnchor constraintEqualToAnchor:self.window.safeAreaLayoutGuide.bottomAnchor constant:-12],[bar.heightAnchor constraintEqualToConstant:54],[stack.leadingAnchor constraintEqualToAnchor:bar.leadingAnchor constant:8],[stack.trailingAnchor constraintEqualToAnchor:bar.trailingAnchor constant:-8],[stack.topAnchor constraintEqualToAnchor:bar.topAnchor],[stack.bottomAnchor constraintEqualToAnchor:bar.bottomAnchor]]];
    self.selectionTap=[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(select:)];self.selectionTap.delegate=self;self.selectionTap.cancelsTouchesInView=YES;[self.window addGestureRecognizer:self.selectionTap];
}
- (void)close { [self.bar removeFromSuperview];self.bar=nil;[self.highlight removeFromSuperview];self.highlight=nil;[self.window removeGestureRecognizer:self.selectionTap];self.selectionTap=nil;self.selected=nil;[self dismiss]; }
- (void)toolbar:(UIButton *)b {
    NSString *k=b.accessibilityIdentifier;
    if([k isEqual:@"done"])[self close];else if([k isEqual:@"edits"])[self management];else if([k isEqual:@"advanced"])[self advanced];else [self message:LT(@"tap")];
}
- (void)select:(UITapGestureRecognizer *)g {
    self.highlight.hidden=YES;self.bar.hidden=YES;
    UIView *v=[self.window hitTest:[g locationInView:self.window] withEvent:nil];
    self.bar.hidden=NO;self.highlight.hidden=NO;
    if(!v || v==self.window || !LESafeView(v)){[self message:LT(@"unsupported")];return;}
    self.selected=v;[self.highlight removeFromSuperview];
    self.highlight=[[UIView alloc] initWithFrame:[v convertRect:v.bounds toView:self.window]];
    self.highlight.userInteractionEnabled=NO;self.highlight.accessibilityIdentifier=[LEName stringByAppendingString:@".highlight"];self.highlight.layer.borderWidth=2;self.highlight.layer.borderColor=UIColor.systemPurpleColor.CGColor;
    [self.window insertSubview:self.highlight belowSubview:self.bar];[self properties];
}
- (void)properties {
    UIView *v=self.selected;if(!v)return;
    [self list:NSStringFromClass(v.class) items:@[LT(@"hide"),LT(@"text"),LT(@"color"),LT(@"size"),LT(@"alpha"),LT(@"radius"),LT(@"reset")] choose:^(NSUInteger n){
        if(n==0){[self change:@"hidden" value:@(!self.selected.hidden)];return;}
        if(n==6){NSArray *path=LEPath(self.selected);[self.edits filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSDictionary *e,NSDictionary *bindings){(void)bindings;return !([e[@"path"] isEqual:path] && [e[@"version"] isEqual:LEVersion()]);}]];[self restore:self.selected];[self save];return;}
        if((n==1 || n==3) && ![self.selected isKindOfClass:UILabel.class]){[self message:LT(@"unsupported")];return;}
        NSString *key=@{@1:@"text",@2:@"color",@3:@"size",@4:@"alpha",@5:@"radius"}[@(n)];
        [self ask:LT(key) value:@"" completion:^(NSString *s){
            if(n==1){if(s.length<=2000)[self change:key value:s];}
            else if(n==2){unsigned int hex=0;NSScanner *scanner=[NSScanner scannerWithString:s];if(s.length==6 && [scanner scanHexInt:&hex] && scanner.isAtEnd)[self change:key value:@[@(((hex>>16)&255)/255.0),@(((hex>>8)&255)/255.0),@((hex&255)/255.0),@1]];else [self message:LT(@"invalid")];}
            else {NSScanner *scanner=[NSScanner scannerWithString:s];double x=0;if([scanner scanDouble:&x] && scanner.isAtEnd && isfinite(x) && x>=(n==3?6:0) && x<=(n==3?120:n==4?1:100))[self change:key value:@(x)];else [self message:LT(@"invalid")];}
        }];
    }];
}
- (BOOL)matches:(NSDictionary *)e {
    if(![e[@"version"] isEqual:LEVersion()])return NO;
    NSMutableArray *queue=[NSMutableArray arrayWithObject:self.window];NSUInteger count=0;
    while(queue.count && count++<5000){UIView *v=queue.lastObject;[queue removeLastObject];if([LEPath(v) isEqual:e[@"path"]])return YES;[queue addObjectsFromArray:v.subviews];}return NO;
}
- (void)management {
    NSMutableArray *rows=[NSMutableArray arrayWithObjects:LT(@"export"),LT(@"import"),nil];
    for(NSDictionary *e in self.edits)[rows addObject:[NSString stringWithFormat:@"%@ %@ %@",[e[@"enabled"] boolValue]?@"✓":@"○",[e[@"path"] lastObject][@"class"],[self matches:e]?@"":LT(@"missing")]];
    [self list:LT(@"edits") items:rows choose:^(NSUInteger i){
        if(i==0){[self exportEdits];return;}if(i==1){UIDocumentPickerViewController *p=[[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeJSON] asCopy:YES];p.delegate=self;[[self presenter] presentViewController:p animated:YES completion:nil];return;}
        NSMutableDictionary *e=self.edits[i-2];
        [self list:LT(@"edits") items:@[LT(@"toggle"),LT(@"delete")] choose:^(NSUInteger n){
            if(n==0){[self resetApplied];e[@"enabled"]=@(![e[@"enabled"] boolValue]);[self save];[self refresh];[self.navigation popViewControllerAnimated:YES];}
            else [self confirm:LT(@"delete") completion:^{[self resetApplied];[self.edits removeObjectIdenticalTo:e];[self save];[self.navigation popToRootViewControllerAnimated:YES];[self refresh];}];
        }];
    }];
}
- (void)exportEdits {
    NSData *d=[NSJSONSerialization dataWithJSONObject:@{@"schema":@1,@"bundle":NSBundle.mainBundle.bundleIdentifier ?: @"",@"edits":self.edits} options:NSJSONWritingPrettyPrinted error:nil];
    NSURL *u=[NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:@"MirsaLiveEdits.json"]];
    if([d writeToURL:u options:NSDataWritingAtomic|NSDataWritingFileProtectionComplete error:nil])LEShare([self presenter],u);
}
- (void)documentPicker:(UIDocumentPickerViewController *)c didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    (void)c;NSURL *u=urls.firstObject;BOOL access=[u startAccessingSecurityScopedResource];
    NSNumber *size=nil;[u getResourceValue:&size forKey:NSURLFileSizeKey error:nil];
    NSData *d=size && size.unsignedLongLongValue<=1048576?[NSData dataWithContentsOfURL:u]:nil;
    if(access)[u stopAccessingSecurityScopedResource];
    id doc=d?[NSJSONSerialization JSONObjectWithData:d options:NSJSONReadingMutableContainers error:nil]:nil;
    BOOL valid=[doc isKindOfClass:NSDictionary.class] && [doc[@"schema"] isEqual:@1] && [doc[@"bundle"] isEqual:NSBundle.mainBundle.bundleIdentifier] && [doc[@"edits"] isKindOfClass:NSArray.class] && [doc[@"edits"] count]<=300;
    if(valid)for(id e in doc[@"edits"])if(!LEValidEdit(e)){valid=NO;break;}
    if(!valid){[self message:LT(@"invalid")];return;}
    // Imported sets never activate until the user explicitly enables each edit.
    [self resetApplied];[self.edits removeAllObjects];for(NSDictionary *e in doc[@"edits"]){NSMutableDictionary *m=[e mutableCopy];m[@"enabled"]=@NO;[self.edits addObject:m];}[self save];[self message:LT(@"imported")];
}
- (void)advanced {
    [self list:LT(@"advanced") items:@[LT(@"hierarchy"),LT(@"network"),LT(@"files"),LT(@"defaults"),LT(@"keychain"),LT(@"coverage")] choose:^(NSUInteger n){
        if(n==0)[self hierarchy:self.window];if(n==1)[self networkMenu];if(n==2){NSURL *root=[self activeRoot];if(root)[self files:root];else [self message:LT(@"protected")];}if(n==3)[self defaults];if(n==4)[self keychain];if(n==5)[self message:LT(@"limitations")];
    }];
}
- (void)hierarchy:(UIView *)v {
    NSPointerArray *views=[NSPointerArray weakObjectsPointerArray];NSMutableArray *rows=[NSMutableArray arrayWithObject:LT(@"edit")];
    for(UIView *s in v.subviews)if(LESafeView(s)){[views addPointer:(__bridge void *)s];[rows addObject:[NSString stringWithFormat:@"%@ (%lu)",NSStringFromClass(s.class),(unsigned long)s.subviews.count]];}
    __weak UIView *weak=v;
    [self list:NSStringFromClass(v.class) items:rows choose:^(NSUInteger n){if(n==0){if(weak!=self.window){self.selected=weak;[self properties];}}else {UIView *child=(__bridge UIView *)[views pointerAtIndex:n-1];if(child)[self hierarchy:child];}}];
}
// Only the active process Documents, Library and tmp trees. No app groups or other containers.
// Multi-account integrations must add a reviewed active-scope bridge before enabling these tools.
// Until then, known protection markers disable file/defaults/keychain/network access.
- (NSURL *)activeRoot {
    NSDictionary *i=NSBundle.mainBundle.infoDictionary;
    if(i[@"MirsaLiveEditAccountProtection"] || i[@"MirsaMultiAccount"] || i[@"MirsaMultiAccountEnabled"] || i[@"MirsaAccountContainers"])return nil;
    // Conservative co-injection guard until an authenticated active-scope bridge is reviewed.
    NSArray *libraries=[NSFileManager.defaultManager contentsOfDirectoryAtPath:[NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"Frameworks"] error:nil];
    for(NSString *name in libraries){NSString *n=name.lowercaseString;if([n containsString:@"account"] || [n containsString:@"container"])return nil;}
    for(uint32_t n=0;n<_dyld_image_count();n++){const char *name=_dyld_get_image_name(n);if(!name)continue;NSString *path=[NSString stringWithUTF8String:name];if([path hasPrefix:NSBundle.mainBundle.bundlePath]){NSString *base=path.lastPathComponent.lowercaseString;if([base containsString:@"account"] || [base containsString:@"container"])return nil;}}
    return [NSURL fileURLWithPath:NSHomeDirectory() isDirectory:YES].URLByResolvingSymlinksInPath;
}
- (BOOL)safeFile:(NSURL *)u {
    NSURL *root=[self activeRoot];if(!root)return NO;
    NSString *r=root.URLByResolvingSymlinksInPath.path,*p=u.URLByResolvingSymlinksInPath.path;
    NSString *raw=u.URLByStandardizingPath.path;
    if(![p isEqual:raw])return NO;
    if(![p hasPrefix:[r stringByAppendingString:@"/"]])return NO;
    NSString *relative=[p substringFromIndex:r.length+1];NSString *first=[relative componentsSeparatedByString:@"/"].firstObject;
    if(![@[@"Documents",@"Library",@"tmp"] containsObject:first])return NO;
    NSString *lower=relative.lowercaseString;
    for(NSString *x in @[@"mirsa",@"account",@"container",@"keychain",@"cookies",@"websitedata",@"preferences",@"safari",@"session",@"credential"])if([lower containsString:x])return NO;
    return YES;
}
// Traverse each parent from the canonical root using no-follow descriptors. This also
// prevents a same-process symlink swap between the UI's validation and the actual read/delete.
- (int)parentFD:(NSURL *)u leaf:(NSString **)leaf {
    if(![self safeFile:u])return -1;NSString *root=[self activeRoot].path;
    NSString *relative=[u.path substringFromIndex:root.length+1];NSArray *parts=[relative componentsSeparatedByString:@"/"];
    if(parts.count<2)return -1;
    int fd=open(root.fileSystemRepresentation,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);if(fd<0)return -1;
    for(NSUInteger n=0;n+1<parts.count;n++){NSString *part=parts[n];if(!part.length || [part isEqual:@".."] || [part isEqual:@"."]){close(fd);return -1;}
        int next=openat(fd,part.fileSystemRepresentation,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);close(fd);if(next<0)return -1;fd=next;
    }
    *leaf=parts.lastObject;return fd;
}
- (NSData *)readFile:(NSURL *)u {
    NSString *leaf=nil;int parent=[self parentFD:u leaf:&leaf];if(parent<0)return nil;
    int fd=openat(parent,leaf.fileSystemRepresentation,O_RDONLY|O_NOFOLLOW|O_CLOEXEC);close(parent);if(fd<0)return nil;
    struct stat st;if(fstat(fd,&st)!=0 || !S_ISREG(st.st_mode) || st.st_size<0 || st.st_size>1048576){close(fd);return nil;}
    NSMutableData *data=[NSMutableData data];unsigned char bytes[4096];ssize_t got;
    while((got=read(fd,bytes,sizeof(bytes)))>0){if(data.length+(NSUInteger)got>1048576){close(fd);return nil;}[data appendBytes:bytes length:(NSUInteger)got];}
    close(fd);return got<0?nil:data;
}
- (BOOL)deleteFile:(NSURL *)u {
    NSString *leaf=nil;int parent=[self parentFD:u leaf:&leaf];if(parent<0)return NO;
    struct stat st;BOOL ok=fstatat(parent,leaf.fileSystemRepresentation,&st,AT_SYMLINK_NOFOLLOW)==0 && S_ISREG(st.st_mode);
    if(ok)ok=unlinkat(parent,leaf.fileSystemRepresentation,0)==0;close(parent);return ok;
}
- (void)files:(NSURL *)dir {
    NSURL *root=[self activeRoot];if(!root){[self message:LT(@"protected")];return;}
    BOOL atRoot=[dir.path isEqual:root.path];
    if(!atRoot && ![self safeFile:dir]){[self message:LT(@"protected")];return;}
    NSArray *all=[NSFileManager.defaultManager contentsOfDirectoryAtURL:dir includingPropertiesForKeys:@[NSURLIsDirectoryKey,NSURLFileSizeKey] options:NSDirectoryEnumerationSkipsHiddenFiles error:nil];
    NSMutableArray *files=[NSMutableArray array],*names=[NSMutableArray array];
    for(NSURL *u in all)if([self safeFile:u] && files.count<300){[files addObject:u];[names addObject:u.lastPathComponent];}
    [self list:LT(@"files") items:names choose:^(NSUInteger n){NSURL *u=files[n];if(![self safeFile:u])return;
        NSNumber *isDir=nil;[u getResourceValue:&isDir forKey:NSURLIsDirectoryKey error:nil];if(isDir.boolValue){[self files:u];return;}
        [self list:u.lastPathComponent items:@[LT(@"view"),LT(@"share"),LT(@"delete")] choose:^(NSUInteger action){
            if(![self safeFile:u])return;
            if(action==2){[self confirm:LT(@"delete") completion:^{if(![self deleteFile:u])[self message:LT(@"protected")];[self.navigation popViewControllerAnimated:YES];}];return;}
            NSNumber *size=nil;[u getResourceValue:&size forKey:NSURLFileSizeKey error:nil];if(!size || size.unsignedLongLongValue>1048576){[self message:LT(@"limit")];return;}
            [self auth:^{NSData *d=[self readFile:u];if(!d){[self message:LT(@"protected")];return;}if(action==1){
                NSString *name=[NSString stringWithFormat:@"MirsaFile-%@.%@",NSUUID.UUID.UUIDString,u.pathExtension.length?u.pathExtension:@"data"];
                NSURL *copy=[NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:name]];
                if([d writeToURL:copy options:NSDataWritingAtomic|NSDataWritingFileProtectionComplete error:nil]){
                    LEShare([self presenter],copy);dispatch_after(dispatch_time(DISPATCH_TIME_NOW,300*NSEC_PER_SEC),dispatch_get_main_queue(),^{[NSFileManager.defaultManager removeItemAtURL:copy error:nil];});
                }return;}NSString *s=[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];[self secretMessage:s ?: LT(@"unsupported")];}];
        }];
    }];
}
- (void)defaults {
    if(![self activeRoot]){[self message:LT(@"protected")];return;}
    NSDictionary *domain=[NSUserDefaults.standardUserDefaults persistentDomainForName:NSBundle.mainBundle.bundleIdentifier] ?: @{};
    NSArray *keys=[[domain.allKeys filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *k,NSDictionary *b){(void)b;return !LESecret(k) && ![k.lowercaseString containsString:@"mirsa"] && ![k.lowercaseString containsString:@"account"];}]] sortedArrayUsingSelector:@selector(compare:)];
    if(keys.count>300)keys=[keys subarrayWithRange:NSMakeRange(0,300)];
    [self list:LT(@"defaults") items:keys choose:^(NSUInteger n){NSString *key=keys[n];id value=domain[key];
        if(![value isKindOfClass:NSString.class] && ![value isKindOfClass:NSNumber.class]){[self message:LT(@"unsupported")];return;}
        [self auth:^{[self ask:key value:[value description] completion:^(NSString *s){
            if(s.length>2000 || ![self activeRoot])return;id updated=s;
            if([value isKindOfClass:NSNumber.class]){if(CFGetTypeID((__bridge CFTypeRef)value)==CFBooleanGetTypeID()){if(![@[@"true",@"false",@"0",@"1"] containsObject:s.lowercaseString]){[self message:LT(@"invalid")];return;}updated=@([s isEqual:@"1"] || [s.lowercaseString isEqual:@"true"]);}else{NSScanner *scan=[NSScanner scannerWithString:s];double x;if(![scan scanDouble:&x] || !scan.isAtEnd || !isfinite(x)){[self message:LT(@"invalid")];return;}updated=@(x);}}
            [NSUserDefaults.standardUserDefaults setObject:updated forKey:key];
        }];}];
    }];
}
- (void)keychain {
    if(![self activeRoot]){[self message:LT(@"protected")];return;}
    NSMutableArray *items=[NSMutableArray array],*rows=[NSMutableArray array];
    for(id cls in @[(__bridge id)kSecClassGenericPassword,(__bridge id)kSecClassInternetPassword]) {
        NSDictionary *q=@{(__bridge id)kSecClass:cls,(__bridge id)kSecReturnAttributes:@YES,(__bridge id)kSecReturnPersistentRef:@YES,(__bridge id)kSecMatchLimit:(__bridge id)kSecMatchLimitAll,(__bridge id)kSecUseAuthenticationUI:(__bridge id)kSecUseAuthenticationUIFail};CFTypeRef result=NULL;
        OSStatus status=SecItemCopyMatching((__bridge CFDictionaryRef)q,&result);id found=CFBridgingRelease(result);
        if(status!=errSecSuccess || ![found isKindOfClass:NSArray.class])continue;
        for(NSDictionary *e in found){
            if(items.count>=100)break;
            NSString *group=e[(__bridge id)kSecAttrAccessGroup];NSString *bundle=NSBundle.mainBundle.bundleIdentifier;
            // Omitted access-group queries may include entitled shared groups. Never expose those.
            if(![group isKindOfClass:NSString.class] || !bundle.length || ![group hasSuffix:[@"." stringByAppendingString:bundle]])continue;
            NSString *prefix=[group substringToIndex:group.length-bundle.length-1];
            if(prefix.length!=10 || [prefix rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"].invertedSet].location!=NSNotFound)continue;
            NSMutableDictionary *item=[e mutableCopy];item[(__bridge id)kSecClass]=cls;[items addObject:item];
            [rows addObject:[NSString stringWithFormat:@"%@ ••••",e[(__bridge id)kSecAttrService] ?: e[(__bridge id)kSecAttrServer] ?: LT(@"keychain")]];
        }
    }
    [self list:LT(@"keychain") items:rows choose:^(NSUInteger n){NSDictionary *item=items[n];
        [self auth:^{
            LAContext *context=self.authorizedContext ?: [LAContext new];context.localizedReason=LT(@"authenticate");
            NSData *ref=item[(__bridge id)kSecValuePersistentRef];if(!ref)return;
            NSDictionary *q=@{(__bridge id)kSecValuePersistentRef:ref,(__bridge id)kSecReturnData:@YES,(__bridge id)kSecUseAuthenticationContext:context};CFTypeRef value=NULL;
            OSStatus status=SecItemCopyMatching((__bridge CFDictionaryRef)q,&value);NSData *data=CFBridgingRelease(value);
            if(status!=errSecSuccess || ![data isKindOfClass:NSData.class] || data.length>16384){[self message:LT(@"authFailed")];return;}
            // Dedicated short-lived screen, no clipboard/export/edit. Normal Security ACL enforced above.
            UIViewController *screen=[UIViewController new];screen.title=LT(@"keychain");screen.view.backgroundColor=UIColor.systemBackgroundColor;
            UILabel *label=[[UILabel alloc] initWithFrame:CGRectInset(screen.view.bounds,24,80)];label.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;label.numberOfLines=0;[self.secretLabels addObject:label];label.text=[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: LT(@"unsupported");[screen.view addSubview:label];
            [self.navigation pushViewController:screen animated:YES];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,30*NSEC_PER_SEC),dispatch_get_main_queue(),^{label.text=@"••••";});
        }];
    }];
}
- (void)networkMenu {
    NSMutableArray *rows=[NSMutableArray arrayWithObjects:[NSString stringWithFormat:@"%@ %@",self.capture?@"✓":@"○",LT(@"capture")],LT(@"reveal"),LT(@"clear"),nil];
    NSArray *snapshot=[self.network copy];
    for(NSDictionary *e in snapshot)[rows addObject:[NSString stringWithFormat:@"%@ %@",e[@"method"],e[@"url"]]];
    [self list:LT(@"network") items:rows choose:^(NSUInteger n){
        if(n==0){if(![self activeRoot]){[self message:LT(@"protected")];return;}self.capture=!self.capture;[self message:LT(@"networkScope")];return;}
        if(n==1){if(self.reveal){self.reveal=NO;self.revealUntil=nil;[self purgeRaw];}else [self auth:^{if(![self activeRoot]){[self message:LT(@"protected")];return;}self.capture=YES;self.reveal=YES;self.revealUntil=[NSDate dateWithTimeIntervalSinceNow:30];[self message:LT(@"revealScope")];}];return;}
        if(n==2){[self.network removeAllObjects];[self.navigation popViewControllerAnimated:YES];return;}
        NSDictionary *entry=snapshot[n-3];BOOL reveal=self.reveal && [self.revealUntil timeIntervalSinceNow]>0;
        NSDictionary *shown=reveal?(entry[@"raw"] ?: entry):entry[@"safe"];
        NSData *d=[NSJSONSerialization dataWithJSONObject:shown options:NSJSONWritingPrettyPrinted error:nil];
        if(reveal)[self secretMessage:[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] ?: @""];else [self message:[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] ?: @""];
    }];
}
- (void)recordRequest:(NSURLRequest *)r response:(NSURLResponse *)response data:(NSData *)data error:(NSError *)error {
    if(!self.capture || UIApplication.sharedApplication.applicationState!=UIApplicationStateActive || ![self activeRoot])return;
    if(r.URL.absoluteString.length>8192)return;
    NSURLComponents *c=[NSURLComponents componentsWithURL:r.URL resolvingAgainstBaseURL:NO];c.user=nil;c.password=nil;c.fragment=nil;
    NSMutableArray *parts=[NSMutableArray array];for(NSURLQueryItem *part in c.queryItems)[parts addObject:[NSURLQueryItem queryItemWithName:part.name value:@"[redacted]"]];c.queryItems=parts;
    NSMutableDictionary *headers=[NSMutableDictionary dictionary];NSUInteger headerBudget=0;for(NSString *k in r.allHTTPHeaderFields){if(headers.count>=40 || headerBudget+k.length>4096)break;headers[k]=@"[redacted]";headerBudget+=k.length;}
    NSDictionary *responseHeaders=[response isKindOfClass:NSHTTPURLResponse.class]?((NSHTTPURLResponse *)response).allHeaderFields:@{};
    NSMutableDictionary *safeResponse=[NSMutableDictionary dictionary];headerBudget=0;for(id k in responseHeaders){NSString *key=[k description];if(safeResponse.count>=40 || headerBudget+key.length>4096)break;safeResponse[key]=@"[redacted]";headerBudget+=key.length;}
    NSDictionary *safe=@{@"method":r.HTTPMethod ?: @"GET",@"url":[NSString stringWithFormat:@"%@://%@/[redacted]",c.scheme ?: @"",c.host ?: @""],@"status":@([response isKindOfClass:NSHTTPURLResponse.class]?((NSHTTPURLResponse *)response).statusCode:0),@"headers":headers,@"responseHeaders":safeResponse,@"body":@"[redacted]",@"error":@(error.code)};
    NSMutableDictionary *entry=[@{@"method":safe[@"method"],@"url":safe[@"url"],@"safe":safe} mutableCopy];
    // No raw secrets retained by default. Authenticated reveal captures future requests only.
    if(self.reveal && [self.revealUntil timeIntervalSinceNow]>0 && [self activeRoot]){
        NSMutableDictionary *raw=[safe mutableCopy];raw[@"url"]=[c.URL.absoluteString substringToIndex:MIN(c.URL.absoluteString.length,4096)];
        NSMutableDictionary *bounded=[NSMutableDictionary dictionary];NSUInteger bytes=0;
        for(NSString *k in r.allHTTPHeaderFields){NSString *v=r.allHTTPHeaderFields[k];if(bytes+k.length+v.length>8192)break;bounded[k]=v;bytes+=k.length+v.length;}
        raw[@"headers"]=bounded;
        NSMutableDictionary *boundedResponse=[NSMutableDictionary dictionary];bytes=0;
        for(id k in responseHeaders){NSString *key=[k description],*v=[responseHeaders[k] description];if(bytes+key.length+v.length>8192)break;boundedResponse[key]=v;bytes+=key.length+v.length;}raw[@"responseHeaders"]=boundedResponse;
        NSData *body=r.HTTPBody;if(body.length>8192)body=[body subdataWithRange:NSMakeRange(0,8192)];
        raw[@"requestBody"]=body?([[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding] ?: @"[binary]"):@"";
        NSData *responseData=data.length>8192?[data subdataWithRange:NSMakeRange(0,8192)]:data;
        raw[@"responseBody"]=responseData?([[NSString alloc] initWithData:responseData encoding:NSUTF8StringEncoding] ?: @"[binary]"):@"";entry[@"raw"]=raw;
        __weak NSMutableDictionary *weak=entry;dispatch_after(dispatch_time(DISPATCH_TIME_NOW,30*NSEC_PER_SEC),dispatch_get_main_queue(),^{[weak removeObjectForKey:@"raw"];});
    }
    if(self.network.count>=40)[self.network removeObjectAtIndex:0];[self.networkEntries addObject:entry];[self.network addObject:entry];
}
@end

// Chain the concrete NSURLSession class implementation once. No global URLProtocol, no TLS changes,
// no background/delegate/stream/body-stream interception or request mutation.
static NSURLSessionDataTask *(*LEDataTask)(id,SEL,NSURLRequest *,void (^)(NSData *,NSURLResponse *,NSError *));
static NSURLSessionDataTask *LETask(id self,SEL cmd,NSURLRequest *request,void (^completion)(NSData *,NSURLResponse *,NSError *)) {
    if(!completion || !atomic_load(&LEWantsCapture))return LEDataTask(self,cmd,request,completion);
    return LEDataTask(self,cmd,request,^(NSData *data,NSURLResponse *response,NSError *error){
        if(atomic_load(&LEWantsCapture)){
            BOOL raw=atomic_load(&LEWantsRaw);NSURLRequest *loggedRequest=request;NSURLResponse *loggedResponse=response;
            NSData *bounded=raw?(data.length>8192?[data subdataWithRange:NSMakeRange(0,8192)]:data):nil;
            if(!raw){
                // Do not carry secret payloads to the main queue in the default redacted mode.
                NSURLComponents *url=[NSURLComponents componentsWithURL:request.URL resolvingAgainstBaseURL:NO];url.user=nil;url.password=nil;url.query=nil;url.fragment=nil;url.path=@"/[redacted]";
                NSMutableURLRequest *sanitized=[NSMutableURLRequest requestWithURL:url.URL ?: [NSURL URLWithString:@"https://redacted.invalid/"]];sanitized.HTTPMethod=request.HTTPMethod;
                NSMutableDictionary *headers=[NSMutableDictionary dictionary];for(NSString *key in request.allHTTPHeaderFields){if(headers.count>=40)break;headers[key]=@"[redacted]";}sanitized.allHTTPHeaderFields=headers;loggedRequest=sanitized;
                if([response isKindOfClass:NSHTTPURLResponse.class]){NSHTTPURLResponse *http=(id)response;NSMutableDictionary *fields=[NSMutableDictionary dictionary];for(id key in http.allHeaderFields){if(fields.count>=40)break;fields[[key description]]=@"[redacted]";}loggedResponse=[[NSHTTPURLResponse alloc] initWithURL:sanitized.URL statusCode:http.statusCode HTTPVersion:@"HTTP/1.1" headerFields:fields];}
                else loggedResponse=nil;
            }
            // Avoid retaining NSError.userInfo, which may contain URLs, headers or request payloads.
            NSError *sanitizedError=error?[NSError errorWithDomain:@"MirsaLiveEdit.Network" code:error.code userInfo:nil]:nil;
            dispatch_async(dispatch_get_main_queue(),^{[LE recordRequest:loggedRequest response:loggedResponse data:bounded error:sanitizedError];});
        }
        completion(data,response,error);
    });
}
#ifndef LE_TESTING
__attribute__((constructor)) static void LEStart(void) {
    dispatch_async(dispatch_get_main_queue(),^{
        LE=[MirsaLiveEditController new];
        Class cls=object_getClass(NSURLSession.sharedSession);SEL sel=@selector(dataTaskWithRequest:completionHandler:);
        Method method=class_getInstanceMethod(cls,sel);
        if(method){IMP old=method_getImplementation(method);LEDataTask=(void *)old;if(old!=(IMP)LETask){class_addMethod(cls,sel,(IMP)LETask,method_getTypeEncoding(method));if(class_getMethodImplementation(cls,sel)!=(IMP)LETask)class_replaceMethod(cls,sel,(IMP)LETask,method_getTypeEncoding(method));}}
    });
}

#endif
#include "Strings.inc"
