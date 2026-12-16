#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <sys/stat.h>

static NSMutableArray *MIRequests;
static NSObject *MILock;
static BOOL MIBusy;
static NSURL *MILatest;
static NSMutableSet *MIHooked;
static const NSUInteger MIMaxNodes = 12000;
// Drop userinfo, fragment and the complete query, not merely known secret names.
static NSString *MISafeURL(NSURL *url) {
    if (!url) return @"";
    NSURLComponents *c = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    if (![@[@"https",@"http"] containsObject:c.scheme.lowercaseString]) return @"[non-http URL omitted]";
    c.user=nil; c.password=nil; c.query=nil; c.fragment=nil;
    NSMutableArray *parts=[NSMutableArray array];
    for (NSString *p in c.percentEncodedPath.pathComponents) {
        // Keep route names, omit numeric IDs and opaque/token-like path segments.
        NSSet *routes=[NSSet setWithArray:@[@"/",@"api",@"aweme",@"v1",@"v2",@"v3",@"v4",@"feed",@"item",@"list",@"detail",@"user",@"profile",@"comment",@"comments",@"search",@"video",@"play",@"download",@"upload",@"music",@"settings",@"recommend",@"foryou",@"following",@"login",@"logout",@"passport",@"auth"]];
        [parts addObject:[routes containsObject:p.lowercaseString] ? p : @"_redacted_"];
    }
    c.percentEncodedPath=[NSString pathWithComponents:parts];
    return c.string ?: @"";
}
static void MIRecord(NSURLRequest *r) {
    if (!r.URL) return;
    NSDictionary *entry=@{@"url":MISafeURL(r.URL), @"method":r.HTTPMethod ?: @"GET",
      @"time":@([[NSDate date] timeIntervalSince1970])};
    @synchronized(MILock) {
        [MIRequests addObject:entry];
        if (MIRequests.count>300) [MIRequests removeObjectAtIndex:0];
    }
}
@interface NSURLSession (MirsaInspector)
- (NSURLSessionDataTask *)mi_dataRequest:(NSURLRequest *)r;
- (NSURLSessionDataTask *)mi_dataRequest:(NSURLRequest *)r completion:(void (^)(NSData *,NSURLResponse *,NSError *))b;
- (NSURLSessionDataTask *)mi_dataURL:(NSURL *)u;
- (NSURLSessionDataTask *)mi_dataURL:(NSURL *)u completion:(void (^)(NSData *,NSURLResponse *,NSError *))b;
- (NSURLSessionDownloadTask *)mi_downloadRequest:(NSURLRequest *)r;
- (NSURLSessionDownloadTask *)mi_downloadURL:(NSURL *)u;
@end
@implementation NSURLSession (MirsaInspector)
- (NSURLSessionDataTask *)mi_dataRequest:(NSURLRequest *)r { MIRecord(r); return [self mi_dataRequest:r]; }
- (NSURLSessionDataTask *)mi_dataRequest:(NSURLRequest *)r completion:(void (^)(NSData *,NSURLResponse *,NSError *))b { MIRecord(r); return [self mi_dataRequest:r completion:b]; }
- (NSURLSessionDataTask *)mi_dataURL:(NSURL *)u { if(u) MIRecord([NSURLRequest requestWithURL:u]); return [self mi_dataURL:u]; }
- (NSURLSessionDataTask *)mi_dataURL:(NSURL *)u completion:(void (^)(NSData *,NSURLResponse *,NSError *))b { if(u) MIRecord([NSURLRequest requestWithURL:u]); return [self mi_dataURL:u completion:b]; }
- (NSURLSessionDownloadTask *)mi_downloadRequest:(NSURLRequest *)r { MIRecord(r); return [self mi_downloadRequest:r]; }
- (NSURLSessionDownloadTask *)mi_downloadURL:(NSURL *)u { if(u) MIRecord([NSURLRequest requestWithURL:u]); return [self mi_downloadURL:u]; }
@end
static void MIHook(Class cls, SEL original, SEL replacement) {
    Method m=class_getInstanceMethod(cls,original), n=class_getInstanceMethod(NSURLSession.class,replacement);
    if(!m || !n) return;
    // Each concrete session class receives its own original alias, avoiding mutation of its superclass.
    IMP originalIMP=method_getImplementation(m);
    IMP replacementIMP=method_getImplementation(n);
    if(originalIMP==method_getImplementation(n)) return;
    if(!class_addMethod(cls,replacement,originalIMP,method_getTypeEncoding(m))) {
        // Base category already owns this alias.
        if(cls!=NSURLSession.class) return;
        class_replaceMethod(cls,replacement,originalIMP,method_getTypeEncoding(m));
    }
    class_replaceMethod(cls,original,replacementIMP,method_getTypeEncoding(m));
}
static NSDictionary *MIClass(Class cls) {
    NSMutableDictionary *d=[@{@"class":NSStringFromClass(cls),@"superclass":NSStringFromClass(class_getSuperclass(cls)) ?: @""} mutableCopy];
    NSMutableArray *methods=[NSMutableArray array], *ivars=[NSMutableArray array], *props=[NSMutableArray array];
    for(int meta=0;meta<2;meta++) {
        unsigned int count=0; Method *list=class_copyMethodList(meta?object_getClass(cls):cls,&count);
        for(unsigned int i=0;i<count;i++) [methods addObject:@{@"selector":NSStringFromSelector(method_getName(list[i])),@"kind":meta?@"+":@"-",@"types":@(method_getTypeEncoding(list[i]) ?: "")}];
        free(list);
    }
    unsigned int count=0; Ivar *il=class_copyIvarList(cls,&count);
    for(unsigned int i=0;i<count;i++) [ivars addObject:@{@"name":@(ivar_getName(il[i]) ?: ""),@"type":@(ivar_getTypeEncoding(il[i]) ?: "")}];
    free(il); objc_property_t *pl=class_copyPropertyList(cls,&count);
    for(unsigned int i=0;i<count;i++) [props addObject:@{@"name":@(property_getName(pl[i]) ?: ""),@"attributes":@(property_getAttributes(pl[i]) ?: "")}];
    free(pl); d[@"methods"]=methods;d[@"ivars"]=ivars;d[@"properties"]=props; return d;
}
static NSString *MIText(NSString *s) { return s.length>512 ? [[s substringToIndex:512] stringByAppendingString:@"…"] : (s ?: @""); }
// Select by loaded image ownership, never by product-specific class prefixes.
__attribute__((visibility("default"))) NSArray *MICollectedClasses(void) {
    NSString *bundleRoot=[NSBundle.mainBundle.bundlePath stringByAppendingString:@"/"];
    NSMutableSet<NSString *> *names=[NSMutableSet set];
    unsigned int imageCount=0;
    const char **images=objc_copyImageNames(&imageCount);
    for(unsigned int i=0;i<imageCount;i++){
        NSString *image=[NSString stringWithUTF8String:images[i]];
        if(![image hasPrefix:bundleRoot])continue;
        unsigned int n=0;const char **imageNames=objc_copyClassNamesForImage(images[i],&n);
        for(unsigned int j=0;j<n;j++)if(imageNames[j])[names addObject:[NSString stringWithUTF8String:imageNames[j]]];
        free(imageNames);
    }
    free(images);
    unsigned int count=0;Class *list=objc_copyClassList(&count);
    for(unsigned int i=0;i<count;i++){
        const char *image=class_getImageName(list[i]);
        if(image && [[NSString stringWithUTF8String:image] hasPrefix:bundleRoot]){
            const char *name=class_getName(list[i]);
            if(name)[names addObject:[NSString stringWithUTF8String:name]];
        }
    }
    free(list);
    NSMutableArray *result=[NSMutableArray array];
    for(NSString *name in [[names allObjects] sortedArrayUsingSelector:@selector(compare:)]){
        Class cls=objc_getClass(name.UTF8String);
        if(!cls)cls=NSClassFromString(name);
        if(cls){
            NSMutableDictionary *entry=[MIClass(cls) mutableCopy];
            entry[@"runtimeName"]=name;
            entry[@"image"]=[NSString stringWithUTF8String:class_getImageName(cls) ?: ""];
            [result addObject:entry];
        }
    }
    return result;
}
static NSDictionary *MIView(UIView *v,NSUInteger depth,NSUInteger *nodes,BOOL privateAncestor) {
    if(depth>60 || ++*nodes>MIMaxNodes) return @{@"truncated":@YES};
    BOOL editable=privateAncestor || [v isKindOfClass:UITextField.class] || [v isKindOfClass:UITextView.class];
    NSMutableDictionary *d=[@{@"class":NSStringFromClass(v.class),@"frame":NSStringFromCGRect(v.frame),@"hidden":@(v.hidden),@"alpha":@(v.alpha)} mutableCopy];
    d[@"accessibilityLabel"]=editable?@"[editable redacted]":MIText(v.accessibilityLabel);
    d[@"text"]=editable?@"[editable redacted]":([v isKindOfClass:UILabel.class]?MIText(((UILabel *)v).text):([v isKindOfClass:UIButton.class]?MIText(((UIButton *)v).currentTitle):@""));
    NSMutableArray *children=[NSMutableArray array];
    for(UIView *sub in v.subviews) {if(*nodes>=MIMaxNodes){d[@"truncated"]=@YES;break;} [children addObject:MIView(sub,depth+1,nodes,editable)];}
    d[@"subviews"]=children; return d;
}
static NSDictionary *MIVC(UIViewController *vc,NSHashTable *seen,NSUInteger depth) {
    if(!vc || depth>60 || [seen containsObject:vc]) return @{};
    [seen addObject:vc]; NSMutableArray *children=[NSMutableArray array];
    for(UIViewController *child in vc.childViewControllers) [children addObject:MIVC(child,seen,depth+1)];
    NSMutableDictionary *d=[@{@"class":NSStringFromClass(vc.class),@"children":children,@"viewLoaded":@(vc.isViewLoaded)} mutableCopy];
    if(vc.presentedViewController) d[@"presented"]=MIVC(vc.presentedViewController,seen,depth+1);
    return d;
}
static NSArray<UIWindow *> *MIWindows(void) {
    NSMutableArray *a=[NSMutableArray array];
    for(UIScene *scene in UIApplication.sharedApplication.connectedScenes)
        if([scene isKindOfClass:UIWindowScene.class] && scene.activationState==UISceneActivationStateForegroundActive)
            [a addObjectsFromArray:((UIWindowScene *)scene).windows];
    return a;
}
@interface MirsaInspector : NSObject <UIGestureRecognizerDelegate>
+ (instancetype)shared;
- (void)collect;
- (void)share:(UIButton *)sender;
@end
@implementation MirsaInspector
+ (instancetype)shared { static MirsaInspector *x;static dispatch_once_t once;dispatch_once(&once,^{x=[self new];});return x; }
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {return YES;}
- (void)install {
    for(UIWindow *w in MIWindows()) {
        if(objc_getAssociatedObject(w,@selector(install))) continue;
        UILongPressGestureRecognizer *g=[[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(gesture:)];
        g.numberOfTouchesRequired=3;g.minimumPressDuration=1.2;g.cancelsTouchesInView=NO;g.delaysTouchesBegan=NO;g.delegate=self;
        [w addGestureRecognizer:g];objc_setAssociatedObject(w,@selector(install),@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}
- (void)gesture:(UILongPressGestureRecognizer *)g {if(g.state==UIGestureRecognizerStateBegan)[self collect];}
- (void)share:(UIButton *)sender {
    if(!MILatest) return;
    UIViewController *vc=sender.window.rootViewController;
    while(vc.presentedViewController)vc=vc.presentedViewController;
    if(!vc)return;
    UIActivityViewController *sheet=[[UIActivityViewController alloc] initWithActivityItems:@[MILatest] applicationActivities:nil];
    sheet.popoverPresentationController.sourceView=sender;
    sheet.popoverPresentationController.sourceRect=sender.bounds;
    [vc presentViewController:sheet animated:YES completion:nil];
}
- (void)toast:(BOOL)success {
    UIWindow *w=nil; for(UIWindow *candidate in MIWindows()) if(candidate.isKeyWindow){w=candidate;break;}
    if(!w) return;
    UIButton *b=[UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:success?@"تم الجمع   •   مشاركة":@"تعذّر حفظ التقرير" forState:UIControlStateNormal];
    b.backgroundColor=[UIColor colorWithWhite:0.08 alpha:0.96];[b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    b.titleLabel.font=[UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    b.layer.cornerRadius=16;b.frame=CGRectMake((w.bounds.size.width-240)/2,w.safeAreaInsets.top+12,240,48);
    b.autoresizingMask=UIViewAutoresizingFlexibleLeftMargin|UIViewAutoresizingFlexibleRightMargin;
    if(success)[b addTarget:self action:@selector(share:) forControlEvents:UIControlEventTouchUpInside];
    [w addSubview:b];dispatch_after(dispatch_time(DISPATCH_TIME_NOW,12*NSEC_PER_SEC),dispatch_get_main_queue(),^{[b removeFromSuperview];});
}
- (void)collect {
    if(MIBusy)return; MIBusy=YES;
    NSMutableArray *windows=[NSMutableArray array];NSUInteger nodes=0;
    for(UIWindow *w in MIWindows()) {
        @try { [windows addObject:@{@"view":MIView(w,0,&nodes,NO),@"controllers":MIVC(w.rootViewController,[NSHashTable weakObjectsHashTable],0)}]; } @catch(NSException *e) { [windows addObject:@{@"error":@"view getter threw exception"}]; }
    }
    NSDictionary *info=NSBundle.mainBundle.infoDictionary;
    NSDictionary *bundle=@{@"identifier":NSBundle.mainBundle.bundleIdentifier ?: @"",@"name":info[@"CFBundleDisplayName"] ?: info[@"CFBundleName"] ?: @"",@"version":info[@"CFBundleShortVersionString"] ?: @"",@"build":info[@"CFBundleVersion"] ?: @""};
    NSArray *requests; @synchronized(MILock){requests=[MIRequests copy];}
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{
        @autoreleasepool {
            NSArray *classes=MICollectedClasses();
            NSDictionary *report=@{@"schema":@"mirsa.inspector.v2",@"time":@([[NSDate date] timeIntervalSince1970]),@"bundle":bundle,@"classes":classes,@"windows":windows,@"recentRequests":requests,@"privacy":@"Local only. Query, fragment, URL userinfo and opaque path components omitted. Editable fields omitted. Visible labels may contain personal data. Review before sharing.",@"networkCoverage":@"NSURLSession data/download task factory calls; no bodies, headers, cookies or credentials. Other networking stacks and upload tasks are not observed. Internal delegation may produce duplicates."};
            NSError *error=nil;NSData *data=[NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:&error];
            NSURL *dir=[[[NSFileManager defaultManager] URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject URLByAppendingPathComponent:@"MirsaInspector" isDirectory:YES];
            BOOL ok=data && [[NSFileManager defaultManager] createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:@{NSFileProtectionKey:NSFileProtectionCompleteUntilFirstUserAuthentication} error:&error];
            NSURL *file=[dir URLByAppendingPathComponent:@"MirsaInspector.json"];
            if(ok)ok=[data writeToURL:file options:NSDataWritingAtomic|NSDataWritingFileProtectionCompleteUntilFirstUserAuthentication error:&error];
            if(ok) [file setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
            dispatch_async(dispatch_get_main_queue(),^{if(ok)MILatest=file;MIBusy=NO;[self toast:ok];});
        }
    });
}
@end
__attribute__((constructor)) static void MIStart(void) {
    @autoreleasepool {
        // Explicit injection enables collection even when a container changes the host bundle identifier.
        MILock=[NSObject new];MIRequests=[NSMutableArray array];MIHooked=[NSMutableSet set];
        // Hook concrete session class before base; collect actual IMPs before any base mutation.
        Class concrete=[NSURLSession.sharedSession class];
        NSArray *pairs=@[
          @[@"dataTaskWithRequest:",@"mi_dataRequest:"],
          @[@"dataTaskWithRequest:completionHandler:",@"mi_dataRequest:completion:"],
          @[@"dataTaskWithURL:",@"mi_dataURL:"],
          @[@"dataTaskWithURL:completionHandler:",@"mi_dataURL:completion:"],
          @[@"downloadTaskWithRequest:",@"mi_downloadRequest:"],
          @[@"downloadTaskWithURL:",@"mi_downloadURL:"]];
        for(NSArray *p in pairs) MIHook(concrete,NSSelectorFromString(p[0]),NSSelectorFromString(p[1]));
        // Only the concrete class is hooked to avoid super-dispatch alias recursion.
        dispatch_async(dispatch_get_main_queue(),^{
            MirsaInspector *x=[MirsaInspector shared];
            [x install];
            [[NSNotificationCenter defaultCenter] addObserverForName:UISceneDidActivateNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){(void)n;[x install];}];
            [[NSNotificationCenter defaultCenter] addObserverForName:UIWindowDidBecomeVisibleNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){(void)n;[x install];}];
            [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){(void)n;[x install];}];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,5*NSEC_PER_SEC),dispatch_get_main_queue(),^{[x install];[x collect];});
        });
    }
}
