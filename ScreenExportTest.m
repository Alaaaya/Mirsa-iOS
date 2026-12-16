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
    root.tintColor=[UIColor colorWithDisplayP3Red:1.25 green:-0.1 blue:0.4 alpha:1];
    NSString *hex=LEXColor(root.tintColor,root.traitCollection);
    NSCAssert(hex.length==9,@"Invalid extended-range color");
    NSDictionary *plain=LEXView([UIView new],self.window);
    NSCAssert(!plain[@"transform"] && !plain[@"hidden"] && !plain[@"alpha"],@"Default view values not omitted");
    NSCAssert(!plain[@"layer"][@"shadowOpacity"] && !plain[@"layer"][@"sublayerTransform"],@"Default layer values not omitted");
    NSDictionary *report=LEXScreen();NSData *data=[NSJSONSerialization dataWithJSONObject:report options:0 error:nil];
    NSString *json=[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    NSCAssert(data && [report[@"windows"] count]>=2,@"Missing windows");
    NSCAssert(![json containsString:@"SECRET_FIELD_CONTENT"] && ![json containsString:@"SECRET_LABEL_CONTENT"],@"Text privacy failed");
    NSCAssert([json containsString:@"fixture-field"] && [json containsString:@"UIVisualEffectView"] && [json containsString:@"frameWindow"] && [json containsString:@"shadowOpacity"],@"Missing export fields");
    for(NSString *name in @[@"MirsaLiveEdit",@"MirsaInspector"])NSCAssert(dlopen([[NSBundle.mainBundle pathForResource:name ofType:@"dylib"] fileSystemRepresentation],RTLD_NOW),@"Dylib load failed");
    void *collector=dlopen([[NSBundle.mainBundle pathForResource:@"MirsaInspector" ofType:@"dylib"] fileSystemRepresentation],RTLD_NOW);
    NSArray *(*collect)(void)=(NSArray *(*)(void))dlsym(collector,"MICollectedClasses");
    NSCAssert(collect,@"Collector symbol missing");
    NSCAssert(dlopen([[NSBundle.mainBundle pathForResource:@"MIExportFixture" ofType:@"dylib"] fileSystemRepresentation],RTLD_NOW),@"Swift fixture failed to load");
    NSArray *classes=collect();
    NSCAssert(classes.count>0,@"Collector classes empty");
    BOOL found=NO,swiftFound=NO,nativeSwiftFound=NO;
    for(NSDictionary *entry in classes)if([entry[@"class"] isEqual:@"ScreenExportTest"])found=YES;
    for(NSDictionary *entry in classes){
        if([entry[@"class"] isEqual:@"MISwiftFixture"])swiftFound=YES;
        if([entry[@"class"] containsString:@"NativeSwiftFixture"])nativeSwiftFound=YES;
    }
    NSCAssert(swiftFound && nativeSwiftFound,@"Swift framework classes missing");
    NSCAssert(found,@"Main executable class absent");
    NSURL *dir=[NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    [[NSJSONSerialization dataWithJSONObject:@{@"classes":classes} options:0 error:nil] writeToURL:[dir URLByAppendingPathComponent:@"collector-fixture.json"] atomically:YES];
    [data writeToURL:[dir URLByAppendingPathComponent:@"screen-fixture.json"] atomically:YES];
    [@"PASS" writeToURL:[dir URLByAppendingPathComponent:@"result.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    return YES;
}
@end
int main(int argc,char **argv){@autoreleasepool{return UIApplicationMain(argc,argv,nil,NSStringFromClass(ScreenExportTest.class));}}
