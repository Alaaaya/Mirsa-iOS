#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <stdatomic.h>
#include "MirsaAdBlock.h"
#include "MirsaAdMatch.h"
#include "domains.inc"

/* Scope: NSURLSession traffic (data, download, upload, background configs) created through the
   public session factories. Direct CFNetwork/CFStream/socket use and WKWebView content are NOT covered.
   TLS is untouched, no request headers, bodies or URLs are read beyond the host name. */

static atomic_bool gEnabled = true;
static atomic_ulong gBlocked = 0;
static NSSet<NSString *> *gAllow;
static NSString *const kHandled = @"MirsaAdBlockHandled";

static BOOL HostAllowedByUser(NSString *host) {
    NSSet *allow = gAllow; if (!allow.count || !host) return NO;
    NSString *h = host.lowercaseString;
    while ([h hasSuffix:@"."]) h = [h substringToIndex:h.length - 1];
    for (NSString *a in allow) { if ([h isEqualToString:a] || [h hasSuffix:[@"." stringByAppendingString:a]]) return YES; }
    return NO;
}
static BOOL ShouldBlock(NSURLRequest *r) {
    if (!atomic_load(&gEnabled)) return NO;
    NSString *scheme = r.URL.scheme.lowercaseString;
    if (![scheme isEqualToString:@"http"] && ![scheme isEqualToString:@"https"]) return NO;
    NSString *host = r.URL.host; if (!host.length) return NO;
    if (HostAllowedByUser(host)) return NO;
    return MirsaAdHostBlocked(host.UTF8String) != 0;
}

@interface MirsaAdBlockProtocol : NSURLProtocol @end
@implementation MirsaAdBlockProtocol
+ (BOOL)canInitWithRequest:(NSURLRequest *)request {
    if ([NSURLProtocol propertyForKey:kHandled inRequest:request]) return NO;
    return ShouldBlock(request);
}
+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request { return request; }
- (void)startLoading {
    atomic_fetch_add(&gBlocked, 1);
    NSError *e = [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCannotConnectToHost userInfo:@{NSLocalizedDescriptionKey: @"Blocked by Mirsa ad blocker"}];
    [self.client URLProtocol:self didFailWithError:e];
}
- (void)stopLoading {}
@end

static void Prepend(NSURLSessionConfiguration *c) {
    if (![c isKindOfClass:NSURLSessionConfiguration.class]) return;
    NSArray *cur = c.protocolClasses ?: @[];
    if ([cur containsObject:MirsaAdBlockProtocol.class]) return;
    NSMutableArray *n = [NSMutableArray arrayWithObject:MirsaAdBlockProtocol.class];
    [n addObjectsFromArray:cur];
    c.protocolClasses = n;
}

static void SwizzleClassMethod(Class cls, SEL sel, id (^makeBlock)(IMP orig)) {
    Method m = class_getClassMethod(cls, sel); if (!m) return;
    IMP orig = method_getImplementation(m);
    method_setImplementation(m, imp_implementationWithBlock(makeBlock(orig)));
}

static void Install(void) {
    MirsaAdLoadList(kMirsaAdDefaultDomains);
    Class cfg = NSURLSessionConfiguration.class;
    SEL sels[] = { @selector(defaultSessionConfiguration), @selector(ephemeralSessionConfiguration) };
    for (int i = 0; i < 2; i++) {
        SEL s = sels[i];
        SwizzleClassMethod(cfg, s, ^id(IMP orig) {
            return ^id(id self) { id c = ((id(*)(id, SEL))orig)(self, s); Prepend(c); return c; };
        });
    }
    SEL bg = @selector(backgroundSessionConfigurationWithIdentifier:);
    SwizzleClassMethod(cfg, bg, ^id(IMP orig) {
        return ^id(id self, NSString *ident) { id c = ((id(*)(id, SEL, NSString *))orig)(self, bg, ident); Prepend(c); return c; };
    });
    Class sess = NSURLSession.class;
    SEL s1 = @selector(sessionWithConfiguration:);
    SwizzleClassMethod(sess, s1, ^id(IMP orig) {
        return ^id(id self, NSURLSessionConfiguration *c) { Prepend(c); return ((id(*)(id, SEL, id))orig)(self, s1, c); };
    });
    SEL s2 = @selector(sessionWithConfiguration:delegate:delegateQueue:);
    SwizzleClassMethod(sess, s2, ^id(IMP orig) {
        return ^id(id self, NSURLSessionConfiguration *c, id d, id q) { Prepend(c); return ((id(*)(id, SEL, id, id, id))orig)(self, s2, c, d, q); };
    });
    [NSURLProtocol registerClass:MirsaAdBlockProtocol.class]; /* sharedSession */
}

int MirsaAdBlockConfigure(const char *json) {
    if (!json) return 0;
    id o = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:json length:strlen(json)] options:0 error:nil];
    if (![o isKindOfClass:NSDictionary.class]) return 0;
    NSDictionary *d = o; id en = d[@"enabled"];
    if (en && ![en isKindOfClass:NSNumber.class]) return 0;
    if (en) atomic_store(&gEnabled, [en boolValue]);
    id al = d[@"allow"];
    if ([al isKindOfClass:NSArray.class]) {
        NSMutableSet *s = [NSMutableSet set];
        for (id x in al) {
            if (![x isKindOfClass:NSString.class]) continue;
            char buf[256];
            if (MirsaAdNormalizeHost([x UTF8String], buf, sizeof buf)) [s addObject:@(buf)];
        }
        gAllow = s;
    }
    return 1;
}
unsigned long MirsaAdBlockBlockedCount(void) { return atomic_load(&gBlocked); }

/* Signing-time config: optional MirsaAdBlock.json at the root of the app bundle (written when the user signs).
   Read only from the main bundle, size capped, invalid content ignored (defaults stay). Changing it needs re-signing. */
static void LoadBundleConfig(void) {
    NSString *path = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"MirsaAdBlock.json"];
    NSData *d = [NSData dataWithContentsOfFile:path];
    if (!d.length || d.length > 16384) return;
    NSString *j = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
    if (j) MirsaAdBlockConfigure(j.UTF8String);
}
__attribute__((constructor)) static void MirsaAdBlockInit(void) { Install(); LoadBundleConfig(); }
