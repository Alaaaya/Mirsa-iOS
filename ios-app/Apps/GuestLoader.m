// GuestLoader.m — AirCard's own minimal in-process app loader ("Container", Beta).
//
// Written from scratch for AirCard. It follows the publicly known idea of
// loading an iOS app's main executable as a library (the approach LiveContainer
// popularised), but contains no LiveContainer code (LiveContainer is AGPL-3.0).
//
// Flow:
//   1. The Apps tab writes the guest's bundle/data paths to NSUserDefaults and
//      relaunches AirCard.
//   2. main() (see main.m) calls AirCardGuestLaunchIfRequested() before
//      SwiftUI starts. If a launch is pending it consumes it (one-shot), points
//      HOME/TMPDIR at the guest's private data folder, makes +[NSBundle
//      mainBundle] return the guest bundle, dlopen()s the guest executable
//      (already patched to MH_DYLIB and signed with the user's dev cert by
//      rust-core/src/container.rs) and jumps to its LC_MAIN entry point.
//   3. If anything fails, the error is stored and AirCard starts normally.
//
// Not supported (documented in the README): app extensions/widgets, push
// notifications, app groups, separate keychain (guests share AirCard's),
// CFBundleGetMainBundle / CFPreferences isolation, URL schemes of the guest.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <UserNotifications/UserNotifications.h>
#import <dlfcn.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <signal.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <crt_externs.h>
#include <fcntl.h>
#include <sys/fcntl.h>
#include <unistd.h>
#include <sys/stat.h>
#include <limits.h>
#include <errno.h>
#include <stdlib.h>
#include "MirsaLaunchGeneration.h"
#include "MirsaNotesReadProbe.h"

static NSString *const kBundleKey = @"aircard.guest.bundlePath";
static NSString *const kDataKey   = @"aircard.guest.dataPath";
static NSString *const kErrorKey  = @"aircard.guest.lastError";

// Every state access and terminal callback is serialized on the main queue.
static MirsaLaunchGeneration launchGeneration;
static NSString *const kLaunchOwnerKey = @"aircard.guest.launchOwner";
static NSString *const kLaunchRequestedAtKey = @"aircard.guest.launchRequestedAt";
static const NSTimeInterval kLaunchRequestMaxAgeSeconds = 120.0;
static NSString *MirsaLaunchOwner(uint64_t token) { return [NSString stringWithFormat:@"%llu", (unsigned long long)token]; }
int MirsaGuestLaunchCurrent(uint64_t token) {
    NSCAssert(NSThread.isMainThread, @"Launch state requires main queue");
    return MirsaLaunchCurrent(&launchGeneration, token);
}
void MirsaGuestLaunchCancel(uint64_t token, int background) {
    NSCAssert(NSThread.isMainThread, @"Launch state requires main queue");
    if (!MirsaLaunchInvalidate(&launchGeneration, token, background != 0)) return;
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    if ([[d stringForKey:kLaunchOwnerKey] isEqualToString:MirsaLaunchOwner(token)]) {
        [d removeObjectForKey:kBundleKey]; [d removeObjectForKey:kDataKey];
        [d removeObjectForKey:kLaunchOwnerKey]; [d removeObjectForKey:kLaunchRequestedAtKey];
        [d synchronize];
    }
    [UNUserNotificationCenter.currentNotificationCenter removePendingNotificationRequestsWithIdentifiers:
        @[[@"aircard.guest.relaunch." stringByAppendingString:MirsaLaunchOwner(token)]]];
}
uint64_t MirsaGuestLaunchBegin(void) {
    MirsaGuestLaunchCancel(launchGeneration.token, 0);
    return MirsaLaunchBegin(&launchGeneration);
}
int MirsaGuestLaunchCommit(uint64_t token) {
    NSCAssert(NSThread.isMainThread, @"Launch state requires main queue");
    return MirsaLaunchCommit(&launchGeneration, token);
}

