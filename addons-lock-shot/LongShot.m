// Mirsa Long Screenshot add-on. User initiated only. Captures the largest vertical UIScrollView on screen by
// programmatic scrolling and stitches the frames. No background capture, no DRM bypass. See ADDON-CONTRACT.md.
#import <UIKit/UIKit.h>
#import <Photos/Photos.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <objc/runtime.h>
#import <time.h>
#import "LongShotCore.h"
#import "AddonStrings.h"

// Cross-module signals, posted on the main thread, exactly once per started capture on every end path.
// Other modules may observe them by name, with no link dependency.
__attribute__((visibility("default"))) NSString *const MirsaAddonsLongCaptureWillBeginNotification = @"MirsaAddonsLongCaptureWillBegin";
__attribute__((visibility("default"))) NSString *const MirsaAddonsLongCaptureDidEndNotification = @"MirsaAddonsLongCaptureDidEnd";
static NSInteger gLang;
static BOOL gEnabled, gObserving;
static uint64_t gGeneration;         // bumps on start/cancel/finish
static BOOL gBusy;

static NSString *LST(NSString *k) {
    static NSDictionary *t; static dispatch_once_t once;
    dispatch_once(&once, ^{ t = @{
        @"title": @[@"Long screenshot", @"لقطة شاشة طويلة", @"Langer Screenshot", @"وێنەی شاشەی درێژ", @"Dîmena dirêj"],
        @"here": @[@"From here to the end", @"من هنا حتى النهاية", @"Von hier bis zum Ende", @"لێرەوە تا کۆتایی", @"Ji vir heta dawiyê"],
        @"whole": @[@"Whole page", @"الصفحة كاملة", @"Ganze Seite", @"هەموو پەڕەکە", @"Tevahiya rûpelê"],
        @"cancel": @[@"Cancel", @"إلغاء", @"Abbrechen", @"هەڵوەشاندنەوە", @"Betal"],
        @"notnow": @[@"Not now", @"ليس الآن", @"Nicht jetzt", @"ئێستا نا", @"Niha na"],
        @"offer": @[@"Capture this screen as one long image?", @"هل تريد التقاط هذه الشاشة كصورة طويلة واحدة؟", @"Diesen Bildschirm als ein langes Bild aufnehmen?", @"ئەم شاشەیە وەک یەک وێنەی درێژ بگیرێت؟", @"Ev dîmen wekî yek wêneyê dirêj bê girtin?"],
        @"working": @[@"Capturing… do not touch the screen", @"جارٍ الالتقاط… لا تلمس الشاشة", @"Aufnahme läuft… Bildschirm nicht berühren", @"وێنە دەگیرێت… دەست بە شاشەکە مەدە", @"Tê girtin… dest nede ekranê"],
        @"noscroll": @[@"No scrollable content found on this screen.", @"لم يتم العثور على محتوى قابل للتمرير في هذه الشاشة.", @"Auf diesem Bildschirm wurde kein scrollbarer Inhalt gefunden.", @"ناوەڕۆکی هەڵگەڕاو لەم شاشەیەدا نەدۆزرایەوە.", @"Di vê ekranê de naverokeke bi gerok nehat dîtin."],
        @"secure": @[@"This screen contains a password field, so it was not captured.", @"تحتوي هذه الشاشة على حقل كلمة مرور لذلك لم يتم التقاطها.", @"Dieser Bildschirm enthält ein Passwortfeld und wurde nicht aufgenommen.", @"ئەم شاشەیە خانەی وشەی نهێنی تێدایە بۆیە نەگیرا.", @"Di vê ekranê de qadeke şîfreyê heye ji ber vê nehat girtin."],
        @"trunc": @[@"The page was too long, so only the first part was captured.", @"الصفحة طويلة جداً لذلك تم التقاط الجزء الأول فقط.", @"Die Seite war zu lang, daher wurde nur der erste Teil aufgenommen.", @"پەڕەکە زۆر درێژ بوو بۆیە تەنها بەشی یەکەم گیرا.", @"Rûpel pir dirêj bû ji ber vê tenê beşa pêşîn hat girtin."],
        @"grew": @[@"More content loaded while capturing. Only what was there at the start is included.", @"تم تحميل محتوى إضافي أثناء الالتقاط. تم تضمين ما كان موجوداً عند البداية فقط.", @"Beim Aufnehmen wurde mehr Inhalt geladen. Enthalten ist nur der Stand zu Beginn.", @"لە کاتی گرتندا ناوەڕۆکی زیاتر بارکرا. تەنها ئەوەی لە سەرەتادا هەبوو هاتووە.", @"Di dema girtinê de naveroka zêde barkir. Tenê ya di destpêkê de heye hatiye girtin."],
        @"note": @[@"Protected video, DRM and some web or game content can appear blank.", @"الفيديو المحمي وDRM وبعض محتوى الويب أو الألعاب قد يظهر فارغاً.", @"Geschützte Videos, DRM sowie manche Web- oder Spielinhalte können leer erscheinen.", @"ڤیدیۆی پارێزراو و DRM و هەندێک ناوەڕۆکی وێب یان یاری ڕەنگە بەتاڵ دەرکەون.", @"Vîdyoya parastî, DRM û hin naveroka malperê an lîstikê dibe ku vala xuya bike."],
        @"saved": @[@"Saved to Photos.", @"تم الحفظ في الصور.", @"In Fotos gesichert.", @"لە وێنەکان پاشەکەوت کرا.", @"Di Wêneyan de hat tomarkirin."],
        @"share": @[@"Share", @"مشاركة", @"Teilen", @"هاوبەشکردن", @"Parve bike"],
        @"done": @[@"Done", @"تم", @"Fertig", @"تەواو", @"Qediya"],
        @"denied": @[@"Photos access is off, so you can share the image instead.", @"الوصول إلى الصور متوقف، يمكنك مشاركة الصورة بدلاً من ذلك.", @"Der Zugriff auf Fotos ist aus, du kannst das Bild stattdessen teilen.", @"دەستگەیشتن بە وێنەکان کوژاوەتەوە، دەتوانیت وێنەکە هاوبەش بکەیت.", @"Gihîştina Wêneyan girtî ye, tu dikarî wêneyê parve bikî."],
        @"failed": @[@"Capture failed. Your scroll position was restored.", @"فشل الالتقاط. تمت استعادة موضع التمرير.", @"Aufnahme fehlgeschlagen. Die Scrollposition wurde wiederhergestellt.", @"گرتن سەرکەوتوو نەبوو. شوێنی هەڵگەڕان گەڕایەوە.", @"Girtin têk çû. Cihê gerê hat vegerandin."],
        @"stopped": @[@"Capture stopped. Your scroll position was restored.", @"تم إيقاف الالتقاط. تمت استعادة موضع التمرير.", @"Aufnahme gestoppt. Die Scrollposition wurde wiederhergestellt.", @"گرتن ڕاگیرا. شوێنی هەڵگەڕان گەڕایەوە.", @"Girtin hat sekinandin. Cihê gerê hat vegerandin."],
    }; });
    NSArray *a = t[k]; return a[(NSUInteger)gLang < a.count ? gLang : 0];
}

