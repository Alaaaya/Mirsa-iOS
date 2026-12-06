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
#import <time.h>

// All view operations and edit persistence stay on the main queue. No selectors from imports.
static NSString *LT(NSString *key);
static NSString * const LEName = @"MirsaLiveEdit";
static _Atomic(bool) LEWantsCapture=false;
static _Atomic(bool) LEWantsRaw=false;
static atomic_uint_fast64_t LECaptureGeneration=0, LERawGeneration=0, LERawDeadline=0;
static atomic_uint LEPending=0;
enum { LEMaxPending=12 };
static uint64_t LENow(void) { return clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW); }
static BOOL LEAcquirePending(void) {
    unsigned n=atomic_load(&LEPending);
    while(n<LEMaxPending)if(atomic_compare_exchange_weak(&LEPending,&n,n+1))return YES;
    return NO;
}
static NSString *LEBoundString(NSString *s,NSUInteger max) {
    if(!s)return @"";
    NSUInteger n=MIN(s.length,max);
    if(n<s.length && n && CFStringIsSurrogateHighCharacter([s characterAtIndex:n-1]))n--;
    // Materialize independent storage, rather than retaining a substring backing buffer.
    unichar chars[8192];n=MIN(n,sizeof(chars)/sizeof(chars[0]));
    if(n)[s getCharacters:chars range:NSMakeRange(0,n)];
    return n?[[NSString alloc] initWithCharacters:chars length:n]:@"";
}
static NSDictionary *LEHeaderSnapshot(NSDictionary *headers,BOOL raw) {
    NSMutableDictionary *result=[NSMutableDictionary dictionary];NSUInteger budget=raw?8192:4096;
    for(id key in headers){
        if(result.count>=40 || !budget)break;
        if(![key isKindOfClass:NSString.class] || [key length]>budget)continue;
        NSString *k=LEBoundString(key,MIN(budget,256));if(!k.length)continue;budget-=k.length;
        id value=raw?headers[key]:nil;
        NSString *v=raw && [value isKindOfClass:NSString.class]?LEBoundString(value,budget):@"[redacted]";
        result[k]=v;budget-=MIN(budget,v.length);
    }
    return [result copy];
}
static NSString *LEBodySnapshot(NSData *data) {
    if(!data.length)return @"";
    return [[NSString alloc] initWithBytes:data.bytes length:MIN(data.length,8192) encoding:NSUTF8StringEncoding] ?: @"[binary]";
}
static NSDictionary *LERequestSnapshot(NSURLRequest *r,BOOL raw) {
    NSURLComponents *c=nil;
    if(r.URL.absoluteString.length<=8192)c=[NSURLComponents componentsWithURL:r.URL resolvingAgainstBaseURL:NO];
    NSString *url=[NSString stringWithFormat:@"%@://%@/[redacted]",LEBoundString(c.scheme,16),LEBoundString(c.host,256)];
    if(raw && c){c.user=nil;c.password=nil;c.query=nil;c.fragment=nil;url=LEBoundString(c.string,4096);}
    NSMutableDictionary *fields=[@{@"method":LEBoundString(r.HTTPMethod ?: @"GET",32),@"url":url,@"headers":LEHeaderSnapshot(r.allHTTPHeaderFields,raw)} mutableCopy];
    if(raw)fields[@"requestBody"]=LEBodySnapshot(r.HTTPBody);
    return [fields copy];
}
static NSDictionary *LECompletionSnapshot(NSDictionary *request,NSURLResponse *response,NSData *data,NSError *error,BOOL raw) {
    NSHTTPURLResponse *http=[response isKindOfClass:NSHTTPURLResponse.class]?(id)response:nil;
    NSMutableDictionary *fields=[request mutableCopy];
    fields[@"status"]=@(http.statusCode);fields[@"error"]=@(error.code);
    fields[@"responseHeaders"]=LEHeaderSnapshot(http.allHeaderFields,raw);
    if(raw)fields[@"responseBody"]=LEBodySnapshot(data);else fields[@"body"]=@"[redacted]";
    return [fields copy];
}
static BOOL LESecret(NSString *key) {
    NSString *s = key.lowercaseString;
    for (NSString *word in @[@"pass",@"token",@"secret",@"auth",@"cookie",@"credential",@"session",@"apikey",@"api_key",@"pin",@"private"]) if ([s containsString:word]) return YES;
    return NO;
}
static BOOL LESafeView(UIView *v) {
    NSUInteger depth=0;
    for (UIView *p=v; p; p=p.superview) {
        if(++depth>40)return NO;
        if(([p isKindOfClass:UITextField.class] && [(UITextField *)p isSecureTextEntry]) || ([p isKindOfClass:UITextView.class] && [(UITextView *)p isSecureTextEntry]))return NO;
        NSString *contentType=nil;
        if([p isKindOfClass:UITextField.class])contentType=[(UITextField *)p textContentType];
        if([p isKindOfClass:UITextView.class])contentType=[(UITextView *)p textContentType];
        if(contentType && [@[UITextContentTypePassword,UITextContentTypeNewPassword,UITextContentTypeOneTimeCode,UITextContentTypeUsername,UITextContentTypeCreditCardNumber] containsObject:contentType])return NO;
        if ([p.accessibilityIdentifier hasPrefix:LEName] || LESecret(p.accessibilityIdentifier ?: @"") || p.accessibilityIdentifier.length>256) return NO;
        NSString *name=NSStringFromClass(p.class).lowercaseString;
        if ([name containsString:@"keyboard"] || [name containsString:@"secure"] || [name containsString:@"password"]) return NO;
    }
    return YES;
}
static BOOL LETextView(UIView *v) {
    return [v isKindOfClass:UILabel.class] || [v isKindOfClass:UIButton.class] ||
        [v isKindOfClass:UITextField.class] || [v isKindOfClass:UITextView.class];
}
static NSString *LEText(UIView *v) {
    if([v isKindOfClass:UILabel.class])return [(UILabel *)v text];
    if([v isKindOfClass:UITextField.class])return [(UITextField *)v text];
    if([v isKindOfClass:UITextView.class])return [(UITextView *)v text];
    if([v isKindOfClass:UIButton.class]){UIButton *b=(id)v;if(@available(iOS 15.0,*)){if(b.configuration)return b.configuration.title ?: b.configuration.attributedTitle.string;}return b.currentTitle;}
    return nil;
}
static void LESetText(UIView *v,NSString *text) {
    if([v isKindOfClass:UILabel.class])[(UILabel *)v setText:text];
    else if([v isKindOfClass:UITextField.class])[(UITextField *)v setText:text];
    else if([v isKindOfClass:UITextView.class])[(UITextView *)v setText:text];
    else if([v isKindOfClass:UIButton.class]){
        UIButton *b=(id)v;
        if(@available(iOS 15.0,*)){if(b.configuration){UIButtonConfiguration *c=[b.configuration copy];c.attributedTitle=nil;c.title=text;b.configuration=c;return;}}
        [b setAttributedTitle:nil forState:b.state];[b setTitle:text forState:b.state];
    }
}
static UIFont *LEFont(UIView *v) {
    if([v isKindOfClass:UILabel.class])return [(UILabel *)v font];
    if([v isKindOfClass:UITextField.class])return [(UITextField *)v font];
    if([v isKindOfClass:UITextView.class])return [(UITextView *)v font];
    if([v isKindOfClass:UIButton.class] && ![(UIButton *)v configuration])return [(UIButton *)v titleLabel].font;
    return nil;
}
static void LESetFont(UIView *v,UIFont *font) {
    if([v isKindOfClass:UILabel.class])[(UILabel *)v setFont:font];
    else if([v isKindOfClass:UITextField.class])[(UITextField *)v setFont:font];
    else if([v isKindOfClass:UITextView.class])[(UITextView *)v setFont:font];
    else if([v isKindOfClass:UIButton.class] && ![(UIButton *)v configuration])[(UIButton *)v titleLabel].font=font;
}
static BOOL LEPassthrough(UIView *v) {
    NSString *name=NSStringFromClass(v.class);
    return [name hasPrefix:@"_UI"] && [name.lowercaseString containsString:@"passthrough"];
}
static BOOL LEContent(UIView *v) {
    if(LEPassthrough(v) || [v isKindOfClass:UIWindow.class])return NO;
    if([v isKindOfClass:UILabel.class])return LEText(v).length>0;
    if([v isKindOfClass:UIButton.class]){
        UIButton *button=(id)v;
        return LEText(v).length>0 || button.currentImage!=nil || button.configuration.image!=nil ||
            (v.backgroundColor && CGColorGetAlpha(v.backgroundColor.CGColor)>0.01);
    }
    if(LETextView(v))return YES;
    if([v isKindOfClass:UIImageView.class])return [(UIImageView *)v image]!=nil;
    return (v.backgroundColor && CGColorGetAlpha(v.backgroundColor.CGColor)>0.01) || v.layer.contents!=nil;
}
// Front-to-back postorder keeps visible descendants ahead of their containers.
// Point conversion honors transforms and bounds origins, including scroll offsets.
static void LECollect(UIView *v,CGPoint point,NSUInteger depth,NSUInteger *remaining,CGFloat alpha,NSMutableArray *out,BOOL *blocked) {
    if(!v || !*remaining || depth>40 || v.hidden || (alpha*=v.alpha)<=0.01)return;
    --*remaining;BOOL inside=CGRectContainsPoint(v.bounds,point);
    if(!inside && v.clipsToBounds)return;
    if(!LESafeView(v)){if(inside)*blocked=YES;return;}
    // Native controls are semantic leaves; their implementation labels are not separate targets.
    BOOL control=[v isKindOfClass:UIButton.class] || [v isKindOfClass:UITextField.class] || [v isKindOfClass:UITextView.class];
    if(!control)for(UIView *child in v.subviews.reverseObjectEnumerator){
        LECollect(child,[child convertPoint:point fromView:v],depth+1,remaining,alpha,out,blocked);
        if(*blocked)return;
    }
    if(inside && LEContent(v))[out addObject:v];
}
static __attribute__((unused)) UIView *LEVisibleViewAtPoint(UIView *v,CGPoint point,NSUInteger depth,NSUInteger *remaining,BOOL *blocked) {
    NSMutableArray *out=[NSMutableArray array];LECollect(v,point,depth,remaining,1,out,blocked);
    return out.firstObject;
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
    if (![p isKindOfClass:NSArray.class] || p.count==0 || p.count>40 || ![props isKindOfClass:NSDictionary.class] || props.count>10) return NO;
    if (![e[@"version"] isKindOfClass:NSString.class] || [e[@"version"] length]>128 || ![e[@"enabled"] isKindOfClass:NSNumber.class]) return NO;
    for (id part in p) {
        if (![part isKindOfClass:NSDictionary.class]) return NO;
        if (![part[@"class"] isKindOfClass:NSString.class] || [part[@"class"] length]>200 || ![part[@"id"] isKindOfClass:NSString.class] || [part[@"id"] length]>256 || LESecret(part[@"id"])) return NO;
        if (![part[@"index"] isKindOfClass:NSNumber.class] || [part[@"index"] integerValue]<0 || [part[@"index"] integerValue]>10000) return NO;
    }
    for (NSString *k in props) {
        id value=props[k];
        if (([k isEqual:@"text"] || [k isEqual:@"placeholder"])) { if (![value isKindOfClass:NSString.class] || [value length]>2000) return NO; }
        else if ([k isEqual:@"frame"]) {
            if(![value isKindOfClass:NSArray.class] || [value count]!=4)return NO;
            for(id n in value)if(![n isKindOfClass:NSNumber.class] || !isfinite([n doubleValue]) || fabs([n doubleValue])>100000)return NO;
            if([value[2] doubleValue]<0 || [value[3] doubleValue]<0)return NO;
        } else if ([k isEqual:@"buttonState"]) {
            if(![value isKindOfClass:NSNumber.class] || [value unsignedIntegerValue]>15)return NO;
        } else if ([k isEqual:@"color"]) {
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

@interface MirsaLiveEditList : UITableViewController <UISearchResultsUpdating>
@property(nonatomic,copy) NSArray<NSString *> *items;
@property(nonatomic,copy) void (^choose)(NSUInteger);
@property(nonatomic,strong) NSArray<NSNumber *> *filtered;
@end
@implementation MirsaLiveEditList
- (void)viewDidLoad {
    [super viewDidLoad];self.tableView.backgroundColor=[UIColor colorWithRed:.07 green:.05 blue:.11 alpha:1];self.overrideUserInterfaceStyle=UIUserInterfaceStyleDark;
    UISearchController *search=[[UISearchController alloc] initWithSearchResultsController:nil];search.searchResultsUpdater=self;search.obscuresBackgroundDuringPresentation=NO;
    self.navigationItem.searchController=search;self.definesPresentationContext=YES;[self updateSearchResultsForSearchController:search];
}
- (void)updateSearchResultsForSearchController:(UISearchController *)search {
    NSMutableArray *indexes=[NSMutableArray array];NSString *query=search.searchBar.text ?: @"";
    [self.items enumerateObjectsUsingBlock:^(NSString *row,NSUInteger i,BOOL *stop){(void)stop;if(!query.length || [row rangeOfString:query options:NSCaseInsensitiveSearch|NSDiacriticInsensitiveSearch].location!=NSNotFound)[indexes addObject:@(i)];}];
    self.filtered=indexes;[self.tableView reloadData];
}
- (NSInteger)tableView:(UITableView *)t numberOfRowsInSection:(NSInteger)s { (void)t;(void)s;return self.filtered.count; }
- (UITableViewCell *)tableView:(UITableView *)t cellForRowAtIndexPath:(NSIndexPath *)p {
    UITableViewCell *c=[t dequeueReusableCellWithIdentifier:@"row"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"row"];
    c.textLabel.text=self.items[[self.filtered[p.row] unsignedIntegerValue]];c.backgroundColor=[UIColor colorWithRed:.11 green:.08 blue:.17 alpha:1]; c.textLabel.numberOfLines=3; c.textLabel.font=[UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline]; return c;
}
- (void)tableView:(UITableView *)t didSelectRowAtIndexPath:(NSIndexPath *)p { [t deselectRowAtIndexPath:p animated:YES]; if(self.choose && p.row<(NSInteger)self.filtered.count) self.choose([self.filtered[p.row] unsignedIntegerValue]); }
@end

@interface MirsaLiveEditController : NSObject <UIGestureRecognizerDelegate, UIDocumentPickerDelegate>
@property(nonatomic,strong) NSMutableArray<NSMutableDictionary *> *edits;
@property(nonatomic,strong) NSDictionary<NSString *,NSArray *> *editIndex;
@property(nonatomic,strong) NSMapTable<UIView *,NSDictionary *> *originals;
@property(nonatomic,strong) NSHashTable<UIWindow *> *windows;
@property(nonatomic,weak) UIWindow *window;
@property(nonatomic,weak) UIView *selected;
@property(nonatomic,strong) NSPointerArray *pointViews;
@property(nonatomic,strong) NSHashTable *observed;
@property(nonatomic,strong) UILabel *info;
@property(nonatomic) BOOL selecting;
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
- (void)recordSnapshot:(NSDictionary *)safe raw:(NSDictionary *)raw;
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
- (void)setCapture:(BOOL)value {
    if(_capture==value)return;
    if(!value){atomic_store(&LEWantsCapture,false);self.reveal=NO;self.revealUntil=nil;[self purgeRaw];}
    _capture=value;atomic_fetch_add(&LECaptureGeneration,1);atomic_store(&LEWantsCapture,value);
}
- (void)setReveal:(BOOL)value {
    if(_reveal==value)return;
    atomic_store(&LEWantsRaw,false);atomic_fetch_add(&LERawGeneration,1);_reveal=value;
    atomic_store(&LERawDeadline,value?LENow()+30*NSEC_PER_SEC:0);atomic_store(&LEWantsRaw,value);
}
- (instancetype)init {
    if ((self=[super init])) {
        _observed=[NSHashTable hashTableWithOptions:NSPointerFunctionsWeakMemory|NSPointerFunctionsObjectPointerPersonality];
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
    [self list:title items:items replace:NO choose:choose];
}
- (void)list:(NSString *)title items:(NSArray *)items replace:(BOOL)replace choose:(void (^)(NSUInteger))choose {
    MirsaLiveEditList *l=[[MirsaLiveEditList alloc] initWithStyle:UITableViewStyleInsetGrouped]; l.title=title;l.items=items;l.choose=choose;
    l.view.accessibilityIdentifier=[LEName stringByAppendingString:@".list"];
    if(self.navigation.presentingViewController && replace){
        l.navigationItem.leftBarButtonItem=[[UIBarButtonItem alloc] initWithTitle:LT(@"done") style:UIBarButtonItemStyleDone target:self action:@selector(dismiss)];
        [self.navigation setViewControllers:@[l] animated:NO];
    }else if(self.navigation.presentingViewController)[self.navigation pushViewController:l animated:YES];
    else {
        self.navigation=[[UINavigationController alloc] initWithRootViewController:l];self.navigation.view.accessibilityIdentifier=[LEName stringByAppendingString:@".navigation"];self.navigation.navigationBar.tintColor=UIColor.systemPurpleColor;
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
            [self walk:w budget:[NSMutableArray arrayWithObject:@0]];
        }
    }
    if (self.reveal && [self.revealUntil timeIntervalSinceNow]<=0) {self.reveal=NO;self.revealUntil=nil;[self purgeRaw];}
    if (self.selected && self.highlight.superview) {self.highlight.frame=[self.selected convertRect:self.selected.bounds toView:self.window];[self updateInfo];}
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldReceiveTouch:(UITouch *)t {
    if (g==self.selectionTap) return self.selecting && !self.navigation.presentingViewController && ![t.view isDescendantOfView:self.bar];
    return ![t.view isDescendantOfView:self.bar] && !self.navigation.presentingViewController;
}
- (void)walk:(UIView *)v budget:(NSMutableArray *)budget {
    NSUInteger n=[budget[0] unsignedIntegerValue]; if(n>=5000) return;budget[0]=@(n+1);
    if ([v.accessibilityIdentifier hasPrefix:LEName]) return;
    if(LESafeView(v) && self.observed.count<5000)[self.observed addObject:v];
    NSArray *candidates=self.editIndex[NSStringFromClass(v.class)];
    if(candidates.count && LESafeView(v)){NSArray *path=LEPath(v);for(NSDictionary *e in candidates)if([e[@"path"] isEqual:path])[self apply:e[@"props"] to:v];}
    for(UIView *s in v.subviews) [self walk:s budget:budget];
}
- (void)remember:(UIView *)v {
    if([self.originals objectForKey:v])return;
    NSMutableDictionary *o=[@{@"hidden":@(v.hidden),@"alpha":@(v.alpha),@"radius":@(v.layer.cornerRadius),@"frame":[NSValue valueWithCGRect:v.frame],@"background":v.backgroundColor ?: UIColor.clearColor} mutableCopy];
    if([v isKindOfClass:UILabel.class]) {UILabel *l=(id)v; o[@"text"]=l.text ?: @"";o[@"font"]=l.font;o[@"textColor"]=l.textColor;}
    if(LETextView(v))o[@"text"]=LEText(v) ?: @"";
    if(LEFont(v))o[@"font"]=LEFont(v);
    if([v isKindOfClass:UILabel.class] && [(UILabel *)v attributedText])o[@"attributed"]=[(UILabel *)v attributedText];
    if([v isKindOfClass:UITextField.class] && [(UITextField *)v attributedText])o[@"attributed"]=[(UITextField *)v attributedText];
    if([v isKindOfClass:UITextView.class] && [(UITextView *)v attributedText])o[@"attributed"]=[(UITextView *)v attributedText];
    if([v isKindOfClass:UITextField.class]){o[@"placeholder"]=[(UITextField *)v placeholder] ?: @"";if([(UITextField *)v attributedPlaceholder])o[@"attributedPlaceholder"]=[(UITextField *)v attributedPlaceholder];}
    if([v isKindOfClass:UIButton.class]){
        UIButton *b=(id)v;NSMutableArray *titles=[NSMutableArray array],*attrs=[NSMutableArray array];
        for(NSUInteger state=0;state<16;state++){[titles addObject:[b titleForState:state] ?: NSNull.null];[attrs addObject:[b attributedTitleForState:state] ?: NSNull.null];}
        o[@"buttonTitles"]=titles;o[@"buttonAttributes"]=attrs;
        if(@available(iOS 15.0,*)){if(b.configuration)o[@"configuration"]=[b.configuration copy];}
    }
    [self.originals setObject:o forKey:v];
}
- (void)apply:(NSDictionary *)p to:(UIView *)v {
    if(!LESafeView(v))return;[self remember:v];
    if(p[@"hidden"])v.hidden=[p[@"hidden"] boolValue];
    if(p[@"alpha"])v.alpha=[p[@"alpha"] doubleValue];
    if(p[@"radius"])v.layer.cornerRadius=[p[@"radius"] doubleValue];
    if(p[@"color"]) {NSArray *c=p[@"color"];v.backgroundColor=[UIColor colorWithRed:[c[0] doubleValue] green:[c[1] doubleValue] blue:[c[2] doubleValue] alpha:[c[3] doubleValue]];}
    if(p[@"frame"] && CGAffineTransformIsIdentity(v.transform)){NSArray *f=p[@"frame"];v.frame=CGRectMake([f[0] doubleValue],[f[1] doubleValue],[f[2] doubleValue],[f[3] doubleValue]);}
    if(p[@"text"] && LETextView(v)){
        if([v isKindOfClass:UIButton.class] && p[@"buttonState"] && [(UIButton *)v state]!=[p[@"buttonState"] unsignedIntegerValue]){
            UIButton *button=(id)v;if(button.configuration){UIButtonConfiguration *config=[self.originals objectForKey:v][@"configuration"];if(config)button.configuration=[config copy];}
        }else LESetText(v,p[@"text"]);
    }
    if(p[@"placeholder"] && [v isKindOfClass:UITextField.class])[(UITextField *)v setPlaceholder:p[@"placeholder"]];
    if(p[@"size"] && LEFont(v))LESetFont(v,[LEFont(v) fontWithSize:[p[@"size"] doubleValue]]);
}
- (void)restore:(UIView *)v {
    NSDictionary *o=[self.originals objectForKey:v];if(!o)return;
    v.hidden=[o[@"hidden"] boolValue];v.alpha=[o[@"alpha"] doubleValue];v.layer.cornerRadius=[o[@"radius"] doubleValue];v.backgroundColor=o[@"background"];if(CGAffineTransformIsIdentity(v.transform))v.frame=[o[@"frame"] CGRectValue];
    if([v isKindOfClass:UILabel.class]){UILabel *l=(id)v;l.text=o[@"text"];l.font=o[@"font"];l.textColor=o[@"textColor"];}
    if(LETextView(v) && ![v isKindOfClass:UIButton.class])LESetText(v,o[@"text"]);
    if([v isKindOfClass:UITextField.class]){[(UITextField *)v setPlaceholder:o[@"placeholder"]];if(o[@"attributedPlaceholder"])[(UITextField *)v setAttributedPlaceholder:o[@"attributedPlaceholder"]];}
    if([v isKindOfClass:UIButton.class]){
        UIButton *b=(id)v;
        for(NSUInteger state=0;state<16;state++){
            id title=o[@"buttonTitles"][state],attr=o[@"buttonAttributes"][state];
            [b setTitle:title==NSNull.null?nil:title forState:state];[b setAttributedTitle:attr==NSNull.null?nil:attr forState:state];
        }
        if(@available(iOS 15.0,*)){b.configuration=o[@"configuration"];}
    }
    if(o[@"font"])LESetFont(v,o[@"font"]);
    if(o[@"attributed"]){
        if([v isKindOfClass:UILabel.class])[(UILabel *)v setAttributedText:o[@"attributed"]];
        if([v isKindOfClass:UITextField.class])[(UITextField *)v setAttributedText:o[@"attributed"]];
        if([v isKindOfClass:UITextView.class])[(UITextView *)v setAttributedText:o[@"attributed"]];
    }
    [self.originals removeObjectForKey:v];
}
- (void)resetApplied { for(UIView *v in self.originals.keyEnumerator.allObjects) [self restore:v]; }
- (void)change:(NSString *)key value:(id)value {
    UIView *v=self.selected;if(!v || !LESafeView(v))return;
    NSArray *path=LEPath(v);NSMutableDictionary *found=nil;
    for(NSMutableDictionary *e in self.edits)if([e[@"path"] isEqual:path] && [e[@"version"] isEqual:LEVersion()]){found=e;break;}
    if(!found){if(self.edits.count>=300){[self message:LT(@"limit")];return;}found=[@{@"path":path,@"version":LEVersion(),@"enabled":@YES,@"props":@{}} mutableCopy];[self.edits addObject:found];}
    NSMutableDictionary *p=[found[@"props"] mutableCopy];p[key]=value;if([key isEqual:@"text"] && [v isKindOfClass:UIButton.class])p[@"buttonState"]=@([(UIButton *)v state]);found[@"props"]=p;found[@"enabled"]=@YES;
    if(LEValidEdit(found)){[self apply:p to:v];[self save];}
}
- (void)open:(UITapGestureRecognizer *)g {
    if(self.bar){[self close];return;}self.window=(UIWindow *)g.view;
    UIView *bar=[[UIView alloc] initWithFrame:CGRectZero];bar.accessibilityIdentifier=[LEName stringByAppendingString:@".bar"];
    bar.backgroundColor=[UIColor colorWithRed:0.10 green:0.08 blue:0.15 alpha:0.98];bar.layer.cornerRadius=18;
    bar.layer.borderWidth=1;bar.layer.borderColor=[UIColor colorWithWhite:1 alpha:.16].CGColor;bar.translatesAutoresizingMaskIntoConstraints=NO;
    UIStackView *stack=[[UIStackView alloc] init];stack.axis=UILayoutConstraintAxisHorizontal;stack.distribution=UIStackViewDistributionFillEqually;stack.translatesAutoresizingMaskIntoConstraints=NO;
    for(NSString *key in @[@"selectView",@"underFinger",@"menu",@"move",@"done"]) {
        UIButton *b=[UIButton buttonWithType:UIButtonTypeSystem];[b setTitle:LT(key) forState:UIControlStateNormal];[b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];b.titleLabel.font=[UIFont systemFontOfSize:10 weight:UIFontWeightSemibold];b.accessibilityIdentifier=key;
        [b addTarget:self action:@selector(toolbar:) forControlEvents:UIControlEventTouchUpInside];[stack addArrangedSubview:b];
    }
    self.selecting=YES;
    UILabel *info=[UILabel new];info.text=LT(@"tap");info.textColor=UIColor.whiteColor;info.font=[UIFont monospacedSystemFontOfSize:10 weight:UIFontWeightRegular];info.numberOfLines=2;info.translatesAutoresizingMaskIntoConstraints=NO;[bar addSubview:info];self.info=info;
    UIPanGestureRecognizer *pan=[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(moveBar:)];[bar addGestureRecognizer:pan];
    [bar addSubview:stack];[self.window addSubview:bar];self.bar=bar;
    [NSLayoutConstraint activateConstraints:@[[bar.leadingAnchor constraintEqualToAnchor:self.window.safeAreaLayoutGuide.leadingAnchor constant:12],[bar.trailingAnchor constraintEqualToAnchor:self.window.safeAreaLayoutGuide.trailingAnchor constant:-12],[bar.bottomAnchor constraintEqualToAnchor:self.window.safeAreaLayoutGuide.bottomAnchor constant:-12],[bar.heightAnchor constraintEqualToConstant:88],[stack.leadingAnchor constraintEqualToAnchor:bar.leadingAnchor constant:8],[stack.trailingAnchor constraintEqualToAnchor:bar.trailingAnchor constant:-8],[stack.topAnchor constraintEqualToAnchor:bar.topAnchor constant:34],[info.topAnchor constraintEqualToAnchor:bar.topAnchor constant:7],[info.leadingAnchor constraintEqualToAnchor:bar.leadingAnchor constant:12],[info.trailingAnchor constraintEqualToAnchor:bar.trailingAnchor constant:-12],[stack.bottomAnchor constraintEqualToAnchor:bar.bottomAnchor]]];
    self.selectionTap=[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(select:)];self.selectionTap.delegate=self;self.selectionTap.cancelsTouchesInView=YES;[self.window addGestureRecognizer:self.selectionTap];
}
- (void)close { [self.bar removeFromSuperview];self.bar=nil;[self.highlight removeFromSuperview];self.highlight=nil;[self.window removeGestureRecognizer:self.selectionTap];self.selectionTap=nil;self.selected=nil;[self dismiss]; }
- (void)updateInfo {
    UIView *v=self.selected;if(!v){self.info.text=LT(@"tap");return;}
    self.info.text=[NSString stringWithFormat:@"%@\n%@",NSStringFromClass(v.class),NSStringFromCGRect(v.frame)];
}
- (void)moveBar:(UIPanGestureRecognizer *)pan {
    CGPoint delta=[pan translationInView:self.window];CGAffineTransform t=self.bar.transform;
    CGFloat minY=CGRectGetMinY(self.window.safeAreaLayoutGuide.layoutFrame),maxY=CGRectGetMaxY(self.window.safeAreaLayoutGuide.layoutFrame);
    CGRect f=self.bar.frame;CGFloat dy=MAX(minY-CGRectGetMinY(f),MIN(delta.y,maxY-CGRectGetMaxY(f)));
    self.bar.transform=CGAffineTransformTranslate(t,0,dy);[pan setTranslation:CGPointZero inView:self.window];
}
- (void)toolbar:(UIButton *)b {
    NSString *k=b.accessibilityIdentifier;
    if([k isEqual:@"done"])[self close];
    else if([k isEqual:@"selectView"]){self.selecting=!self.selecting;b.alpha=self.selecting?1:.45;}
    else if([k isEqual:@"underFinger"])[self pointChooser];
    else if([k isEqual:@"move"])[self message:LT(@"dragBar")];
    else [self inspectorMenu];
}
- (void)inspectorMenu {
    [self list:LT(@"menu") items:@[LT(@"explorer"),LT(@"hierarchy"),LT(@"edits"),LT(@"advanced"),LT(@"objects")] choose:^(NSUInteger n){
        if(n==0){if(self.selected)[self properties];else [self message:LT(@"tap")];}
        if(n==1)[self hierarchy:self.window];if(n==2)[self management];if(n==3)[self advanced];if(n==4)[self observedObjects];
    }];
}
- (void)select:(UITapGestureRecognizer *)g {
    self.highlight.hidden=YES;self.bar.hidden=YES;
    NSUInteger remaining=5000;BOOL blocked=NO;NSMutableArray *views=[NSMutableArray array];
    LECollect(self.window,[g locationInView:self.window],0,&remaining,1,views,&blocked);
    self.pointViews=[NSPointerArray weakObjectsPointerArray];
    for(UIView *v in views)[self.pointViews addPointer:(__bridge void *)v];
    self.bar.hidden=NO;self.highlight.hidden=NO;
    UIView *v=views.firstObject;
    if(!v){[self message:LT(@"unsupported")];return;}
    [self chooseView:v];
}
- (void)chooseView:(UIView *)v {
    if(!v || v==self.window || !LESafeView(v) || v.window!=self.window)return;
    self.selected=v;[self updateInfo];if(self.observed.count<5000)[self.observed addObject:v];[self.highlight removeFromSuperview];
    self.highlight=[[UIView alloc] initWithFrame:[v convertRect:v.bounds toView:self.window]];
    self.highlight.userInteractionEnabled=NO;self.highlight.accessibilityIdentifier=[LEName stringByAppendingString:@".highlight"];self.highlight.layer.borderWidth=2;self.highlight.layer.borderColor=UIColor.systemPurpleColor.CGColor;
    if(self.bar.superview)[self.window insertSubview:self.highlight belowSubview:self.bar];[self properties];
}
- (void)pointChooser {
    NSPointerArray *snapshot=self.pointViews;NSMutableArray *rows=[NSMutableArray array];
    for(NSUInteger i=0;i<snapshot.count;i++){UIView *v=(__bridge UIView *)[snapshot pointerAtIndex:i];[rows addObject:v?NSStringFromClass(v.class):LT(@"missing")];}
    [self list:LT(@"underFinger") items:rows choose:^(NSUInteger n){if(n<snapshot.count)[self chooseView:(__bridge UIView *)[snapshot pointerAtIndex:n]];}];
}
- (void)properties {
    UIView *v=self.selected;if(!v || !LESafeView(v))return;
    NSMutableArray *keys=[NSMutableArray arrayWithObject:@"underFinger"];
    if(v.superview && v.superview!=self.window && LESafeView(v.superview))[keys addObject:@"parent"];
    if(v.subviews.count)[keys addObject:@"children"];
    [keys addObjectsFromArray:@[@"metadata",@"hide"]];
    if(LETextView(v))[keys addObject:@"text"];
    if([v isKindOfClass:UITextField.class])[keys addObject:@"placeholder"];
    [keys addObject:@"color"];if(CGAffineTransformIsIdentity(v.transform))[keys addObject:@"frame"];if(LEFont(v))[keys addObject:@"size"];
    [keys addObjectsFromArray:@[@"alpha",@"radius",@"reset"]];
    NSMutableArray *rows=[NSMutableArray array];for(NSString *key in keys)[rows addObject:LT(key)];
    __weak UIView *target=v;
    [self list:NSStringFromClass(v.class) items:rows choose:^(NSUInteger n){
        UIView *view=target;if(!view || self.selected!=view || n>=keys.count || !LESafeView(view))return;
        NSString *key=keys[n];
        if([key isEqual:@"underFinger"]){[self pointChooser];return;}
        if([key isEqual:@"parent"]){[self chooseView:view.superview];return;}
        if([key isEqual:@"metadata"]){[self metadata:view];return;}
        if([key isEqual:@"children"]){[self hierarchy:view];return;}
        if([key isEqual:@"hide"]){[self change:@"hidden" value:@(!view.hidden)];return;}
        if([key isEqual:@"reset"]){NSArray *path=LEPath(view);[self.edits filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSDictionary *e,NSDictionary *bindings){(void)bindings;return !([e[@"path"] isEqual:path] && [e[@"version"] isEqual:LEVersion()]);}]];[self restore:view];[self save];return;}
        NSString *value=[key isEqual:@"text"]?LEText(view):[key isEqual:@"placeholder"]?[(UITextField *)view placeholder]:[key isEqual:@"alpha"]?[@(view.alpha) stringValue]:[key isEqual:@"radius"]?[@(view.layer.cornerRadius) stringValue]:[key isEqual:@"size"]?[@(LEFont(view).pointSize) stringValue]:@"";
        if([key isEqual:@"frame"])value=[NSString stringWithFormat:@"%g,%g,%g,%g",view.frame.origin.x,view.frame.origin.y,view.frame.size.width,view.frame.size.height];
        if([key isEqual:@"color"]){CGFloat r=0,g=0,b=0,a=0;if([view.backgroundColor getRed:&r green:&g blue:&b alpha:&a])value=[NSString stringWithFormat:@"%02X%02X%02X",(unsigned)(r*255),(unsigned)(g*255),(unsigned)(b*255)];}
        [self ask:LT(key) value:value ?: @"" completion:^(NSString *text){
            if(self.selected!=target || !target || !LESafeView(target))return;
            if([key isEqual:@"text"] || [key isEqual:@"placeholder"]){if(text.length<=2000)[self change:key value:text];}
            else if([key isEqual:@"frame"]){
                NSArray *parts=[text componentsSeparatedByString:@","];NSMutableArray *f=[NSMutableArray array];BOOL valid=parts.count==4;
                for(NSString *part in parts){NSScanner *scan=[NSScanner scannerWithString:part];double x=0;if(![scan scanDouble:&x] || !scan.isAtEnd || !isfinite(x) || fabs(x)>100000){valid=NO;break;}[f addObject:@(x)];}
                if(valid && [f[2] doubleValue]>=0 && [f[3] doubleValue]>=0)[self change:key value:f];else [self message:LT(@"invalid")];
            }
            else if([key isEqual:@"color"]){unsigned int hex=0;NSScanner *scan=[NSScanner scannerWithString:text];if(text.length==6 && [scan scanHexInt:&hex] && scan.isAtEnd)[self change:key value:@[@(((hex>>16)&255)/255.0),@(((hex>>8)&255)/255.0),@((hex&255)/255.0),@1]];else [self message:LT(@"invalid")];}
            else {NSScanner *scan=[NSScanner scannerWithString:text];double x=0;BOOL size=[key isEqual:@"size"],alpha=[key isEqual:@"alpha"];if([scan scanDouble:&x] && scan.isAtEnd && isfinite(x) && x>=(size?6:0) && x<=(size?120:alpha?1:100))[self change:key value:@(x)];else [self message:LT(@"invalid")];}
        }];
    }];
}
- (BOOL)matches:(NSDictionary *)e {
    if(![e[@"version"] isEqual:LEVersion()])return NO;
    NSMutableArray *queue=[NSMutableArray arrayWithObject:self.window];NSUInteger count=0;
    while(queue.count && count++<5000){UIView *v=queue.lastObject;[queue removeLastObject];if([LEPath(v) isEqual:e[@"path"]])return YES;[queue addObjectsFromArray:v.subviews];}return NO;
}
// Snapshot rows address edit objects by identity, never a mutable model index. Even
// callbacks retained by a removed table cannot act on a replacement/imported edit.
- (NSMutableDictionary *)managedEdit:(NSArray *)snapshot row:(NSUInteger)row {
    if(row<2 || row-2>=snapshot.count)return nil;
    NSMutableDictionary *edit=snapshot[row-2];
    return [self.edits indexOfObjectIdenticalTo:edit]==NSNotFound?nil:edit;
}
- (void)management {
    NSArray *snapshot=[self.edits copy];
    NSMutableArray *rows=[NSMutableArray arrayWithObjects:LT(@"export"),LT(@"import"),nil];
    for(NSDictionary *e in snapshot)[rows addObject:[NSString stringWithFormat:@"%@ %@ %@",[e[@"enabled"] boolValue]?@"✓":@"○",[e[@"path"] lastObject][@"class"],[self matches:e]?@"":LT(@"missing")]];
    [self list:LT(@"edits") items:rows replace:YES choose:^(NSUInteger i){
        if(i==0){[self exportEdits];return;}if(i==1){UIDocumentPickerViewController *p=[[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeJSON] asCopy:YES];p.delegate=self;[[self presenter] presentViewController:p animated:YES completion:nil];return;}
        NSMutableDictionary *e=[self managedEdit:snapshot row:i];if(!e){[self management];return;}
        [self list:LT(@"edits") items:@[LT(@"toggle"),LT(@"delete")] choose:^(NSUInteger n){
            if(n>1)return;
            if(n==0){if([self.edits indexOfObjectIdenticalTo:e]==NSNotFound){[self management];return;}[self resetApplied];e[@"enabled"]=@(![e[@"enabled"] boolValue]);[self save];[self refresh];[self management];}
            else [self confirm:LT(@"delete") completion:^{if([self.edits indexOfObjectIdenticalTo:e]!=NSNotFound){[self resetApplied];[self.edits removeObjectIdenticalTo:e];[self save];[self refresh];}[self management];}];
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
    if([self importDocument:doc]){[self management];[self message:LT(@"imported")];}else [self message:LT(@"invalid")];
}
- (BOOL)importDocument:(id)doc {
    BOOL valid=[doc isKindOfClass:NSDictionary.class] && [doc[@"schema"] isEqual:@1] && [doc[@"bundle"] isEqual:NSBundle.mainBundle.bundleIdentifier] && [doc[@"edits"] isKindOfClass:NSArray.class] && [doc[@"edits"] count]<=300;
    if(valid)for(id e in doc[@"edits"])if(!LEValidEdit(e)){valid=NO;break;}
    if(!valid)return NO;
    // Imported sets never activate until the user explicitly enables each edit.
    [self resetApplied];[self.edits removeAllObjects];for(NSDictionary *e in doc[@"edits"]){NSMutableDictionary *m=[e mutableCopy];m[@"enabled"]=@NO;[self.edits addObject:m];}[self save];return YES;
}
- (void)advanced {
    [self list:LT(@"advanced") items:@[LT(@"hierarchy"),LT(@"network"),LT(@"files"),LT(@"defaults"),LT(@"keychain"),LT(@"coverage")] choose:^(NSUInteger n){
        if(n==0)[self hierarchy:self.window];if(n==1)[self networkMenu];if(n==2){NSURL *root=[self activeRoot];if(root)[self files:root];else [self message:LT(@"protected")];}if(n==3)[self defaults];if(n==4)[self keychain];if(n==5)[self message:LT(@"limitations")];
    }];
}
// Enumeration reads runtime metadata only, never ivar storage, getters or method bodies.
- (NSArray *)metadataRows:(UIView *)view {
    NSMutableArray *rows=[NSMutableArray arrayWithObjects:NSStringFromClass(view.class),NSStringFromCGRect(view.frame),nil];
    NSUInteger depth=0;
    for(Class cls=view.class;cls && depth++<40 && rows.count<1500;cls=class_getSuperclass(cls)){
        [rows addObject:[NSString stringWithFormat:@"◆ %@",NSStringFromClass(cls)]];
        unsigned count=0;objc_property_t *props=class_copyPropertyList(cls,&count);
        for(unsigned i=0;i<count && rows.count<1500;i++)[rows addObject:[NSString stringWithFormat:@"P %s  %s",property_getName(props[i]),property_getAttributes(props[i]) ?: ""]];
        free(props);Ivar *ivars=class_copyIvarList(cls,&count);
        for(unsigned i=0;i<count && rows.count<1500;i++)[rows addObject:[NSString stringWithFormat:@"I %s  %s",ivar_getName(ivars[i]),ivar_getTypeEncoding(ivars[i]) ?: ""]];
        free(ivars);Method *methods=class_copyMethodList(cls,&count);
        for(unsigned i=0;i<count && rows.count<1500;i++)[rows addObject:[NSString stringWithFormat:@"M %s  %s",sel_getName(method_getName(methods[i])),method_getTypeEncoding(methods[i]) ?: ""]];
        free(methods);
    }
    return rows;
}
- (void)metadata:(UIView *)view {
    if(!view || !LESafeView(view))return;
    [self list:LT(@"metadata") items:[self metadataRows:view] choose:^(NSUInteger n){(void)n;}];
}
- (void)tree:(UIView *)v depth:(NSUInteger)depth views:(NSPointerArray *)views rows:(NSMutableArray *)rows {
    if(!v || rows.count>=3000 || depth>40 || !LESafeView(v))return;
    [views addPointer:(__bridge void *)v];
    NSString *indent=[@"" stringByPaddingToLength:depth*2 withString:@" " startingAtIndex:0];
    [rows addObject:[NSString stringWithFormat:@"%@%@ %@%@",indent,NSStringFromClass(v.class),NSStringFromCGRect(v.frame),v.hidden?@" ○":@""]];
    if(self.observed.count<5000)[self.observed addObject:v];
    for(UIView *child in v.subviews)[self tree:child depth:depth+1 views:views rows:rows];
}
- (void)hierarchy:(UIView *)v {
    NSPointerArray *views=[NSPointerArray weakObjectsPointerArray];NSMutableArray *rows=[NSMutableArray array];
    [self tree:v depth:0 views:views rows:rows];
    [self list:LT(@"hierarchy") items:rows choose:^(NSUInteger n){if(n<views.count){UIView *target=(__bridge UIView *)[views pointerAtIndex:n];if(target!=self.window)[self chooseView:target];}}];
}
- (void)observedObjects {
    // Weak registry covers observed UIKit hierarchy objects, not the process allocation heap.
    NSPointerArray *views=[NSPointerArray weakObjectsPointerArray];NSMutableArray *rows=[NSMutableArray arrayWithObject:LT(@"objectsCoverage")];
    for(UIView *v in self.observed)if(LESafeView(v) && rows.count<=5000){[views addPointer:(__bridge void *)v];[rows addObject:[NSString stringWithFormat:@"%@ %@",NSStringFromClass(v.class),NSStringFromCGRect(v.frame)]];}
    [self list:LT(@"objects") items:rows choose:^(NSUInteger n){if(!n){[self message:LT(@"objectsCoverage")];return;}if(n-1<views.count)[self chooseView:(__bridge UIView *)[views pointerAtIndex:n-1]];}];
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
        if(n==2){atomic_fetch_add(&LECaptureGeneration,1);[self purgeRaw];[self.network removeAllObjects];[self.navigation popViewControllerAnimated:YES];return;}
        NSDictionary *entry=snapshot[n-3];BOOL reveal=self.reveal && [self.revealUntil timeIntervalSinceNow]>0;
        NSDictionary *shown=reveal?(entry[@"raw"] ?: entry):entry[@"safe"];
        NSData *d=[NSJSONSerialization dataWithJSONObject:shown options:NSJSONWritingPrettyPrinted error:nil];
        if(reveal)[self secretMessage:[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] ?: @""];else [self message:[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] ?: @""];
    }];
}
- (void)recordSnapshot:(NSDictionary *)safe raw:(NSDictionary *)raw {
    if(!self.capture || UIApplication.sharedApplication.applicationState!=UIApplicationStateActive || ![self activeRoot])return;
    NSMutableDictionary *entry=[@{@"method":safe[@"method"],@"url":safe[@"url"],@"safe":safe} mutableCopy];
    NSTimeInterval remaining=[self.revealUntil timeIntervalSinceNow];
    if(raw && self.reveal && remaining>0){
        entry[@"raw"]=raw;
        __weak NSMutableDictionary *weak=entry;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(MIN(remaining,30)*NSEC_PER_SEC)),dispatch_get_main_queue(),^{[weak removeObjectForKey:@"raw"];});
    }
    if(self.network.count>=40)[self.network removeObjectAtIndex:0];[self.networkEntries addObject:entry];[self.network addObject:entry];
}

@end

// Chain the concrete NSURLSession class implementation once. No global URLProtocol, no TLS changes,
// no background/delegate/stream/body-stream interception or request mutation.
static NSURLSessionDataTask *(*LEDataTask)(id,SEL,NSURLRequest *,void (^)(NSData *,NSURLResponse *,NSError *));
static NSURLSessionDataTask *LETask(id self,SEL cmd,NSURLRequest *request,void (^completion)(NSData *,NSURLResponse *,NSError *)) {
    if(!completion || !atomic_load(&LEWantsCapture))return LEDataTask(self,cmd,request,completion);
    uint64_t captureGeneration=atomic_load(&LECaptureGeneration);
    NSDictionary *safeRequest=LERequestSnapshot(request,NO);
    __weak NSURLRequest *weakRequest=request;
    return LEDataTask(self,cmd,request,^(NSData *data,NSURLResponse *response,NSError *error){
        if(atomic_load(&LEWantsCapture) && captureGeneration==atomic_load(&LECaptureGeneration) && LEAcquirePending()){
            uint64_t rawGeneration=atomic_load(&LERawGeneration);
            BOOL wantsRaw=atomic_load(&LEWantsRaw) && LENow()<atomic_load(&LERawDeadline);
            NSDictionary *safe=LECompletionSnapshot(safeRequest,response,nil,error,NO);
            NSURLRequest *original=wantsRaw?weakRequest:nil;
            NSDictionary *raw=wantsRaw?LECompletionSnapshot(original?LERequestSnapshot(original,YES):safeRequest,response,data,error,YES):nil;
            // Only immutable capped primitives cross to main; no request, response, data or error.
            dispatch_async(dispatch_get_main_queue(),^{
                if(atomic_load(&LEWantsCapture) && captureGeneration==atomic_load(&LECaptureGeneration)){
                    BOOL allowed=raw && atomic_load(&LEWantsRaw) && rawGeneration==atomic_load(&LERawGeneration) && LENow()<atomic_load(&LERawDeadline);
                    [LE recordSnapshot:safe raw:allowed?raw:nil];
                }
                atomic_fetch_sub(&LEPending,1);
            });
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
