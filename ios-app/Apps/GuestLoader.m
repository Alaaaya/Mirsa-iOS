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
#import <sys/stat.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <signal.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <crt_externs.h>
#include <mach/mach.h>
#include <fcntl.h>
#include <sys/fcntl.h>
#include <unistd.h>
#include <sys/stat.h>
#include <limits.h>
#include <errno.h>
#include <stdlib.h>
#include "MirsaLaunchGeneration.h"
#include "MirsaNotesReadProbe.h"

// Mirsa Multitask (MirsaMultitaskRuntime.swift). Both are no-ops while Settings ›
// Multitask is off. prepare runs while HOME and +[NSBundle mainBundle] are still
// Mirsa's; arm runs once the guest is loaded, right before its entry point.
extern void mirsa_multitask_guest_prepare(const char *bundlePath);
extern void mirsa_multitask_guest_arm(void);
// Clears this launch's crash marker; set once the marker is written.
static void (^gClearCrashMarker)(NSNotification *) = nil;
/// A deliberate exit (Mirsa Multitask switching apps or going back to Mirsa) is not a crash.
void MirsaGuestEndedDeliberately(void) { if (gClearCrashMarker) gClearCrashMarker(nil); }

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
static id<UIApplicationDelegate> gGuestAppDelegate = nil;
static id<UIWindowSceneDelegate> gGuestSceneDelegate = nil;

static NSBundle *MirsaGuestMainBundle(id self, SEL _cmd) {
    return gGuestBundle;
}

static int MirsaGuestUIApplicationMain(int argc, char * _Nullable argv[_Nonnull],
                                       NSString *principalClassName,
                                       NSString *delegateClassName) {
    (void)argc;
    (void)argv;
    (void)principalClassName;
    UIApplication *app = UIApplication.sharedApplication;
    UIWindowScene *activeScene = nil;
    for (UIScene *scene in app.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        UIWindowScene *ws = (UIWindowScene *)scene;
        if (ws.activationState == UISceneActivationStateForegroundActive) {
            activeScene = ws;
            break;
        }
        if (!activeScene) activeScene = ws;
    }

    if (delegateClassName.length > 0) {
        Class delCls = NSClassFromString(delegateClassName);
        if (delCls) {
            gGuestAppDelegate = [[delCls alloc] init];
            app.delegate = gGuestAppDelegate;
        }
    }

    if (activeScene) {
        for (UIWindow *w in activeScene.windows) {
            w.hidden = YES;
        }
    }

    if ([gGuestAppDelegate respondsToSelector:@selector(application:willFinishLaunchingWithOptions:)]) {
        [gGuestAppDelegate application:app willFinishLaunchingWithOptions:nil];
    }
    if ([gGuestAppDelegate respondsToSelector:@selector(application:didFinishLaunchingWithOptions:)]) {
        [gGuestAppDelegate application:app didFinishLaunchingWithOptions:nil];
    }

    Class sceneDelCls = nil;
    UISceneConnectionOptions *connOpts = nil;
    if (NSClassFromString(@"UISceneConnectionOptions")) {
        // UIKit marks direct construction unavailable in recent SDK headers.
        // This synthetic guest lifecycle needs an empty runtime options object.
        id options = [UISceneConnectionOptions alloc];
        connOpts = ((id (*)(id, SEL))objc_msgSend)(options, sel_registerName("init"));
    }
    if (activeScene && [gGuestAppDelegate respondsToSelector:@selector(application:configurationForConnectingSceneSession:options:)]) {
        UISceneConfiguration *cfg = [gGuestAppDelegate application:app
                               configurationForConnectingSceneSession:activeScene.session
                                                              options:connOpts];
        sceneDelCls = cfg.delegateClass;
    }
    if (!sceneDelCls) {
        NSDictionary *manifest = gGuestBundle.infoDictionary[@"UIApplicationSceneManifest"];
        NSDictionary *configs = manifest[@"UISceneConfigurations"];
        NSArray *appScenes = configs[@"UIWindowSceneSessionRoleApplication"];
        if ([appScenes isKindOfClass:NSArray.class] && appScenes.count > 0) {
            NSString *name = appScenes.firstObject[@"UISceneDelegateClassName"];
            if ([name isKindOfClass:NSString.class] && name.length > 0) {
                sceneDelCls = NSClassFromString(name);
            }
        }
    }

    if (activeScene && sceneDelCls) {
        gGuestSceneDelegate = [[sceneDelCls alloc] init];
        activeScene.delegate = gGuestSceneDelegate;
        if ([gGuestSceneDelegate respondsToSelector:@selector(scene:willConnectToSession:options:)]) {
            [gGuestSceneDelegate scene:activeScene willConnectToSession:activeScene.session options:connOpts];
        }
        if ([gGuestSceneDelegate respondsToSelector:@selector(sceneWillEnterForeground:)]) {
            [gGuestSceneDelegate sceneWillEnterForeground:activeScene];
        }
        if ([gGuestSceneDelegate respondsToSelector:@selector(sceneDidBecomeActive:)]) {
            [gGuestSceneDelegate sceneDidBecomeActive:activeScene];
        }
    } else if (activeScene) {
        UIWindow *gw = nil;
        if ([gGuestAppDelegate respondsToSelector:@selector(window)]) {
            gw = [(id)gGuestAppDelegate window];
        }
        if (!gw) {
            NSString *sbName = gGuestBundle.infoDictionary[@"UIMainStoryboardFile"];
            if ([sbName isKindOfClass:NSString.class] && sbName.length > 0) {
                UIStoryboard *sb = [UIStoryboard storyboardWithName:sbName bundle:gGuestBundle];
                UIViewController *vc = [sb instantiateInitialViewController];
                if (vc) {
                    gw = [[UIWindow alloc] initWithWindowScene:activeScene];
                    gw.rootViewController = vc;
                    if ([gGuestAppDelegate respondsToSelector:@selector(setWindow:)]) {
                        [(id)gGuestAppDelegate setWindow:gw];
                    }
                }
            }
        }
        if (gw) {
            gw.windowScene = activeScene;
            [gw makeKeyAndVisible];
        }
    }

    if ([gGuestAppDelegate respondsToSelector:@selector(applicationDidBecomeActive:)]) {
        [gGuestAppDelegate applicationDidBecomeActive:app];
    }
    return 0;
}