#pragma mark helpers
static UIWindow *LSKeyWindow(void) {
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if (![s isKindOfClass:UIWindowScene.class] || s.activationState != UISceneActivationStateForegroundActive) continue;
        for (UIWindow *w in ((UIWindowScene *)s).windows) if (w.isKeyWindow) return w;
    }
    return nil;
}
static UIViewController *LSTopVC(UIWindow *w) {
    UIViewController *vc = w.rootViewController;
    while (vc.presentedViewController && !vc.presentedViewController.isBeingDismissed) vc = vc.presentedViewController;
    return vc;
}
static UIEdgeInsets LSInsets(UIScrollView *sv) { return sv.adjustedContentInset; }
static BOOL LSHasSecureField(UIView *v, int depth) {
    if (depth > 40) return YES; // too deep to prove safe
    if ([v isKindOfClass:UITextField.class] && ((UITextField *)v).secureTextEntry) return YES;
    if ([v isKindOfClass:UITextView.class] && ((UITextView *)v).secureTextEntry) return YES;
    for (UIView *s in v.subviews) if (LSHasSecureField(s, depth + 1)) return YES;
    return NO;
}
static void LSCollect(UIView *v, UIView *root, NSMutableArray *out, int depth) {
    if (depth > 60 || v.hidden || v.alpha < 0.01) return;
    if ([v isKindOfClass:UIScrollView.class] && ![v isKindOfClass:UITextView.class]) {
        UIScrollView *sv = (UIScrollView *)v; UIEdgeInsets in = LSInsets(sv);
        BOOL vertical = sv.contentSize.height + in.top + in.bottom > sv.bounds.size.height + 1;
        if (vertical && sv.scrollEnabled && sv.bounds.size.width > 50) [out addObject:sv];
    }
    for (UIView *s in v.subviews) LSCollect(s, root, out, depth + 1);
}
static UIScrollView *LSFindTarget(UIWindow *w) {
    NSMutableArray *c = [NSMutableArray array]; LSCollect(w, w, c, 0);
    UIScrollView *best = nil; CGFloat bestScore = 0;
    for (UIScrollView *sv in c) {
        CGRect r = CGRectIntersection([sv convertRect:sv.bounds toView:w], w.bounds);
        if (CGRectIsNull(r)) continue;
        CGFloat score = r.size.width * r.size.height;
        if (score > bestScore) { bestScore = score; best = sv; }
    }
    return best;
}
static NSString *LSTempDir(void) {
    NSString *d = [NSTemporaryDirectory() stringByAppendingPathComponent:@"MirsaLongShot"];
    [NSFileManager.defaultManager createDirectoryAtPath:d withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions:@0700} error:nil];
    return d;
}
static void LSPurgeTemp(void) {
    NSString *d = LSTempDir(); NSDate *cut = [NSDate dateWithTimeIntervalSinceNow:-3600];
    for (NSString *f in [NSFileManager.defaultManager contentsOfDirectoryAtPath:d error:nil]) {
        NSString *p = [d stringByAppendingPathComponent:f];
        NSDate *m = [NSFileManager.defaultManager attributesOfItemAtPath:p error:nil].fileModificationDate;
        if (!m || [m compare:cut] == NSOrderedAscending) [NSFileManager.defaultManager removeItemAtPath:p error:nil];
    }
}
static void LSAlert(NSString *msg, NSArray<UIAlertAction *> *extra) {
    UIWindow *w = LSKeyWindow(); UIViewController *vc = LSTopVC(w); if (!vc) return;
    UIAlertController *a = [UIAlertController alertControllerWithTitle:LST(@"title") message:msg preferredStyle:UIAlertControllerStyleAlert];
    for (UIAlertAction *x in extra) [a addAction:x];
    [a addAction:[UIAlertAction actionWithTitle:LST(@"done") style:UIAlertActionStyleCancel handler:nil]];
    [vc presentViewController:a animated:YES completion:nil];
}

