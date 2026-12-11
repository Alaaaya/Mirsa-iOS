#import "MirsaTokenHandoffIdentity.h"
#import <Security/Security.h>
#import <dlfcn.h>

NSDictionary<NSString *, id> *MirsaTokenHandoffRuntimeEntitlements(void) {
    typedef CFTypeRef (*Create)(CFAllocatorRef);
    typedef CFTypeRef (*Copy)(CFTypeRef, CFStringRef, CFErrorRef *);
    void *library = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_NOW | RTLD_LOCAL);
    if (!library) return nil;
    Create create = (Create)dlsym(library, "SecTaskCreateFromSelf");
    Copy copy = (Copy)dlsym(library, "SecTaskCopyValueForEntitlement");
    CFTypeRef task = create ? create(kCFAllocatorDefault) : NULL;
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    BOOL valid = task && copy;
    if (valid) {
        for (NSString *key in @[@"application-identifier", @"com.apple.developer.team-identifier", @"keychain-access-groups"]) {
            CFErrorRef error = NULL;
            CFTypeRef value = copy(task, (__bridge CFStringRef)key, &error);
            if (!value || error) valid = NO;
            if (value) { result[key] = (__bridge id)value; CFRelease(value); }
            if (error) CFRelease(error);
        }
    }
    if (task) CFRelease(task);
    dlclose(library);
    return valid ? [result copy] : nil;
}
