// Mirsa App Lock add-on. Real LocalAuthentication (device owner policy, passcode fallback).
// No custom credential UI, no network, no logging of secrets. Config comes from MirsaAppLock.json in the
// main bundle or MirsaAppLockConfigure(). See ADDON-CONTRACT.md.
#import <UIKit/UIKit.h>
#import <LocalAuthentication/LocalAuthentication.h>
#import <time.h>
#import "AppLockCore.h"
#import "AddonStrings.h"

static ALState gState;
static NSInteger gLang = 0;
static BOOL gConfigured = NO, gObserving = NO, gNoticeShown = NO;
static NSMapTable *gCovers;      // scene (or NSNull key) -> cover window

static uint64_t ALNow(void) { return clock_gettime_nsec_np(CLOCK_MONOTONIC); } // includes device sleep

static NSString *ALT(NSString *k) {
    static NSDictionary *t;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ t = @{
        @"locked": @[@"Locked", @"التطبيق مقفل", @"Gesperrt", @"قفڵ کراوە", @"Girtî ye"],
        @"unlock": @[@"Unlock", @"فتح القفل", @"Entsperren", @"کردنەوە", @"Veke"],
        @"reason": @[@"Unlock to use this app.", @"افتح القفل لاستخدام التطبيق.", @"Entsperre, um die App zu nutzen.", @"بۆ بەکارهێنانی ئەپەکە قفڵەکە بکەرەوە.", @"Ji bo bikaranîna sepanê veke."],
        @"nopass": @[@"App lock is off because this device has no passcode set. Set a device passcode to use it.", @"قفل التطبيق متوقف لأن الجهاز لا يملك رمز مرور. فعّل رمز مرور للجهاز لاستخدامه.", @"Die App-Sperre ist aus, weil auf diesem Gerät kein Code festgelegt ist. Lege einen Gerätecode fest, um sie zu nutzen.", @"قفڵی ئەپ ڕاگیراوە چونکە ئامێرەکە کۆدی نییە. کۆدێک بۆ ئامێرەکە دابنێ.", @"Qufla sepanê girtî ye ji ber ku li ser vê cîhazê pêborîn nehatiye danîn. Pêborînekê deyne."],
        @"unavail": @[@"App lock is off because the system cannot provide device authentication right now.", @"قفل التطبيق متوقف لأن النظام لا يوفر التحقق من الجهاز حالياً.", @"Die App-Sperre ist aus, weil das System die Geräteauthentifizierung gerade nicht bereitstellt.", @"قفڵی ئەپ ڕاگیراوە چونکە سیستەم ئێستا پشتڕاستکردنەوەی ئامێر پێشکەش ناکات.", @"Qufla sepanê girtî ye ji ber ku pergal niha rastandina cîhazê nade."],
        @"ok": @[@"OK", @"حسناً", @"OK", @"باشە", @"Baş e"],
    }; });
    NSArray *a = t[k]; return a[(NSUInteger)gLang < a.count ? gLang : 0];
}

static NSArray<UIWindowScene *> *ALScenes(void) {
    NSMutableArray *r = [NSMutableArray array];
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) if ([s isKindOfClass:UIWindowScene.class]) [r addObject:s];
    return r;
}
static void ALEvaluate(void);
static void ALRefreshWith(UIScene *extra);
static void ALRefresh(void) { ALRefreshWith(nil); }