#pragma mark capture session
@interface MirsaLSSession : NSObject
@property(nonatomic,weak) UIScrollView *sv;
@property(nonatomic) LSPlan plan; @property(nonatomic) LSInput input;
@property(nonatomic) CGPoint originalOffset; @property(nonatomic) BOOL originalInteraction;
@property(nonatomic) int index, failures; @property(nonatomic) uint64_t gen; @property(nonatomic) uint64_t startNs;
@property(nonatomic) BOOL grew; @property(nonatomic) BOOL ended; @property(nonatomic) CGContextRef canvas; @property(nonatomic,strong) dispatch_queue_t q;
@property(nonatomic,strong) UIWindow *hud; @property(nonatomic,strong) UIButton *cancelButton;
@end
static MirsaLSSession *gSession;

static void LSFinish(MirsaLSSession *s, NSString *failKey);

@implementation MirsaLSSession
- (void)dealloc { if (_canvas) CGContextRelease(_canvas); }
- (void)restore {
    UIScrollView *sv = self.sv;
    @try { if (sv) [sv setContentOffset:self.originalOffset animated:NO]; }
    @finally {
        @try { if (sv) sv.userInteractionEnabled = self.originalInteraction; }
        @finally { self.hud.hidden = YES; self.hud = nil; }
    }
}
- (void)cancel { LSFinish(self, @"stopped"); }
@end