static NSBundle *gGuestBundle = nil;

static NSBundle *MirsaGuestMainBundle(id self, SEL _cmd) {
    return gGuestBundle;
}

static void MirsaGuestFail(NSString *msg) {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    [d setObject:msg forKey:kErrorKey];
    [d synchronize];
    NSLog(@"[Mirsa Container] %@", msg);
}

static const struct mach_header_64 *MirsaFindImage(const char *path) {
    char want[PATH_MAX];
    if (!realpath(path, want)) strlcpy(want, path, sizeof(want));
    uint32_t n = _dyld_image_count();
    for (uint32_t i = 0; i < n; i++) {
        const char *name = _dyld_get_image_name(i);
        if (!name) continue;
        char have[PATH_MAX];
        if (!realpath(name, have)) strlcpy(have, name, sizeof(have));
        if (strcmp(have, want) == 0) {
            return (const struct mach_header_64 *)_dyld_get_image_header(i);
        }
    }
    return NULL;
}

static uint64_t MirsaEntryOffset(const struct mach_header_64 *h) {
    const uint8_t *p = (const uint8_t *)(h + 1);
    for (uint32_t i = 0; i < h->ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)p;
        if (lc->cmd == LC_MAIN) {
            return ((const struct entry_point_command *)lc)->entryoff;
        }
        p += lc->cmdsize;
    }
    return 0;
}

static char *gOrigHome, *gOrigFixed, *gOrigTmp;

/// Asks the kernel to validate the guest's signature and returns its reason
/// (F_ADDFILESIGS_RETURN + F_CHECK_LV), for the error shown in Mirsa.
NSString *MirsaKernelSignatureCheck(const char *path) {
    int fd = open(path, O_RDONLY);
    if (fd < 0) return [NSString stringWithFormat:@"open errno=%d", errno];
    struct mach_header_64 h;
    if (pread(fd, &h, sizeof(h), 0) != sizeof(h) || h.magic != MH_MAGIC_64) { close(fd); return @"not a thin arm64 Mach-O"; }
    NSMutableData *cmds = [NSMutableData dataWithLength:h.sizeofcmds];
    pread(fd, cmds.mutableBytes, h.sizeofcmds, sizeof(h));
    const uint8_t *p = cmds.bytes; uint32_t dataoff = 0, datasize = 0;
    for (uint32_t i = 0; i < h.ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)p;
        if (lc->cmd == LC_CODE_SIGNATURE) {
            const struct linkedit_data_command *cs = (const struct linkedit_data_command *)lc;
            dataoff = cs->dataoff; datasize = cs->datasize;
        }
        p += lc->cmdsize;
    }
    if (!datasize) { close(fd); return @"no LC_CODE_SIGNATURE"; }
    fsignatures_t sig = {0};
    sig.fs_file_start = 0;
    sig.fs_blob_start = (void *)(uintptr_t)dataoff;
    sig.fs_blob_size = datasize;
    NSString *r;
    if (fcntl(fd, F_ADDFILESIGS_RETURN, &sig) == -1) {
        r = [NSString stringWithFormat:@"F_ADDFILESIGS failed errno=%d (%s)", errno, strerror(errno)];
    } else {
        char msg[1024] = {0};
        fchecklv_t lv = {0};
        lv.lv_file_start = 0;
        lv.lv_error_message_size = sizeof(msg);
        lv.lv_error_message = msg;
        if (fcntl(fd, F_CHECK_LV, &lv) == -1)
            r = [NSString stringWithFormat:@"F_CHECK_LV failed errno=%d: %s", errno, msg];
        else
            r = @"kernel accepts the signature";
    }
    close(fd);
    return r;
}

