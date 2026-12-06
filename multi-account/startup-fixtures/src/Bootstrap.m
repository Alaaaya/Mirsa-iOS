#import <UIKit/UIKit.h>
#import <LocalAuthentication/LocalAuthentication.h>
#import <Security/Security.h>
#import <mach-o/dyld.h>
#include <dlfcn.h>
#include <sqlite3.h>
#include <pthread.h>
#include "Gate.h"

static MGate gate;
static NSMutableDictionary *events;
static UIWindow *fixtureWindow;
static NSString *fixtureRoot;
static BOOL authorized;
static NSString *seedError;
static NSString *loadError;
static unsigned unauthorizedProbes;
static void *guestHandle;
int MirsaFixtureAuthorized(void) { return authorized; }
/* Fixed storage exists before +load/constructors. Never lose eager evidence. */
static struct { char phase[64]; BOOL valid; BOOL beforeAuthorization; } rawEvents[16];
static unsigned rawEventCount;
void MirsaFixtureRecord(const char *phase, int valid) {
    if (!pthread_main_np() || rawEventCount>=16 || strlen(phase)>=64) abort();
    for(unsigned i=0;i<rawEventCount;i++) if(strcmp(rawEvents[i].phase,phase)==0) abort();
    if (!authorized) unauthorizedProbes++;
    strcpy(rawEvents[rawEventCount].phase,phase);
    rawEvents[rawEventCount].valid=valid!=0;
    rawEvents[rawEventCount].beforeAuthorization=!authorized;
    rawEventCount++;
}
static BOOL guestAbsent(void) {
 for(uint32_t i=0;i<_dyld_image_count();i++) {
    const char *name=_dyld_get_image_name(i);
    if(name && (strstr(name,"Guest.dylib") || strstr(name,"Dependency.dylib") || strstr(name,"Later.dylib"))) return NO;
 }
 return YES;
}
static void report(BOOL expectedAllowed, NSString *error) {
 NSMutableArray *beforeAuthorization=[NSMutableArray new];
 for(unsigned i=0;i<rawEventCount;i++) {
   NSString *phase=@(rawEvents[i].phase);
   events[phase]=@(rawEvents[i].valid);
   if(rawEvents[i].beforeAuthorization) [beforeAuthorization addObject:phase];
 }

 NSArray *phases=@[@"dependency-ctor",@"dependency-load",@"guest-ctor",@"guest-ui",@"later-ctor",@"later-load",@"later-dlopen"];
 BOOL pass=error==nil && unauthorizedProbes==0;
 if(expectedAllowed) {
    pass = pass && gate.state==MG_LOADED && events.count==phases.count;
    for(NSString *key in phases) pass=pass && [events[key] boolValue];
 } else pass=pass && gate.state==MG_DENIED && events.count==0 && guestAbsent() && gate.load_attempts==0;
 NSDictionary *result=@{@"passed":@(pass),@"allowed":@(expectedAllowed),@"events":events,
    @"beforeAuthorization":beforeAuthorization, @"loadAttempts":@(gate.load_attempts),@"unauthorizedProbes":@(unauthorizedProbes),@"error":error ?: @"",
    @"scope":@"fixture-only cooperative lifecycle, not arbitrary application isolation"};
 NSData *json=[NSJSONSerialization dataWithJSONObject:result options:NSJSONWritingPrettyPrinted error:NULL];
 [json writeToFile:[fixtureRoot stringByAppendingPathComponent:@"result.json"] atomically:YES];
 UILabel *label=[UILabel new];
 label.frame=CGRectMake(24,100,340,180); label.numberOfLines=0;
 label.text=pass ? @"Fixture PASS" : @"Fixture FAILED";
 label.textColor=UIColor.labelColor;
 [fixtureWindow.rootViewController.view addSubview:label];
}
static bool loadGuest(void *context) {
 (void)context;
 NSString *directory=[NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"Frameworks"];
 NSString *path=[directory stringByAppendingPathComponent:@"Guest.dylib"];
 guestHandle=dlopen(path.fileSystemRepresentation,RTLD_NOW|RTLD_LOCAL);
 if(!guestHandle) { const char *error=dlerror(); loadError=error ? @(error) : @"dlopen failed without diagnostic"; return false; }
 typedef void (*Attach)(UIWindow *,NSString *);
 Attach attach=(Attach)dlsym(guestHandle,"MirsaFixtureAttach");
 if(!attach) { const char *error=dlerror(); loadError=error ? @(error) : @"Guest export missing"; return false; }
 attach(fixtureWindow,directory);
 return true;
}
static void decide(BOOL allow) {
 if(!NSThread.isMainThread || !mg_decide(&gate,allow)) abort();
 authorized=allow;
 if(!allow) { report(NO,nil); return; }
 BOOL ok=mg_load(&gate,loadGuest,NULL);
 report(YES,ok ? nil : (loadError ?: @"Deferred guest load failed"));
}
static BOOL seed(void) {
 NSData *value=[@"fixture-only" dataUsingEncoding:NSUTF8StringEncoding];
 NSError *writeError=nil;
 if(![value writeToFile:[fixtureRoot stringByAppendingPathComponent:@"sentinel"] options:NSDataWritingAtomic error:&writeError]) { seedError=[NSString stringWithFormat:@"Sentinel write domain=%@ code=%ld",writeError.domain,(long)writeError.code]; return NO; }
 sqlite3 *db=NULL;
 int status=sqlite3_open([[fixtureRoot stringByAppendingPathComponent:@"fixture.sqlite"] fileSystemRepresentation],&db);
 if(status!=SQLITE_OK) { seedError=[NSString stringWithFormat:@"SQLite open %d",status]; if(db) sqlite3_close(db); return NO; }
 status=sqlite3_exec(db,"CREATE TABLE IF NOT EXISTS proof(value TEXT); DELETE FROM proof; INSERT INTO proof VALUES('fixture-only');",NULL,NULL,NULL);
 sqlite3_close(db); if(status!=SQLITE_OK) { seedError=[NSString stringWithFormat:@"SQLite seed %d",status]; return NO; }
 NSDictionary *query=@{(__bridge id)kSecClass:(__bridge id)kSecClassGenericPassword,
    (__bridge id)kSecAttrService:@"com.mirsa.startupproof.fixture",
    (__bridge id)kSecAttrAccount:@"fixture-only"};
 /* Only this disposable app's synthetic fixture item is changed. */
 OSStatus deleted=SecItemDelete((__bridge CFDictionaryRef)query);
 if(deleted!=errSecSuccess && deleted!=errSecItemNotFound) { seedError=[NSString stringWithFormat:@"Keychain delete %d",(int)deleted]; return NO; }
 NSMutableDictionary *add=[query mutableCopy];
 add[(__bridge id)kSecValueData]=value;
 add[(__bridge id)kSecAttrAccessible]=(__bridge id)kSecAttrAccessibleWhenUnlockedThisDeviceOnly;
 OSStatus added=SecItemAdd((__bridge CFDictionaryRef)add,NULL);
 if(added!=errSecSuccess) seedError=[NSString stringWithFormat:@"Keychain add %d",(int)added];
 return added==errSecSuccess;
}
static NSString *text(NSString *key) {
 NSString *lang=NSLocale.preferredLanguages.firstObject ?: @"en";
 NSDictionary *strings;
 if([lang hasPrefix:@"ar"]) strings=@{@"title":@"اختبار بدء التشغيل",@"open":@"فتح باستخدام Face ID",@"cancel":@"إلغاء",@"reason":@"فتح حساب الاختبار"};
 else if([lang hasPrefix:@"de"]) strings=@{@"title":@"Starttest",@"open":@"Mit Face ID öffnen",@"cancel":@"Abbrechen",@"reason":@"Testkonto öffnen"};
 else if([lang hasPrefix:@"ku"]) strings=@{@"title":@"Ceribandina destpêkê",@"open":@"Bi Face ID veke",@"cancel":@"Betal bike",@"reason":@"Hesabê ceribandinê veke"};
 else if([lang hasPrefix:@"ckb"]) strings=@{@"title":@"تاقیکردنەوەی دەستپێک",@"open":@"کردنەوە بە Face ID",@"cancel":@"هەڵوەشاندنەوە",@"reason":@"کردنەوەی هەژماری تاقیکردنەوە"};
 else strings=@{@"title":@"Startup proof",@"open":@"Open with Face ID",@"cancel":@"Cancel",@"reason":@"Open the test account"};
 return strings[key];
}
@interface MirsaProofDelegate : UIResponder <UIApplicationDelegate>
@property(nonatomic,strong) UIWindow *window;
@property(nonatomic,strong) LAContext *authentication;
@end
@implementation MirsaProofDelegate
- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)options {
 (void)application; (void)options;
 events=[NSMutableDictionary new];
 fixtureRoot=NSSearchPathForDirectoriesInDomains(NSDocumentDirectory,NSUserDomainMask,YES).firstObject;
 setenv("MIRSA_FIXTURE_ROOT",fixtureRoot.fileSystemRepresentation,1);
 self.window=[[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
 fixtureWindow=self.window;
 UIViewController *vc=[UIViewController new];
 vc.view.backgroundColor=UIColor.systemBackgroundColor;
 self.window.rootViewController=vc;
 [self.window makeKeyAndVisible];
 /* UIKit has exactly one main. No waiting in constructors or dyld callbacks. */
 dispatch_async(dispatch_get_main_queue(),^{
   if(!guestAbsent() || !seed()) { report(NO,seedError ?: @"Eager guest graph or fixture seeding failure"); return; }
   NSArray *args=NSProcessInfo.processInfo.arguments;
   if([args containsObject:@"--fixture-allow"]) { decide(YES); return; }
   if([args containsObject:@"--fixture-deny"]) { decide(NO); return; }
   UIAlertController *alert=[UIAlertController alertControllerWithTitle:text(@"title")
      message:nil preferredStyle:UIAlertControllerStyleAlert];
   [alert addAction:[UIAlertAction actionWithTitle:text(@"cancel") style:UIAlertActionStyleCancel
      handler:^(UIAlertAction *action){ (void)action; decide(NO); }]];
   [alert addAction:[UIAlertAction actionWithTitle:text(@"open") style:UIAlertActionStyleDefault
      handler:^(UIAlertAction *action){
       (void)action;
       self.authentication=[LAContext new];
       NSError *error=nil;
       if(![self.authentication canEvaluatePolicy:LAPolicyDeviceOwnerAuthenticationWithBiometrics error:&error]) { decide(NO); return; }
       [self.authentication evaluatePolicy:LAPolicyDeviceOwnerAuthenticationWithBiometrics localizedReason:text(@"reason")
         reply:^(BOOL success,NSError *failure){
          (void)failure;
          dispatch_async(dispatch_get_main_queue(),^{ decide(success); });
       }];
   }]];
   [vc presentViewController:alert animated:YES completion:nil];
 });
 return YES;
}
@end
int main(int argc,char **argv) {
 @autoreleasepool { return UIApplicationMain(argc,argv,nil,NSStringFromClass(MirsaProofDelegate.class)); }
}