static void LSShowHUD(MirsaLSSession *s) {
    UIWindowScene *scene = LSKeyWindow().windowScene; if (!scene) return;
    UIWindow *w = [[UIWindow alloc] initWithWindowScene:scene];
    w.windowLevel = UIWindowLevelAlert + 500; w.backgroundColor = UIColor.clearColor;
    UIViewController *vc = [UIViewController new]; vc.view.backgroundColor = UIColor.clearColor;
    UIView *pill = [UIView new]; pill.backgroundColor = [UIColor colorWithWhite:0.1 alpha:0.92]; pill.layer.cornerRadius = 20; pill.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *l = [UILabel new]; l.text = LST(@"working"); l.textColor = UIColor.whiteColor; l.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium]; l.numberOfLines = 0;
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem]; [b setTitle:LST(@"cancel") forState:UIControlStateNormal]; b.tintColor = [UIColor colorWithRed:0.7 green:0.55 blue:1 alpha:1];
    [b addTarget:s action:@selector(cancel) forControlEvents:UIControlEventTouchUpInside];
    UIStackView *st = [[UIStackView alloc] initWithArrangedSubviews:@[l, b]]; st.spacing = 12; st.alignment = UIStackViewAlignmentCenter; st.translatesAutoresizingMaskIntoConstraints = NO;
    [pill addSubview:st]; [vc.view addSubview:pill];
    [NSLayoutConstraint activateConstraints:@[
        [st.leadingAnchor constraintEqualToAnchor:pill.leadingAnchor constant:16], [st.trailingAnchor constraintEqualToAnchor:pill.trailingAnchor constant:-16],
        [st.topAnchor constraintEqualToAnchor:pill.topAnchor constant:10], [st.bottomAnchor constraintEqualToAnchor:pill.bottomAnchor constant:-10],
        [pill.centerXAnchor constraintEqualToAnchor:vc.view.centerXAnchor], [pill.bottomAnchor constraintEqualToAnchor:vc.view.safeAreaLayoutGuide.bottomAnchor constant:-12],
        [pill.widthAnchor constraintLessThanOrEqualToAnchor:vc.view.widthAnchor constant:-24]]];
    w.rootViewController = vc; w.hidden = NO; s.hud = w;
}

static void LSSavePhotosOrShare(NSURL *url, NSString *notes);

static void LSFinish(MirsaLSSession *s, NSString *failKey) {
    if (s != gSession || s.gen != gGeneration) return;
    gGeneration++; gSession = nil; // late callbacks see a stale generation
    // Restoration can call app-owned scroll/layout overrides. Always release the motion pause,
    // even if one throws, and do not let an observer exception skip canvas/busy cleanup below.
    @try { [s restore]; }
    @catch (NSException *__unused exception) { failKey = @"failed"; }
    @finally {
        if (!s.ended) {
            s.ended = YES;
            @try {
                [NSNotificationCenter.defaultCenter postNotificationName:MirsaAddonsLongCaptureDidEndNotification object:nil userInfo:@{@"result": failKey ? ([failKey isEqualToString:@"stopped"] ? @"cancelled" : @"failed") : @"completed"}];
            } @catch (NSException *__unused exception) { failKey = @"failed"; }
        }
    }
    if (failKey) { gBusy = NO; dispatch_async(s.q, ^{ if (s.canvas) { CGContextRelease(s.canvas); s.canvas = NULL; } }); LSAlert(LST(failKey), nil); return; }
    NSString *notes = @""; if (s.plan.truncated) notes = [notes stringByAppendingFormat:@"%@\n", LST(@"trunc")];
    if (s.grew) notes = [notes stringByAppendingFormat:@"%@\n", LST(@"grew")];
    notes = [notes stringByAppendingString:LST(@"note")];
    dispatch_async(s.q, ^{ // encode off the main thread
        CGImageRef img = s.canvas ? CGBitmapContextCreateImage(s.canvas) : NULL;
        NSURL *url = nil;
        if (img) {
            LSPurgeTemp();
            NSString *p = [LSTempDir() stringByAppendingPathComponent:[NSString stringWithFormat:@"long-%llu.png", (unsigned long long)clock_gettime_nsec_np(CLOCK_MONOTONIC)]];
            url = [NSURL fileURLWithPath:p];
            CGImageDestinationRef d = CGImageDestinationCreateWithURL((__bridge CFURLRef)url, (__bridge CFStringRef)UTTypePNG.identifier, 1, NULL);
            BOOL ok = NO; if (d) { CGImageDestinationAddImage(d, img, NULL); ok = CGImageDestinationFinalize(d); CFRelease(d); }
            if (!ok) url = nil; else [NSFileManager.defaultManager setAttributes:@{NSFileProtectionKey:NSFileProtectionComplete} ofItemAtPath:p error:nil];
            CGImageRelease(img);
        }
        if (s.canvas) { CGContextRelease(s.canvas); s.canvas = NULL; }
        dispatch_async(dispatch_get_main_queue(), ^{ gBusy = NO; if (url) LSSavePhotosOrShare(url, notes); else LSAlert(LST(@"failed"), nil); });
    });
}