static void MirsaRestoreEnv(void) {
    if (gOrigHome) setenv("HOME", gOrigHome, 1); else unsetenv("HOME");
    if (gOrigFixed) setenv("CFFIXED_USER_HOME", gOrigFixed, 1); else unsetenv("CFFIXED_USER_HOME");
    if (gOrigTmp) setenv("TMPDIR", gOrigTmp, 1); else unsetenv("TMPDIR");
}

static void MirsaPrepareDataDir(NSString *data) {
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSString *sub in @[@"Documents", @"Library/Preferences", @"Library/Caches",
                            @"Library/Application Support", @"tmp"]) {
        [fm createDirectoryAtPath:[data stringByAppendingPathComponent:sub]
      withIntermediateDirectories:YES attributes:nil error:nil];
    }
    setenv("HOME", data.fileSystemRepresentation, 1);
    setenv("CFFIXED_USER_HOME", data.fileSystemRepresentation, 1);
    NSString *tmp = [[data stringByAppendingPathComponent:@"tmp"] stringByAppendingString:@"/"];
    setenv("TMPDIR", tmp.fileSystemRepresentation, 1);
}

// Host-only output. Pin the trusted sandbox first, then never follow descendant
// symlinks. This never creates or opens a report in the guest data tree.
__attribute__((unused))
static int MirsaNotesHostReport(NSUserDefaults *defaults) {
    char host[PATH_MAX];
    if (!realpath(NSHomeDirectory().fileSystemRepresentation, host)) return -1;
    int home = open(host, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (home < 0) return -1;
    int documents = openat(home, "Documents", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    close(home);
    if (documents < 0) return -1;
    if (mkdirat(documents, "Diagnostics", 0700) != 0 && errno != EEXIST) { close(documents); return -1; }
    int diagnostics = openat(documents, "Diagnostics", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    close(documents);
    if (diagnostics < 0) return -1;
    NSString *name = [NSString stringWithFormat:@"notes-probe-%@.txt", NSUUID.UUID.UUIDString];
    int fd = openat(diagnostics, name.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
    close(diagnostics);
    if (fd >= 0) {
        [defaults setObject:name forKey:@"mirsa.notesProbe.lastHostReport"];
        [defaults synchronize];
    }
    return fd;
}

/// Returns only when no guest launch is pending or the launch failed.
/// On success the guest's main() runs and the process exits with its status.
int MirsaGuestLaunchIfRequested(int argc, char *argv[]) {
    @autoreleasepool {
        NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
        NSString *bundlePath = [d stringForKey:kBundleKey];
        NSString *dataPath = [d stringForKey:kDataKey];
        double requestedAt = [d doubleForKey:kLaunchRequestedAtKey];
        // Disarm removed temporary Notes probe flag in host prefs before any guest HOME mutation.
        if ([d objectForKey:@"mirsa.notesProbe.nextGuestID"] != nil) {
            [d removeObjectForKey:@"mirsa.notesProbe.nextGuestID"];
            [d synchronize];
        }
        if (bundlePath.length == 0) return -1;

        // One-shot: the next normal launch of AirCard opens AirCard again.
        [d removeObjectForKey:kBundleKey];
        [d removeObjectForKey:kDataKey];
        [d removeObjectForKey:kLaunchOwnerKey];
        [d removeObjectForKey:kLaunchRequestedAtKey];
        [d synchronize];

        if (requestedAt > 0.0 && (NSDate.date.timeIntervalSince1970 - requestedAt) > kLaunchRequestMaxAgeSeconds) {
            return -1; // Expired pending launch must never hijack ordinary Mirsa icon taps.
        }

        NSBundle *guest = [NSBundle bundleWithPath:bundlePath];
        NSString *exe = guest.executablePath;
        if (!guest || exe.length == 0) {
            MirsaGuestFail([NSString stringWithFormat:@"Guest bundle missing: %@", bundlePath]);
            return -1;
        }

        BOOL notesProbe = NO;
        int notesReportFD = -1;
        (void)notesReportFD;

        // Remember Mirsa's own environment so a failed launch can put it back;
        // otherwise Mirsa keeps running with the guest's HOME and nests its files.
        const char *oh = getenv("HOME"), *oc = getenv("CFFIXED_USER_HOME"), *ot = getenv("TMPDIR");
        gOrigHome = oh ? strdup(oh) : NULL;
        gOrigFixed = oc ? strdup(oc) : NULL;
        gOrigTmp = ot ? strdup(ot) : NULL;
        if (dataPath.length) MirsaPrepareDataDir(dataPath);

        // +[NSBundle mainBundle] -> guest bundle (Info.plist, resources, bundle id).
        gGuestBundle = guest;
        Method m = class_getClassMethod(NSBundle.class, @selector(mainBundle));
        IMP original = method_setImplementation(m, (IMP)MirsaGuestMainBundle);

        bool notesProbeStarted = MirsaNotesReadProbeBegin(notesProbe, notesReportFD, getenv("HOME"), dataPath.fileSystemRepresentation);
        if (notesReportFD >= 0) close(notesReportFD); // Helper duplicates, never reopens.
        void *handle = dlopen(exe.fileSystemRepresentation, RTLD_LAZY | RTLD_GLOBAL);
        // Capture dlerror first; runtime discovery must not clobber launch diagnostics.
        const char *loadError = handle ? NULL : dlerror();
        NSString *loadErrorText = handle ? nil : [NSString stringWithUTF8String:loadError ?: "unknown"];
        if (notesProbeStarted) MirsaNotesReadProbeDiscoverLoadedClass(); // Once, including dlopen failure.
        if (!handle) {
            NSString *kc = MirsaKernelSignatureCheck(exe.fileSystemRepresentation);
            MirsaGuestFail([NSString stringWithFormat:@"[kernel] %@\n\ndlopen failed: %@", kc, loadErrorText]);
            // Restore so AirCard itself keeps working.
            gGuestBundle = nil;
            method_setImplementation(m, original);
            MirsaRestoreEnv();
            return -1;
        }

        const struct mach_header_64 *h = MirsaFindImage(exe.fileSystemRepresentation);
        uint64_t off = h ? MirsaEntryOffset(h) : 0;
        if (!h || off == 0) {
            MirsaGuestFail(@"Guest has no LC_MAIN entry point");
            gGuestBundle = nil;
            method_setImplementation(m, original);
            MirsaRestoreEnv();
            return -1;
        }

        typedef int (*guest_main_t)(int, char **, char **, char **);
        guest_main_t entry = (guest_main_t)((const uint8_t *)h + off);

        char *gargv[2] = { (char *)exe.fileSystemRepresentation, NULL };
        char *apple[1] = { NULL };
        NSLog(@"[Mirsa Container] launching %@", guest.bundleIdentifier);
        // Crash marker: cleared after 20 s alive or on clean background/terminate; a leftover marker is read by Mirsa next start.
        NSString *markedID = guest.bundleIdentifier ?: @"";
        [d setObject:@{@"bundleID": markedID, @"at": @(NSDate.date.timeIntervalSince1970)} forKey:@"mirsa.guest.crashMarker"];
        [d synchronize];
        void (^clearMarker)(NSNotification *) = ^(NSNotification *n) {
            [d removeObjectForKey:@"mirsa.guest.crashMarker"];
            [d synchronize];
        };
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:nil usingBlock:clearMarker];
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationWillTerminateNotification object:nil queue:nil usingBlock:clearMarker];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ clearMarker(nil); });
        int rc = entry(1, gargv, *_NSGetEnviron(), apple);
        exit(rc);
    }
}