static void MirsaRebindUIApplicationMainInImage(const struct mach_header_64 *mh, intptr_t slide, void *target, void *replacement) {
    if (!mh || mh->magic != MH_MAGIC_64 || !target || !replacement) return;
    const uint8_t *cmdPtr = (const uint8_t *)(mh + 1);
    for (uint32_t i = 0; i < mh->ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)cmdPtr;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            BOOL isDataConst = (strcmp(seg->segname, "__DATA_CONST") == 0);
            BOOL isData = isDataConst || (strcmp(seg->segname, "__DATA") == 0) || (strcmp(seg->segname, "__DATA_DIRTY") == 0);
            if (isData) {
                const struct section_64 *sects = (const struct section_64 *)(seg + 1);
                for (uint32_t s = 0; s < seg->nsects; s++) {
                    uint32_t kind = sects[s].flags & SECTION_TYPE;
                    if (kind != S_LAZY_SYMBOL_POINTERS && kind != S_NON_LAZY_SYMBOL_POINTERS) continue;
                    void **ptrs = (void **)(sects[s].addr + slide);
                    size_t count = (size_t)(sects[s].size / sizeof(void *));
                    if (count == 0) continue;
                    vm_address_t pageStart = trunc_page((vm_address_t)ptrs);
                    vm_size_t pageLen = round_page((vm_address_t)(ptrs + count)) - pageStart;
                    if (isDataConst) {
                        vm_protect(mach_task_self(), pageStart, pageLen, FALSE, VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY);
                    }
                    for (size_t j = 0; j < count; j++) {
                        if (ptrs[j] == target) ptrs[j] = replacement;
                    }
                    if (isDataConst) {
                        vm_protect(mach_task_self(), pageStart, pageLen, FALSE, VM_PROT_READ);
                    }
                }
            }
        }
        cmdPtr += lc->cmdsize;
    }
}