static void LSShare(NSURL *url) {
    UIWindow *w = LSKeyWindow(); UIViewController *vc = LSTopVC(w); if (!vc) return;
    UIActivityViewController *a = [[UIActivityViewController alloc] initWithActivityItems:@[url] applicationActivities:nil];
    a.completionWithItemsHandler = ^(UIActivityType __unused t, BOOL __unused c, NSArray *__unused r, NSError *__unused e) { [NSFileManager.defaultManager removeItemAtURL:url error:nil]; };
    a.popoverPresentationController.sourceView = vc.view;
    a.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(vc.view.bounds), CGRectGetMaxY(vc.view.bounds) - 1, 1, 1);
    [vc presentViewController:a animated:YES completion:nil];
}
static void LSSavePhotosOrShare(NSURL *url, NSString *notes) {
    void (^denied)(void) = ^{
        LSAlert([NSString stringWithFormat:@"%@\n%@", LST(@"denied"), notes], @[[UIAlertAction actionWithTitle:LST(@"share") style:UIAlertActionStyleDefault handler:^(UIAlertAction *__unused x) { LSShare(url); }]]);
    };
    [PHPhotoLibrary requestAuthorizationForAccessLevel:PHAccessLevelAddOnly handler:^(PHAuthorizationStatus st) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (st != PHAuthorizationStatusAuthorized && st != PHAuthorizationStatusLimited) { denied(); return; }
            [PHPhotoLibrary.sharedPhotoLibrary performChanges:^{ [PHAssetCreationRequest creationRequestForAssetFromImageAtFileURL:url]; } completionHandler:^(BOOL ok, NSError *__unused e) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (!ok) { denied(); return; }
                    [NSFileManager.defaultManager removeItemAtURL:url error:nil];
                    LSAlert([NSString stringWithFormat:@"%@\n%@", LST(@"saved"), notes], nil);
                });
            }];
        });
    }];
}

static void LSStep(MirsaLSSession *s);
static void LSScheduleStep(MirsaLSSession *s) {
    uint64_t gen = s.gen;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.14 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ if (gen == gGeneration && s == gSession) LSStep(s); });
}
static void LSStep(MirsaLSSession *s) {
    UIScrollView *sv = s.sv;
    if (!sv || !sv.window) { LSFinish(s, @"failed"); return; }
    if (!ls_time_ok((double)(clock_gettime_nsec_np(CLOCK_MONOTONIC) - s.startNs) / 1e9)) { s.plan = (LSPlan){0}; LSFinish(s, @"failed"); return; }
    if (s.index >= s.plan.frames) {
        LSFinish(s, nil); return;
    }
    double target = s.plan.offsets[s.index];
    [sv setContentOffset:CGPointMake(sv.contentOffset.x, target) animated:NO];
    [sv layoutIfNeeded];
    // Let lazy cells, images and headers settle for one more turn of the run loop before drawing.
    dispatch_async(dispatch_get_main_queue(), ^{
        if (s != gSession || s.gen != gGeneration) return;
        UIEdgeInsets in = LSInsets(sv); CGFloat actual = sv.contentOffset.y;
        CGSize bs = sv.bounds.size; double scale = s.plan.scale;
        UIGraphicsImageRendererFormat *f = [UIGraphicsImageRendererFormat preferredFormat]; f.scale = scale; f.opaque = NO;
        UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:bs format:f];
        __block BOOL drew = YES;
        UIImage *frame = [r imageWithActions:^(UIGraphicsImageRendererContext *__unused c) { drew = [sv drawViewHierarchyInRect:CGRectMake(0, 0, bs.width, bs.height) afterScreenUpdates:YES]; }];
        if (!drew || !frame.CGImage) { if (++s.failures > 2) { LSFinish(s, @"failed"); return; } LSScheduleStep(s); return; }
        double cy = ls_canvas_y(actual, in.top, s.input.startY);
        double visH = s.input.visibleHeightPt, W = s.input.widthPt, top = in.top;
        CGFloat drawW = bs.width;
        dispatch_async(s.q, ^{
            if (!s.canvas) return;
            CGContextRef ctx = s.canvas;
            UIGraphicsPushContext(ctx); CGContextSaveGState(ctx);
            CGContextClipToRect(ctx, CGRectMake(0, cy, W, visH));
            [frame drawInRect:CGRectMake(0, cy - top, drawW, bs.height)];
            CGContextRestoreGState(ctx); UIGraphicsPopContext();
        });
        if (sv.contentSize.height > s.input.endY + 40 && s.index == s.plan.frames - 1) s.grew = YES;
        s.index++; LSScheduleStep(s);
    });
}

