#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <math.h>
#import <dlfcn.h>
#include "live-edit/ScreenExport.inc"
@interface ScreenExportTest : UIResponder <UIApplicationDelegate>
@property(nonatomic,strong) UIWindow *window;
@property(nonatomic,strong) UIWindow *second;
@end
@implementation ScreenExportTest
- (BOOL)application:(UIApplication *)app didFinishLaunchingWithOptions:(NSDictionary *)options {
    self.window=[[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    self.window.rootViewController=[UIViewController new];[self.window makeKeyAndVisible];
    UIView *root=self.window.rootViewController.view;
    UITextField *field=[[UITextField alloc] initWithFrame:CGRectMake(12,30,150,40)];field.text=@"SECRET_FIELD_CONTENT";field.accessibilityIdentifier=@"fixture-field";[root addSubview:field];
    UILabel *label=[[UILabel alloc] initWithFrame:CGRectMake(20,90,160,40)];label.text=@"SECRET_LABEL_CONTENT";label.font=[UIFont boldSystemFontOfSize:22];label.layer.cornerRadius=9;label.layer.shadowOpacity=.5;[root addSubview:label];
    UIVisualEffectView *blur=[[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleLight]];blur.frame=CGRectMake(0,150,100,100);[root addSubview:blur];
    CALayer *extra=[CALayer layer];extra.frame=CGRectMake(1,2,3,4);extra.name=@"not-exported";[root.layer addSublayer:extra];
    self.second=[[UIWindow alloc] initWithFrame:CGRectMake(0,0,30,30)];self.second.rootViewController=[UIViewController new];self.second.hidden=NO;
    NSDictionary *report=LEXScreen();NSData *data=[NSJSONSerialization dataWithJSONObject:report options:0 error:nil];
    NSString *json=[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    NSCAssert(data && [report[@"windows"] count]>=2,@"Missing windows");
    NSCAssert(![json containsString:@"SECRET_FIELD_CONTENT"] && ![json containsString:@"SECRET_LABEL_CONTENT"],@"Text privacy failed");
    NSCAssert([json containsString:@"fixture-field"] && [json containsString:@"UIVisualEffectView"] && [json containsString:@"frameWindow"] && [json containsString:@"shadowOpacity"],@"Missing export fields");
    for(NSString *name in @[@"MirsaLiveEdit",@"MirsaInspector"])NSCAssert(dlopen([[NSBundle.mainBundle pathForResource:name ofType:@"dylib"] fileSystemRepresentation],RTLD_NOW),@"Dylib load failed");
    NSURL *dir=[NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    [data writeToURL:[dir URLByAppendingPathComponent:@"screen-fixture.json"] atomically:YES];
    [@"PASS" writeToURL:[dir URLByAppendingPathComponent:@"result.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    return YES;
}
@end
int main(int argc,char **argv){@autoreleasepool{return UIApplicationMain(argc,argv,nil,NSStringFromClass(ScreenExportTest.class));}}