static void MirsaRebindUIApplicationMainForBundle(NSString *bundlePath) {
    void *target = dlsym(RTLD_DEFAULT, "UIApplicationMain");
    if (!target) return;
    char wantPrefix[PATH_MAX];
    if (!realpath(bundlePath.fileSystemRepresentation, wantPrefix)) {
        strlcpy(wantPrefix, bundlePath.fileSystemRepresentation, sizeof(wantPrefix));
    }
    size_t prefixLen = strlen(wantPrefix);
    uint32_t n = _dyld_image_count();
    for (uint32_t i = 0; i < n; i++) {
        const char *name = _dyld_get_image_name(i);
        if (!name) continue;
        char resolved[PATH_MAX];
        if (!realpath(name, resolved)) strlcpy(resolved, name, sizeof(resolved));
        if (strncmp(resolved, wantPrefix, prefixLen) == 0) {
            const struct mach_header_64 *mh = (const struct mach_header_64 *)_dyld_get_image_header(i);
            intptr_t slide = _dyld_get_image_vmaddr_slide(i);
            MirsaRebindUIApplicationMainInImage(mh, slide, target, (void *)MirsaGuestUIApplicationMain);
        }
    }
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

typedef int (*guest_main_t)(int, char **, char **, char **);


// Tweak code uses the same OS-validated loading path as the guest. Failed
// signatures/dependencies are reported, never bypassed. Libraries stay loaded
// for the lifetime of the guest; toggling takes effect on the next launch.
static BOOL MirsaTweakPathSafe(NSString *path, BOOL directory) {
    NSString *p = path.stringByStandardizingPath;
    if ([p isEqualToString:@"/var"] || [p hasPrefix:@"/var/"]) p = [@"/private" stringByAppendingString:p];
    NSString *walk = @"/";
    struct stat st;
    for (NSString *component in p.pathComponents) {
        if ([component isEqualToString:@"/"]) continue;
        walk = [walk stringByAppendingPathComponent:component];
        if (lstat(walk.fileSystemRepresentation, &st) != 0 || S_ISLNK(st.st_mode)) return NO;
    }
    return directory ? S_ISDIR(st.st_mode) : S_ISREG(st.st_mode);
}

static void MirsaLoadTweakFolder(NSString *root) {
    NSFileManager *fm = NSFileManager.defaultManager;
    // Roots must already exist, created by the native host before launch.
    if (!MirsaTweakPathSafe(root, YES)) return;
    NSArray<NSString *> *names = [[fm contentsOfDirectoryAtPath:root error:nil] sortedArrayUsingSelector:@selector(compare:)];
    NSMutableArray *report = [NSMutableArray array];
    NSUInteger count = 0;
    for (NSString *name in names) {
        if ([name hasPrefix:@"."] || [name hasSuffix:@".disabled"]) continue;
        NSString *binary = nil;
        NSString *candidate = [root stringByAppendingPathComponent:name];
        if ([name hasSuffix:@".dylib"]) {
            binary = candidate;
        } else if ([[NSUUID alloc] initWithUUIDString:name] && MirsaTweakPathSafe(candidate, YES)) {
            binary = [candidate stringByAppendingPathComponent:@"Frameworks/Tweak.dylib"];
            if (![fm fileExistsAtPath:binary]) continue; // disabled packages are inert
        } else {
            continue;
        }
        if (++count > 64) {
            [report addObject:@{@"name": @"", @"error": @"Tweak limit exceeded; remaining entries skipped."}];
            break;
        }
        if (!MirsaTweakPathSafe(binary, NO)) {
            [report addObject:@{@"name": name, @"error": @"Unsafe tweak path; skipped."}];
            continue;
        }
        dlerror();
        void *image = dlopen(binary.fileSystemRepresentation, RTLD_NOW | RTLD_GLOBAL);
        if (!image) {
            const char *reason = dlerror();
            NSString *detail = reason ? [NSString stringWithUTF8String:reason] : @"Unknown loader error";
            [report addObject:@{@"name": name, @"error": detail ?: @"Loader error"}];
        } else {
            [report addObject:@{@"name": name, @"loaded": @YES}];
        }
    }
    NSData *data = [NSJSONSerialization dataWithJSONObject:report options:0 error:nil];
    NSString *reportPath = [root stringByAppendingPathComponent:@".last-load.json"];
    // Atomic replacement never follows a pre-existing report-file symlink.
    [data writeToFile:reportPath options:NSDataWritingAtomic error:nil];
}

static int MirsaLoadAndRunGuest(NSString *bundlePath, NSString *dataPath, BOOL inProcess) {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    BOOL skipTweaks = [NSUserDefaults.standardUserDefaults boolForKey:@"mirsa.containerTweaks.safeMode"];
    NSBundle *guest = [NSBundle bundleWithPath:bundlePath];
    // Mirsa AI Safe Mode: a one-time launch flag set by the owner; cleared right here
    // so only this single launch skips tweak/dylib loading.
    NSString *safeGuestID = guest.bundleIdentifier ?: @"";
    if (safeGuestID.length) {
        NSString *onceKey = [@"mirsa.ai.safeMode.once." stringByAppendingString:safeGuestID];
        if ([d boolForKey:onceKey]) {
            skipTweaks = YES;
            [d removeObjectForKey:onceKey];
            [d setObject:@{@"bundleID": safeGuestID, @"at": @(NSDate.date.timeIntervalSince1970)} forKey:@"mirsa.ai.safeMode.lastLaunch"];
            [d synchronize];
        }
    }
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
    mirsa_multitask_guest_prepare(bundlePath.fileSystemRepresentation);
    if (dataPath.length) MirsaPrepareDataDir(dataPath);

    // +[NSBundle mainBundle] -> guest bundle (Info.plist, resources, bundle id).
    gGuestBundle = guest;
    Method m = class_getClassMethod(NSBundle.class, @selector(mainBundle));
    IMP original = method_setImplementation(m, (IMP)MirsaGuestMainBundle);

    bool notesProbeStarted = MirsaNotesReadProbeBegin(notesProbe, notesReportFD, getenv("HOME"), dataPath.fileSystemRepresentation);
    if (notesReportFD >= 0) close(notesReportFD); // Helper duplicates, never reopens.
    int dlFlags = (inProcess ? RTLD_NOW : RTLD_LAZY) | RTLD_GLOBAL;
    void *handle = dlopen(exe.fileSystemRepresentation, dlFlags);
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

    if (inProcess) {
        MirsaRebindUIApplicationMainForBundle(bundlePath);
    }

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
    gClearCrashMarker = clearMarker;
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:nil usingBlock:clearMarker];
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationWillTerminateNotification object:nil queue:nil usingBlock:clearMarker];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ clearMarker(nil); });
    // Guest classes exist now. Constructors already run by dlopen are not replayed.
    if (!skipTweaks) {
        if (gOrigHome) MirsaLoadTweakFolder([[NSString stringWithUTF8String:gOrigHome] stringByAppendingPathComponent:@"Documents/Tweaks"]);
        MirsaLoadTweakFolder([dataPath stringByAppendingPathComponent:@"Tweaks"]);
    }
    mirsa_multitask_guest_arm();
    int rc = entry(1, gargv, *_NSGetEnviron(), apple);
    if (!inProcess) {
        exit(rc);
    }
    return 0;
}