static void LSStart(UIScrollView *sv, BOOL whole) {
    UIEdgeInsets in = LSInsets(sv);
    CGFloat boundsH = sv.bounds.size.height, visH = boundsH - in.top - in.bottom;
    double contentH = sv.contentSize.height;
    double curY = sv.contentOffset.y + in.top;
    LSInput li = { sv.bounds.size.width, visH, whole ? 0 : MAX(0, curY), contentH, in.top, -in.top,
        MAX(-in.top, contentH + in.bottom - boundsH), MAX(1.0, sv.window.screen.scale) };
    LSPlan plan = ls_plan(li);
    if (!plan.valid) { LSAlert(LST(@"noscroll"), nil); return; }
    MirsaLSSession *s = [MirsaLSSession new];
    s.sv = sv; s.plan = plan; s.input = li; s.originalOffset = sv.contentOffset; s.originalInteraction = sv.userInteractionEnabled;
    s.startNs = clock_gettime_nsec_np(CLOCK_MONOTONIC); s.q = dispatch_queue_create("mirsa.longshot.stitch", DISPATCH_QUEUE_SERIAL);
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    s.canvas = CGBitmapContextCreate(NULL, (size_t)plan.pixelW, (size_t)plan.pixelH, 8, 0, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(cs);
    if (!s.canvas) { LSAlert(LST(@"failed"), nil); return; }
    // Top-left origin, point units, matching UIKit drawing.
    CGContextTranslateCTM(s.canvas, 0, (CGFloat)plan.pixelH); CGContextScaleCTM(s.canvas, (CGFloat)plan.scale, -(CGFloat)plan.scale);
    gGeneration++; s.gen = gGeneration; gSession = s; gBusy = YES;
    [NSNotificationCenter.defaultCenter postNotificationName:MirsaAddonsLongCaptureWillBeginNotification object:nil];
    // Notification delivery is synchronous; an observer may already have cancelled/restored us.
    if (s != gSession || s.gen != gGeneration) return;
    sv.userInteractionEnabled = NO;
    LSShowHUD(s);
    LSScheduleStep(s);
}

static void LSOffer(BOOL fromScreenshot) {
    if (!gEnabled || gBusy) return;
    UIWindow *w = LSKeyWindow(); if (!w) return;
    UIViewController *vc = LSTopVC(w); if (!vc) return;
    if ([vc isKindOfClass:UIAlertController.class] || [vc isKindOfClass:UIActivityViewController.class]) return;
    UIAlertController *a = [UIAlertController alertControllerWithTitle:LST(@"title") message:LST(@"offer") preferredStyle:UIAlertControllerStyleAlert];
    void (^go)(BOOL) = ^(BOOL whole) {
        // Alert is dismissed before capture, so it never appears in the frames.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            UIWindow *kw = LSKeyWindow(); UIScrollView *sv = kw ? LSFindTarget(kw) : nil;
            if (!sv) { LSAlert(LST(@"noscroll"), nil); return; }
            if (LSHasSecureField(sv, 0) || (sv.superview && LSHasSecureField(kw, 0))) { LSAlert(LST(@"secure"), nil); return; }
            LSStart(sv, whole);
        });
    };
    [a addAction:[UIAlertAction actionWithTitle:LST(@"here") style:UIAlertActionStyleDefault handler:^(UIAlertAction *__unused x) { go(NO); }]];
    [a addAction:[UIAlertAction actionWithTitle:LST(@"whole") style:UIAlertActionStyleDefault handler:^(UIAlertAction *__unused x) { go(YES); }]];
    [a addAction:[UIAlertAction actionWithTitle:LST(fromScreenshot ? @"notnow" : @"cancel") style:UIAlertActionStyleCancel handler:nil]];
    [vc presentViewController:a animated:YES completion:nil];
}