@interface MirsaALCover : UIWindow
@property(nonatomic,strong) UIButton *button;
@property(nonatomic,strong) UIView *lockBox;
@end
@implementation MirsaALCover
- (instancetype)initWithScene:(UIWindowScene *)scene {
    self = scene ? [super initWithWindowScene:scene] : [super initWithFrame:UIScreen.mainScreen.bounds];
    if (!self) return nil;
    self.windowLevel = UIWindowLevelAlert + 1000;
    UIViewController *vc = [UIViewController new];
    UIVisualEffectView *blur = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterialDark]];
    blur.frame = vc.view.bounds; blur.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [vc.view addSubview:blur];
    UIView *box = [UIView new]; box.translatesAutoresizingMaskIntoConstraints = NO; self.lockBox = box;
    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"lock.fill"]];
    icon.tintColor = UIColor.whiteColor; icon.contentMode = UIViewContentModeScaleAspectFit;
    UILabel *l = [UILabel new]; l.text = ALT(@"locked"); l.textColor = UIColor.whiteColor; l.font = [UIFont systemFontOfSize:20 weight:UIFontWeightSemibold];
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem]; [b setTitle:ALT(@"unlock") forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold]; b.tintColor = UIColor.whiteColor;
    b.backgroundColor = [UIColor colorWithRed:0.45 green:0.27 blue:0.85 alpha:1]; b.layer.cornerRadius = 12;
    b.contentEdgeInsets = UIEdgeInsetsMake(12, 32, 12, 32);
    [b addTarget:self action:@selector(retry) forControlEvents:UIControlEventTouchUpInside];
    self.button = b;
    UIStackView *st = [[UIStackView alloc] initWithArrangedSubviews:@[icon, l, b]];
    st.axis = UILayoutConstraintAxisVertical; st.alignment = UIStackViewAlignmentCenter; st.spacing = 16; st.translatesAutoresizingMaskIntoConstraints = NO;
    [vc.view addSubview:st];
    [NSLayoutConstraint activateConstraints:@[[st.centerXAnchor constraintEqualToAnchor:vc.view.centerXAnchor], [st.centerYAnchor constraintEqualToAnchor:vc.view.centerYAnchor], [icon.heightAnchor constraintEqualToConstant:44], [icon.widthAnchor constraintEqualToConstant:44]]];
    self.lockBox = st;
    self.rootViewController = vc;
    return self;
}
- (void)retry { if (al_manual_retry(&gState)) ALEvaluate(); }
@end

static void ALRefreshWith(UIScene *extra) {
    if (!gCovers) gCovers = [NSMapTable strongToStrongObjectsMapTable];
    BOOL want = al_cover_wanted(&gState);
    NSArray *scenes = ALScenes();
    NSMutableSet *keys = [NSMutableSet set];
    for (UIWindowScene *s in scenes) [keys addObject:s];
    if ([extra isKindOfClass:UIWindowScene.class]) [keys addObject:extra]; // scene still connecting
    if (!keys.count) [keys addObject:NSNull.null];
    for (id k in [[gCovers keyEnumerator] allObjects]) if (![keys containsObject:k]) { MirsaALCover *c = [gCovers objectForKey:k]; c.hidden = YES; [gCovers removeObjectForKey:k]; }
    for (id k in keys) {
        MirsaALCover *c = [gCovers objectForKey:k];
        if (want && !c) { c = [[MirsaALCover alloc] initWithScene:k == NSNull.null ? nil : k]; [gCovers setObject:c forKey:k]; }
        if (!c) continue;
        c.lockBox.hidden = !gState.locked;
        c.button.enabled = !gState.authInFlight;
        c.hidden = !want; // covers stay allocated per scene, only visibility changes
        if (want) c.alpha = 1;
    }
}

static void ALNotice(NSString *key) {
    if (gNoticeShown) return; gNoticeShown = YES;
    UIViewController *vc = nil;
    for (UIWindowScene *s in ALScenes()) for (UIWindow *w in s.windows) if (w.isKeyWindow) vc = w.rootViewController;
    while (vc.presentedViewController) vc = vc.presentedViewController;
    if (!vc) return;
    UIAlertController *a = [UIAlertController alertControllerWithTitle:nil message:ALT(key) preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:ALT(@"ok") style:UIAlertActionStyleDefault handler:nil]];
    [vc presentViewController:a animated:YES completion:nil];
}

static BOOL ALPolicyOK(LAContext *ctx) {
    NSError *e = nil;
    if ([ctx canEvaluatePolicy:LAPolicyDeviceOwnerAuthentication error:&e]) return YES;
    al_policy_result(&gState, e.code == LAErrorPasscodeNotSet ? AL_POLICY_NO_PASSCODE : AL_POLICY_UNAVAILABLE);
    return NO;
}

