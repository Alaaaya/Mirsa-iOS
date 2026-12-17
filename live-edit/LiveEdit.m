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
#import <os/log.h>
#import <dlfcn.h>

// Live inspector for signed apps. Written from scratch for Mirsa: an in-process
// UIKit inspector with a floating toolbar, tap selection, a searchable element
// tree, live property editing, a network log, a file-operation log and a
// UserDefaults editor. No selectors from imports, no private writes, no
// execution of foreign code. All view operations and edit persistence stay on
// the main queue.
static NSString *LT(NSString *key);
static NSString * const LEName = @"MirsaLiveEdit";
static _Atomic(bool) LEWantsCapture=false;
static _Atomic(bool) LEWantsRaw=false;
static _Atomic(bool) LEWantsFileLog=false;
static atomic_uint_fast64_t LECaptureGeneration=0, LERawGeneration=0, LERawDeadline=0;
static atomic_uint LEPending=0;
enum { LEMaxPending=12 };
static NSMutableArray *LEFileLogEntries;
// Diagnostics: every stage writes one public os_log line (subsystem
// com.mirsa.liveedit, category inspector) and keeps the last 300 lines in
// memory for the in-app "Diagnostics" page. Messages never carry user text,
// file contents, network payloads or keychain values.
static os_log_t LELogger(void) {
    static os_log_t logger;static dispatch_once_t once;
    dispatch_once(&once,^{logger=os_log_create("com.mirsa.liveedit","inspector");});
    return logger;
}
static NSMutableArray<NSString *> *LELogRing;
static void LELogRecord(NSString *line) {
    os_log(LELogger(),"%{public}@",line);
    void (^store)(void)=^{
        if(!LELogRing)LELogRing=[NSMutableArray array];
        static NSDateFormatter *f;if(!f){f=[NSDateFormatter new];f.dateFormat=@"HH:mm:ss.SSS";}
        [LELogRing addObject:[NSString stringWithFormat:@"%@ %@",[f stringFromDate:[NSDate date]],line]];
        while(LELogRing.count>300)[LELogRing removeObjectAtIndex:0];
    };
    if([NSThread isMainThread])store();else dispatch_async(dispatch_get_main_queue(),store);
}
#define LELOG(fmt, ...) LELogRecord([NSString stringWithFormat:@"[MirsaLiveEdit] " fmt, ##__VA_ARGS__])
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
static void LEFileLogAppend(NSDictionary *entry) {
    if(!LEFileLogEntries)LEFileLogEntries=[NSMutableArray array];
    [LEFileLogEntries addObject:entry];
    while(LEFileLogEntries.count>100)[LEFileLogEntries removeObjectAtIndex:0];
}
static void LEFileLogNote(NSString *method,NSString *path) {
    if(!atomic_load(&LEWantsFileLog))return;
    if(!path || [path containsString:LEName])return;
    NSDictionary *entry=@{@"time":[NSDate date],@"method":method,@"path":LEBoundString(path,512)};
    if([NSThread isMainThread])LEFileLogAppend(entry);
    else dispatch_async(dispatch_get_main_queue(),^{LEFileLogAppend(entry);});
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
// Identifier words that mark a credential view. Narrower than LESecret so that
// ordinary identifiers ("spinner", "author", "pinned") never block selection.
static BOOL LESensitiveIdentifier(NSString *identifier) {
    NSString *s=identifier.lowercaseString;
    for(NSString *word in @[@"password",@"passcode",@"passwd",@"secret",@"token",@"credential",@"cvv",@"cardnumber",@"apikey",@"api_key"])if([s containsString:word])return YES;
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
        if ([p.accessibilityIdentifier hasPrefix:LEName] || LESensitiveIdentifier(p.accessibilityIdentifier ?: @"") || p.accessibilityIdentifier.length>256) return NO;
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
// Replace the string of an attributed value while keeping the attributes of
// the first character, so styled labels keep their look after an edit.
static void LESetAttributedString(id target,NSAttributedString *current,NSString *text) {
    if(!current){if([target respondsToSelector:@selector(setText:)])[target setText:text];return;}
    NSMutableAttributedString *m=[current mutableCopy];
    [m replaceCharactersInRange:NSMakeRange(0,m.length) withString:text ?: @""];
    if([target isKindOfClass:UILabel.class])[(UILabel *)target setAttributedText:m];
    else if([target isKindOfClass:UITextField.class])[(UITextField *)target setAttributedText:m];
    else if([target isKindOfClass:UITextView.class])[(UITextView *)target setAttributedText:m];
}
static void LESetText(UIView *v,NSString *text) {
    if([v isKindOfClass:UILabel.class]){UILabel *l=(id)v;if(l.attributedText)LESetAttributedString(l,l.attributedText,text);else [l setText:text];}
    else if([v isKindOfClass:UITextField.class]){UITextField *f=(id)v;if(f.attributedText)LESetAttributedString(f,f.attributedText,text);else [f setText:text];}
    else if([v isKindOfClass:UITextView.class]){UITextView *t=(id)v;if(t.attributedText)LESetAttributedString(t,t.attributedText,text);else [t setText:text];}
    else if([v isKindOfClass:UIButton.class]){
        UIButton *b=(id)v;
        if(@available(iOS 15.0,*)){if(b.configuration){UIButtonConfiguration *c=[b.configuration copy];c.attributedTitle=nil;c.title=text;b.configuration=c;return;}}
        [b setAttributedTitle:nil forState:b.state];[b setTitle:text forState:b.state];
    }
}
// Set a button title for one recorded state only, so other states keep theirs.
static void LESetTextForState(UIButton *b,NSString *text,UIControlState state) {
    if(@available(iOS 15.0,*)){if(b.configuration){UIButtonConfiguration *c=[b.configuration copy];c.attributedTitle=nil;c.title=text;b.configuration=c;return;}}
    [b setAttributedTitle:nil forState:state];[b setTitle:text forState:state];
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
// Font families offered by the properties page. Names are persisted, sizes are not.
static UIFont *LEFontWithDesign(NSString *design,CGFloat size) {
    UIFontDescriptor *base=[UIFontDescriptor preferredFontDescriptorWithTextStyle:UIFontTextStyleBody];
    if([design isEqual:@"bold"])return [UIFont boldSystemFontOfSize:size];
    if([design isEqual:@"mono"])return [UIFont monospacedSystemFontOfSize:size weight:UIFontWeightRegular];
    if([design isEqual:@"serif"])return [UIFont fontWithDescriptor:[base fontDescriptorWithDesign:UIFontDescriptorSystemDesignSerif] size:size];
    if([design isEqual:@"rounded"])return [UIFont fontWithDescriptor:[base fontDescriptorWithDesign:UIFontDescriptorSystemDesignRounded] size:size];
    return [UIFont systemFontOfSize:size];
}
static UIColor *LETextColor(UIView *v) {
    if([v isKindOfClass:UILabel.class])return [(UILabel *)v textColor];
    if([v isKindOfClass:UITextField.class])return [(UITextField *)v textColor];
    if([v isKindOfClass:UITextView.class])return [(UITextView *)v textColor];
    if([v isKindOfClass:UIButton.class])return [(UIButton *)v titleColorForState:UIControlStateNormal];
    return nil;
}
static void LESetTextColor(UIView *v,UIColor *color) {
    if(!color)return;
    if([v isKindOfClass:UILabel.class])[(UILabel *)v setTextColor:color];
    else if([v isKindOfClass:UITextField.class])[(UITextField *)v setTextColor:color];
    else if([v isKindOfClass:UITextView.class])[(UITextView *)v setTextColor:color];
    else if([v isKindOfClass:UIButton.class]){
        UIButton *b=(id)v;
        if(@available(iOS 15.0,*)){if(b.configuration){UIButtonConfiguration *c=[b.configuration copy];c.baseForegroundColor=color;b.configuration=c;return;}}
        [b setTitleColor:color forState:UIControlStateNormal];
    }
}
static UIColor *LEColorFromHex(NSString *hex) {
    if(hex.length!=6)return nil;
    unsigned int value=0;NSScanner *scan=[NSScanner scannerWithString:hex];
    if(![scan scanHexInt:&value] || !scan.isAtEnd)return nil;
    return [UIColor colorWithRed:((value>>16)&255)/255.0 green:((value>>8)&255)/255.0 blue:(value&255)/255.0 alpha:1];
}
static NSString *LEHexFromColor(UIColor *color) {
    CGFloat r=0,g=0,b=0,a=0;
    if(!color || ![color getRed:&r green:&g blue:&b alpha:&a])return @"";
    return [NSString stringWithFormat:@"%02X%02X%02X",(unsigned)(r*255),(unsigned)(g*255),(unsigned)(b*255)];
}
static NSArray *LERGBA(UIColor *color) {
    CGFloat r=0,g=0,b=0,a=0;
    if(!color || ![color getRed:&r green:&g blue:&b alpha:&a])return @[@0,@0,@0,@1];
    return @[@(r),@(g),@(b),@(a)];
}
static UIColor *LEColorFromRGBA(NSArray *c) {
    if(![c isKindOfClass:NSArray.class] || c.count!=4)return nil;
    return [UIColor colorWithRed:[c[0] doubleValue] green:[c[1] doubleValue] blue:[c[2] doubleValue] alpha:[c[3] doubleValue]];
}
// A view draws something itself when it has text, an image, a visible
// background or layer content. Containers without direct content are never
// tap targets; the walk descends into them instead.
static BOOL LEDirectContent(UIView *v) {
    if([v isKindOfClass:UILabel.class])return LEText(v).length>0;
    if([v isKindOfClass:UIButton.class]){
        UIButton *button=(id)v;
        return LEText(v).length>0 || button.currentImage!=nil || button.configuration.image!=nil ||
            (v.backgroundColor && CGColorGetAlpha(v.backgroundColor.CGColor)>0.01);
    }
    if([v isKindOfClass:UITextField.class] || [v isKindOfClass:UITextView.class])return YES;
    if([v isKindOfClass:UIImageView.class])return [(UIImageView *)v image]!=nil;
    return (v.backgroundColor && CGColorGetAlpha(v.backgroundColor.CGColor)>0.01) || v.layer.contents!=nil;
}
static BOOL LEPassthrough(UIView *v) {
    NSString *name=NSStringFromClass(v.class);
    if([name hasPrefix:@"_UI"] && [name.lowercaseString containsString:@"passthrough"])return YES;
    // Any other private system layer without direct content is structural:
    // descend into it, never select it. This keeps transparent system layers
    // from ever becoming the tap target.
    if([name hasPrefix:@"_UI"] && !LEDirectContent(v))return YES;
    return NO;
}
static BOOL LEContent(UIView *v) {
    if(LEPassthrough(v) || [v isKindOfClass:UIWindow.class])return NO;
    return LEDirectContent(v);
}
// Front-to-back postorder keeps visible descendants ahead of their containers.
// Point conversion honors transforms and bounds origins, including scroll offsets.
// A secure input covering the point blocks the whole pick: nothing under a
// password field is ever exposed.
static void LECollect(UIView *v,CGPoint point,NSUInteger depth,NSUInteger *remaining,CGFloat alpha,NSMutableArray *out,BOOL *blocked) {
    if(!v || !*remaining || depth>40 || v.hidden || (alpha*=v.alpha)<=0.01)return;
    --*remaining;BOOL inside=CGRectContainsPoint(v.bounds,point);
    if(!inside && v.clipsToBounds)return;
    if(!LESafeView(v)){if(inside)*blocked=YES;return;}
    // Native controls are semantic leaves; their implementation labels are not separate targets.
    BOOL control=[v isKindOfClass:UIControl.class] || [v isKindOfClass:UITextView.class];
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
        NSUInteger index=[v.superview.subviews indexOfObjectIdenticalTo:v];
        if(index==NSNotFound)index=0;
        NSString *identifier=v.accessibilityIdentifier ?: @"";
        // No label contents, text inputs, credentials or accessibility values are persisted.
        [a insertObject:@{@"class":NSStringFromClass(v.class),@"index":@(index),@"id":identifier} atIndex:0];
        v=v.superview;
    }
    return a;
}
// A path alone collides between screens/windows and follows recycled cells.
// Scope is structural only: no original text or accessibility values are saved.
static NSDictionary *LEScope(UIView *v) {
    NSMutableArray *controllers=[NSMutableArray array];
    for(UIResponder *r=v;r;r=r.nextResponder)if([r isKindOfClass:UIViewController.class]){
        UIViewController *c=(id)r;
        NSUInteger index=c.parentViewController?[c.parentViewController.childViewControllers indexOfObjectIdenticalTo:c]:0;
        [controllers addObject:@{ @"class":NSStringFromClass(c.class), @"index":@(index==NSNotFound?0:index) }];
    }
    NSMutableArray *cells=[NSMutableArray array];
    for(UIView *a=v;a;a=a.superview){
        NSIndexPath *ip=nil;
        if([a isKindOfClass:UITableViewCell.class])for(UIView *t=a.superview;t;t=t.superview)if([t isKindOfClass:UITableView.class]){ip=[(UITableView *)t indexPathForCell:(id)a];break;}
        if([a isKindOfClass:UICollectionViewCell.class])for(UIView *t=a.superview;t;t=t.superview)if([t isKindOfClass:UICollectionView.class]){ip=[(UICollectionView *)t indexPathForCell:(id)a];break;}
        if([a isKindOfClass:UITableViewCell.class] || [a isKindOfClass:UICollectionViewCell.class])
            [cells addObject:ip?@[@(ip.section),@(ip.item)]:@[@(-1),@(-1)]];
    }
    CGRect f=v.frame;
    return @{ @"controllers":controllers, @"cells":cells,
        @"scene":v.window.windowScene.session.persistentIdentifier ?: @"",
        @"frame":@[@(f.origin.x),@(f.origin.y),@(f.size.width),@(f.size.height)] };
}
static BOOL LEValidEdit(id obj) {
    if (![obj isKindOfClass:NSDictionary.class]) return NO;
    NSDictionary *e=obj; NSArray *p=e[@"path"]; NSDictionary *props=e[@"props"];
    if (![p isKindOfClass:NSArray.class] || p.count==0 || p.count>40 || ![props isKindOfClass:NSDictionary.class] || props.count>16) return NO;
    if (![e[@"version"] isKindOfClass:NSString.class] || [e[@"version"] length]>128 || ![e[@"enabled"] isKindOfClass:NSNumber.class]) return NO;
    for (id part in p) {
        if (![part isKindOfClass:NSDictionary.class]) return NO;
        if (![part[@"class"] isKindOfClass:NSString.class] || [part[@"class"] length]>200 || ![part[@"id"] isKindOfClass:NSString.class] || [part[@"id"] length]>256 || LESecret(part[@"id"])) return NO;
        if (![part[@"index"] isKindOfClass:NSNumber.class] || [part[@"index"] integerValue]<0 || [part[@"index"] integerValue]>10000) return NO;
    }
    for (NSString *k in props) {
        id value=props[k];
        if (([k isEqual:@"text"] || [k isEqual:@"placeholder"])) { if (![value isKindOfClass:NSString.class] || [value length]>2000) return NO; }
        else if ([k isEqual:@"fontName"]) { if (![value isKindOfClass:NSString.class] || [value length]>128) return NO; }
        else if ([k isEqual:@"frame"]) {
            if(![value isKindOfClass:NSArray.class] || [value count]!=4)return NO;
            for(id n in value)if(![n isKindOfClass:NSNumber.class] || !isfinite([n doubleValue]) || fabs([n doubleValue])>100000)return NO;
            if([value[2] doubleValue]<0 || [value[3] doubleValue]<0)return NO;
        } else if ([k isEqual:@"buttonState"]) {
            if(![value isKindOfClass:NSNumber.class] || [value unsignedIntegerValue]>15)return NO;
        } else if ([k isEqual:@"color"] || [k isEqual:@"textColor"]) {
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

// The inspector lives in its own overlay window above the app, never inside
// an app window: its views can never be picked, walked or edited by mistake.
//
// Touch routing (the cause of "nothing works" in the previous build): a
// UIWindow returns itself from hitTest when no subview takes the point, so an
// alert-level overlay window swallowed every touch on the screen. The app
// froze and the selection tap installed on the app window never fired.
// Now the overlay window returns nil for its own background, and the root
// view takes a touch only while selection mode is armed (toolbar expanded,
// no inspector sheet open). Everywhere else touches reach the app.
static BOOL LEOverlayCapturesTouches(void);
@interface MirsaLiveEditOverlayWindow : UIWindow
@end
@implementation MirsaLiveEditOverlayWindow
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit=[super hitTest:point withEvent:event];
    return hit==self?nil:hit;
}
@end
@interface MirsaLiveEditOverlayView : UIView
@end
@implementation MirsaLiveEditOverlayView
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit=[super hitTest:point withEvent:event];
    if(hit!=self)return hit;
    return LEOverlayCapturesTouches()?self:nil;
}
@end
static UIViewController *LEAppTopController(void);
@interface MirsaLiveEditOverlayController : UIViewController
@end
@implementation MirsaLiveEditOverlayController
- (void)loadView { self.view=[[MirsaLiveEditOverlayView alloc] initWithFrame:UIScreen.mainScreen.bounds];self.view.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;self.view.backgroundColor=UIColor.clearColor; }
// The overlay never takes over the app's status bar or orientation.
- (BOOL)prefersStatusBarHidden { UIViewController *top=LEAppTopController();return top?top.prefersStatusBarHidden:NO; }
- (UIStatusBarStyle)preferredStatusBarStyle { UIViewController *top=LEAppTopController();return top?top.preferredStatusBarStyle:UIStatusBarStyleDefault; }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { UIViewController *top=LEAppTopController();return top?top.supportedInterfaceOrientations:UIInterfaceOrientationMaskAll; }
@end

// Selection frame: purple border, translucent fill, corner ticks and a class tag.
@interface MirsaLiveEditHighlight : UIView
@property(nonatomic,strong) UILabel *tagLabel;
@end
@implementation MirsaLiveEditHighlight
- (instancetype)initWithFrame:(CGRect)frame {
    if((self=[super initWithFrame:frame])){
        self.userInteractionEnabled=NO;
        self.backgroundColor=[UIColor colorWithRed:.49 green:.38 blue:1 alpha:.08];
        self.layer.borderWidth=2;self.layer.borderColor=[UIColor colorWithRed:.49 green:.38 blue:1 alpha:1].CGColor;
        for(NSUInteger i=0;i<4;i++){
            UIView *tick=[[UIView alloc] initWithFrame:CGRectZero];
            tick.backgroundColor=[UIColor colorWithRed:.49 green:.38 blue:1 alpha:1];
            tick.tag=100+i;[self addSubview:tick];
        }
        _tagLabel=[[UILabel alloc] initWithFrame:CGRectZero];
        _tagLabel.backgroundColor=[UIColor colorWithRed:.49 green:.38 blue:1 alpha:1];
        _tagLabel.textColor=UIColor.whiteColor;_tagLabel.font=[UIFont systemFontOfSize:11 weight:UIFontWeightSemibold];
        _tagLabel.textAlignment=NSTextAlignmentCenter;_tagLabel.layer.cornerRadius=4;_tagLabel.clipsToBounds=YES;
        [self addSubview:_tagLabel];
    }
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat s=10;
    NSArray *points=@[[NSValue valueWithCGPoint:CGPointMake(-s/2,-s/2)],[NSValue valueWithCGPoint:CGPointMake(self.bounds.size.width-s/2,-s/2)],[NSValue valueWithCGPoint:CGPointMake(-s/2,self.bounds.size.height-s/2)],[NSValue valueWithCGPoint:CGPointMake(self.bounds.size.width-s/2,self.bounds.size.height-s/2)]];
    for(NSUInteger i=0;i<4;i++){UIView *tick=[self viewWithTag:100+i];CGPoint p=[points[i] CGPointValue];tick.frame=CGRectMake(p.x,p.y,s,s);}
    [self.tagLabel sizeToFit];
    CGRect tagFrame=CGRectMake(0,-self.tagLabel.bounds.size.height-6,self.tagLabel.bounds.size.width+16,self.tagLabel.bounds.size.height+6);
    if(CGRectGetMinY(tagFrame)<0)tagFrame.origin.y=self.bounds.size.height+6;
    self.tagLabel.frame=tagFrame;
}
@end

@class MirsaLiveEditController;
@interface MirsaLiveEditProperties : UIViewController <UITextViewDelegate, UITextFieldDelegate>
@property(nonatomic,weak) MirsaLiveEditController *editor;
@property(nonatomic,weak) UIView *target;
@property(nonatomic) BOOL resetting;
- (instancetype)initWithEditor:(MirsaLiveEditController *)editor view:(UIView *)view;
@end

@interface MirsaLiveEditController : NSObject <UIGestureRecognizerDelegate, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate>
@property(nonatomic,strong) NSMutableArray<NSMutableDictionary *> *edits;
@property(nonatomic,strong) NSDictionary<NSString *,NSArray *> *editIndex;
@property(nonatomic,strong) NSMapTable<NSString *,UIView *> *bindings;
@property(nonatomic,strong) NSMutableSet<NSString *> *retired;
@property(nonatomic,strong) NSMapTable<UIView *,NSDictionary *> *originals;
@property(nonatomic,strong) NSHashTable<UIWindow *> *windows;
@property(nonatomic,weak) UIWindow *window;
@property(nonatomic,strong) UIWindow *overlayWindow;
@property(nonatomic,weak) UIView *selected;
@property(nonatomic,strong) NSPointerArray *pointViews;
@property(nonatomic,strong) NSHashTable *observed;
@property(nonatomic,strong) UILabel *info;
@property(nonatomic) BOOL selecting;
@property(nonatomic) BOOL dirty;
@property(nonatomic,strong) MirsaLiveEditHighlight *highlight;
@property(nonatomic,strong) UIView *bar;
@property(nonatomic,strong) UIView *dot;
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
@property(nonatomic) BOOL launcherShown;
@property(nonatomic) BOOL userClosed;
@property(nonatomic) NSUInteger refreshCount;
- (void)refresh;
- (BOOL)capturesTouches;
- (void)presentInspector:(UIViewController *)controller;
- (void)recordSnapshot:(NSDictionary *)safe raw:(NSDictionary *)raw;
- (void)change:(NSString *)key value:(id)value view:(UIView *)view;
- (void)previewChange:(NSString *)key value:(id)value view:(UIView *)view;
- (void)restore:(UIView *)v;
- (void)resetView:(UIView *)view;
- (void)retireCell:(UIView *)cell;
- (void)resetScreen:(UIView *)view;
- (BOOL)edit:(NSDictionary *)edit matchesView:(UIView *)view;
- (void)chooseView:(UIView *)v;
- (void)hierarchy:(UIView *)v;
- (void)metadata:(UIView *)view;
- (void)properties;
- (void)close;
@end

static MirsaLiveEditController *LE;
static BOOL LEOverlayCapturesTouches(void) { return LE && [LE capturesTouches]; }
static UIViewController *LEAppTopController(void) {
    UIViewController *v=LE.window.rootViewController;
    while(v.presentedViewController && ![v.presentedViewController isKindOfClass:UIAlertController.class])v=v.presentedViewController;
    return v;
}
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
        _bindings=[NSMapTable strongToWeakObjectsMapTable];_retired=[NSMutableSet set];_edits=[NSMutableArray array]; _originals=[NSMapTable weakToStrongObjectsMapTable]; _windows=[NSHashTable weakObjectsHashTable]; _network=[NSMutableArray array];_networkEntries=[NSHashTable hashTableWithOptions:NSPointerFunctionsWeakMemory|NSPointerFunctionsObjectPointerPersonality];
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
        LELOG(@"controller init: bundle=%@ version=%@ savedEdits=%lu store=%@",NSBundle.mainBundle.bundleIdentifier,LEVersion(),(unsigned long)_edits.count,_store?@"ok":@"missing");
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(background) name:UIApplicationDidEnterBackgroundNotification object:nil];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(resignActive) name:UIApplicationWillResignActiveNotification object:nil];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refresh) name:UIApplicationDidBecomeActiveNotification object:nil];
        // Common modes: keep re-applying edits and tracking the highlight while the app scrolls.
        _timer=[NSTimer timerWithTimeInterval:1 target:self selector:@selector(refresh) userInfo:nil repeats:YES];
        [NSRunLoop.mainRunLoop addTimer:_timer forMode:NSRunLoopCommonModes];
    } return self;
}
- (void)purgeRaw { for(NSMutableDictionary *entry in self.networkEntries)[entry removeObjectForKey:@"raw"];for(UIAlertController *alert in self.secretAlerts)alert.message=@"••••"; }
- (void)resignActive { [self purgeRaw];self.capture=NO;self.reveal=NO;self.revealUntil=nil;for(UILabel *label in self.secretLabels)label.text=@"••••";for(UIAlertController *alert in self.secretAlerts)alert.message=@"••••";[self.network removeAllObjects]; }
- (void)background { LELOG(@"app entered background: closing inspector");[self resignActive];self.authGeneration++;self.authorizedContext=nil;[self close];self.launcherShown=NO; }
- (void)secretMessage:(NSString *)s {
    UIAlertController *a=[UIAlertController alertControllerWithTitle:LT(@"live") message:s preferredStyle:UIAlertControllerStyleAlert];[self.secretAlerts addObject:a];
    __weak UIAlertController *weakAlert=a;
    [a addAction:[UIAlertAction actionWithTitle:LT(@"done") style:UIAlertActionStyleCancel handler:^(UIAlertAction *x){(void)x;weakAlert.message=@"••••";}]];
    [self presentInspector:a];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,30*NSEC_PER_SEC),dispatch_get_main_queue(),^{a.message=@"••••";});
}
- (void)save {
    NSData *d=[NSJSONSerialization dataWithJSONObject:@{@"schema":@1,@"bundle":NSBundle.mainBundle.bundleIdentifier ?: @"",@"edits":self.edits} options:0 error:nil];
    NSError *error=nil;
    if (d.length<=1048576 && [d writeToURL:self.store options:NSDataWritingAtomic|NSDataWritingFileProtectionComplete error:&error]) return;
    LELOG(@"save failed: bytes=%lu error=%@",(unsigned long)d.length,error.localizedDescription ?: @"too large or not serializable");
}
- (UIViewController *)presenter {
    UIViewController *v=self.window.rootViewController;
    while (v.presentedViewController) v=v.presentedViewController;
    return v;
}
// Inspector sheets present from the overlay window when it exists, so they
// never disturb the app window's presentation stack.
- (UIViewController *)inspectorPresenter {
    if(self.overlayWindow && self.overlayWindow.rootViewController){
        UIViewController *v=self.overlayWindow.rootViewController;
        while (v.presentedViewController) v=v.presentedViewController;
        return v;
    }
    return [self presenter];
}
// Every inspector sheet and alert goes through here. The overlay window becomes
// key while it shows something, so text fields in the properties page and in
// alerts receive the keyboard. refresh hands key status back to the app window
// as soon as nothing is presented any more.
- (void)presentInspector:(UIViewController *)controller {
    UIViewController *from=[self inspectorPresenter];
    if(!from){LELOG(@"present failed: no presenter for %@",NSStringFromClass(controller.class));return;}
    if(self.overlayWindow && !self.overlayWindow.isKeyWindow)[self.overlayWindow makeKeyWindow];
    if(controller==self.navigation)controller.presentationController.delegate=self;
    LELOG(@"present %@ from %@",NSStringFromClass(controller.class),NSStringFromClass(from.class));
    [from presentViewController:controller animated:YES completion:nil];
}
- (void)restoreAppKeyWindow {
    if(!self.overlayWindow || !self.overlayWindow.isKeyWindow || self.overlayWindow.rootViewController.presentedViewController)return;
    if(self.window && !self.window.hidden){[self.window makeKeyWindow];LELOG(@"key window returned to app window");}
}
- (void)presentationControllerDidDismiss:(UIPresentationController *)presentationController {
    (void)presentationController;LELOG(@"inspector sheet dismissed by swipe");[self restoreAppKeyWindow];
}
- (BOOL)capturesTouches {
    return self.selecting && self.bar && !self.bar.hidden && self.overlayWindow && !self.overlayWindow.rootViewController.presentedViewController;
}
- (void)message:(NSString *)s {
    UIAlertController *a=[UIAlertController alertControllerWithTitle:LT(@"live") message:s preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:LT(@"done") style:UIAlertActionStyleCancel handler:nil]];
    [self presentInspector:a];
}
- (void)ask:(NSString *)title value:(NSString *)value completion:(void (^)(NSString *))block {
    UIAlertController *a=[UIAlertController alertControllerWithTitle:title message:nil preferredStyle:UIAlertControllerStyleAlert];
    [a addTextFieldWithConfigurationHandler:^(UITextField *t){ t.text=value; t.autocorrectionType=UITextAutocorrectionTypeNo; }];
    [a addAction:[UIAlertAction actionWithTitle:LT(@"cancel") style:UIAlertActionStyleCancel handler:nil]];
    [a addAction:[UIAlertAction actionWithTitle:LT(@"save") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action){(void)action; block(a.textFields.firstObject.text ?: @"");}]];
    [self presentInspector:a];
}
- (void)confirm:(NSString *)title completion:(void (^)(void))block {
    UIAlertController *a=[UIAlertController alertControllerWithTitle:title message:LT(@"confirm") preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:LT(@"cancel") style:UIAlertActionStyleCancel handler:nil]];
    [a addAction:[UIAlertAction actionWithTitle:LT(@"delete") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x){(void)x;block();}]];
    [self presentInspector:a];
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
        [self presentInspector:self.navigation];
    }
}
- (void)dismiss { if(!self.navigation.presentingViewController)return;[self.navigation dismissViewControllerAnimated:YES completion:^{[self restoreAppKeyWindow];}]; }
- (CGRect)highlightFrameForView:(UIView *)v {
    CGRect inWindow=[v convertRect:v.bounds toView:self.window];
    if(self.overlayWindow)return [self.overlayWindow convertRect:inWindow fromWindow:self.window];
    return inWindow;
}
- (void)refresh {
    if (UIApplication.sharedApplication.applicationState!=UIApplicationStateActive) return;
    if (self.dirty) { self.dirty=NO; [self save]; }
    NSMutableDictionary *index=[NSMutableDictionary dictionary];
    for(NSDictionary *e in self.edits)if([e[@"enabled"] boolValue] && [e[@"version"] isEqual:LEVersion()]){NSString *name=[e[@"path"] lastObject][@"class"];if(!index[name])index[name]=[NSMutableArray array];[index[name] addObject:e];}self.editIndex=index;
    self.refreshCount++;
    NSUInteger appWindows=0;UIWindow *launcherWindow=nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) if ([scene isKindOfClass:UIWindowScene.class] && scene.activationState==UISceneActivationStateForegroundActive) {
        for (UIWindow *w in ((UIWindowScene *)scene).windows) {
            // App content windows only. The old check required isKeyWindow, which
            // dropped the app window whenever the overlay or an alert was key.
            NSString *cls=NSStringFromClass(w.class);
            if (w==self.overlayWindow || [w isKindOfClass:MirsaLiveEditOverlayWindow.class] || w.hidden || !w.rootViewController || w.windowLevel>=UIWindowLevelStatusBar || [cls containsString:@"TextEffects"] || [cls containsString:@"Keyboard"]) continue;
            appWindows++;
            if (![self.windows containsObject:w]) {
                [self.windows addObject:w]; UITapGestureRecognizer *g=[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(open:)];
                g.numberOfTouchesRequired=3;g.numberOfTapsRequired=2;g.cancelsTouchesInView=NO;g.delegate=self; [w addGestureRecognizer:g];
                LELOG(@"attached open gesture (3 fingers, double tap) to window %@ level=%.0f key=%d root=%@",cls,(double)w.windowLevel,w.isKeyWindow,NSStringFromClass(w.rootViewController.class));
            }
            if(!launcherWindow || w.isKeyWindow)launcherWindow=w;
            [self walk:w budget:[NSMutableArray arrayWithObject:@0]];
        }
    }
    if(self.refreshCount<=3 || self.refreshCount%60==0)LELOG(@"refresh #%lu: appWindows=%lu activeEdits=%lu observed=%lu overlay=%d",(unsigned long)self.refreshCount,(unsigned long)appWindows,(unsigned long)self.editIndex.count,(unsigned long)self.observed.count,self.overlayWindow!=nil);
    if(!appWindows && self.refreshCount<=3)LELOG(@"refresh: no foreground app window yet (scenes=%lu)",(unsigned long)UIApplication.sharedApplication.connectedScenes.count);
    // Show the collapsed launcher dot once per foreground session, so the
    // inspector is reachable even where the system keeps the three-finger
    // double tap for itself (iOS uses it for Undo in text contexts).