#pragma mark gesture
@interface MirsaLSGesture : NSObject <UIGestureRecognizerDelegate>
+ (instancetype)shared; - (void)tap:(UITapGestureRecognizer *)g;
@end
@implementation MirsaLSGesture
+ (instancetype)shared { static MirsaLSGesture *g; static dispatch_once_t o; dispatch_once(&o, ^{ g = [MirsaLSGesture new]; }); return g; }
- (void)tap:(UITapGestureRecognizer *)g { if (g.state == UIGestureRecognizerStateRecognized) LSOffer(NO); }
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)a shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)b { return YES; }
@end
static const void *kLSAttached = &kLSAttached;
static void LSAttach(void) {
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if (![s isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)s).windows) {
            if (objc_getAssociatedObject(w, kLSAttached) || w.windowLevel > UIWindowLevelNormal) continue;
            // Four finger single tap. Other Mirsa tools use two finger triple tap, three finger double tap and three finger long press, so this does not clash and never competes with one or two finger interaction.
            UITapGestureRecognizer *g = [[UITapGestureRecognizer alloc] initWithTarget:MirsaLSGesture.shared action:@selector(tap:)];
            g.numberOfTouchesRequired = 4; g.cancelsTouchesInView = NO; g.delaysTouchesEnded = NO; g.delegate = MirsaLSGesture.shared;
            [w addGestureRecognizer:g]; objc_setAssociatedObject(w, kLSAttached, g, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
}

void MirsaLongShotConfigure(NSDictionary *cfg) {
    gEnabled = [cfg[@"enabled"] respondsToSelector:@selector(boolValue)] ? [cfg[@"enabled"] boolValue] : NO;
    gLang = MirsaAddonLangIndex([cfg[@"language"] isKindOfClass:NSString.class] ? cfg[@"language"] : nil);
    if (!gEnabled || gObserving) return;
    gObserving = YES;
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter; NSOperationQueue *q = NSOperationQueue.mainQueue;
    [nc addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:q usingBlock:^(NSNotification *__unused n) { LSPurgeTemp(); LSAttach(); }];
    [nc addObserverForName:UIWindowDidBecomeVisibleNotification object:nil queue:q usingBlock:^(NSNotification *__unused n) { LSAttach(); }];
    // Only offers a prompt. The system screenshot itself is never intercepted or altered.
    [nc addObserverForName:UIApplicationUserDidTakeScreenshotNotification object:nil queue:q usingBlock:^(NSNotification *__unused n) { LSOffer(YES); }];
    void (^stop)(NSNotification *) = ^(NSNotification *__unused n) { if (gSession) [gSession cancel]; };
    [nc addObserverForName:UIApplicationWillResignActiveNotification object:nil queue:q usingBlock:stop];
    [nc addObserverForName:UIApplicationDidReceiveMemoryWarningNotification object:nil queue:q usingBlock:stop];
}

__attribute__((constructor)) static void MirsaLongShotInit(void) {
    NSString *p = [NSBundle.mainBundle pathForResource:@"MirsaLongShot" ofType:@"json"];
    NSData *d = p ? [NSData dataWithContentsOfFile:p options:0 error:nil] : nil;
    id cfg = (d && d.length < 4096) ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    if ([cfg isKindOfClass:NSDictionary.class]) MirsaLongShotConfigure(cfg);
}
