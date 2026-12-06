#import "Probe.h"
#import <UIKit/UIKit.h>
#include <dlfcn.h>
extern void MirsaFixtureDependencyAnchor(void);
__attribute__((constructor)) static void initialize(void) {
 MirsaFixtureDependencyAnchor(); probe("guest-ctor");
}
/* Cooperative lifecycle export, deliberately not evidence for arbitrary main(). */
__attribute__((visibility("default"))) void MirsaFixtureAttach(UIWindow *window, NSString *directory) {
 probe("guest-ui");
 UIViewController *vc=[UIViewController new];
 vc.view.backgroundColor=UIColor.systemGreenColor;
 window.rootViewController=vc;
 [window makeKeyAndVisible];
 void *later=dlopen([[directory stringByAppendingPathComponent:@"Later.dylib"] fileSystemRepresentation],RTLD_NOW|RTLD_LOCAL);
 MirsaFixtureRecord("later-dlopen",later!=NULL);
}
int main(int argc, char **argv) { (void)argc; (void)argv; return 0; }