#ifndef LE_TESTING
    if(launcherWindow && !self.launcherShown && !self.userClosed && !self.bar){self.launcherShown=YES;[self showInspectorInWindow:launcherWindow expanded:NO];}
#else
    (void)launcherWindow;
#endif
    [self restoreAppKeyWindow];
    if (self.reveal && [self.revealUntil timeIntervalSinceNow]<=0) {self.reveal=NO;self.revealUntil=nil;[self purgeRaw];}
    if (self.selected && self.highlight.superview) {self.highlight.frame=[self highlightFrameForView:self.selected];[self.highlight setNeedsLayout];[self updateInfo];}
}
// The open gesture never competes with the app's own recognizers.
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    (void)other;return g!=self.selectionTap;
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldReceiveTouch:(UITouch *)t {
    if (g==self.selectionTap) return self.selecting && !self.navigation.presentingViewController && ![t.view isDescendantOfView:self.bar] && ![t.view isDescendantOfView:self.dot];
    return ![t.view isDescendantOfView:self.bar] && ![t.view isDescendantOfView:self.dot] && !self.navigation.presentingViewController;
}
- (void)walk:(UIView *)v budget:(NSMutableArray *)budget {
    NSUInteger n=[budget[0] unsignedIntegerValue]; if(n>=5000) return;budget[0]=@(n+1);
    if ([v.accessibilityIdentifier hasPrefix:LEName]) return;
    if(LESafeView(v) && self.observed.count<5000)[self.observed addObject:v];
    NSArray *candidates=self.editIndex[NSStringFromClass(v.class)];
    if(candidates.count && LESafeView(v)){NSArray *path=LEPath(v);for(NSDictionary *e in candidates)if([e[@"path"] isEqual:path] && [self edit:e matchesView:v])[self apply:e[@"props"] to:v];}
    for(UIView *s in v.subviews) [self walk:s budget:budget];
}
- (void)remember:(UIView *)v {
    if([self.originals objectForKey:v])return;
    NSMutableDictionary *o=[@{@"hidden":@(v.hidden),@"alpha":@(v.alpha),@"radius":@(v.layer.cornerRadius),@"frame":[NSValue valueWithCGRect:v.frame],@"background":v.backgroundColor ?: UIColor.clearColor} mutableCopy];
    if([v isKindOfClass:UILabel.class]) {UILabel *l=(id)v; o[@"text"]=l.text ?: @"";o[@"font"]=l.font;o[@"textColor"]=l.textColor;}
    if(LETextView(v))o[@"text"]=LEText(v) ?: @"";
    if(LETextView(v) && LETextColor(v))o[@"textColor"]=LETextColor(v);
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
    if(p[@"textColor"] && LETextView(v))LESetTextColor(v,LEColorFromRGBA(p[@"textColor"]));
    if(p[@"fontName"] && LEFont(v))LESetFont(v,LEFontWithDesign(p[@"fontName"],LEFont(v).pointSize));
    if(p[@"frame"] && CGAffineTransformIsIdentity(v.transform)){NSArray *f=p[@"frame"];v.frame=CGRectMake([f[0] doubleValue],[f[1] doubleValue],[f[2] doubleValue],[f[3] doubleValue]);}
    if(p[@"text"] && LETextView(v)){
        if([v isKindOfClass:UIButton.class] && p[@"buttonState"])LESetTextForState((UIButton *)v,p[@"text"],[p[@"buttonState"] unsignedIntegerValue]);
        else LESetText(v,p[@"text"]);
    }
    if(p[@"placeholder"] && [v isKindOfClass:UITextField.class])[(UITextField *)v setPlaceholder:p[@"placeholder"]];
    if(p[@"size"] && LEFont(v))LESetFont(v,[LEFont(v) fontWithSize:[p[@"size"] doubleValue]]);
}
- (void)restore:(UIView *)v {
    NSDictionary *o=[self.originals objectForKey:v];if(!o)return;
    v.hidden=[o[@"hidden"] boolValue];v.alpha=[o[@"alpha"] doubleValue];v.layer.cornerRadius=[o[@"radius"] doubleValue];v.backgroundColor=o[@"background"];if(CGAffineTransformIsIdentity(v.transform))v.frame=[o[@"frame"] CGRectValue];
    if([v isKindOfClass:UILabel.class]){UILabel *l=(id)v;l.text=o[@"text"];l.font=o[@"font"];l.textColor=o[@"textColor"];}
    if(LETextView(v) && ![v isKindOfClass:UIButton.class])LESetText(v,o[@"text"]);
    if(o[@"textColor"])LESetTextColor(v,o[@"textColor"]);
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
// Bind a saved edit to one live instance. A detached live instance cannot
// silently transfer its edit to another same-looking view on another screen.
- (BOOL)edit:(NSDictionary *)e matchesView:(UIView *)v {
    NSString *token=e[@"targetID"];
    if(![token isKindOfClass:NSString.class] || [self.retired containsObject:token] ||
       ![e[@"scope"] isKindOfClass:NSDictionary.class] || ![e[@"version"] isEqual:LEVersion()] ||
       ![e[@"path"] isEqual:LEPath(v)])return NO;
    UIView *bound=[self.bindings objectForKey:token];
    if(bound && bound!=v)return NO;
    NSDictionary *scope=LEScope(v);NSMutableDictionary *expected=[e[@"scope"] mutableCopy];
    // A deliberate frame edit must not invalidate itself on the next refresh.
    if(bound==v && e[@"props"][@"frame"])expected[@"frame"]=scope[@"frame"];
    if(![expected isEqual:scope]){
        if(bound==v){[self.originals removeObjectForKey:v];[self.retired addObject:token];}
        return NO;
    }
    NSDictionary *original=[self.originals objectForKey:v];
    NSString *text=LEText(v),*replacement=e[@"props"][@"text"];
    if(bound==v && replacement && original && ![text isEqual:replacement] && ![text isEqual:original[@"text"]]){
        // App reconfigured this cell. Never overwrite its new model or restore
        // the previous row's captured text during a later reset.
        [self.originals removeObjectForKey:v];[self.retired addObject:token];return NO;
    }
    [self.bindings setObject:v forKey:token];return YES;
}
- (NSMutableDictionary *)editForView:(UIView *)v create:(BOOL)create {
    for(NSMutableDictionary *e in self.edits)if([self edit:e matchesView:v])return e;
    if(!create || self.edits.count>=300)return nil;
    NSMutableDictionary *found=[@{@"path":LEPath(v),@"scope":LEScope(v),@"targetID":NSUUID.UUID.UUIDString,@"version":LEVersion(),@"enabled":@YES,@"props":@{}} mutableCopy];
    [self.bindings setObject:v forKey:found[@"targetID"]];[self.edits addObject:found];return found;
}
- (void)retireCell:(UIView *)cell {
    for(NSDictionary *e in self.edits){
        UIView *v=[self.bindings objectForKey:e[@"targetID"] ?: @""];
        if(v && (v==cell || [v isDescendantOfView:cell])){
            [self restore:v];[self.retired addObject:e[@"targetID"]];
        }
    }
}
- (void)resetView:(UIView *)view {
    for(NSMutableDictionary *e in self.edits.copy)if([self.bindings objectForKey:e[@"targetID"] ?: @""]==view || [self edit:e matchesView:view]){
        [self.bindings removeObjectForKey:e[@"targetID"]];[self.edits removeObjectIdenticalTo:e];
    }
    [self restore:view];[self save];
}
- (void)resetScreen:(UIView *)view {
    UIViewController *owner=nil;
    for(UIResponder *r=view;r;r=r.nextResponder)if([r isKindOfClass:UIViewController.class]){owner=(id)r;break;}
    UIView *root=owner.view ?: view.window;
    if(!root)return;
    // Remove matching saved edits even when their views are temporarily absent.
    NSArray *controllers=LEScope(view)[@"controllers"];
    NSString *scene=LEScope(view)[@"scene"];
    for(NSMutableDictionary *e in self.edits.copy)if([e[@"scope"][@"controllers"] isEqual:controllers] && [e[@"scope"][@"scene"] isEqual:scene]){
        UIView *bound=[self.bindings objectForKey:e[@"targetID"] ?: @""];
        if(bound && ![bound isDescendantOfView:root] && bound!=root)continue;
        if(bound)[self restore:bound];
        [self.bindings removeObjectForKey:e[@"targetID"] ?: @""];[self.edits removeObjectIdenticalTo:e];
    }
    for(UIView *v in self.originals.keyEnumerator.allObjects)if(v==root || [v isDescendantOfView:root])[self restore:v];
    [self save];
}
- (void)change:(NSString *)key value:(id)value { [self change:key value:value view:self.selected]; }
- (void)change:(NSString *)key value:(id)value view:(UIView *)view {
    if(!view || !LESafeView(view)){LELOG(@"change %@ ignored: no view or protected view",key);return;}
    NSMutableDictionary *found=[self editForView:view create:YES];
    if(!found){LELOG(@"change %@ ignored: edit limit reached",key);[self message:LT(@"limit")];return;}
    NSDictionary *before=found[@"props"];
    NSMutableDictionary *p=[before mutableCopy];p[key]=value;if([key isEqual:@"text"] && [view isKindOfClass:UIButton.class])p[@"buttonState"]=@([(UIButton *)view state]);found[@"props"]=p;found[@"enabled"]=@YES;
    if(LEValidEdit(found)){[self apply:p to:view];[self save];LELOG(@"change %@ applied to %@ (props=%lu edits=%lu)",key,NSStringFromClass(view.class),(unsigned long)p.count,(unsigned long)self.edits.count);}
    else {found[@"props"]=before;LELOG(@"change %@ rejected by validation on %@",key,NSStringFromClass(view.class));[self message:LT(@"invalid")];}
}
// Live preview: applies immediately and marks the edit dirty; the refresh
// timer persists it within a second, so sliders and typing stay smooth.
- (void)previewChange:(NSString *)key value:(id)value view:(UIView *)view {
    if(!view || !LESafeView(view))return;
    NSMutableDictionary *found=[self editForView:view create:YES];
    if(!found)return;
    NSDictionary *before=found[@"props"];
    NSMutableDictionary *p=[before mutableCopy];p[key]=value;if([key isEqual:@"text"] && [view isKindOfClass:UIButton.class])p[@"buttonState"]=@([(UIButton *)view state]);found[@"props"]=p;found[@"enabled"]=@YES;
    if(LEValidEdit(found)){[self apply:p to:view];self.dirty=YES;}
    else found[@"props"]=before;
}

- (void)open:(UITapGestureRecognizer *)g {
    LELOG(@"open gesture recognized on %@ (state=%ld)",NSStringFromClass(g.view.class),(long)g.state);
    if(g.state!=UIGestureRecognizerStateRecognized && g.state!=UIGestureRecognizerStateEnded)return;
    if(self.bar && !self.bar.hidden){[self close];self.userClosed=YES;return;}
    if(self.bar){[self expandToolbar];return;}
    self.userClosed=NO;
    [self showInspectorInWindow:(UIWindow *)g.view expanded:YES];
}
- (void)showInspectorInWindow:(UIWindow *)appWindow expanded:(BOOL)expanded {
    if(self.bar || ![appWindow isKindOfClass:UIWindow.class])return;
    self.window=appWindow;
    UIWindowScene *scene=(UIWindowScene *)self.window.windowScene;
    if(scene){
        self.overlayWindow=[[MirsaLiveEditOverlayWindow alloc] initWithWindowScene:scene];
        self.overlayWindow.frame=scene.coordinateSpace.bounds;
        self.overlayWindow.windowLevel=UIWindowLevelAlert+1;
        self.overlayWindow.backgroundColor=UIColor.clearColor;
        self.overlayWindow.accessibilityIdentifier=[LEName stringByAppendingString:@".overlay"];
        self.overlayWindow.rootViewController=[MirsaLiveEditOverlayController new];
        self.overlayWindow.hidden=NO;
        [self.overlayWindow layoutIfNeeded];
        LELOG(@"overlay window created: frame=%@ level=%.0f scene=%@",NSStringFromCGRect(self.overlayWindow.frame),(double)self.overlayWindow.windowLevel,scene.session.persistentIdentifier);
    } else LELOG(@"app window has no scene: inspector falls back to the app window itself");
    UIView *container=self.overlayWindow.rootViewController.view ?: self.window;
    CGFloat width=MIN(container.bounds.size.width-24,480);
    CGRect barFrame=CGRectMake((container.bounds.size.width-width)/2,container.bounds.size.height-container.safeAreaInsets.bottom-116,width,104);
    UIView *bar=[[UIView alloc] initWithFrame:barFrame];bar.accessibilityIdentifier=[LEName stringByAppendingString:@".bar"];
    bar.backgroundColor=[UIColor colorWithRed:0.10 green:0.08 blue:0.15 alpha:0.98];bar.layer.cornerRadius=18;
    bar.layer.borderWidth=1;bar.layer.borderColor=[UIColor colorWithWhite:1 alpha:.16].CGColor;
    UIView *grip=[[UIView alloc] initWithFrame:CGRectMake((width-36)/2,6,36,4)];grip.backgroundColor=[UIColor colorWithWhite:1 alpha:.25];grip.layer.cornerRadius=2;[bar addSubview:grip];
    UILabel *info=[UILabel new];info.text=LT(@"tap");info.textColor=UIColor.whiteColor;info.font=[UIFont monospacedSystemFontOfSize:10 weight:UIFontWeightRegular];info.numberOfLines=2;info.frame=CGRectMake(12,14,width-24,28);[bar addSubview:info];self.info=info;
    UIScrollView *scroll=[[UIScrollView alloc] initWithFrame:CGRectMake(8,46,width-16,50)];scroll.showsHorizontalScrollIndicator=NO;[bar addSubview:scroll];
    UIStackView *stack=[[UIStackView alloc] init];stack.axis=UILayoutConstraintAxisHorizontal;stack.spacing=6;stack.distribution=UIStackViewDistributionFillProportionally;
    for(NSString *key in @[@"selectView",@"underFinger",@"hierarchy",@"network",@"files",@"defaults",@"menu",@"hide",@"done"]) {
        UIButton *b=[UIButton buttonWithType:UIButtonTypeSystem];[b setTitle:LT(key) forState:UIControlStateNormal];[b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];b.titleLabel.font=[UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];b.accessibilityIdentifier=key;
        b.backgroundColor=[UIColor colorWithRed:.49 green:.38 blue:1 alpha:.22];b.layer.cornerRadius=10;b.contentEdgeInsets=UIEdgeInsetsMake(6,10,6,10);
        [b addTarget:self action:@selector(toolbar:) forControlEvents:UIControlEventTouchUpInside];[stack addArrangedSubview:b];
    }
    [scroll addSubview:stack];
    CGFloat stackWidth=0;
    for(UIButton *item in stack.arrangedSubviews){stackWidth+=[item intrinsicContentSize].width;}
    stackWidth+=stack.spacing*(stack.arrangedSubviews.count-1);
    stack.frame=CGRectMake(0,0,stackWidth,50);scroll.contentSize=CGSizeMake(stackWidth,50);
    UIPanGestureRecognizer *pan=[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragToolbar:)];[bar addGestureRecognizer:pan];
    [container addSubview:bar];self.bar=bar;
    // Right edge, a little above the middle: clear of navigation bars and tab bars.
    UIView *dot=[[UIView alloc] initWithFrame:CGRectMake(container.bounds.size.width-container.safeAreaInsets.right-56,floor(container.bounds.size.height*0.42),44,44)];
    dot.backgroundColor=[UIColor colorWithRed:.49 green:.38 blue:1 alpha:1];dot.layer.cornerRadius=22;dot.layer.borderWidth=2;dot.layer.borderColor=UIColor.whiteColor.CGColor;dot.hidden=YES;dot.accessibilityIdentifier=[LEName stringByAppendingString:@".dot"];dot.accessibilityLabel=LT(@"live");
    UITapGestureRecognizer *dotTap=[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(expandToolbar)];[dot addGestureRecognizer:dotTap];
    UIPanGestureRecognizer *dotPan=[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragToolbar:)];[dot addGestureRecognizer:dotPan];
    [container addSubview:dot];self.dot=dot;
    self.selecting=YES;
    // Selection taps land on the overlay root view while selection is armed,
    // so the app's own buttons do not fire while picking an element.
    UIView *host=self.overlayWindow?self.overlayWindow.rootViewController.view:self.window;
    self.selectionTap=[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(select:)];self.selectionTap.delegate=self;self.selectionTap.cancelsTouchesInView=YES;[host addGestureRecognizer:self.selectionTap];
    if(expanded)[self expandToolbar];else [self collapseToolbar];
    LELOG(@"toolbar ready: bar=%@ dot=%@ expanded=%d host=%@ buttons=%lu",NSStringFromCGRect(bar.frame),NSStringFromCGRect(dot.frame),expanded,NSStringFromClass(host.class),(unsigned long)stack.arrangedSubviews.count);
}
- (void)expandToolbar { self.bar.hidden=NO;self.dot.hidden=YES;self.highlight.hidden=NO;LELOG(@"toolbar expanded, selection %@",self.selecting?@"armed":@"paused"); }
- (void)collapseToolbar { self.bar.hidden=YES;self.dot.hidden=NO;LELOG(@"toolbar collapsed to dot, touches pass to the app"); }
- (void)close {
    LELOG(@"close inspector");
    if(self.navigation.presentingViewController)[self.navigation dismissViewControllerAnimated:NO completion:nil];
    if(self.selectionTap)[self.selectionTap.view removeGestureRecognizer:self.selectionTap];self.selectionTap=nil;
    [self.bar removeFromSuperview];self.bar=nil;[self.dot removeFromSuperview];self.dot=nil;[self.highlight removeFromSuperview];self.highlight=nil;self.selected=nil;
    if(self.overlayWindow){BOOL wasKey=self.overlayWindow.isKeyWindow;self.overlayWindow.hidden=YES;self.overlayWindow=nil;if(wasKey && self.window && !self.window.hidden)[self.window makeKeyWindow];}
}
- (void)updateInfo {
    UIView *v=self.selected;if(!v){self.info.text=LT(@"tap");return;}
    self.info.text=[NSString stringWithFormat:@"%@\n%@",NSStringFromClass(v.class),NSStringFromCGRect(v.frame)];
}
- (void)dragToolbar:(UIPanGestureRecognizer *)pan {
    UIView *container=self.overlayWindow.rootViewController.view ?: self.window;
    CGPoint delta=[pan translationInView:container];
    UIView *target=self.bar.hidden?self.dot:self.bar;
    if(!target || target.hidden)return;
    CGRect f=target.frame;f.origin.x+=delta.x;f.origin.y+=delta.y;
    UIEdgeInsets insets=container.safeAreaInsets;
    CGFloat minX=insets.left+4,maxX=container.bounds.size.width-insets.right-4-f.size.width;
    CGFloat minY=insets.top+4,maxY=container.bounds.size.height-insets.bottom-4-f.size.height;
    f.origin.x=MAX(minX,MIN(f.origin.x,MAX(minX,maxX)));f.origin.y=MAX(minY,MIN(f.origin.y,MAX(minY,maxY)));
    target.frame=f;[pan setTranslation:CGPointZero inView:container];
}
- (void)toolbar:(UIButton *)b {
    NSString *k=b.accessibilityIdentifier;
    LELOG(@"toolbar button: %@",k);
    if([k isEqual:@"done"]){[self close];self.userClosed=YES;}
    else if([k isEqual:@"selectView"]){self.selecting=!self.selecting;b.alpha=self.selecting?1:.45;}
    else if([k isEqual:@"underFinger"])[self pointChooser];
    else if([k isEqual:@"hierarchy"])[self hierarchy:self.window];
    else if([k isEqual:@"network"])[self networkMenu];
    else if([k isEqual:@"files"]){NSURL *root=[self activeRoot];if(root)[self files:root];else [self message:LT(@"protected")];}
    else if([k isEqual:@"defaults"])[self defaults];
    else if([k isEqual:@"hide"])[self collapseToolbar];
    else [self inspectorMenu];
}
- (void)inspectorMenu {
    [self list:LT(@"menu") items:@[LT(@"explorer"),LT(@"hierarchy"),LT(@"edits"),LT(@"advanced"),LT(@"objects"),@"Diagnostics (os_log)"] choose:^(NSUInteger n){
        if(n==0){if(self.selected)[self properties];else [self message:LT(@"tap")];}
        if(n==1)[self hierarchy:self.window];if(n==2)[self management];if(n==3)[self advanced];if(n==4)[self observedObjects];if(n==5)[self diagnostics];
    }];
}
// Last 300 inspector log lines, newest first. Same text as os_log.
- (void)diagnostics {
    NSArray *lines=[[LELogRing copy] ?: @[] reverseObjectEnumerator].allObjects;
    [self list:@"Diagnostics" items:lines.count?lines:@[@"(empty)"] choose:^(NSUInteger n){(void)n;}];
}
- (void)select:(UITapGestureRecognizer *)g {
    BOOL collapsed=self.bar.hidden;
    self.highlight.hidden=YES;self.bar.hidden=YES;self.dot.hidden=YES;
    NSUInteger remaining=5000;BOOL blocked=NO;NSMutableArray *views=[NSMutableArray array];
    // The tap lands on the overlay; convert it into the app window's space.
    CGPoint point;
    UIWindow *tapWindow=g.view.window;
    if(tapWindow && self.window && tapWindow!=self.window)point=[self.window convertPoint:[g locationInView:tapWindow] fromWindow:tapWindow];
    else point=[g locationInView:self.window];
    LECollect(self.window,point,0,&remaining,1,views,&blocked);
    LELOG(@"select at %@: candidates=%lu blocked=%d visited=%lu",NSStringFromCGPoint(point),(unsigned long)views.count,blocked,(unsigned long)(5000-remaining));
    self.pointViews=[NSPointerArray weakObjectsPointerArray];
    for(UIView *v in views)[self.pointViews addPointer:(__bridge void *)v];
    self.bar.hidden=collapsed;self.dot.hidden=!collapsed;self.highlight.hidden=NO;
    UIView *v=views.firstObject;
    if(!v){LELOG(@"select: nothing selectable under the finger%@",blocked?@" (secure input blocks this point)":@"");[self message:LT(@"unsupported")];return;}
    [self chooseView:v];
}
- (void)chooseView:(UIView *)v {
    if(!v || v==self.window || !LESafeView(v) || v.window!=self.window){LELOG(@"chooseView rejected %@ (nil, window, protected or other window)",v?NSStringFromClass(v.class):@"nil");return;}
    LELOG(@"selected %@ frame=%@ text=%d",NSStringFromClass(v.class),NSStringFromCGRect(v.frame),LETextView(v));
    self.selected=v;[self updateInfo];if(self.observed.count<5000)[self.observed addObject:v];[self.highlight removeFromSuperview];
    MirsaLiveEditHighlight *frame=[[MirsaLiveEditHighlight alloc] initWithFrame:[self highlightFrameForView:v]];
    frame.accessibilityIdentifier=[LEName stringByAppendingString:@".highlight"];
    frame.tagLabel.text=NSStringFromClass(v.class);
    self.highlight=frame;
    if(self.overlayWindow)[self.overlayWindow.rootViewController.view addSubview:frame];
    else [self.window addSubview:frame];
    [self properties];
}
- (void)pointChooser {
    NSPointerArray *snapshot=self.pointViews;NSMutableArray *rows=[NSMutableArray array];
    for(NSUInteger i=0;i<snapshot.count;i++){UIView *v=(__bridge UIView *)[snapshot pointerAtIndex:i];if(!v){[rows addObject:LT(@"missing")];continue;}
        NSString *text=LEBoundString(LEText(v) ?: @"",40);
        [rows addObject:[NSString stringWithFormat:@"%@%@ %@",NSStringFromClass(v.class),text.length?[NSString stringWithFormat:@"  \"%@\"",text]:@"",NSStringFromCGRect(v.frame)]];}
    [self list:LT(@"underFinger") items:rows choose:^(NSUInteger n){if(n<snapshot.count)[self chooseView:(__bridge UIView *)[snapshot pointerAtIndex:n]];}];
}
- (void)properties {
    UIView *v=self.selected;if(!v || !LESafeView(v))return;
    LELOG(@"open properties for %@",NSStringFromClass(v.class));
    MirsaLiveEditProperties *p=[[MirsaLiveEditProperties alloc] initWithEditor:self view:v];
    p.title=NSStringFromClass(v.class);
    if(self.navigation.presentingViewController)[self.navigation pushViewController:p animated:YES];
    else {
        self.navigation=[[UINavigationController alloc] initWithRootViewController:p];self.navigation.view.accessibilityIdentifier=[LEName stringByAppendingString:@".navigation"];self.navigation.navigationBar.tintColor=UIColor.systemPurpleColor;
        p.navigationItem.leftBarButtonItem=[[UIBarButtonItem alloc] initWithTitle:LT(@"done") style:UIBarButtonItemStyleDone target:self action:@selector(dismiss)];
        [self presentInspector:self.navigation];
    }
}
- (BOOL)matches:(NSDictionary *)e {
    if(![e[@"version"] isEqual:LEVersion()])return NO;
    NSMutableArray *queue=[NSMutableArray arrayWithObject:self.window];NSUInteger count=0;
    while(queue.count && count++<5000){UIView *v=queue.lastObject;[queue removeLastObject];if([self edit:e matchesView:v])return YES;[queue addObjectsFromArray:v.subviews];}return NO;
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
        if(i==0){[self exportEdits];return;}if(i==1){UIDocumentPickerViewController *p=[[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeJSON] asCopy:YES];p.delegate=self;[self presentInspector:p];return;}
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
    if([d writeToURL:u options:NSDataWritingAtomic|NSDataWritingFileProtectionComplete error:nil])LEShare([self inspectorPresenter],u);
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
    [self list:LT(@"advanced") items:@[LT(@"hierarchy"),LT(@"network"),LT(@"fileLog"),LT(@"files"),LT(@"defaults"),LT(@"keychain"),LT(@"coverage")] choose:^(NSUInteger n){
        if(n==0)[self hierarchy:self.window];if(n==1)[self networkMenu];if(n==2)[self fileLog];if(n==3){NSURL *root=[self activeRoot];if(root)[self files:root];else [self message:LT(@"protected")];}if(n==4)[self defaults];if(n==5)[self keychain];if(n==6)[self message:LT(@"limitations")];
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
    NSString *text=LEBoundString(LEText(v) ?: @"",40);
    [rows addObject:[NSString stringWithFormat:@"%@%@ %@%@%@",indent,NSStringFromClass(v.class),NSStringFromCGRect(v.frame),v.hidden?@" ○":@"",text.length?[NSString stringWithFormat:@"  \"%@\"",text]:@""]];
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
                    LEShare([self inspectorPresenter],copy);dispatch_after(dispatch_time(DISPATCH_TIME_NOW,300*NSEC_PER_SEC),dispatch_get_main_queue(),^{[NSFileManager.defaultManager removeItemAtURL:copy error:nil];});
                }return;}NSString *s=[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];[self secretMessage:s ?: LT(@"unsupported")];}];
        }];
    }];
}
// File-operation log: every intercepted NSFileManager call while logging is on.
- (void)fileLog {
    if(![self activeRoot]){[self message:LT(@"protected")];return;}
    BOOL on=atomic_load(&LEWantsFileLog);
    NSMutableArray *rows=[NSMutableArray arrayWithObject:on?LT(@"fileLogOn"):LT(@"fileLogOff")];
    NSArray *entries=[LEFileLogEntries copy] ?: @[];
    if(!entries.count)[rows addObject:LT(@"emptyLog")];
    for(NSDictionary *e in entries.reverseObjectEnumerator){
        NSDateFormatter *f=[NSDateFormatter new];f.dateFormat=@"HH:mm:ss";
        [rows addObject:[NSString stringWithFormat:@"%@  %@  %@",[f stringFromDate:e[@"time"]],e[@"method"],LEBoundString(e[@"path"],120)]];
    }
    [self list:LT(@"fileLog") items:rows replace:YES choose:^(NSUInteger n){
        if(n==0){atomic_store(&LEWantsFileLog,!on);[self fileLog];return;}
        if(!entries.count)return;
        NSDictionary *e=entries[entries.count-(n-1)-1];
        if(!e)return;
        NSDateFormatter *f=[NSDateFormatter new];f.dateFormat=@"HH:mm:ss";
        [self message:[NSString stringWithFormat:@"%@\n%@\n%@",e[@"method"],[f stringFromDate:e[@"time"]],e[@"path"]]];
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

@implementation MirsaLiveEditProperties {
    UIScrollView *_scroll;
    UIStackView *_stack;
    UITextView *_textEditor;
    UITextField *_placeholderField;
    UISlider *_alphaSlider;
    UISlider *_radiusSlider;
    UISlider *_sizeSlider;
    UILabel *_alphaValue;
    UILabel *_radiusValue;
    UILabel *_sizeValue;
    UISwitch *_hiddenSwitch;
    NSArray<UIButton *> *_fontButtons;
    UITextField *_frameX;
    UITextField *_frameY;
    UITextField *_frameW;
    UITextField *_frameH;
    UITextField *_bgHexField;
    UITextField *_textHexField;
}
- (instancetype)initWithEditor:(MirsaLiveEditController *)editor view:(UIView *)view {
    if((self=[super init])){ _editor=editor; _target=view; }
    return self;
}
- (UIColor *)cardColor { return [UIColor colorWithRed:.11 green:.08 blue:.17 alpha:1]; }
- (UIColor *)accentColor { return [UIColor colorWithRed:.49 green:.38 blue:1 alpha:1]; }
- (UILabel *)sectionLabel:(NSString *)text {
    UILabel *l=[UILabel new];l.text=text;l.textColor=UIColor.whiteColor;l.font=[UIFont systemFontOfSize:13 weight:UIFontWeightBold];
    return l;
}
- (UILabel *)noteLabel:(NSString *)text {
    UILabel *l=[UILabel new];l.text=text;l.textColor=[UIColor colorWithWhite:1 alpha:.55];l.font=[UIFont systemFontOfSize:12 weight:UIFontWeightRegular];l.numberOfLines=0;
    return l;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor=[UIColor colorWithRed:.07 green:.05 blue:.11 alpha:1];
    self.overrideUserInterfaceStyle=UIUserInterfaceStyleDark;
    UIView *target=self.target;
    if(!target){return;}
    _scroll=[[UIScrollView alloc] init];_scroll.translatesAutoresizingMaskIntoConstraints=NO;[self.view addSubview:_scroll];
    _stack=[[UIStackView alloc] init];_stack.axis=UILayoutConstraintAxisVertical;_stack.spacing=14;_stack.translatesAutoresizingMaskIntoConstraints=NO;[_scroll addSubview:_stack];
    [NSLayoutConstraint activateConstraints:@[
        [_scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [_scroll.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [_scroll.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor],
        [_stack.leadingAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.leadingAnchor constant:16],
        [_stack.trailingAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.trailingAnchor constant:-16],
        [_stack.topAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.topAnchor constant:12],
        [_stack.bottomAnchor constraintEqualToAnchor:_scroll.contentLayoutGuide.bottomAnchor constant:-16],
        [_stack.widthAnchor constraintEqualToAnchor:_scroll.frameLayoutGuide.widthAnchor constant:-32]]];
    [_stack addArrangedSubview:[self sectionLabel:NSStringFromClass(target.class)]];
    [_stack addArrangedSubview:[self noteLabel:NSStringFromCGRect(target.frame)]];
    NSMutableArray *pathParts=[NSMutableArray array];
    for(NSDictionary *part in LEPath(target))[pathParts addObject:part[@"class"]];
    [_stack addArrangedSubview:[self noteLabel:[pathParts componentsJoinedByString:@" > "]]];
    if(LETextView(target)){
        [_stack addArrangedSubview:[self sectionLabel:LT(@"text")]];
        UITextView *editor=[[UITextView alloc] init];editor.text=LEText(target) ?: @"";editor.textColor=UIColor.whiteColor;
        editor.backgroundColor=[self cardColor];editor.font=[UIFont systemFontOfSize:15 weight:UIFontWeightRegular];
        editor.layer.cornerRadius=10;editor.delegate=self;editor.textAlignment=NSTextAlignmentNatural;
        [editor.heightAnchor constraintEqualToConstant:110].active=YES;
        [_stack addArrangedSubview:editor];_textEditor=editor;
        if([target isKindOfClass:UITextField.class]){
            [_stack addArrangedSubview:[self sectionLabel:LT(@"placeholder")]];
            UITextField *field=[UITextField new];field.text=[(UITextField *)target placeholder] ?: @"";field.textColor=UIColor.whiteColor;
            field.backgroundColor=[self cardColor];field.layer.cornerRadius=10;field.leftView=[[UIView alloc] initWithFrame:CGRectMake(0,0,10,1)];field.leftViewMode=UITextFieldViewModeAlways;
            [field.heightAnchor constraintEqualToConstant:44].active=YES;
            [field addTarget:self action:@selector(placeholderChanged:) forControlEvents:UIControlEventEditingChanged];
            [field addTarget:self action:@selector(placeholderEnded:) forControlEvents:UIControlEventEditingDidEnd];
            [_stack addArrangedSubview:field];_placeholderField=field;
        }
        [_stack addArrangedSubview:[self sectionLabel:LT(@"textColor")]];
        UITextField *textHex=nil;
        [_stack addArrangedSubview:[self colorRowForKey:@"textColor" current:LETextColor(target) hexField:&textHex]];
        _textHexField=textHex;
        [_stack addArrangedSubview:[self sectionLabel:LT(@"fontName")]];
        [_stack addArrangedSubview:[self fontRow]];
    }
    [_stack addArrangedSubview:[self sectionLabel:LT(@"color")]];
    UITextField *bgHex=nil;
    [_stack addArrangedSubview:[self colorRowForKey:@"color" current:target.backgroundColor hexField:&bgHex]];
    _bgHexField=bgHex;
    if(LEFont(target)){
        [_stack addArrangedSubview:[self sectionLabel:LT(@"size")]];
        UISlider *sizeSlider=nil;UILabel *sizeValue=nil;
        [_stack addArrangedSubview:[self sliderRowForKey:@"size" value:LEFont(target).pointSize min:6 max:120 slider:&sizeSlider valueLabel:&sizeValue]];
        _sizeSlider=sizeSlider;_sizeValue=sizeValue;
    }
    [_stack addArrangedSubview:[self sectionLabel:LT(@"alpha")]];
    UISlider *alphaSlider=nil;UILabel *alphaValue=nil;
    [_stack addArrangedSubview:[self sliderRowForKey:@"alpha" value:target.alpha min:0 max:1 slider:&alphaSlider valueLabel:&alphaValue]];
    _alphaSlider=alphaSlider;_alphaValue=alphaValue;
    [_stack addArrangedSubview:[self sectionLabel:LT(@"radius")]];
    UISlider *radiusSlider=nil;UILabel *radiusValue=nil;
    [_stack addArrangedSubview:[self sliderRowForKey:@"radius" value:target.layer.cornerRadius min:0 max:100 slider:&radiusSlider valueLabel:&radiusValue]];
    _radiusSlider=radiusSlider;_radiusValue=radiusValue;
    [_stack addArrangedSubview:[self sectionLabel:LT(@"hide")]];
    UISwitch *hideSwitch=[UISwitch new];hideSwitch.on=target.hidden;hideSwitch.onTintColor=[self accentColor];
    [hideSwitch addTarget:self action:@selector(hiddenChanged:) forControlEvents:UIControlEventValueChanged];
    [_stack addArrangedSubview:hideSwitch];_hiddenSwitch=hideSwitch;
    if(CGAffineTransformIsIdentity(target.transform)){
        [_stack addArrangedSubview:[self sectionLabel:LT(@"frame")]];
        [_stack addArrangedSubview:[self frameRow]];
    }
    [_stack addArrangedSubview:[self sectionLabel:LT(@"menu")]];
    [_stack addArrangedSubview:[self navRow]];
    UIButton *reset=[UIButton buttonWithType:UIButtonTypeSystem];
    [reset setTitle:LT(@"reset") forState:UIControlStateNormal];[reset setTitleColor:UIColor.systemRedColor forState:UIControlStateNormal];
    reset.titleLabel.font=[UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];reset.backgroundColor=[self cardColor];reset.layer.cornerRadius=10;
    [reset.heightAnchor constraintEqualToConstant:44].active=YES;
    [reset addTarget:self action:@selector(resetTapped) forControlEvents:UIControlEventTouchUpInside];
    [_stack addArrangedSubview:reset];
    UIButton *resetAll=[UIButton buttonWithType:UIButtonTypeSystem];
    [resetAll setTitle:LT(@"resetAll") forState:UIControlStateNormal];
    [resetAll setTitleColor:UIColor.systemRedColor forState:UIControlStateNormal];
    [resetAll.heightAnchor constraintEqualToConstant:44].active=YES;
    [resetAll addTarget:self action:@selector(resetScreenTapped) forControlEvents:UIControlEventTouchUpInside];
    [_stack addArrangedSubview:resetAll];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    if(!self.target){[self.navigationController popViewControllerAnimated:NO];return;}
    self.editor.selected=self.target;
}
- (UIView *)sliderRowForKey:(NSString *)key value:(double)value min:(double)min max:(double)max slider:(UISlider **)sliderOut valueLabel:(UILabel **)labelOut {
    UIStackView *row=[[UIStackView alloc] init];row.axis=UILayoutConstraintAxisHorizontal;row.spacing=10;row.alignment=UIStackViewAlignmentCenter;
    UISlider *slider=[UISlider new];slider.minimumValue=min;slider.maximumValue=max;slider.value=value;slider.accessibilityIdentifier=key;
    slider.minimumTrackTintColor=[self accentColor];
    [slider addTarget:self action:@selector(sliderChanged:) forControlEvents:UIControlEventValueChanged];
    [slider addTarget:self action:@selector(sliderEnded:) forControlEvents:UIControlEventTouchUpInside|UIControlEventTouchUpOutside|UIControlEventTouchCancel];
    UILabel *valueLabel=[UILabel new];valueLabel.textColor=UIColor.whiteColor;valueLabel.font=[UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightRegular];
    valueLabel.text=[self sliderTextForKey:key value:value];
    [row addArrangedSubview:slider];[row addArrangedSubview:valueLabel];
    [valueLabel.widthAnchor constraintEqualToConstant:52].active=YES;
    *sliderOut=slider;*labelOut=valueLabel;
    return row;
}
- (NSString *)sliderTextForKey:(NSString *)key value:(double)value {
    if([key isEqual:@"alpha"])return [NSString stringWithFormat:@"%.2f",value];
    return [NSString stringWithFormat:@"%.0f",value];
}
- (void)sliderChanged:(UISlider *)slider {
    UIView *target=self.target;if(!target)return;
    NSString *key=slider.accessibilityIdentifier;
    UILabel *label=[key isEqual:@"alpha"]?_alphaValue:[key isEqual:@"radius"]?_radiusValue:_sizeValue;
    label.text=[self sliderTextForKey:key value:slider.value];
    [self.editor previewChange:key value:@(slider.value) view:target];
}
- (void)sliderEnded:(UISlider *)slider {
    UIView *target=self.target;if(!target)return;
    [self.editor change:slider.accessibilityIdentifier value:@(slider.value) view:target];
}
- (void)hiddenChanged:(UISwitch *)s {
    UIView *target=self.target;if(!target)return;
    [self.editor change:@"hidden" value:@(s.on) view:target];
}
- (UIView *)colorRowForKey:(NSString *)key current:(UIColor *)current hexField:(UITextField **)fieldOut {
    UIStackView *column=[[UIStackView alloc] init];column.axis=UILayoutConstraintAxisVertical;column.spacing=10;
    UIStackView *swatches=[[UIStackView alloc] init];swatches.axis=UILayoutConstraintAxisHorizontal;swatches.spacing=8;swatches.distribution=UIStackViewDistributionFillEqually;
    NSArray *palette=@[UIColor.whiteColor,UIColor.blackColor,UIColor.systemRedColor,UIColor.systemGreenColor,UIColor.systemBlueColor,UIColor.systemYellowColor,UIColor.systemPurpleColor,UIColor.systemOrangeColor,UIColor.systemGrayColor,UIColor.clearColor];
    for(UIColor *color in palette){
        UIButton *swatch=[UIButton buttonWithType:UIButtonTypeCustom];swatch.backgroundColor=color;
        swatch.layer.cornerRadius=14;swatch.layer.borderWidth=1;swatch.layer.borderColor=[UIColor colorWithWhite:1 alpha:.35].CGColor;
        swatch.accessibilityIdentifier=key;
        [swatch.heightAnchor constraintEqualToConstant:28].active=YES;
        [swatch addTarget:self action:@selector(swatchTapped:) forControlEvents:UIControlEventTouchUpInside];
        [swatches addArrangedSubview:swatch];
    }
    [column addArrangedSubview:swatches];
    UIStackView *hexRow=[[UIStackView alloc] init];hexRow.axis=UILayoutConstraintAxisHorizontal;hexRow.spacing=8;
    UITextField *hex=[UITextField new];hex.text=LEHexFromColor(current);hex.textColor=UIColor.whiteColor;hex.backgroundColor=[self cardColor];
    hex.layer.cornerRadius=10;hex.leftView=[[UIView alloc] initWithFrame:CGRectMake(0,0,10,1)];hex.leftViewMode=UITextFieldViewModeAlways;
    hex.placeholder=@"RRGGBB";hex.autocapitalizationType=UITextAutocapitalizationTypeAllCharacters;hex.accessibilityIdentifier=key;
    [hex.heightAnchor constraintEqualToConstant:40].active=YES;
    UIButton *apply=[UIButton buttonWithType:UIButtonTypeSystem];[apply setTitle:LT(@"apply") forState:UIControlStateNormal];
    [apply setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];apply.backgroundColor=[self accentColor];apply.layer.cornerRadius=10;
    [apply.widthAnchor constraintEqualToConstant:76].active=YES;
    [apply addTarget:self action:@selector(hexApply:) forControlEvents:UIControlEventTouchUpInside];
    [hexRow addArrangedSubview:hex];[hexRow addArrangedSubview:apply];
    [column addArrangedSubview:hexRow];
    *fieldOut=hex;
    return column;
}
- (void)swatchTapped:(UIButton *)swatch {
    UIView *target=self.target;if(!target)return;
    NSString *key=swatch.accessibilityIdentifier;
    [self.editor change:key value:LERGBA(swatch.backgroundColor) view:target];
    UITextField *field=[key isEqual:@"textColor"]?_textHexField:_bgHexField;
    field.text=LEHexFromColor(swatch.backgroundColor);
}
- (void)hexApply:(UIButton *)button {
    UIView *target=self.target;if(!target)return;
    UIStackView *row=(UIStackView *)button.superview;
    UITextField *hex=nil;
    for(UIView *item in row.arrangedSubviews)if([item isKindOfClass:UITextField.class])hex=(UITextField *)item;
    if(!hex)return;
    UIColor *color=LEColorFromHex(hex.text);
    if(!color){[self.editor message:LT(@"invalid")];return;}
    [self.editor change:hex.accessibilityIdentifier value:LERGBA(color) view:target];
}
- (UIView *)fontRow {
    UIStackView *row=[[UIStackView alloc] init];row.axis=UILayoutConstraintAxisHorizontal;row.spacing=8;row.distribution=UIStackViewDistributionFillEqually;
    NSArray *designs=@[@"system",@"bold",@"mono",@"serif",@"rounded"];
    NSArray *titles=@[LT(@"fontSystem"),LT(@"fontBold"),LT(@"fontMono"),LT(@"fontSerif"),LT(@"fontRounded")];
    NSMutableArray *buttons=[NSMutableArray array];
    for(NSUInteger i=0;i<designs.count;i++){
        UIButton *b=[UIButton buttonWithType:UIButtonTypeSystem];[b setTitle:titles[i] forState:UIControlStateNormal];
        [b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];b.titleLabel.font=[UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
        b.backgroundColor=[self cardColor];b.layer.cornerRadius=10;b.accessibilityIdentifier=designs[i];
        [b.heightAnchor constraintEqualToConstant:40].active=YES;
        [b addTarget:self action:@selector(fontTapped:) forControlEvents:UIControlEventTouchUpInside];
        [row addArrangedSubview:b];[buttons addObject:b];
    }
    _fontButtons=buttons;
    return row;
}
- (void)fontTapped:(UIButton *)button {
    UIView *target=self.target;if(!target)return;
    [self.editor change:@"fontName" value:button.accessibilityIdentifier view:target];
    for(UIButton *b in _fontButtons)b.backgroundColor=(b==button?[self accentColor]:[self cardColor]);
}
- (UIView *)frameRow {
    UIView *target=self.target;
    UIStackView *row=[[UIStackView alloc] init];row.axis=UILayoutConstraintAxisHorizontal;row.spacing=8;row.distribution=UIStackViewDistributionFillEqually;
    NSArray *values=@[@(target.frame.origin.x),@(target.frame.origin.y),@(target.frame.size.width),@(target.frame.size.height)];
    NSMutableArray *fields=[NSMutableArray array];
    for(NSNumber *number in values){
        UITextField *field=[UITextField new];field.text=[NSString stringWithFormat:@"%g",[number doubleValue]];field.textColor=UIColor.whiteColor;
        field.backgroundColor=[self cardColor];field.layer.cornerRadius=10;field.textAlignment=NSTextAlignmentCenter;field.keyboardType=UIKeyboardTypeNumbersAndPunctuation;
        [field.heightAnchor constraintEqualToConstant:40].active=YES;
        [row addArrangedSubview:field];[fields addObject:field];
    }
    _frameX=fields[0];_frameY=fields[1];_frameW=fields[2];_frameH=fields[3];
    UIButton *apply=[UIButton buttonWithType:UIButtonTypeSystem];[apply setTitle:LT(@"apply") forState:UIControlStateNormal];
    [apply setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];apply.backgroundColor=[self accentColor];apply.layer.cornerRadius=10;
    [apply.widthAnchor constraintEqualToConstant:64].active=YES;
    [apply addTarget:self action:@selector(frameApply:) forControlEvents:UIControlEventTouchUpInside];
    [row addArrangedSubview:apply];
    return row;
}
- (void)frameApply:(UIButton *)button {
    (void)button;UIView *target=self.target;if(!target)return;
    NSArray *fields=@[_frameX,_frameY,_frameW,_frameH];NSMutableArray *f=[NSMutableArray array];BOOL valid=YES;
    for(UITextField *field in fields){NSScanner *scan=[NSScanner scannerWithString:field.text ?: @""];double x=0;if(![scan scanDouble:&x] || !scan.isAtEnd || !isfinite(x) || fabs(x)>100000){valid=NO;break;}[f addObject:@(x)];}
    if(valid && [f[2] doubleValue]>=0 && [f[3] doubleValue]>=0)[self.editor change:@"frame" value:f view:target];
    else [self.editor message:LT(@"invalid")];
}
- (UIView *)navRow {
    UIView *target=self.target;
    UIStackView *row=[[UIStackView alloc] init];row.axis=UILayoutConstraintAxisHorizontal;row.spacing=8;row.distribution=UIStackViewDistributionFillEqually;
    NSMutableArray *items=[NSMutableArray array];
    if(target.superview && target.superview!=self.editor.window && LESafeView(target.superview))[items addObject:@[@"parent",LT(@"parent")]];
    if(target.subviews.count)[items addObject:@[@"children",LT(@"children")]];
    [items addObject:@[@"metadata",LT(@"metadata")]];
    for(NSArray *item in items){
        UIButton *b=[UIButton buttonWithType:UIButtonTypeSystem];[b setTitle:item[1] forState:UIControlStateNormal];
        [b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];b.titleLabel.font=[UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
        b.backgroundColor=[self cardColor];b.layer.cornerRadius=10;b.accessibilityIdentifier=item[0];
        [b.heightAnchor constraintEqualToConstant:40].active=YES;
        [b addTarget:self action:@selector(navTapped:) forControlEvents:UIControlEventTouchUpInside];
        [row addArrangedSubview:b];
    }
    return row;
}
- (void)navTapped:(UIButton *)button {
    UIView *target=self.target;if(!target)return;
    NSString *key=button.accessibilityIdentifier;
    if([key isEqual:@"parent"])[self.editor chooseView:target.superview];
    else if([key isEqual:@"children"])[self.editor hierarchy:target];
    else [self.editor metadata:target];
}
- (void)resetTapped {
    UIView *target=self.target;if(!target)return;
    self.resetting=YES;[self.view endEditing:YES];
    [self.editor resetView:target];
    [self.navigationController popViewControllerAnimated:YES];
}
- (void)resetScreenTapped {
    UIView *target=self.target;if(!target)return;
    [self.editor confirm:LT(@"resetAll") completion:^{self.resetting=YES;[self.view endEditing:YES];[self.editor resetScreen:target];[self.navigationController popViewControllerAnimated:YES];}];
}
- (void)textViewDidChange:(UITextView *)textView {
    if(self.resetting)return;
    UIView *target=self.target;if(!target)return;
    if(textView.text.length<=2000)[self.editor previewChange:@"text" value:textView.text view:target];
}
- (void)textViewDidEndEditing:(UITextView *)textView {
    if(self.resetting)return;
    UIView *target=self.target;if(!target)return;
    if(textView.text.length<=2000)[self.editor change:@"text" value:textView.text view:target];
}
- (void)placeholderChanged:(UITextField *)field {
    UIView *target=self.target;if(!target)return;
    if(field.text.length<=2000)[self.editor previewChange:@"placeholder" value:field.text view:target];
}
- (void)placeholderEnded:(UITextField *)field {
    UIView *target=self.target;if(!target)return;
    if(field.text.length<=2000)[self.editor change:@"placeholder" value:field.text view:target];
}
@end

// File-operation log: chain the concrete NSFileManager methods once, mirroring
// the network capture pattern. Reads only, no mutation of any call.
static NSArray *(*LEOrigFileContents)(id,SEL,NSString *,NSError **);
static BOOL (*LEOrigFileCreate)(id,SEL,NSString *,NSData *,NSDictionary *);
static BOOL (*LEOrigFileRemove)(id,SEL,NSString *,NSError **);
static BOOL (*LEOrigFileCopy)(id,SEL,NSString *,NSString *,NSError **);
static BOOL (*LEOrigFileMove)(id,SEL,NSString *,NSString *,NSError **);
static NSArray *LEFileContents(id self,SEL cmd,NSString *path,NSError **error) {
    NSArray *result=LEOrigFileContents?LEOrigFileContents(self,cmd,path,error):nil;
    LEFileLogNote(@"contents",path);return result;
}
static BOOL LEFileCreate(id self,SEL cmd,NSString *path,NSData *data,NSDictionary *attr) {
    BOOL result=LEOrigFileCreate?LEOrigFileCreate(self,cmd,path,data,attr):NO;
    LEFileLogNote(@"create",path);return result;
}
static BOOL LEFileRemove(id self,SEL cmd,NSString *path,NSError **error) {
    BOOL result=LEOrigFileRemove?LEOrigFileRemove(self,cmd,path,error):NO;
    LEFileLogNote(@"remove",path);return result;
}
static BOOL LEFileCopy(id self,SEL cmd,NSString *src,NSString *dst,NSError **error) {
    BOOL result=LEOrigFileCopy?LEOrigFileCopy(self,cmd,src,dst,error):NO;
    LEFileLogNote(@"copy",src);LEFileLogNote(@"copy",dst);return result;
}
static BOOL LEFileMove(id self,SEL cmd,NSString *src,NSString *dst,NSError **error) {
    BOOL result=LEOrigFileMove?LEOrigFileMove(self,cmd,src,dst,error):NO;
    LEFileLogNote(@"move",src);LEFileLogNote(@"move",dst);return result;
}
static void LEInstallFileMethod(Class cls,SEL sel,IMP replacement,IMP *original) {
    Method method=class_getInstanceMethod(cls,sel);
    if(!method)return;
    IMP old=method_getImplementation(method);
    if(old==replacement)return;
    *original=old;
    class_addMethod(cls,sel,replacement,method_getTypeEncoding(method));
    if(class_getMethodImplementation(cls,sel)!=replacement)class_replaceMethod(cls,sel,replacement,method_getTypeEncoding(method));
}
static void LEInstallFileLog(void) {
    Class cls=object_getClass(NSFileManager.defaultManager);
    LEInstallFileMethod(cls,@selector(contentsOfDirectoryAtPath:error:),(IMP)LEFileContents,(IMP *)&LEOrigFileContents);
    LEInstallFileMethod(cls,@selector(createFileAtPath:contents:attributes:),(IMP)LEFileCreate,(IMP *)&LEOrigFileCreate);
    LEInstallFileMethod(cls,@selector(removeItemAtPath:error:),(IMP)LEFileRemove,(IMP *)&LEOrigFileRemove);
    LEInstallFileMethod(cls,@selector(copyItemAtPath:toPath:error:),(IMP)LEFileCopy,(IMP *)&LEOrigFileCopy);
    LEInstallFileMethod(cls,@selector(moveItemAtPath:toPath:error:),(IMP)LEFileMove,(IMP *)&LEOrigFileMove);
}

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
static void (*LETableReuse)(id,SEL);
static void (*LECollectionReuse)(id,SEL);
static void LETablePrepare(id cell,SEL cmd){[LE retireCell:cell];if(LETableReuse)LETableReuse(cell,cmd);}
static void LECollectionPrepare(id cell,SEL cmd){[LE retireCell:cell];if(LECollectionReuse)LECollectionReuse(cell,cmd);}
static void LEInstallReuseGuards(void){
    LEInstallFileMethod(UITableViewCell.class,@selector(prepareForReuse),(IMP)LETablePrepare,(IMP *)&LETableReuse);
    LEInstallFileMethod(UICollectionViewCell.class,@selector(prepareForReuse),(IMP)LECollectionPrepare,(IMP *)&LECollectionReuse);
}
#ifndef LE_TESTING
__attribute__((constructor)) static void LEStart(void) {
    Dl_info info;const char *image=dladdr((const void *)&LEStart,&info) && info.dli_fname?info.dli_fname:"?";
    NSString *config=[NSBundle.mainBundle pathForResource:@"MirsaLiveEdit" ofType:@"plist"];
    LELOG(@"constructor: dylib loaded from %s into %@ (%@), config=%@, main thread=%d",image,NSBundle.mainBundle.bundleIdentifier,LEVersion(),config?@"found":@"MISSING",[NSThread isMainThread]);
    dispatch_async(dispatch_get_main_queue(),^{
        LELOG(@"main queue running: starting controller (app state=%ld)",(long)UIApplication.sharedApplication.applicationState);
        LE=[MirsaLiveEditController new];
        LEInstallFileLog();
        LEInstallReuseGuards();
        Class cls=object_getClass(NSURLSession.sharedSession);SEL sel=@selector(dataTaskWithRequest:completionHandler:);
        Method method=class_getInstanceMethod(cls,sel);
        if(method){IMP old=method_getImplementation(method);LEDataTask=(void *)old;if(old!=(IMP)LETask){class_addMethod(cls,sel,(IMP)LETask,method_getTypeEncoding(method));if(class_getMethodImplementation(cls,sel)!=(IMP)LETask)class_replaceMethod(cls,sel,(IMP)LETask,method_getTypeEncoding(method));}}
        LELOG(@"hooks installed: fileLog=ok network=%@ on %@",method?@"ok":@"missing",NSStringFromClass(cls));
        // First pass right away instead of waiting a full timer tick.
        dispatch_async(dispatch_get_main_queue(),^{[LE refresh];});
    });
}

#endif
#include "Strings.inc"
