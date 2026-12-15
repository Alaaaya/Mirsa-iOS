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
        NSString *home = NSHomeDirectory().stringByResolvingSymlinksInPath;
        // Only the canonical OS application-data container is an acceptable anchor.
        NSString *prefix = @"/private/var/mobile/Containers/Data/Application/";
        if ([home hasPrefix:@"/var/"]) home = [@"/private" stringByAppendingString:home];
        NSString *leaf = [home substringFromIndex:MIN(home.length, prefix.length)];
        const char *fixed = getenv("CFFIXED_USER_HOME");
        BOOL fixedMatches = !fixed || [[NSString stringWithUTF8String:fixed].stringByResolvingSymlinksInPath isEqualToString:NSHomeDirectory().stringByResolvingSymlinksInPath];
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