/// For Swift (via @_silgen_name): the kernel's verdict on a file's signature.
extern int csops(pid_t pid, unsigned int ops, void *useraddr, size_t usersize);

/// This process's code-signing flags, for the self-test.
char *MirsaProcessFlags(void) {
    uint32_t f = 0;
    if (csops(getpid(), 0 /* CS_OPS_STATUS */, &f, sizeof(f)) != 0)
        return strdup([NSString stringWithFormat:@"csops errno=%d", errno].UTF8String);
    NSString *s = [NSString stringWithFormat:@"0x%08x get-task-allow=%@ debugged=%@ hard=%@ kill=%@ lib-validation=%@ platform=%@",
        f, (f & 0x4) ? @"yes" : @"NO", (f & 0x10000000) ? @"yes" : @"no",
        (f & 0x100) ? @"yes" : @"no", (f & 0x200) ? @"yes" : @"no",
        (f & 0x2000) ? @"yes" : @"no", (f & 0x4000000) ? @"yes" : @"no"];
    return strdup(s.UTF8String);
}

char *MirsaKernelCheck(const char *path) {
    return strdup(MirsaKernelSignatureCheck(path).UTF8String);
}

// Ask LaunchServices to reopen Mirsa ONLY when already suspended/entitled.
// While Mirsa is active in the foreground without launch entitlements, calling
// openApplicationWithBundleIdentifier: on self immediately invokes done(YES) as
// a no-op and raise(SIGKILL) would dump the user to Home Screen with no relaunch.
int MirsaRelaunchSelf(uint64_t token) {
    if (!MirsaGuestLaunchCurrent(token)) return 0;
    if (UIApplication.sharedApplication.applicationState == UIApplicationStateActive) {
        return 0;
    }
    Class wsClass = NSClassFromString(@"LSApplicationWorkspace");
    id ws = [wsClass performSelector:NSSelectorFromString(@"defaultWorkspace")];
    NSString *bid = NSBundle.mainBundle.bundleIdentifier;
    SEL withConfig = NSSelectorFromString(@"openApplicationWithBundleIdentifier:configuration:completionHandler:");
    Class cfgClass = NSClassFromString(@"_LSOpenConfiguration");
    if (!ws || !bid) return 0;
    void (^done)(BOOL, NSError *) = ^(BOOL ok, NSError *err) {
        (void)err;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (ok && MirsaGuestLaunchCurrent(token) &&
                UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
                raise(SIGKILL);
            }
        });
    };
    if (cfgClass && [ws respondsToSelector:withConfig]) {
        id cfg = [[cfgClass alloc] init];
        ((void (*)(id, SEL, NSString *, id, id))objc_msgSend)(ws, withConfig, bid, cfg, done);
        return 1;
    }
    return 0;
}


