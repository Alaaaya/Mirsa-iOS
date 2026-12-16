// main.m — AirCard entry point.
//
// Gives the Container loader a chance to run a guest app before SwiftUI
// starts; otherwise hands over to the SwiftUI app (AirCardApp).
#import <Foundation/Foundation.h>
#include "MirsaHostRoots.h"
#include "MirsaInstallOwnership.h"

extern int MirsaGuestLaunchIfRequested(int argc, char *argv[]);
extern void mirsa_swift_main(void);

int main(int argc, char *argv[]) {
    @autoreleasepool {
        NSString *normalize = ^NSString *(NSString *p) {
            if (!p) return nil;
            NSString *r = p.stringByResolvingSymlinksInPath;
            if ([r hasPrefix:@"/var/"]) r = [@"/private" stringByAppendingString:r];
            while ([r hasSuffix:@"/"] && r.length > 1) r = [r substringToIndex:r.length - 1];
            return r;
        };
        NSString *home = normalize(NSHomeDirectory());
        // Only the canonical OS application-data container is an acceptable anchor.
        NSString *prefix = @"/private/var/mobile/Containers/Data/Application/";
        NSString *leaf = [home substringFromIndex:MIN(home.length, prefix.length)];
        const char *fixed = getenv("CFFIXED_USER_HOME");
        NSString *fixedNorm = fixed ? normalize([NSString stringWithUTF8String:fixed]) : nil;
        BOOL fixedMatches = !fixed || [fixedNorm isEqualToString:home];
        if ([home hasPrefix:prefix] && [[NSUUID alloc] initWithUUIDString:leaf] && fixedMatches)
            MirsaHostRootsCapture(home.fileSystemRepresentation, getenv("HOME"));
        else
            MirsaHostRootsCapture(NULL, NULL); // permanently disabled, no runtime fallback
    }
    MirsaGuestLaunchIfRequested(argc, argv); // returns only when nothing to launch / failed
    MirsaInstallOwnedRecover(); // host only, never while a guest owns this process
    mirsa_swift_main();
    return 0;
}