static void ALEvaluate(void) {
    if (!gState.enabled || gState.authInFlight) return;
    LAContext *ctx = [LAContext new];
    if (!ALPolicyOK(ctx)) { ALRefresh(); ALNotice(gState.disabledReason == AL_POLICY_NO_PASSCODE ? @"nopass" : @"unavail"); return; }
    al_auth_started(&gState); ALRefresh();
    [ctx evaluatePolicy:LAPolicyDeviceOwnerAuthentication localizedReason:ALT(@"reason") reply:^(BOOL success, NSError *err) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!success && err.code == LAErrorPasscodeNotSet) { al_policy_result(&gState, AL_POLICY_NO_PASSCODE); gState.authInFlight = false; ALRefresh(); ALNotice(@"nopass"); return; }
            al_auth_finished(&gState, success);
            // A system/app cancel because we left the foreground must not suppress the prompt on return.
            if (!success && (err.code == LAErrorSystemCancel || err.code == LAErrorAppCancel)) gState.autoPromptSuppressed = false;
            ALRefresh();
        });
    }];
}

void MirsaAppLockConfigure(NSDictionary *cfg) {
    BOOL en = [cfg[@"enabled"] respondsToSelector:@selector(boolValue)] ? [cfg[@"enabled"] boolValue] : NO;
    long grace = [cfg[@"graceSeconds"] respondsToSelector:@selector(longValue)] ? [cfg[@"graceSeconds"] longValue] : 0;
    NSString *lang = [cfg[@"language"] isKindOfClass:NSString.class] ? cfg[@"language"] : nil;
    gLang = MirsaAddonLangIndex(lang);
    al_init(&gState, en, grace);
    gConfigured = YES;
    if (!gObserving) {
        gObserving = YES;
        NSNotificationCenter *nc = NSNotificationCenter.defaultCenter; NSOperationQueue *q = NSOperationQueue.mainQueue;
        [nc addObserverForName:UIApplicationWillResignActiveNotification object:nil queue:q usingBlock:^(NSNotification *__unused n) { al_will_resign(&gState); ALRefresh(); }];
        [nc addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:q usingBlock:^(NSNotification *__unused n) { al_did_background(&gState, ALNow()); ALRefresh(); }];
        [nc addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:q usingBlock:^(NSNotification *__unused n) {
            BOOL prompt = al_did_become_active(&gState, ALNow()); ALRefresh();
            if (prompt) ALEvaluate();
        }];
        // Earliest hooks: the cover is created synchronously when a scene connects and again whenever any window
        // becomes visible, in the same run loop turn, so it commits in the same frame as that window.
        [nc addObserverForName:UISceneWillConnectNotification object:nil queue:q usingBlock:^(NSNotification *n) { ALRefreshWith(n.object); }];
        [nc addObserverForName:UIWindowDidBecomeVisibleNotification object:nil queue:q usingBlock:^(NSNotification *__unused n) { ALRefresh(); }];
        [nc addObserverForName:UIWindowDidBecomeKeyNotification object:nil queue:q usingBlock:^(NSNotification *__unused n) { ALRefresh(); }];
        [nc addObserverForName:UISceneDidDisconnectNotification object:nil queue:q usingBlock:^(NSNotification *__unused n) { ALRefresh(); }];
        [nc addObserverForName:UIApplicationDidFinishLaunchingNotification object:nil queue:q usingBlock:^(NSNotification *__unused n) { ALRefresh(); }];
    }
    if (UIApplication.sharedApplication) dispatch_async(dispatch_get_main_queue(), ^{ ALRefresh(); });
}

__attribute__((constructor)) static void MirsaAppLockInit(void) {
    NSString *p = [NSBundle.mainBundle pathForResource:@"MirsaAppLock" ofType:@"json"];
    NSData *d = p ? [NSData dataWithContentsOfFile:p options:0 error:nil] : nil;
    id cfg = (d && d.length < 4096) ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    if ([cfg isKindOfClass:NSDictionary.class]) MirsaAppLockConfigure(cfg);
}