// Targeted, read-only local query. Missing/filtered/unsupported results are UNKNOWN,
// never proof of absence. Do not enumerate apps or infer presence from URL schemes.
int MirsaInstalledBundleState(const char *bundleID) {
    @try {
        if (!bundleID) return -1;
        NSString *bid = [NSString stringWithUTF8String:bundleID];
        Class cls = NSClassFromString(@"LSApplicationProxy");
        SEL lookup = NSSelectorFromString(@"applicationProxyForIdentifier:");
        if (!bid.length || ![cls respondsToSelector:lookup]) return -1;
        id proxy = ((id (*)(id, SEL, id))objc_msgSend)(cls, lookup, bid);
        SEL identifier = NSSelectorFromString(@"bundleIdentifier");
        SEL installed = NSSelectorFromString(@"isInstalled");
        if (!proxy || ![proxy respondsToSelector:identifier] || ![proxy respondsToSelector:installed]) return -1;
        NSString *actual = ((id (*)(id, SEL))objc_msgSend)(proxy, identifier);
        if (![actual isKindOfClass:NSString.class] || [actual caseInsensitiveCompare:bid] != NSOrderedSame) return -1;
        // A negative from this private API can be privacy-filtered or offloaded.
        // Only a positive is reliable enough to block replacement.
        return ((BOOL (*)(id, SEL))objc_msgSend)(proxy, installed) ? 1 : -1;
    } @catch (NSException *exception) { return -1; }
}
