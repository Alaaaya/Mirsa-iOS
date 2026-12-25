// MirsaMultitaskRelaunch.m — Mirsa Multitask: leave the running container app.
//
// Written from scratch for Mirsa. A container app owns this whole process (see
// GuestLoader.m), so switching apps or going back to Mirsa ends the process and lets
// Mirsa start again, the same LaunchServices activation the Apps tab uses
// (MirsaRelaunchSelf). The bundle identifier is Mirsa's own, captured before the
// guest replaced +[NSBundle mainBundle]. No network, no files.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <signal.h>
#include <unistd.h>

/// Queues activation of Mirsa's own bundle and ends this process once LaunchServices
/// accepted it. Returns 1 when the request was queued, 0 when it could not be made
/// (the caller then shows how to reopen Mirsa).
int MirsaMultitaskRelaunchHost(const char *hostBundleID) {
    if (!hostBundleID || !hostBundleID[0]) return 0;
    @try {
        Class workspaceClass = NSClassFromString(@"LSApplicationWorkspace");
        SEL sharedSelector = NSSelectorFromString(@"defaultWorkspace");
        Class configurationClass = NSClassFromString(@"_LSOpenConfiguration");
        SEL activation = NSSelectorFromString(@"openApplicationWithBundleIdentifier:configuration:completionHandler:");
        if (!workspaceClass || !configurationClass ||
            ![workspaceClass respondsToSelector:sharedSelector]) return 0;
        id workspace = ((id (*)(id, SEL))objc_msgSend)(workspaceClass, sharedSelector);
        if (!workspace || ![workspace respondsToSelector:activation]) return 0;
        NSString *identifier = [NSString stringWithUTF8String:hostBundleID];
        id configuration = [[configurationClass alloc] init];
        if (!identifier.length || !configuration) return 0;

        void (^completed)(BOOL, NSError *) = ^(BOOL accepted, NSError *error) {
            if (!accepted || error) return; // The caller's fallback explains how to reopen Mirsa.
            dispatch_async(dispatch_get_main_queue(), ^{
                // State was written synchronously before this call. Do not run guest teardown.
                kill(getpid(), SIGKILL);
            });
        };
        // Both requests are queued before a completion may end this process.
        for (NSUInteger request = 0; request < 2; request++) {
            ((void (*)(id, SEL, NSString *, id, id))objc_msgSend)(
                workspace, activation, identifier, configuration, completed);
        }
        return 1;
    } @catch (NSException *exception) {
        return 0;
    }
}