/// Direct one-tap in-process launch from the active Mirsa UI without suspend, notification, or exit(0).
int MirsaGuestLaunchNow(const char *bundlePathC, const char *dataPathC) {
    if (!bundlePathC) return -1;
    @autoreleasepool {
        NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
        [d removeObjectForKey:kBundleKey];
        [d removeObjectForKey:kDataKey];
        [d removeObjectForKey:kLaunchOwnerKey];
        [d removeObjectForKey:kLaunchRequestedAtKey];
        [d synchronize];
        NSString *bundlePath = [NSString stringWithUTF8String:bundlePathC];
        NSString *dataPath = dataPathC ? [NSString stringWithUTF8String:dataPathC] : @"";
        return MirsaLoadAndRunGuest(bundlePath, dataPath, YES);
    }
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

        return MirsaLoadAndRunGuest(bundlePath, dataPath, NO);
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

// Queue bundle activation with the system, not a URL delivered to our live process.
// Both requests are submitted before a completion may terminate the old process.
// The cold entry point consumes the already-synchronized guest launch record.
int MirsaRelaunchSelf(uint64_t token) {
    if (!MirsaGuestLaunchCurrent(token)) return 0;
    @try {
        Class workspaceClass = NSClassFromString(@"LSApplicationWorkspace");
        SEL sharedSelector = NSSelectorFromString(@"defaultWorkspace");
        Class configurationClass = NSClassFromString(@"_LSOpenConfiguration");
        SEL activation = NSSelectorFromString(@"openApplicationWithBundleIdentifier:configuration:completionHandler:");
        if (!workspaceClass || !configurationClass ||
            ![workspaceClass respondsToSelector:sharedSelector]) return 0;
        id workspace = ((id (*)(id, SEL))objc_msgSend)(workspaceClass, sharedSelector);
        NSString *identifier = NSBundle.mainBundle.bundleIdentifier;
        if (!identifier.length || ![workspace respondsToSelector:activation]) return 0;
        id configuration = [[configurationClass alloc] init];
        if (!configuration) return 0;

        void (^completed)(BOOL, NSError *) = ^(BOOL accepted, NSError *error) {
            if (!accepted || error) return; // Keep the live process and its fallback on rejection.
            dispatch_async(dispatch_get_main_queue(), ^{
                if (!MirsaGuestLaunchCurrent(token)) return;
                // Do not flush UIKit or run destructors while the activation is pending.
                kill(getpid(), SIGKILL);
            });
        };
        for (NSUInteger request = 0; request < 2; request++) {
            ((void (*)(id, SEL, NSString *, id, id))objc_msgSend)(
                workspace, activation, identifier, configuration, completed);
        }
        return 1;
    } @catch (NSException *exception) {
        return 0;
    }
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
